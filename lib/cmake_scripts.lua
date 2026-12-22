local cmake_language = daukle.require("lib/cmake_language")
local plan = daukle.require("lib/plan")

local function set_of(text)
  local set = {}
  for word in string.gmatch(text, "%S+") do set[word] = true end
  return set
end

--- CMake's `-E` commands that start no other program, of those `cmake -E help` of 4.4.3 lists.
local SELF_CONTAINED_COMMANDS = set_of([[
  bin2c capabilities cat compare_files copy copy_directory copy_directory_if_different copy_directory_if_newer
  copy_if_different copy_if_newer create_hardlink create_symlink echo echo_append environment false make_directory
  md5sum sha1sum sha224sum sha256sum sha384sum sha512sum remove remove_directory rename rm sleep tar touch
  touch_nocreate true
]])

local function is_self_contained_command(name)
  return SELF_CONTAINED_COMMANDS[name] == true
end

local CONFIGURING_COMMANDS = set_of("add_subdirectory project try_compile try_run load_cache build_command")

--- Programs that build a project or run a text the migration does not read.
local OPAQUE_PROGRAMS = set_of([[
  sh bash dash ash zsh ksh fish cmd powershell pwsh cscript wscript python py perl ruby node lua tclsh php java
  make gmake nmake ninja msbuild devenv xcodebuild meson bazel gradle mvn cargo go
  xargs sudo nohup timeout nice time stdbuf setsid start
]])

local EXECUTE_KEYWORDS = set_of([[
  WORKING_DIRECTORY TIMEOUT RESULT_VARIABLE RESULTS_VARIABLE OUTPUT_VARIABLE ERROR_VARIABLE INPUT_FILE OUTPUT_FILE
  ERROR_FILE OUTPUT_QUIET ERROR_QUIET COMMAND_ECHO OUTPUT_STRIP_TRAILING_WHITESPACE ERROR_STRIP_TRAILING_WHITESPACE
  ENCODING ECHO_OUTPUT_VARIABLE ECHO_ERROR_VARIABLE COMMAND_ERROR_IS_FATAL
]])

--- Commands that write variables whose names start with one of their arguments.
local NAME_BUILDING_COMMANDS = set_of("cmake_parse_arguments find_package")

--- Commands that read a variable by its bare name and leave its value alone.
local READING_COMMANDS = set_of("if elseif while message return math foreach")

local CMAKE, CTEST, BUILT = "<cmake>", "<ctest>", "<built>"
local FOLLOWED_SCRIPTS = 32
local NAMES_A_MOVED_FILE = 'names "%s", a CMake file the migration removes'

--- @param target the name of a target of the project
local function built_program(target)
  return BUILT .. target
end

local function file_name_of(path)
  return string.match(path, "([^/\\]+)$") or path
end

local function directory_of(path)
  return string.match(path, "^(.*)/[^/]*$") or "."
end

--- The variable name an argument may be, else nil.
local function plain_name(argument)
  return string.match(argument.text, '^"?([%a_][%w_]*)"?$')
end

