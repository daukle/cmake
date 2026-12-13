local targets = daukle.require("lib/targets")
local tests = daukle.require("lib/tests")

local RUN_TARGET_KEYS = { name = true, target = true, args = true, workingDirectory = true }

--- The tasks this toolchain declares itself, which a run target's task would collide with.
local RESERVED_TASKS = { build = true, run = true, configure = true, plan = true, [tests.TEST_TASK] = true }

local CMAKE_TARGETS = {
  all = true, clean = true, help = true, install = true, package = true, package_source = true, test = true,
  zero_check = true, all_build = true, run_tests = true, edit_cache = true, rebuild_cache = true,
  list_install_components = true,
}

local DASHBOARD_PREFIXES = { "nightly", "experimental", "continuous" }

local function is_like_a_dashboard_target(task, dashboard)
  if not dashboard then return false end
  for _, prefix in ipairs(DASHBOARD_PREFIXES) do
    if string.sub(task, 1, #prefix) == prefix then return true end
  end
  return false
end

local ROOT_WORKING_DIRECTORY_ADVICE = "where a run target runs by default, so omit it"

local function is_run_target_name(value)
  return type(value) == "string" and string.match(value, "^[%w_%.%-]+$") ~= nil
end

local function checked_name(value, at, target_tasks, seen, dashboard)
  if not is_run_target_name(value) then
    error(string.format('%s needs a "name" of letters, digits, ".", "_" and "-", not "%s"', at,
                        tostring(value)), 0)
  end
  local task = targets.task_name_of(value)
  if CMAKE_TARGETS[task] then
    error(string.format('%s is called "%s", which CMake reserves for a target of its own', at, value), 0)
  end
  if is_like_a_dashboard_target(task, dashboard) then
    error(string.format('%s is called "%s", which collides with the dashboard targets include(CTest) adds,'
                        .. ' such as Nightly and ExperimentalSubmit', at, value), 0)
  end
  if RESERVED_TASKS[task] then
    error(string.format('%s is called "%s", which is already a task this toolchain declares:'
                        .. ' "cmake:%s" is taken', at, value, task), 0)
  end
  if target_tasks[task] ~= nil then
    error(string.format('%s is called "%s", and so is the target "%s": CMake names a target once,'
                        .. ' and a run target is one', at, value, target_tasks[task]), 0)
  end
  if seen[task] ~= nil then
    error(string.format('%s and %s are both called "%s": they would be one CMake target and one task',
                        seen[task], at, value), 0)
  end
  seen[task] = at
  return value
end

local function checked_target(value, at, executables)
  if type(value) ~= "string" then
    error(string.format('%s needs a "target" naming the executable it runs, as a string', at), 0)
  end
  if not executables[value] then
    error(string.format('%s runs "%s", which is not an executable target this manifest declares:'
                        .. ' a run target runs a program the build produces', at, value), 0)
  end
  return value
end

--- Every declared run target, as `{ name, target, args, workingDirectory }`, each a CMake target that
--- runs an executable target the build produces.
local function run_targets_of(config, project_targets)
  if config.runTargets == nil then return {} end
  if type(config.runTargets) ~= "table" or #config.runTargets == 0 then
    error('"runTargets" must be a list of run target tables, and an empty one runs nothing: omit the key'
          .. ' when the project declares none', 0)
  end
  local executables, target_tasks = {}, {}
  for _, target in ipairs(project_targets) do
    if target.kind == "executable" then executables[target.name] = true end
    target_tasks[target.task] = target.name
  end
  local built = tests.built_targets_of(project_targets)
  local out, seen = {}, {}
  for index = 1, #config.runTargets do
    local entry = config.runTargets[index]
    local at = "runTargets[" .. index .. "]"
    if type(entry) ~= "table" then
      error(string.format("%s must be a run target table, not a %s", at, type(entry)), 0)
    end
    for key in pairs(entry) do
      if RUN_TARGET_KEYS[key] == nil then
        error(string.format('"%s" is not a key a run target knows, in %s', tostring(key), at), 0)
      end
    end
    out[index] = {
      name = checked_name(entry.name, at, target_tasks, seen, config.dashboard == true),
      target = checked_target(entry.target, at, executables),
      args = tests.checked_args(entry.args, at, built),
      workingDirectory = tests.checked_working_directory(entry.workingDirectory, at,
                                                         ROOT_WORKING_DIRECTORY_ADVICE),
    }
  end
  return out
end

--- The name and task of every run target, read from the manifest as parsed, for a chunk to register.
--- @implNote it skips what it cannot name rather than raising, because this runs at chunk time, where
--- raising takes every command down; the run's own read refuses the entry with its message.
local function task_run_targets(document)
  local toolchains = document.toolchains
  local config = toolchains ~= nil and toolchains.cmake or nil
  if type(config) ~= "table" or type(config.runTargets) ~= "table" then return {} end
  local out = {}
  for _, entry in ipairs(config.runTargets) do
    if type(entry) == "table" and is_run_target_name(entry.name) then
      out[#out + 1] = { name = entry.name, task = targets.task_name_of(entry.name) }
    end
  end
  return out
end

return { run_targets_of = run_targets_of, task_run_targets = task_run_targets, RESERVED_TASKS = RESERVED_TASKS }
