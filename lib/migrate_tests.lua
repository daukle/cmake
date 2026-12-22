local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")
local migrate_owned = daukle.require("lib/migrate_owned")
local trace = daukle.require("lib/trace")
local machine_files = daukle.require("lib/machine_files")
local cmake_scripts = daukle.require("lib/cmake_scripts")

local TESTING_ROW = "CMAKE-SURFACE.md: 8. Testing"
--- The properties that hold test or fixture names, and the manifest key each is carried as.
local NAME_LIST_PROPERTIES = {
  { property = "DEPENDS", key = "depends" },
  { property = "FIXTURES_SETUP", key = "fixturesSetup" },
  { property = "FIXTURES_REQUIRED", key = "fixturesRequired" },
  { property = "FIXTURES_CLEANUP", key = "fixturesCleanup" },
}

local CARRIED_PROPERTIES = { WORKING_DIRECTORY = true, LABELS = true, TIMEOUT = true, WILL_FAIL = true,
                             ENVIRONMENT = true, RUN_SERIAL = true, PASS_REGULAR_EXPRESSION = true,
                             FAIL_REGULAR_EXPRESSION = true, SKIP_RETURN_CODE = true }
--- The properties that hold regular expressions over a test's output, and the manifest key each is carried as.
local EXPRESSION_PROPERTIES = {
  { property = "PASS_REGULAR_EXPRESSION", key = "passRegularExpression" },
  { property = "FAIL_REGULAR_EXPRESSION", key = "failRegularExpression" },
}
for _, list in ipairs(NAME_LIST_PROPERTIES) do CARRIED_PROPERTIES[list.property] = true end

--- ctest's own description of every test a configured build declares.
--- @param build_dir the build directory, relative to the directory ctest runs in
local function listed(ctest, build_dir, configuration)
  local result = daukle.exec(ctest, { "--show-only=json-v1", "--test-dir", build_dir, "-C", configuration },
                             { capture = true, check = false })
  if result.code ~= 0 then
    error("ctest could not list the tests of " .. build_dir .. ":\n" .. (result.stderr or ""), 0)
  end
  return daukle.json_parse(result.stdout).tests or {}
end

--- @implNote a multi-config generator names a test's program only once that configuration is
--- built, so a listed test without a command means the build has to run first.
local function needs_build(tests)
  for _, test in ipairs(tests) do
    if test.command == nil then return true end
  end
  return false
end

--- The target a file is an artifact of, else nil.
local function target_holding(file, reply)
  local wanted = plan.absolute(file, reply.build_root)
  for _, target in pairs(reply.targets) do
    for _, artifact in ipairs(target.artifacts or {}) do
      if plan.absolute(artifact.path, reply.build_root) == wanted then return target end
    end
  end
  return nil
end

--- Whether a target's artifact is the one file `$<TARGET_FILE>` names.
--- @implNote on Windows a shared library's artifacts also hold its import library and its `.pdb`, and an object
--- library's are its object files, of which `$<TARGET_FILE>` names none.
local function is_target_file(file, target)
  return target.type ~= "OBJECT_LIBRARY" and string.match(plan.normalised(file), "([^/]+)$") == target.nameOnDisk
end

local function property_of(test, name)
  for _, property in ipairs(test.properties or {}) do
    if property.name == name then return property.value end
  end
  return nil
end

local function blocker(test, why)
  return { construct = test.name, where = "CMakeLists.txt", why = why, surface = TESTING_ROW }
end

local function is_build_root(path, build_root)
  return plan.normalised(path) == plan.normalised(build_root)
end

