local values = daukle.require("lib/values")

local TEST_KEYS = {
  name = true, target = true, program = true, args = true,
  workingDirectory = true, labels = true, timeout = true, willFail = true, runSerial = true,
  passRegularExpression = true, failRegularExpression = true, skipReturnCode = true,
  depends = true, fixturesSetup = true, fixturesRequired = true, fixturesCleanup = true, environment = true,
}

--- The test's keys that each hold a list of test or fixture names, in the order they render.
local NAME_LIST_KEYS = { "depends", "fixturesSetup", "fixturesRequired", "fixturesCleanup" }

--- The lifecycle task `tests` run through, which a target of the same name would also claim.
local TEST_TASK = "test"

local function checked_test_name(value, at, seen)
  if type(value) ~= "string" or string.match(value, "^[%w_%.%-]+$") == nil then
    error(string.format('%s needs a "name" of letters, digits, ".", "_" and "-", not "%s"',
                        at, tostring(value)), 0)
  end
  if seen[value] ~= nil then
    error(string.format('%s and %s are both called "%s": ctest names a test once', seen[value], at,
                        value), 0)
  end
  seen[value] = at
  return value
end

--- The programs a test may run that the build does not produce, each as the CMake variable naming it.
local PROGRAMS = { cmake = "${CMAKE_COMMAND}" }

local function checked_test_program(entry, at)
  if entry.program == nil then return nil end
  if entry.target ~= nil then
    error(string.format('%s names both a "target" and a "program", and a test runs one of them', at), 0)
  end
  if PROGRAMS[entry.program] == nil then
    error(string.format('%s runs the program "%s", and a test runs a target the build produces or "cmake",'
                        .. ' the CMake that builds it', at, tostring(entry.program)), 0)
  end
  return entry.program
end

local function checked_test_target(value, at, executables)
  if type(value) ~= "string" then
    error(string.format('%s needs a "target" naming the executable it runs, as a string', at), 0)
  end
  if not executables[value] then
    error(string.format('%s runs "%s", which is not an executable target this manifest declares:'
                        .. ' a test runs a program the build produces', at, value), 0)
  end
  return value
end

local ROOT_WORKING_DIRECTORY_ADVICE = "the default working directory of ctest, so omit it"
local ROOT_ARGUMENT_ADVICE = "no path in the build, so name something in it"

local function other_key_of(value)
  for key in pairs(value) do
    if key ~= "build" then return key end
  end
  return nil
end

--- A working directory: a project directory as a string, or `{ build = "..." }` for one in the build.
--- @param root_advice why naming the build root itself is refused, and what to write instead
local function checked_working_directory(value, at, root_advice)
  if value == nil then return nil end
  local key = at .. ".workingDirectory"
  if type(value) == "table" and type(value.build) == "string" and not values.is_build_table(value) then
    error(string.format('%s is a directory as a string or { build = "..." } and nothing else,'
                        .. ' and it holds "%s"', key, tostring(other_key_of(value))), 0)
  end
  if values.is_build_table(value) then
    return { build = values.checked_build_path(value.build, key, "directories", "directory", root_advice) }
  end
  if type(value) ~= "string" then
    error(string.format('%s must be a directory as a string or { build = "..." }, not a %s', key,
                        type(value)), 0)
  end
  return values.path_list({ value }, key, "directories", "directory")[1]
end

--- @implNote each label is one word, because the labels are joined with ";" into one CMake list.
local function checked_labels(value, at)
  local list = values.cmake_text_list(value, at .. ".labels", "labels", "label") or {}
  for _, label in ipairs(list) do
    if string.match(label, "^[%w_%.%-]+$") == nil then
      error(string.format('%s.labels holds "%s", and a label holds only letters, digits, ".", "_"'
                          .. ' and "-"', at, label), 0)
    end
  end
  return list
end

--- @implNote a TOML integer reaches a plugin as a float such as 30.0, because the manifest passes
--- through JSON, so a whole number is told apart by its value rather than its type.
local function checked_timeout(value, at)
  if value == nil then return nil end
  if type(value) ~= "number" or value ~= math.floor(value) or value <= 0 then
    error(string.format('%s.timeout must be a whole number of seconds above 0, not %s', at,
                        tostring(value)), 0)
  end
  return string.format("%d", value)
