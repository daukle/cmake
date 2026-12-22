local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")
local build_tree = daukle.require("lib/build_tree")
local host_paths = daukle.require("lib/host_paths")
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

local function with_another_root(text, from, to)
  local literal = string.gsub(from, "%p", "%%%0")
  return (string.gsub(text, literal, (string.gsub(to, "%%", "%%%%"))))
end

--- ctest's own description of every test a configured build declares.
--- @implNote ctest writes what it finds wrong with a regular expression to its output before the description.
--- @param build_dir the build directory, relative to the directory ctest runs in
--- @param moved `{ from, to }`, the project's root in that build and the one to name instead, nil for the build's own
local function listed(ctest, build_dir, configuration, moved)
  local result = daukle.exec(ctest, { "--show-only=json-v1", "--test-dir", build_dir, "-C", configuration },
                             { capture = true, check = false })
  local listing = string.match("\n" .. (result.stdout or ""), "\n({.*)$")
  if result.code ~= 0 or listing == nil then
    error("ctest could not list the tests of " .. build_dir .. ":\n" .. (result.stderr or ""), 0)
  end
  if moved ~= nil then listing = with_another_root(listing, moved.from, moved.to) end
  return daukle.json_parse(listing).tests or {}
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

local MOVED_ADVICE = "; give it a file of its own"

