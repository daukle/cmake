local migrate_tests = daukle.require("lib/migrate_tests")
local plan = daukle.require("lib/plan")

local VALUE_KEYWORDS = {
  DEPENDS = true, BYPRODUCTS = true, SOURCES = true, WORKING_DIRECTORY = true, COMMENT = true, JOB_POOL = true,
  JOB_SERVER_AWARE = true,
}

--- The keywords that stand alone, and whether a run target may hold each.
local FLAG_KEYWORDS = { VERBATIM = true, USES_TERMINAL = true, COMMAND_EXPAND_LISTS = false }

local REFUSED_VALUE_KEYWORDS = { "BYPRODUCTS", "SOURCES", "JOB_POOL", "JOB_SERVER_AWARE" }

local DROPPED_KEYWORDS = { COMMENT = "lists", USES_TERMINAL = "flags" }

local TARGET_FILE = "^%$<TARGET_FILE:([^<>]+)>$"

--- @implNote without `VERBATIM` a word reaches the build's shell as written, while the generated run
--- target is always `VERBATIM`, so only a word no shell reads differently means the same in both.
local SHELL_INERT = "^[%w_%.%-/:+=,@]+$"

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
    elseif VALUE_KEYWORDS[word] then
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

local function refused_keywords_of(parsed)
  local held = {}
  if parsed.all then held[#held + 1] = "ALL" end
  for _, keyword in ipairs(REFUSED_VALUE_KEYWORDS) do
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

local function fetched_name_of(reply, name)
  return plan.fetched_name_of(reply.targets[name], reply)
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
  if fetched_name_of(reply, target) ~= nil then
    refuse(string.format('runs "%s", which the fetched project %s builds', program, fetched_name_of(reply, target)))
    return nil
  end
  local depends = parsed.lists.DEPENDS or {}
  if #depends ~= 1 or depends[1] ~= target then
    refuse(string.format('depends on "%s", and a run target depends on its program alone',
                         table.concat(depends, ";")))
  end
  return target
end

--- @implNote a dependency `add_dependencies` adds, in either direction, is in the file API and not in the
--- words, and the generated run target carries neither.
local function dependency_refusals(name, utility, target, reply, refuse)
  for _, dependency in ipairs(plan.dependency_names(reply, utility)) do
    if dependency ~= target then refuse("depends on " .. dependency .. " through add_dependencies") end
  end
  local dependents = {}
  for other_name, other in pairs(reply.targets) do
    if plan.is_listed(other) then
      for _, dependency in ipairs(plan.dependency_names(reply, other)) do
        if dependency == name then dependents[#dependents + 1] = other_name end
      end
    end
  end
  table.sort(dependents)
  for _, dependent in ipairs(dependents) do refuse("is depended on by " .. dependent) end
end

local function shell_refusals(parsed, refuse)
  if parsed.flags.VERBATIM then return end
  local command = parsed.commands[1] or {}
  for index = 2, #command do
    if string.match(command[index], SHELL_INERT) == nil then
      refuse('passes "' .. command[index] .. '" without VERBATIM, where a shell reads it')
    end
  end
  for _, directory in ipairs(parsed.lists.WORKING_DIRECTORY or {}) do
    if string.match(directory, SHELL_INERT) == nil then
      refuse('runs in "' .. directory .. '" without VERBATIM, where a shell reads it')
    end
  end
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
  if plan.is_absolute(written[1]) then return written[1] end
  return binary .. "/" .. written[1]
end

local function dropped_keywords_of(parsed)
  local dropped = {}
  for keyword, section in pairs(DROPPED_KEYWORDS) do
    if parsed[section][keyword] ~= nil then dropped[#dropped + 1] = keyword end
  end
  table.sort(dropped)
  return dropped
end

local function run_target_of(name, declared, utility, reply, root, understood)
  local parsed = sections_of(declared.words)
  local refused = {}
  local function refuse(why) refused[#refused + 1] = why end
  local keywords = refused_keywords_of(parsed)
  if keywords ~= nil then refuse(keywords) end
  local target = program_of(parsed, reply, refuse)
  local run_in = directory_path(parsed, utility, reply, refuse)
  local args = {}
  if target ~= nil then
    for index = 2, #parsed.commands[1] do
      args[#args + 1] = migrate_tests.argument_of(parsed.commands[1][index], reply, root, refuse,
                                                  plan.normalised(run_in), understood)
    end
  end
  shell_refusals(parsed, refuse)
  local directory, outside = migrate_tests.directory_of(run_in, reply, root)
  outside = outside or (understood ~= nil and migrate_tests.directory_why(plan.normalised(run_in), understood) or nil)
  if outside ~= nil then refuse(outside) end
  dependency_refusals(name, utility, target, reply, refuse)
  return { name = name, target = target, args = args, workingDirectory = directory,
           dropped = dropped_keywords_of(parsed) }, refused
end

--- Every `add_custom_target` that runs a built program, as `daukle/cmake` declares a run target, and why
--- each other one the project's files declare is refused.
--- @param custom_targets `{ [name] = { words, where } }`, from `trace.scan`
--- @param understood what the read knows of the old build, nil for the generated build
--- @return `{ carried = list sorted by name, refused = { [name] = { why, where } }, notes = list }`
local function of(custom_targets, reply, root, understood)
  local carried, refused, notes = {}, {}, {}
  for name, declared in pairs(custom_targets or {}) do
    local utility = reply.targets[name]
    if utility ~= nil and utility.type == "UTILITY" then
      local run_target, phrases = run_target_of(name, declared, utility, reply, root, understood)
      if #phrases > 0 then
        refused[name] = { why = table.concat(phrases, ", "), where = declared.where }
      else
        carried[#carried + 1] = run_target
        for _, keyword in ipairs(run_target.dropped) do
          notes[#notes + 1] = string.format("not migrated: the %s of the run target %s in %s", keyword, name,
                                            declared.where)
        end
      end
    end
  end
  table.sort(carried, function(left, right) return left.name < right.name end)
  table.sort(notes)
  return { carried = carried, refused = refused, notes = notes }
end

--- Every word the custom targets hold, for the host to say which are paths of its own.
local function texts_of(custom_targets)
  local texts = {}
  for _, declared in pairs(custom_targets or {}) do
    for _, word in ipairs(declared.words) do texts[#texts + 1] = word end
  end
  return texts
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

local function manifest_entries(run_targets)
  local entries = {}
  for index, run_target in ipairs(run_targets) do
    entries[index] = { name = run_target.name, target = run_target.target,
                       args = #run_target.args > 0 and run_target.args or nil,
                       workingDirectory = run_target.workingDirectory }
  end
  return entries
end

return { of = of, texts_of = texts_of, plan_lines = plan_lines, manifest_entries = manifest_entries }