end

--- The keys an argument table names its place by, one of which it holds.
local ARGUMENT_PLACES = { "path", "build", "target" }
local ARGUMENT_FORMS = '{ path = "..." }, { build = "..." } or { target = "..." }, each with an optional prefix'

--- Which place an argument table names, or nil when it is not one: exactly one place, and an optional `prefix`.
local function place_of(value)
  if type(value) ~= "table" then return nil end
  local place
  for key, item in pairs(value) do
    if type(item) ~= "string" then return nil end
    if key ~= "prefix" then
      if place ~= nil then return nil end
      place = key
    end
  end
  for _, known in ipairs(ARGUMENT_PLACES) do
    if place == known then return place end
  end
  return nil
end

--- @param built the names of the targets that build one file, which a `{ target }` argument may name
local function check_argument(argument, key, built)
  if type(argument) == "string" then
    values.cmake_text_list({ argument }, key, "arguments", "argument")
    return
  end
  local place = place_of(argument)
  if place == nil then
    error(string.format('%s holds %s, and an argument is a string, %s', key,
                        type(argument) == "table" and "a table that is not one" or ("a " .. type(argument)),
                        ARGUMENT_FORMS), 0)
  end
  if argument.prefix ~= nil then values.cmake_text_list({ argument.prefix }, key .. ".prefix", "prefixes", "prefix") end
  if place == "path" then
    values.path_list({ argument.path }, key, "paths", "path")
  elseif place == "build" then
    values.checked_build_path(argument.build, key, "paths", "path", ROOT_ARGUMENT_ADVICE)
  elseif not built[argument.target] then
    error(string.format('%s names the file of "%s", which is not a target this manifest builds as one file', key,
                        argument.target), 0)
  end
end

--- A program's arguments, each a string or a table naming a project path, a build path or a target's file.
--- @param built the names of the targets that build one file, which a `{ target }` argument may name
local function checked_args(value, at, built)
  local key = at .. ".args"
  if value == nil then return {} end
  if type(value) ~= "table" or place_of(value) ~= nil then
    error(string.format('"%s" must be a list of arguments, not a %s', key, type(value)), 0)
  end
  for _, argument in ipairs(value) do check_argument(argument, key, built) end
  return value
end

--- The targets that have no one file for `$<TARGET_FILE>` to name.
local FILELESS_LIBRARIES = { INTERFACE = true, OBJECT = true }

--- The names of the targets that build one file, which an argument may name with `{ target }`.
local function built_targets_of(targets)
  local built = {}
  for _, target in ipairs(targets) do
    if not FILELESS_LIBRARIES[target.libraryKeyword] then built[target.name] = true end
  end
  return built
end

--- @implNote each name is one word, because the names are joined with ";" into one CMake list.
local function checked_names(value, at, key)
  local list = values.cmake_text_list(value, at .. "." .. key, "names", "name") or {}
  for _, name in ipairs(list) do
    if string.match(name, "^[%w_%.%-]+$") == nil then
      error(string.format('%s.%s holds "%s", and a name in it holds only letters, digits, ".", "_"'
                          .. ' and "-"', at, key, name), 0)
    end
  end
  return list
end

