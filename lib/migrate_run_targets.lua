local migrate_tests = daukle.require("lib/migrate_tests")

--- The `add_custom_target` keywords other than `COMMAND` that each open a list of values.
local LIST_KEYWORDS = {
  DEPENDS = true, WORKING_DIRECTORY = true, COMMENT = true, BYPRODUCTS = true, SOURCES = true, JOB_POOL = true,
}

--- The keywords that stand alone, and whether a run target may hold each.
local FLAG_KEYWORDS = {
  VERBATIM = true, USES_TERMINAL = true, COMMAND_EXPAND_LISTS = false, JOB_SERVER_AWARE = false,
}

local REFUSED_LISTS = { "BYPRODUCTS", "SOURCES", "JOB_POOL" }

local TARGET_FILE = "^%$<TARGET_FILE:([^<>]+)>$"

--- The words of one `add_custom_target`, after its name, as `{ all, commands, lists, flags }`.
--- @implNote CMake takes the words before the first keyword as a command of their own.
local function sections_of(words)
  local parsed = { all = words[1] == "ALL", commands = {}, lists = {}, flags = {} }
  local current = nil
  for index = parsed.all and 2 or 1, #words do
    local word = words[index]
    if word == "COMMAND" then
      current = {}
      parsed.commands[#parsed.commands + 1] = current
    elseif LIST_KEYWORDS[word] then
      current = parsed.lists[word] or {}
      parsed.lists[word] = current
    elseif FLAG_KEYWORDS[word] ~= nil then
      parsed.flags[word] = true
    else
      if current == nil then
        current = {}
        parsed.commands[#parsed.commands + 1] = current
      end
      current[#current + 1] = word
    end
  end
  return parsed
end

--- The keywords a run target may not hold, as one phrase, else nil.
local function refused_keywords_of(parsed)
  local held = {}
  if parsed.all then held[#held + 1] = "ALL" end
  for _, keyword in ipairs(REFUSED_LISTS) do
    if parsed.lists[keyword] ~= nil then held[#held + 1] = keyword end
  end
  local flags = {}
  for flag in pairs(parsed.flags) do
    if not FLAG_KEYWORDS[flag] then flags[#flags + 1] = flag end
  end
  table.sort(flags)
  for _, flag in ipairs(flags) do held[#held + 1] = flag end
  if #held == 0 then return nil end
  return "holds " .. table.concat(held, ", ")
end

local function is_executable(reply, name)
  local target = reply.targets[name]
  return target ~= nil and target.type == "EXECUTABLE"
end

--- The executable target the one command runs, else nil; each phrase naming what is refused goes to `refuse`.
local function program_of(parsed, reply, refuse)
  if #parsed.commands ~= 1 then
    refuse(string.format("runs %d commands", #parsed.commands))
    return nil
  end
  local program = parsed.commands[1][1] or ""
  local target = string.match(program, TARGET_FILE)
  if target == nil or not is_executable(reply, target) then
    refuse(string.format('runs "%s", which is not a program the project builds', program))
    return nil
  end
  local depends = parsed.lists.DEPENDS or {}
  if #depends ~= 1 or depends[1] ~= target then
    refuse(string.format('depends on "%s", and a run target depends on its program alone',
                         table.concat(depends, ";")))
  end
  return target
end

local function is_absolute(path)
  return string.match(path, "^/") ~= nil or string.match(path, "^%a:[/\\]") ~= nil
end

--- @implNote without one CMake runs the command in the binary directory of the directory that declared
--- the target, and a relative one is taken from there.
local function directory_path(parsed, utility, reply, refuse)
  local binary = reply.build_root .. "/" .. ((utility.paths or {}).build or ".")
  local written = parsed.lists.WORKING_DIRECTORY
  if written == nil then return binary end
  if #written ~= 1 then
    refuse('runs in "' .. table.concat(written, ";") .. '", which is not one directory')
    return binary
  end
  if is_absolute(written[1]) then return written[1] end
  return binary .. "/" .. written[1]
end

--- One declared custom target as a run target, and each phrase naming what is refused in it.
local function run_target_of(name, declared, utility, reply, root)
  local parsed = sections_of(declared.words)
  local refused = {}
  local function refuse(why) refused[#refused + 1] = why end
  local keywords = refused_keywords_of(parsed)
  if keywords ~= nil then refuse(keywords) end
  local target = program_of(parsed, reply, refuse)
  local args = {}
  if target ~= nil then
    for index = 2, #parsed.commands[1] do
      args[#args + 1] = migrate_tests.argument_of(parsed.commands[1][index], reply, root, refuse)
    end
  end
  local directory, outside = migrate_tests.directory_of(directory_path(parsed, utility, reply, refuse), reply, root)
  if outside ~= nil then refuse(outside) end
  return { name = name, target = target, args = args, workingDirectory = directory,
           commented = parsed.lists.COMMENT ~= nil }, refused
end

--- Every `add_custom_target` that runs a built program, as `daukle/cmake` declares a run target, and why
--- each other one the project's files declare is refused.
--- @param custom_targets `{ [name] = { words, where } }`, from `trace.scan`
--- @return `{ carried = list sorted by name, refused = { [name] = { why, where } }, notes = list }`
local function of(custom_targets, reply, root)
  local carried, refused, notes = {}, {}, {}
  for name, declared in pairs(custom_targets or {}) do
    local utility = reply.targets[name]
    if utility ~= nil and utility.type == "UTILITY" then
      local run_target, phrases = run_target_of(name, declared, utility, reply, root)
      if #phrases > 0 then
        refused[name] = { why = table.concat(phrases, ", "), where = declared.where }
      else
        carried[#carried + 1] = run_target
        if run_target.commented then
          notes[#notes + 1] = string.format("not migrated: the COMMENT of the run target %s in %s", name,
                                            declared.where)
        end
      end
    end
  end
  table.sort(carried, function(left, right) return left.name < right.name end)
  table.sort(notes)
  return { carried = carried, refused = refused, notes = notes }
end

--- The plan's line for one run target, the same on both sides of the proof.
local function plan_line(run_target)
  local directory = run_target.workingDirectory
  if type(directory) == "table" then directory = "build:" .. directory.build end
  return string.format("run-target %s %s args=%s directory=%s", run_target.name, run_target.target,
                       table.concat(migrate_tests.plan_words(run_target.args), " "), directory or "-")
end

local function plan_lines(run_targets)
  local lines = {}
  for index, run_target in ipairs(run_targets) do lines[index] = plan_line(run_target) end
  return lines
end

--- The `runTargets` entries of the manifest.
local function manifest_entries(run_targets)
  local entries = {}
  for index, run_target in ipairs(run_targets) do
    entries[index] = { name = run_target.name, target = run_target.target,
                       args = #run_target.args > 0 and run_target.args or nil,
                       workingDirectory = run_target.workingDirectory }
  end
  return entries
end

return { of = of, plan_lines = plan_lines, manifest_entries = manifest_entries }