--- Why a place of the project may miss a CMake file the migration moves aside, as the end of a sentence, else nil.
--- @implNote compared in lower case, because some disks fold it and a folded comparison only ever blocks more.
local function moved_why(relative, understood)
  relative = string.lower(relative)
  for _, file in ipairs(understood.moved) do
    if relative == string.lower(file) then return "is a CMake file the migration removes" .. MOVED_ADVICE end
  end
  for _, file in ipairs(understood.moved) do
    if relative == "." or string.sub(string.lower(file), 1, #relative + 1) == relative .. "/" then
      return string.format('holds "%s", a CMake file the migration removes; name the files it needs', file)
    end
  end
  return nil
end

--- Why the project directory or build a path lies in does not hold after the migration what it held before, as the
--- end of a sentence, else nil.
--- @param path absolute
local function place_why(path, understood)
  local in_build = plan.build_relative(path, understood.reply.build_root, understood.reply.build_root)
  if in_build ~= nil then return build_tree.why_not_the_same(in_build == "." and "" or in_build, understood) end
  local relative = plan.project_relative(path, understood.root, understood.root)
  return relative ~= nil and moved_why(relative, understood) or nil
end

--- Why a word that names a file by its place in the test's working directory cannot be carried, else nil.
local function relative_why(word, directory, understood)
  if word == "" or string.sub(word, 1, 1) == "-" or plan.is_absolute(word) then return nil end
  local path = plan.absolute(word, directory)
  local target = target_holding(path, understood.reply)
  if target ~= nil then
    return string.format('is a file of the target %s, which the generated build may place elsewhere; name it with'
                         .. " $<TARGET_FILE:%s>", target.name, target.name)
  end
  local in_project = plan.project_relative(path, understood.root, understood.root) ~= nil
  if not in_project and string.find(word, "..", 1, true) ~= nil then
    return "lies outside the project; keep it in the project"
  end
  return place_why(path, understood)
end

--- Why a value `daukle/cmake` writes as text would mean something else on another machine or in the new build, as
--- the end of a sentence, else nil.
--- @param directory the working directory of the test or run target, absolute
local function text_why(text, directory, understood)
  if names_the_project_root(text, understood.root) then
    return "holds the path of the project, which only a whole argument or the part after NAME= may; pass each path on"
           .. " its own"
  end
  local path = host_paths.first_in(text, understood.found)
  if path ~= nil then
    local cmake_root = understood.reply.cache.CMAKE_ROOT
    return host_paths.why_of(path, cmake_root ~= nil and plan.normalised(cmake_root) or nil)
  end
  return relative_why(text, directory, understood)
         or relative_why(string.match(text, "^[^=]+=(.+)$") or "", directory, understood)
end

--- A configured argument naming a place, as `daukle/cmake` declares one: `{ target }` for a target's file,
--- `{ build }` or `{ path }`, else nil.
--- @param refuse function(why), called for what the argument holds that cannot be carried
local function place_of(text, reply, root, refuse)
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
    return { build = in_build .. (string.match(text, "[/\\]$") ~= nil and "/" or "") }
  end
  if is_build_root(text, reply.build_root) then
    refuse('passes "' .. text .. '", which lies in the old build; name a directory in it')
    return nil
  end
  local relative = plan.project_relative(text, reply.source_root, root)
  if relative == nil then return nil end
  if refused_in_path(relative, refuse) then return nil end
  return { path = relative }
end

--- The absolute path of a place, else nil for a target's file.
local function path_of(place, reply, root)
  if place.build ~= nil then return plan.absolute(place.build, plan.normalised(reply.build_root)) end
  if place.path ~= nil then return plan.absolute(place.path, plan.normalised(root)) end
  return nil
end

local function count_of_roots(text, root)
  local folded, wanted = string.lower((string.gsub(text, "\\", "/"))), string.lower(plan.normalised(root))
  local count, from = 0, 1
  while true do
    local start, stop = string.find(folded, wanted, from, true)
    if start == nil then return count end
    count, from = count + 1, stop + 1
  end
end

--- A configured argument as `daukle/cmake` declares one: a string, or a place with an optional prefix, such as
--- `-DTOOL=` before a target's file.
--- @implNote one argument holding two paths of the project, as `a|b`, has no form of its own and stays text.
--- @param refuse function(why), called for what the argument holds that cannot be carried
local function carried_argument(text, reply, root, refuse)
  if count_of_roots(text, root) > 1 then return text end
  local whole = place_of(text, reply, root, refuse)
  if whole ~= nil then return whole end
  local prefix, rest = string.match(text, "^([^=]+=)(.+)$")
  if prefix ~= nil and not values.escapes_cmake(prefix) then
    local place = place_of(rest, reply, root, refuse)
    if place ~= nil then
      place.prefix = prefix
      return place
    end
  end
  return text
end

--- A configured argument as `daukle/cmake` declares one, once everything it names is understood.
--- @param refuse function(why), called for what the argument holds that cannot be carried
--- @param directory the working directory it is given in, absolute
--- @param understood what the read knows of the old build, nil for the generated build
--- @param reads_its_directories whether what runs is judged by what it does with a directory, as a CMake script is
local function argument_of(text, reply, root, refuse, directory, understood, reads_its_directories)
  local argument = carried_argument(text, reply, root, refuse)
  if type(argument) == "string" then
    local why = understood ~= nil and text_why(text, directory, understood) or nil
    if why ~= nil then
      refuse(string.format('passes "%s", which %s', text, why))
    else
      refused_in_path(text, refuse)
    end
    return argument
  end
  local path = understood ~= nil and path_of(argument, reply, root) or nil
  local why = path ~= nil and place_why(path, understood) or nil
  if why ~= nil and not (reads_its_directories and argument.path ~= nil and string.find(why, "^holds") ~= nil) then
    refuse(string.format('passes "%s", which %s', text, why))
  end
  return argument
end

--- The working directory a test or run target runs in, absolute.
local function absolute_directory(directory, reply)
  return directory == nil and plan.normalised(reply.build_root) or plan.absolute(directory, reply.build_root)
end

--- Why a program cannot run in a directory of the build, else nil.
--- @param directory absolute
--- @param why_not a function of `build_tree`
local function why_not_there(directory, understood, why_not)
  local in_build = plan.build_relative(directory, understood.reply.build_root, understood.reply.build_root)
  if in_build == nil then return nil end
  local why = why_not(in_build == "." and "" or in_build, understood)
  return why ~= nil and string.format('runs in "%s", which %s', directory, why) or nil
end

--- Why one `ENVIRONMENT` assignment cannot be carried, else nil.
--- @implNote a path into the project or the read's build would be carried as the literal path of the migration's
--- own read, as a test argument into the old build would be, so it blocks.
local function environment_why(assignment, name, value, seen, reply, root, directory, understood)
  if name == nil then
    return string.format('sets ENVIRONMENT to "%s", which is not a NAME=value daukle/cmake writes', assignment)
  elseif seen[string.upper(name)] then
    return string.format("sets %s twice in ENVIRONMENT, and daukle/cmake gives a test each variable once", name)
  elseif holds_a_path_into(value, reply, root) then
    return string.format('sets %s in ENVIRONMENT to a path in the project or its build, "%s", which daukle/cmake'
                         .. ' does not carry', name, value)
  elseif names_the_project_root(value, root) then
    return string.format('sets %s in ENVIRONMENT to "%s", which holds the text of the project root, and daukle'
                         .. ' refuses a generated file that names it', name, value)
  end
  local why = understood ~= nil and text_why(value, directory, understood) or nil
  if why ~= nil then return string.format('sets %s in ENVIRONMENT to "%s", which %s', name, value, why) end
  if not values.escapes_cmake(value) then return nil end
  return string.format('sets %s to "%s" in ENVIRONMENT, which holds a character daukle/cmake refuses in a generated'
                       .. " file", name, value)
end

--- A test's `ENVIRONMENT` as `{ name, value }` pairs sorted by name, and a blocker for an assignment
--- `daukle/cmake` cannot write.
local function environment_of(test, reply, root, blockers, directory, understood)
  local variables, seen = {}, {}
  for _, assignment in ipairs(list_of(test, "ENVIRONMENT")) do
    local name, value = string.match(assignment, "^([%a_][%w_]*)=(.*)$")
    local why = environment_why(assignment, name, value, seen, reply, root, directory, understood)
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

--- Why a run target cannot run in a directory of the build, else nil.
--- @implNote nothing runs it before the migration ends, so a file it may open there by a name of its own blocks.
local function directory_why(directory, understood)
  return why_not_there(directory, understood, build_tree.why_not_run_in)
end

--- Why a test cannot run in a directory of the build, else nil.
--- @implNote a file it may open there is left to the clean copy, which runs the test without it.
local function target_place_why(directory, understood)
  return why_not_there(directory, understood, build_tree.why_not_beside_a_target)
end

--- An argument as a CMake script sees it.
local function word_of(argument, reply, root)
  if type(argument) ~= "table" then return { text = argument, followed = true, raw = argument } end
  local text = argument.target ~= nil and cmake_scripts.built_program(argument.target) or path_of(argument, reply, root)
  return { text = (argument.prefix or "") .. text, followed = true, raw = text }
end

--- The project script CMake runs with `-P`, absolute, else nil.
local function script_run_by(words, directory)
  for index, word in ipairs(words) do
    if word.text == "-P" and words[index + 1] ~= nil then return plan.absolute(words[index + 1].text, directory) end
  end
  return nil
end

--- Why a test running CMake cannot be carried, else nil: it runs a `-E` command that starts no other program, or a
--- script with `-P` that, with every script it includes or runs, can be followed and needs no CMake file the
--- migration removes.
--- @param directory the test's working directory, absolute
--- @param understood what the read knows of the old build, nil for the generated build
local function cmake_run_why(args, reply, root, directory, understood)
  if args[1] == "-E" then
    if cmake_scripts.is_self_contained_command(args[2]) then return nil end
    return string.format("runs CMake with -E %s, which may run another program",
                         type(args[2]) == "string" and args[2] or "and no command")
  end
  local words = {}
  for index, argument in ipairs(args) do words[index] = word_of(argument, reply, root) end
  local script = script_run_by(words, directory)
  if script == nil then
    return "runs CMake on a project rather than a script with -P or a command with -E, and the migration removes"
           .. " the project's CMake files; build the project as a run of its own, not as a test"
  end
  if understood == nil then return nil end
  local given, uncertain = cmake_scripts.definitions_in(words)
  local why, inside = cmake_scripts.why_of_script(script, {
    root = plan.normalised(root), moved = understood.moved, directory = directory, read_source = understood.read_source,
    given = given, uncertain = uncertain, followed = { count = 0 } })
  if why == nil then return nil end
  local name = plan.project_relative(script, root, root) or script
  local through = inside ~= nil and inside ~= name and string.format(' and through it "%s"', inside) or ""
  return string.format('runs the script "%s"%s, which %s', name, through, why)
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

--- What the calls that declare a test say that ctest's own list no longer does, as reasons it cannot be carried.
local function declaration_refusals(declared, refuse)
  if declared.directory ~= nil then
    refuse(string.format('names the directory of a target\'s file with "%s", and the generated build may place that'
                         .. " file elsewhere; name the file itself with $<TARGET_FILE:...>", declared.directory))
  end
  if declared.environment ~= nil then
    refuse(string.format("takes %s from the environment of this machine; have the test read it when it runs",
                         declared.environment))
  end
end

local function property_refusals(test, refuse)
  for _, property in ipairs(test.properties or {}) do
    if not CARRIED_PROPERTIES[property.name] then
      refuse("sets the test property " .. property.name .. ", which daukle/cmake does not declare")
    end
  end
  if not is_one_word(test.name) then
    refuse('is a test name daukle/cmake does not write, which holds only letters, digits, ".", "_" and "-"')
  end
end

--- @param understood what the read knows of the old build, nil for the generated build
local function test_entry(test, reply, root, blockers, understood)
  local declared = understood ~= nil and understood.writes.tests[test.name] or {}
  local own_blockers = {}
  local function refuse(why)
    blockers[#blockers + 1] = { construct = test.name, where = declared.where or "CMakeLists.txt", why = why,
                                surface = TESTING_ROW }
  end
  local runs_cmake = is_the_cmake(test.command[1], reply)
  local target, why_no_target = nil, nil
  if not runs_cmake then target, why_no_target = program_target_of(test.command[1], reply) end
  if why_no_target ~= nil then
    refuse(why_no_target)
    return nil
  end
  property_refusals(test, refuse)
  declaration_refusals(declared, refuse)
  local run_in = absolute_directory(property_of(test, "WORKING_DIRECTORY"), reply)
  local args = {}
  for index = 2, #test.command do
    args[#args + 1] = argument_of(test.command[index], reply, root, refuse, run_in, understood,
                                  runs_cmake and test.command[2] ~= "-E")
  end
  local why = runs_cmake and cmake_run_why(args, reply, root, run_in, understood) or nil
  if why ~= nil then
    refuse(why)
    return nil
  end
  local directory, outside = working_directory_of(test, reply, root)
  outside = outside or (understood ~= nil and target_place_why(run_in, understood) or nil)
  if outside ~= nil then refuse(outside) end
  local will_fail = property_of(test, "WILL_FAIL")
  local entry = { name = test.name, target = target, program = runs_cmake and "cmake" or nil, args = args,
                  workingDirectory = directory,
                  labels = names_of(test, "LABELS", own_blockers), timeout = timeout_of(test, own_blockers),
                  willFail = will_fail == true or will_fail == "ON" or will_fail == "TRUE" or will_fail == "1",
                  runSerial = is_on(property_of(test, "RUN_SERIAL")),
                  skipReturnCode = tonumber(property_of(test, "SKIP_RETURN_CODE") or ""),
                  environment = environment_of(test, reply, root, own_blockers, run_in, understood) }
  for key, names in pairs(name_lists_of(test, own_blockers)) do entry[key] = names end
  for key, expressions in pairs(expressions_of(test, root, own_blockers)) do entry[key] = expressions end
  for _, own in ipairs(own_blockers) do refuse(own.why) end
  return entry
end

--- Every listed test as `daukle/cmake` declares one, sorted by name, and what blocks the rest.
--- @return tests, blockers
--- @param understood what the read knows of the old build, nil for the generated build: `{ reply, root, writes, left,
--- found, moved, read_source }`, the last a function(relative) -> the text of a project file, or nil
local function of(listed_tests, reply, root, understood)
  local tests, blockers = {}, {}
  for _, test in ipairs(listed_tests) do
    local entry = test_entry(test, reply, root, blockers, understood)
    if entry ~= nil then tests[#tests + 1] = entry end
  end
  table.sort(tests, function(left, right) return left.name < right.name end)
  return tests, blockers
end

--- Every value the listed tests are run with, for the host to say which are paths of its own.
local function texts_of(listed_tests)
  local texts = {}
  for _, test in ipairs(listed_tests) do
    for index = 2, #(test.command or {}) do texts[#texts + 1] = test.command[index] end
    for _, assignment in ipairs(list_of(test, "ENVIRONMENT")) do
      texts[#texts + 1] = string.match(assignment, "=(.*)$") or assignment
    end
  end
  return texts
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

return { listed = listed, needs_build = needs_build, of = of, texts_of = texts_of, plan_line = plan_line,
         manifest_entries = manifest_entries, argument_of = argument_of, directory_why = directory_why,
         directory_of = directory_of,
         plan_words = plan_words }