local function build_relative(path, build_root)
  local full, base = plan.normalised(path), plan.normalised(build_root)
  if string.sub(full, 1, #base + 1) ~= base .. "/" then return nil end
  return string.sub(full, #base + 2)
end

--- A configured working directory as `daukle/cmake` declares one: nil for the build root, `{ build }` for
--- one in the build, a project directory as a string; and why it cannot be carried, else nil.
local function directory_of(directory, reply, root)
  if directory == nil or is_build_root(directory, reply.build_root) then return nil, nil end
  local in_build = build_relative(directory, reply.build_root)
  local relative = in_build or plan.project_relative(directory, reply.source_root, root)
  if relative == nil or (in_build == nil and string.sub(relative, 1, 6) == "build/") then
    return nil, 'runs in "' .. directory .. '", outside the project'
  end
  if values.escapes_cmake(relative) then
    return nil, 'runs in "' .. directory .. '", which holds a character daukle/cmake refuses in a generated file'
  end
  if in_build ~= nil then return { build = in_build }, nil end
  return relative, nil
end

local function working_directory_of(test, reply, root)
  return directory_of(property_of(test, "WORKING_DIRECTORY"), reply, root)
end

--- A list-valued property as ctest reports it: a list, or one `;`-separated string.
local function list_of(test, name)
  local value = property_of(test, name)
  if value == nil then return {} end
  if type(value) == "table" then return value end
  local items = {}
  for item in string.gmatch(value, "[^;]+") do items[#items + 1] = item end
  return items
end

local function is_one_word(name)
  return string.match(name, "^[%w_%.%-]+$") ~= nil
end

--- A property's list, and a blocker for a name in it `daukle/cmake` cannot write as one word.
local function names_of(test, property, blockers)
  local names = list_of(test, property)
  for _, name in ipairs(names) do
    if not is_one_word(name) then
      blockers[#blockers + 1] = blocker(test, string.format('sets %s to "%s", and daukle/cmake writes only'
                                        .. ' names of letters, digits, ".", "_" and "-"', property, name))
    end
  end
  return names
end

local function name_lists_of(test, blockers)
  local lists = {}
  for _, list in ipairs(NAME_LIST_PROPERTIES) do lists[list.key] = names_of(test, list.property, blockers) end
  return lists
end

--- A test's `TIMEOUT` in seconds, nil for none, and a blocker for one the manifest refuses.
local function timeout_of(test, blockers)
  local timeout = tonumber(property_of(test, "TIMEOUT") or "")
  if timeout == nil or (timeout > 0 and timeout == math.floor(timeout)) then return timeout end
  blockers[#blockers + 1] = blocker(test, string.format('sets TIMEOUT to "%s", and daukle/cmake writes only a whole'
                                    .. ' number of seconds above 0', tostring(timeout)))
  return nil
end

--- Whether a folded text holds a root as a whole path: after its start or a separator of words or of a list,
--- and before its end or a `/`.
--- @implNote a short root such as `/app` would otherwise be found in `/opt/app/bin`, `/application` or `/app2`.
local function holds_a_root(folded, root)
  local from = 1
  while true do
    local at, stop = string.find(folded, root, from, true)
    if at == nil then return false end
    local starts = at == 1 or string.find(string.sub(folded, at - 1, at - 1), "[=:; ]") ~= nil
    local ends = stop == #folded or string.sub(folded, stop + 1, stop + 1) == "/"
    if starts and ends then return true end
    from = at + 1
  end
end

--- Whether a value holds an absolute path below the project or the read's build, in any spelling CMake writes.
local function holds_a_path_into(value, reply, root)
  local folded = string.lower((string.gsub(value, "\\", "/")))
  for _, base in ipairs({ reply.build_root, root }) do
    if holds_a_root(folded, string.lower(plan.normalised(base))) then return true end
  end
  return false
end

--- Whether a value holds the project root's text anywhere, as core's own check of a generated file finds it.
--- @implNote core refuses such a file whether or not the text is a path, as `/app` inside `/opt/app/bin` is not.
local function names_the_project_root(value, root)
  local folded = string.lower((string.gsub(value, "\\", "/")))
  return string.find(folded, string.lower(plan.normalised(root)), 1, true) ~= nil
end

--- Why one `ENVIRONMENT` assignment cannot be carried, else nil.
--- @implNote a path into the project or the read's build would be carried as the literal path of the migration's
--- own read, as a test argument into the old build would be, so it blocks.
local function environment_why(assignment, name, value, seen, reply, root)
  if name == nil then
    return string.format('sets ENVIRONMENT to "%s", which is not a NAME=value daukle/cmake writes', assignment)
  elseif seen[string.upper(name)] then
    return string.format("sets %s twice in ENVIRONMENT, and daukle/cmake gives a test each variable once", name)
  elseif machine_files.is_tool(value, reply) then
    return string.format('sets %s in ENVIRONMENT to "%s", a tool of this machine', name, value)
  elseif values.escapes_cmake(value) then
    return string.format('sets %s to "%s" in ENVIRONMENT, which holds a character daukle/cmake refuses in a'
                         .. ' generated file', name, value)
  elseif holds_a_path_into(value, reply, root) then
    return string.format('sets %s in ENVIRONMENT to a path in the project or its build, "%s", which daukle/cmake'
                         .. ' does not carry', name, value)
  elseif names_the_project_root(value, root) then
    return string.format('sets %s in ENVIRONMENT to "%s", which holds the text of the project root, and daukle'
                         .. ' refuses a generated file that names it', name, value)
  end
  return nil
end

--- A test's `ENVIRONMENT` as `{ name, value }` pairs sorted by name, and a blocker for an assignment
--- `daukle/cmake` cannot write.
local function environment_of(test, reply, root, blockers)
  local variables, seen = {}, {}
  for _, assignment in ipairs(list_of(test, "ENVIRONMENT")) do
    local name, value = string.match(assignment, "^([%a_][%w_]*)=(.*)$")
    local why = environment_why(assignment, name, value, seen, reply, root)
    if why ~= nil then
      blockers[#blockers + 1] = blocker(test, why)
    else
      seen[string.upper(name)] = true
      variables[#variables + 1] = { name = name, value = value }
    end
  end
  table.sort(variables, function(left, right) return left.name < right.name end)
  return variables
end

local function refused_in_path(text, refuse)
  if not values.escapes_cmake(text) then return false end
  refuse('passes "' .. text .. '", which holds a character daukle/cmake refuses in a generated file')
  return true
end

--- Why an argument naming a target's artifact cannot be carried as `{ target }`, else nil.
local function artifact_why(file, target, reply)
  local fetched = plan.fetched_name_of(target, reply)
  if fetched ~= nil then return string.format('passes "%s", a file of the fetched project %s', file, fetched) end
  if is_target_file(file, target) then return nil end
  return string.format('passes "%s", a file of the target %s other than the one it builds', file, target.name)
end

--- Why an argument naming a place in the build cannot be carried as `{ build }`, else nil.
--- @param writes what `trace.scan` found the read's configure wrote, nil for the generated build
local function build_place_why(text, in_build, writes)
  local written = writes ~= nil and trace.uncarried_write_at(writes, in_build) or nil
  if written == nil then return nil end
  if written == in_build then
    return string.format('passes "%s", which the configure writes and the generated build does not', text)
  end
  return string.format('passes "%s", which holds "%s", a file the configure writes and the generated build does not',
                       text, written)
end

--- A configured argument naming a place, as `daukle/cmake` declares one: `{ target }` for a target's file,
--- `{ build }` or `{ path }`, else nil.
--- @param refuse function(why), called for what the argument holds that cannot be carried
--- @param writes what `trace.scan` found the read's configure wrote, nil for the generated build
local function place_of(text, reply, root, refuse, writes)
  if not plan.is_absolute(text) then return nil end
  local target = target_holding(text, reply)
  if target ~= nil then
    local why = artifact_why(text, target, reply)
    if why ~= nil then refuse(why) end
    return { target = target.name }
  end
  local in_build = build_relative(text, reply.build_root)
  if in_build ~= nil then
    if refused_in_path(in_build, refuse) then return nil end
    local why = build_place_why(text, in_build, writes)
    if why ~= nil then refuse(why) end
    return { build = in_build .. (string.match(text, "[/\\]$") ~= nil and "/" or "") }
  end
  if is_build_root(text, reply.build_root) then
    refuse('passes "' .. text .. '", which lies in the old build')
    return nil
  end
  local relative = plan.project_relative(text, reply.source_root, root)
  if relative == nil then return nil end
  if refused_in_path(relative, refuse) then return nil end
  return { path = relative }
end

--- @implNote every other absolute argument is text: `/W4` and `/dev/null` start with a `/` too.
local function refused_as_a_tool(path, reply, refuse)
  if not machine_files.is_tool(path, reply) then return false end
  refuse('passes "' .. path .. '", a tool of this machine')
  return true
end

--- A configured argument as `daukle/cmake` declares one: a string, or a place with an optional prefix, such as
--- `-DTOOL=` before a target's file.
--- @param refuse function(why), called for what the argument holds that cannot be carried
--- @param writes what `trace.scan` found the read's configure wrote, nil for the generated build
local function argument_of(text, reply, root, refuse, writes)
  local whole = place_of(text, reply, root, refuse, writes)
  if whole ~= nil then return whole end
  if refused_as_a_tool(text, reply, refuse) then return text end
  local prefix, rest = string.match(text, "^([^=]+=)(.+)$")
  if prefix ~= nil and not values.escapes_cmake(prefix) then
    local place = place_of(rest, reply, root, refuse, writes)
    if place ~= nil then
      place.prefix = prefix
      return place
    end
    if refused_as_a_tool(rest, reply, refuse) then return text end
  end
  refused_in_path(text, refuse)
  return text
end

local function holds_or_is(directory, path)
  return directory == "." or path == directory or string.sub(path, 1, #directory + 1) == directory .. "/"
end

--- Whether CMake runs a project's script with `-P`, which configures no project itself.
local function runs_a_script(args)
  for index, argument in ipairs(args) do
    local script = args[index + 1]
    if argument == "-P" and type(script) == "table" and script.path ~= nil and script.prefix == nil then return true end
  end
  return false
end

--- Why the way a test runs CMake cannot be carried, else nil.
local function mode_why(args)
  if args[1] == "-E" then
    if cmake_scripts.is_self_contained_command(args[2]) then return nil end
    return string.format("runs CMake with -E %s, which may run another program",
                         type(args[2]) == "string" and args[2] or "and no command")
  end
  if runs_a_script(args) then return nil end
  return "runs CMake on a project rather than a script with -P or a command with -E, and the migration removes"
         .. " the project's CMake files"
end

local function file_name_of(path)
  return string.match(path, "([^/]+)$") or path
end

--- Why the project scripts a test's arguments name might read a removed file, else nil.
--- @param read_source function(relative) -> the text of a project file, or nil when it has none
local function script_why(args, removed, read_source)
  if read_source == nil then return nil end
  for index, argument in ipairs(args) do
    if type(argument) == "table" and argument.path ~= nil
       and (args[index - 1] == "-P" or string.match(argument.path, "%.cmake$") ~= nil) then
      local text = read_source(argument.path)
      if text == nil then return string.format('runs the script "%s", which the migration cannot read', argument.path) end
      if cmake_scripts.configures_a_project(text) then
        return string.format('runs the script "%s", which configures or builds a project', argument.path)
      end
      for _, file in ipairs(removed) do
        if string.find(text, file_name_of(file), 1, true) ~= nil then
          return string.format('runs the script "%s", which names "%s", a CMake file the migration removes',
                               argument.path, file)
        end
      end
    end
  end
  return nil
end

--- Why a test running CMake cannot be carried, else nil: it runs a project's script with `-P` or a `-E` command
--- that starts no other program, no argument is a CMake file the migration removes, and a script given a
--- directory holding one neither configures a project nor names one of those files.
--- @implNote CMake run on a directory configures that project's `CMakeLists.txt`, which the migration removes; a
--- script reaching a removed file through a script it includes, or by a name it builds, is not caught.
--- @param read_source function(relative) -> the text of a project file, or nil when it has none
local function cmake_run_why(args, reply, root, read_source)
  local unsupported_mode = mode_why(args)
  if unsupported_mode ~= nil then return unsupported_mode end
  local removed = migrate_owned.removed_cmake_files(reply, root)
  local reaches_a_directory = false
  for _, argument in ipairs(args) do
    if type(argument) == "table" and argument.path ~= nil then
      for _, file in ipairs(removed) do
        if argument.path == file then
          return string.format('runs CMake with "%s", a CMake file the migration removes', file)
        end
        reaches_a_directory = reaches_a_directory or holds_or_is(argument.path, file)
      end
    end
  end
  if not reaches_a_directory then return nil end
  return script_why(args, removed, read_source)
end

local function is_the_cmake(program, reply)
  local cmake = reply.cache.CMAKE_COMMAND
  return cmake ~= nil and plan.normalised(program) == plan.normalised(cmake)
end

local function is_on(value)
  return value == true or (type(value) == "string" and not values.is_cmake_false(value))
end

--- Why a regular expression cannot be carried, else nil.
local function expression_why(property, expression, root)
  if string.find(expression, "[\r\n]") ~= nil then
    return string.format('sets %s to "%s", and daukle/cmake writes no expression holding a newline', property,
                         expression)
  elseif names_the_project_root(expression, root) then
    return string.format('sets %s to "%s", which holds the text of the project root, and daukle refuses a generated'
                         .. ' file that names it', property, expression)
  end
  return nil
end

--- Each regular expression list, and a blocker for an expression `daukle/cmake` cannot write.
local function expressions_of(test, root, blockers)
  local lists = {}
  for _, list in ipairs(EXPRESSION_PROPERTIES) do
    lists[list.key] = list_of(test, list.property)
    for _, expression in ipairs(lists[list.key]) do
      local why = expression_why(list.property, expression, root)
      if why ~= nil then blockers[#blockers + 1] = blocker(test, why) end
    end
  end
  return lists
end

--- The name of the project's own executable a test runs, else nil and why it runs none.
local function program_target_of(program, reply)
  local target = target_holding(program, reply)
  if target == nil or target.type ~= "EXECUTABLE" then
    return nil, 'runs "' .. program .. '", which is not a target this project builds'
  end
  local fetched = plan.fetched_name_of(target, reply)
  if fetched ~= nil then
    return nil, string.format('runs "%s", which the fetched project %s builds', program, fetched)
  end
  return target.name, nil
end

--- @param writes what `trace.scan` found the read's configure wrote and declared, nil for the generated build
local function test_entry(test, reply, root, blockers, read_source, writes)
  local runs_cmake = is_the_cmake(test.command[1], reply)
  local target, why_no_target = nil, nil
  if not runs_cmake then target, why_no_target = program_target_of(test.command[1], reply) end
  if why_no_target ~= nil then
    blockers[#blockers + 1] = blocker(test, why_no_target)
    return nil
  end
  for _, property in ipairs(test.properties or {}) do
    if not CARRIED_PROPERTIES[property.name] then
      blockers[#blockers + 1] = blocker(test, "sets the test property " .. property.name
                                        .. ", which daukle/cmake does not declare")
    end
  end
  local function refuse(why) blockers[#blockers + 1] = blocker(test, why) end
  if not is_one_word(test.name) then
    refuse('is a test name daukle/cmake does not write, which holds only letters, digits, ".", "_" and "-"')
  end
  local target_directory = writes ~= nil and writes.test_directories[test.name] or nil
  if target_directory ~= nil then
    refuse(string.format('names the directory of a target\'s file with "%s", and the generated build may place that'
                         .. ' file elsewhere', target_directory))
  end
  local args = {}
  for index = 2, #test.command do
    args[#args + 1] = argument_of(test.command[index], reply, root, refuse, writes)
  end
  if runs_cmake then
    local why = cmake_run_why(args, reply, root, read_source)
    if why ~= nil then
      refuse(why)
      return nil
    end
  end
  local directory, outside = working_directory_of(test, reply, root)
  if outside ~= nil then blockers[#blockers + 1] = blocker(test, outside) end
  local will_fail = property_of(test, "WILL_FAIL")
  local entry = { name = test.name, target = target, program = runs_cmake and "cmake" or nil, args = args,
                  workingDirectory = directory,
                  labels = names_of(test, "LABELS", blockers), timeout = timeout_of(test, blockers),
                  willFail = will_fail == true or will_fail == "ON" or will_fail == "TRUE" or will_fail == "1",
                  runSerial = is_on(property_of(test, "RUN_SERIAL")),
                  skipReturnCode = tonumber(property_of(test, "SKIP_RETURN_CODE") or ""),
                  environment = environment_of(test, reply, root, blockers) }
  for key, names in pairs(name_lists_of(test, blockers)) do entry[key] = names end
  for key, expressions in pairs(expressions_of(test, root, blockers)) do entry[key] = expressions end
  return entry
end

--- Every listed test as `daukle/cmake` declares one, sorted by name, and what blocks the rest.
--- @return tests, blockers
--- @param read_source function(relative) -> the text of a project file, or nil when it has none
--- @param writes what `trace.scan` found the read's configure wrote and declared, nil for the generated build
local function of(listed_tests, reply, root, read_source, writes)
  local tests, blockers = {}, {}
  for _, test in ipairs(listed_tests) do
    local entry = test_entry(test, reply, root, blockers, read_source, writes)
    if entry ~= nil then tests[#tests + 1] = entry end
  end
  table.sort(tests, function(left, right) return left.name < right.name end)
  return tests, blockers
end

local PLACE_SPELLINGS = { build = "build:", path = "project:", target = "target:" }

--- A program's arguments as the plan spells them, each place after its root.
local function plan_words(args)
  local words = {}
  for _, argument in ipairs(args) do
    if type(argument) ~= "table" then
      words[#words + 1] = argument
    else
      for place, spelling in pairs(PLACE_SPELLINGS) do
        if argument[place] ~= nil then words[#words + 1] = (argument.prefix or "") .. spelling .. argument[place] end
      end
    end
  end
  return words
end

--- @implNote a `;` an expression holds is spelled apart from the one between two expressions.
local function expression_words(expressions)
  local words = {}
  for index, expression in ipairs(expressions) do words[index] = string.gsub(expression, ";", "\\;") end
  return table.concat(words, ";")
end

--- The plan's line for one test, the same on both sides of the proof.
local function plan_line(test)
  local directory = test.workingDirectory
  if type(directory) == "table" then directory = "build:" .. directory.build end
  local line = string.format("test %s %s args=%s directory=%s labels=%s timeout=%s will-fail=%s", test.name,
                             test.target or ("program:" .. test.program),
                             table.concat(plan_words(test.args), " "), directory or "-",
                             table.concat(test.labels, ";"),
                             test.timeout ~= nil and string.format("%d", test.timeout) or "-",
                             test.willFail and "yes" or "no")
  for _, list in ipairs(NAME_LIST_PROPERTIES) do
    line = line .. " " .. list.key .. "=" .. table.concat(test[list.key], ";")
  end
  for _, list in ipairs(EXPRESSION_PROPERTIES) do
    line = line .. " " .. list.key .. "=" .. expression_words(test[list.key])
  end
  line = line .. string.format(" run-serial=%s skip-return-code=%s", test.runSerial and "yes" or "no",
                               test.skipReturnCode ~= nil and string.format("%d", test.skipReturnCode) or "-")
  local assignments = {}
  for index, variable in ipairs(test.environment) do assignments[index] = variable.name .. "=" .. variable.value end
  return line .. " environment=" .. table.concat(assignments, ";")
end

--- The `tests` entries of the manifest, leaving out every property at its default.
local function manifest_entries(tests)
  local entries = {}
  for _, test in ipairs(tests) do
    entries[#entries + 1] = {
      name = test.name, target = test.target, program = test.program,
      args = #test.args > 0 and test.args or nil,
      workingDirectory = test.workingDirectory,
      labels = #test.labels > 0 and test.labels or nil,
      timeout = test.timeout,
      willFail = test.willFail or nil,
      runSerial = test.runSerial or nil,
      skipReturnCode = test.skipReturnCode,
    }
    for _, list in ipairs(NAME_LIST_PROPERTIES) do
      if #test[list.key] > 0 then entries[#entries][list.key] = test[list.key] end
    end
    for _, list in ipairs(EXPRESSION_PROPERTIES) do
      if #test[list.key] > 0 then entries[#entries][list.key] = test[list.key] end
    end
    if #test.environment > 0 then
      entries[#entries].environment = {}
      for _, variable in ipairs(test.environment) do entries[#entries].environment[variable.name] = variable.value end
    end
  end
  return entries
end

return { listed = listed, needs_build = needs_build, of = of, plan_line = plan_line,
         manifest_entries = manifest_entries, argument_of = argument_of, directory_of = directory_of,
         plan_words = plan_words }