--- A test's environment as `{ name, value }` pairs sorted by name.
--- @implNote a value lands in one quoted `ENVIRONMENT` list, which ";" would split, so each is checked as text.
local function checked_environment(value, at)
  if value == nil then return {} end
  local key = at .. ".environment"
  if type(value) ~= "table" or #value > 0 then
    error(string.format('%s must be a table of variables, such as { MODE = "fast" }, not a %s', key,
                        type(value) == "table" and "list" or type(value)), 0)
  end
  local variables = {}
  for name, text in pairs(value) do
    if type(name) ~= "string" or string.match(name, "^[%a_][%w_]*$") == nil then
      error(string.format('%s names "%s", and a variable name holds only letters, digits and "_", not first a'
                          .. ' digit', key, tostring(name)), 0)
    end
    if type(text) ~= "string" then
      error(string.format("%s.%s must be a string, not a %s", key, name, type(text)), 0)
    end
    if values.escapes_cmake(text) then
      error(string.format('%s.%s may not carry a CMake metacharacter, and "%s" does', key, name, text), 0)
    end
    variables[#variables + 1] = { name = name, value = text }
  end
  table.sort(variables, function(left, right) return left.name < right.name end)
  return variables
end

local function checked_expressions(value, at, key)
  local expressions = values.string_list(value, at .. "." .. key, "regular expressions", "regular expression") or {}
  for index, expression in ipairs(expressions) do
    if string.find(expression, "[\r\n]") ~= nil then
      error(string.format('%s.%s holds "%s", and a regular expression may not hold a newline', at, key, expression), 0)
    end
    if index < #expressions and not values.separates_from_the_next(expression) then
      error(string.format('%s.%s holds "%s" before another expression, and CMake joins an expression with an'
                          .. ' unmatched "[" or "]", or a backslash at its end, to the next one: put it last',
                          at, key, expression), 0)
    end
  end
  return expressions
end

local function checked_skip_return_code(value, at)
  if value == nil then return nil end
  if type(value) ~= "number" or value ~= math.floor(value) or value < 0 or value > 255 then
    error(string.format('%s.skipReturnCode must be a whole number from 0 to 255, not %s', at, tostring(value)), 0)
  end
  return string.format("%d", value)
end

local function checked_flag(value, at, key)
  if value ~= nil and type(value) ~= "boolean" then
    error(string.format('%s.%s must be true or false, not a %s', at, key, type(value)), 0)
  end
  return value == true
end

--- @implNote a target called "test" already owns the task `cmake:test`, which would otherwise
--- run the tests; refusing the pair keeps both meanings of the name from silently colliding.
local function refuse_a_target_called_test(targets)
  for _, target in ipairs(targets) do
    if target.task == TEST_TASK and target.libraryKeyword ~= "INTERFACE" then
      error(string.format('the target "%s" takes the task "cmake:test", which is the one that runs'
                          .. ' "tests": rename the target to declare tests', target.name), 0)
    end
  end
end

--- Every declared test, as `{ name, target or program, args }` and its properties.
local function tests_of(config, targets)
  if config.tests == nil then return {} end
  if type(config.tests) ~= "table" or #config.tests == 0 then
    error('"tests" must be a list of test tables, and an empty one tests nothing: omit the key'
          .. ' when the project declares no tests', 0)
  end
  refuse_a_target_called_test(targets)

  local executables = {}
  for _, target in ipairs(targets) do
    if target.kind == "executable" then executables[target.name] = true end
  end

  local built = built_targets_of(targets)
  local out = {}
  local seen = {}
  for index = 1, #config.tests do
    local entry = config.tests[index]
    local at = "tests[" .. index .. "]"
    if type(entry) ~= "table" then
      error(string.format("%s must be a test table, not a %s", at, type(entry)), 0)
    end
    for key in pairs(entry) do
      if TEST_KEYS[key] == nil then
        error(string.format('"%s" is not a key a test knows, in %s', key, at), 0)
      end
    end
    local program = checked_test_program(entry, at)
    out[index] = {
      name = checked_test_name(entry.name, at, seen),
      program = program,
      target = program == nil and checked_test_target(entry.target, at, executables) or nil,
      args = checked_args(entry.args, at, built),
      workingDirectory = checked_working_directory(entry.workingDirectory, at, ROOT_WORKING_DIRECTORY_ADVICE),
      labels = checked_labels(entry.labels, at),
      timeout = checked_timeout(entry.timeout, at),
      willFail = checked_flag(entry.willFail, at, "willFail"),
      runSerial = checked_flag(entry.runSerial, at, "runSerial"),
      passRegularExpression = checked_expressions(entry.passRegularExpression, at, "passRegularExpression"),
      failRegularExpression = checked_expressions(entry.failRegularExpression, at, "failRegularExpression"),
      skipReturnCode = checked_skip_return_code(entry.skipReturnCode, at),
      environment = checked_environment(entry.environment, at),
    }
    for _, key in ipairs(NAME_LIST_KEYS) do out[index][key] = checked_names(entry[key], at, key) end
  end
  return out
end

return { tests_of = tests_of, checked_args = checked_args, checked_working_directory = checked_working_directory,
         built_targets_of = built_targets_of, PROGRAMS = PROGRAMS, TEST_TASK = TEST_TASK }