--- The names `find_program` looks for, for its variable.
local function searched_names(arguments, values)
  local words, names = cmake_language.words_of(arguments, values), {}
  local first = words[2] ~= nil and words[2].text == "NAMES" and 3 or 2
  for index = first, #words do
    if string.match(words[index].text, "^[%u_]+$") ~= nil or not words[index].followed then break end
    names[#names + 1] = words[index].text
  end
  return names
end

--- The program a variable `find_program` sets stands for: the first name that needs a closer look, else the first.
local function found_program(names)
  for _, name in ipairs(names) do
    local plain = string.lower(name)
    if plain == "cmake" then return CMAKE end
    if plain == "ctest" or plain == "cpack" then return CTEST end
    if OPAQUE_PROGRAMS[string.match(plain, "^[^%d%.]*")] then return name end
  end
  return names[1]
end

--- How often each variable is written, and the commands that write it.
--- @return `{ [name] = commands }`, and the starts of the names a command builds as it runs, as `set(PART_${x})` does
--- @implNote a variable's bare name in any command but the reading ones counts, because a command writes its result
--- there; so a name written twice, or by anything but one `set` or `find_program`, has no known value.
local function writers_of(commands)
  local writers, built_names = {}, {}
  local function add(name, command)
    writers[name] = writers[name] or {}
    table.insert(writers[name], command)
  end
  for _, command in ipairs(commands) do
    local is_set = command.name == "set" or command.name == "find_program"
    for index, argument in ipairs(command.arguments) do
      local reads = is_set and index > 1 or READING_COMMANDS[command.name] and (command.name ~= "foreach" or index > 1)
      local name = plain_name(argument)
      if not reads and name ~= nil then add(name, command) end
      if NAME_BUILDING_COMMANDS[command.name] and name ~= nil then built_names[#built_names + 1] = name .. "_" end
      if not reads then built_names[#built_names + 1] = string.match(argument.text, '^"?([%a_][%w_]*)%${') end
    end
  end
  return writers, built_names
end

--- Whether a variable nothing gave or wrote is known to be empty.
local function is_surely_empty(name, script)
  if script.given[name] ~= nil or script.writers[name] ~= nil or script.uncertain[name]
     or string.match(name, "^CMAKE_") ~= nil or string.match(name, "^ARG[CVN]%d*$") ~= nil then return false end
  for _, start in ipairs(script.built_names) do
    if string.sub(name, 1, #start) == start then return false end
  end
  return true
end

--- @implNote a module of CMake's own may set any variable, so beside one an unset variable stays unknown.
local function add_empty_values(commands, script)
  for _, command in ipairs(commands) do
    if command.name == "include" and plain_name(command.arguments[1] or { text = "" }) ~= nil then return end
  end
  for _, command in ipairs(commands) do
    for _, argument in ipairs(command.arguments) do
      for name in string.gmatch(argument.text, "%${([%w_]+)}") do
        if script.values[name] == nil and is_surely_empty(name, script) then script.values[name] = {} end
      end
    end
  end
end

local function value_set_by(command, values)
  if command.name == "find_program" then
    local program = found_program(searched_names(command.arguments, values))
    return program ~= nil and { program } or nil
  end
  local words, texts = cmake_language.words_of(command.arguments, values), {}
  for index = 2, #words do
    local text = words[index].text
    if not words[index].followed or text == "PARENT_SCOPE" or text == "CACHE" then return nil end
    texts[#texts + 1] = text
  end
  return texts
end

--- The value of each variable the script can be followed through, beside those it was started with.
--- @param writers what `writers_of` returned for the commands
local function values_in(commands, writers, given)
  local values = {}
  for name, words in pairs(given) do
    if writers[name] == nil then values[name] = words end
  end
  for _, command in ipairs(commands) do
    local name = (command.name == "set" or command.name == "find_program") and command.arguments[1] ~= nil
                 and command.arguments[1].text or nil
    if name ~= nil and given[name] == nil and writers[name] ~= nil and #writers[name] == 1 then
      values[name] = value_set_by(command, values)
    end
  end
  return values
end

--- A file glob as a Lua pattern over a whole path.
local function glob_pattern(glob)
  local pattern = string.gsub(glob, "[%^%$%(%)%%%.%+%-]", "%%%0")
  pattern = string.gsub(string.gsub(pattern, "%*", "[^/]*"), "%?", "[^/]")
  return "^" .. pattern .. "$"
end

local function globbed_file(words, script)
  local recursive = words[1].text ~= "GLOB"
  for index = 3, #words do
    local text = words[index].text
    local base, name = string.match(text, "^(.*)/([^/]*)$")
    for _, file in ipairs(script.moved) do
      local moved = script.root .. "/" .. file
      local in_place = base == nil or not words[index].followed
                       or string.match(directory_of(moved), glob_pattern(plan.normalised(base))) ~= nil
                       or (recursive and string.sub(moved, 1, #base + 1) == plan.normalised(base) .. "/")
      if in_place and string.match(file_name_of(file), glob_pattern(name or text)) ~= nil then return file end
    end
  end
  return nil
end

--- The moved CMake file a word names, else nil.
--- @implNote one the script builds from a variable that cannot be followed counts by its file name alone.
local function named_file(word, script)
  for _, file in ipairs(script.moved) do
    local name, path = file_name_of(file), script.root .. "/" .. file
    if string.find(word.text, name, 1, true) ~= nil then
      if not word.followed or word.text == name then return file end
      if string.find(plan.normalised(word.text), path, 1, true) ~= nil then return file end
      if script.directory ~= nil and not plan.is_absolute(word.text)
         and plan.absolute(word.text, script.directory) == path then return file end
    end
  end
  return nil
end

local why_of_script

--- The variables `-D` words give a script as `{ [name] = words }`, and the names, as a set, of those whose value could
--- not be followed; nil in its place when a word may give any name.
local function definitions_in(words)
  local values, uncertain = {}, {}
  for _, word in ipairs(words) do
    if word.text == "-P" then break end
    local name, value = string.match(word.text, "^%-D([%w_]+):?%u*=(.*)$")
    if name ~= nil and word.followed then
      values[name] = {}
      for item in string.gmatch(value, "[^;]+") do table.insert(values[name], item) end
    elseif name ~= nil then
      uncertain[name] = true
    elseif not word.followed or word.text == "-D" or word.text == "-C" then
      return values, nil
    end
  end
  return values, uncertain
end

local function sliced(words, first)
  local rest = {}
  for index = first, #words do rest[#rest + 1] = words[index] end
  return rest
end

local why_of_program

--- Where the program of an `env` command stands, past its options and variables.
local function after_assignments(words, first)
  while words[first] ~= nil and (string.match(words[first].text, "^[%w_%-]+=") or words[first].text == "--") do
    first = first + 1
  end
  return first
end

--- @param words the words after CMake itself
local function why_of_cmake(words, script)
  local mode = words[1] ~= nil and words[1].text or ""
  if mode == "-E" then
    local name = words[2] ~= nil and words[2].text or ""
    if is_self_contained_command(name) then return nil end
    if name == "env" then return why_of_program(sliced(words, after_assignments(words, 3)), script) end
    if name == "chdir" then return why_of_program(sliced(words, 4), script) end
    if name == "time" then return why_of_program(sliced(words, 3), script) end
    return "runs cmake -E " .. name
  end
  for index, word in ipairs(words) do
    if word.text == "-P" then
      local path = words[index + 1]
      if path == nil or not path.followed or (script.directory == nil and not plan.is_absolute(path.text)) then
        return "runs a script through a name that cannot be followed"
      end
      local given, uncertain = definitions_in(words)
      return why_of_script(plan.absolute(path.text, script.directory), {
        root = script.root, moved = script.moved, directory = script.directory, read_source = script.read_source,
        given = given, uncertain = uncertain, followed = script.followed })
    end
  end
  return "configures or builds a project"
end

local function names_cmake(word)
  return string.find(word.text, CMAKE, 1, true) ~= nil or string.find(word.text, CTEST, 1, true) ~= nil
end

--- Why a script may not run a program, else nil.
--- @param words the program and its arguments
why_of_program = function(words, script)
  local program = words[1]
  if program == nil then return nil end
  if not program.followed then
    return string.format('starts a program through "%s", which cannot be followed', program.raw)
  end
  local name = string.match(string.gsub(string.lower(file_name_of(program.text)), "%.exe$", ""), "^%D*") or ""
  if program.text == CMAKE or name == "cmake" then return why_of_cmake(sliced(words, 2), script) end
  if program.text == CTEST or name == "ctest" or name == "cpack" then return "configures or builds a project" end
  if name == "env" then return why_of_program(sliced(words, after_assignments(words, 2)), script) end
  if OPAQUE_PROGRAMS[name] or string.sub(name, 1, 1) == "-" then
    return string.format("runs %s, which runs what the migration does not read", name)
  end
  if string.sub(program.text, 1, #BUILT) ~= BUILT and string.find(program.text, "[/\\]") ~= nil
     and not plan.is_absolute(program.text) or string.sub(program.text, 1, #script.root + 1) == script.root .. "/" then
    return string.format('runs "%s", which the migration does not read', program.raw)
  end
  for index = 2, #words do
    if names_cmake(words[index]) then return string.format('hands CMake to "%s"', program.raw) end
  end
  return nil
end

--- A script as one of its commands sees it, which runs its programs in a directory of its own when it says so.
local function run_elsewhere(command, script)
  local elsewhere = {}
  for key, value in pairs(script) do elsewhere[key] = value end
  for index, argument in ipairs(command.arguments) do
    if argument.text == "WORKING_DIRECTORY" and command.arguments[index + 1] ~= nil then
      local word = cmake_language.words_of({ command.arguments[index + 1] }, script.values)[1]
      elsewhere.directory = word ~= nil and word.followed and plan.is_absolute(word.text) and word.text or nil
    end
  end
  return elsewhere
end

--- The words of each `COMMAND` of an `execute_process`, and the first word that may hold a `COMMAND` of its own and
--- cannot be followed, else nil.
local function commands_run_by(command, values)
  local groups, group, previous, unfollowed = {}, nil, "", nil
  for _, word in ipairs(cmake_language.words_of(command.arguments, values)) do
    if word.text == "COMMAND" then
      group = {}
      groups[#groups + 1] = group
    elseif EXECUTE_KEYWORDS[word.text] then
      group = nil
    elseif group ~= nil then
      group[#group + 1] = word
    elseif not word.followed and not EXECUTE_KEYWORDS[previous] then
      unfollowed = unfollowed or word
    end
    previous = word.text
  end
  return groups, unfollowed
end

local function why_of_execute(command, script)
  local elsewhere = run_elsewhere(command, script)
  local groups, unfollowed = commands_run_by(command, script.values)
  if unfollowed ~= nil then
    return string.format('starts a program through "%s", which cannot be followed', unfollowed.raw)
  end
  for _, words in ipairs(groups) do
    local why, inside = why_of_program(words, elsewhere)
    if why ~= nil then return why, inside end
  end
  return nil
end

--- Judges an included script, and forgets the value of every variable it writes.
local function why_of_included(path, script)
  local included = { root = script.root, moved = script.moved, directory = script.directory,
                     read_source = script.read_source, given = script.values, followed = script.followed }
  if script.uncertain ~= nil then
    included.uncertain = {}
    for _, names in ipairs({ script.uncertain, script.writers }) do
      for name in pairs(names) do included.uncertain[name] = true end
    end
  end
  local why, inside = why_of_script(path, included)
  for name in pairs(included.writers or {}) do script.values[name] = nil end
  return why, inside
end

--- @implNote a name with no directory and no `.cmake` is one of CMake's own modules, unless the project keeps
--- modules of its own.
local function why_of_include(command, script)
  local word = cmake_language.words_of(command.arguments, script.values)[1]
  if word == nil then return nil end
  if not word.followed then return string.format('includes "%s", which cannot be followed', word.raw) end
  if string.find(word.text, "[/\\%.]") == nil then
    for _, file in ipairs(script.moved) do
      if file_name_of(file) == word.text .. ".cmake" then return string.format(NAMES_A_MOVED_FILE, file) end
    end
    if script.values.CMAKE_MODULE_PATH == nil and script.writers.CMAKE_MODULE_PATH == nil then return nil end
    return string.format('includes the module "%s", which may be a file of the project', word.text)
  end
  if script.directory == nil and not plan.is_absolute(word.text) then
    return string.format('includes "%s", which cannot be followed', word.raw)
  end
  return why_of_included(plan.absolute(word.text, script.directory), script)
end

local function why_of_command(command, script)
  if command.name == "message" then return nil end
  if CONFIGURING_COMMANDS[command.name] or string.match(command.name, "^ctest_") then
    return "configures or builds a project"
  end
  if command.name == "cmake_language" and (command.arguments[1] or {}).text ~= "EXIT" then
    return "runs commands through cmake_language, which cannot be followed"
  end
  local words = cmake_language.words_of(command.arguments, script.values)
  for _, word in ipairs(words) do
    local file = named_file(word, script)
    if file ~= nil then return string.format(NAMES_A_MOVED_FILE, file) end
  end
  if command.name == "file" and words[1] ~= nil and string.match(words[1].text, "^GLOB") then
    local file = globbed_file(words, script)
    if file ~= nil then return string.format('finds "%s", a CMake file the migration removes', file) end
  end
  if command.name == "execute_process" then return why_of_execute(command, script) end
  if command.name == "include" then return why_of_include(command, script) end
  return nil
end

local function values_given_to(path, script)
  local given = {}
  for name, words in pairs(script.given) do given[name] = words end
  given.CMAKE_COMMAND, given.CMAKE_CTEST_COMMAND, given.CMAKE_CPACK_COMMAND = { CMAKE }, { CTEST }, { CTEST }
  given.CMAKE_CURRENT_LIST_FILE, given.CMAKE_CURRENT_LIST_DIR = { path }, { directory_of(path) }
  for _, name in ipairs({ "CMAKE_SOURCE_DIR", "CMAKE_CURRENT_SOURCE_DIR", "CMAKE_BINARY_DIR",
                          "CMAKE_CURRENT_BINARY_DIR" }) do
    given[name] = script.directory ~= nil and { script.directory } or nil
  end
  return given
end

--- Why a script the migrated project still runs may miss a CMake file, `path, why`, else nil: what it, or a script it
--- includes or runs, does with CMake, with the CMake files the migration moves aside, or with a program that cannot
--- be followed.
--- @param path absolute
--- @param script `{ root, moved, directory, read_source, given, followed }`: the project's root; the moved files,
--- relative to it; the directory it runs in, nil when unknown; a reader of a project file; its `-D` variables as
--- `{ [name] = words }`, and in `uncertain` the set of the variables given without a known value, nil when any may be;
--- and how many scripts were followed so far
why_of_script = function(path, script)
  script.followed.count = script.followed.count + 1
  if script.followed.count > FOLLOWED_SCRIPTS then return "runs more scripts than the migration follows", path end
  local relative = plan.project_relative(path, script.root, script.root)
  for _, file in ipairs(script.moved) do
    if file == relative then return string.format(NAMES_A_MOVED_FILE, file), nil end
  end
  local text = relative ~= nil and script.read_source(relative) or nil
  if text == nil then return string.format('runs "%s", which the migration cannot read', path), nil end
  local commands = cmake_language.commands_of(text)
  if commands == nil then return "is not CMake's language as the migration reads it", relative end
  script.writers, script.built_names = writers_of(commands)
  script.values = values_in(commands, script.writers, values_given_to(path, script))
  if script.uncertain ~= nil then add_empty_values(commands, script) end
  for _, command in ipairs(commands) do
    local why, inside = why_of_command(command, script)
    if why ~= nil then return why, inside or relative end
  end
  return nil, nil
end

return { is_self_contained_command = is_self_contained_command, why_of_script = why_of_script,
         definitions_in = definitions_in, built_program = built_program }
