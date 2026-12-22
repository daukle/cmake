local trace = daukle.require("lib/trace")

--- CMake's `-E` commands that start no other program, of those `cmake -E help` of 4.4.3 lists.
local SELF_CONTAINED_COMMANDS = {}
for name in string.gmatch([[
  bin2c capabilities cat compare_files copy copy_directory copy_directory_if_different copy_directory_if_newer
  copy_if_different copy_if_newer create_hardlink create_symlink echo echo_append environment false make_directory
  md5sum sha1sum sha224sum sha256sum sha384sum sha512sum remove remove_directory rename rm sleep tar touch
  touch_nocreate true
]], "%S+") do SELF_CONTAINED_COMMANDS[name] = true end

local function is_self_contained_command(name)
  return SELF_CONTAINED_COMMANDS[name] == true
end

--- Words by which a script configures or builds a project, whichever program they are given to.
local CONFIGURING_WORDS = { "%-S[%s%)\"]", "%-%-build[%s%)\"]", "%-%-build%-and%-test" }

--- Commands by which a script configures a project, in lower case, as CMake reads their names in any.
local CONFIGURING_COMMANDS = { "add_subdirectory%s*%(", "%f[%w_]project%s*%(" }

--- The commands whose arguments run a program, or hold one for a later `execute_process`.
local PROGRAM_HOLDING_COMMANDS = { "execute_process", "set", "list" }

local CMAKE_VARIABLE = "${CMAKE_COMMAND}"
local MODES_WITHOUT_A_PROJECT = { ["-P"] = true, ["-E"] = true }

--- The words of the call that opens the text, a quoted argument without its quotes and a list as its elements.
local function words_of(call)
  local words = {}
  for _, argument in ipairs(trace.arguments_of(call)) do
    for word in string.gmatch(string.gsub(argument.text, '^"(.*)"$', "%1"), "[^;]+") do words[#words + 1] = word end
  end
  return words
end

local function names_cmake(words, position)
  return words[position] == CMAKE_VARIABLE or (words[position] == "cmake" and words[position - 1] == "COMMAND")
end

--- Whether the CMake named at a position runs a script or a `-E` command, by the words up to the next program.
--- @implNote a CMake that `-E env` runs is judged where it is named itself, so `-E` settles only the one before it.
local function runs_without_a_project(words, position)
  for index = position + 1, #words do
    if words[index] == "COMMAND" or names_cmake(words, index) then return false end
    if MODES_WITHOUT_A_PROJECT[words[index]] then return true end
  end
  return false
end

local function runs_cmake_on_a_project(call)
  local words = words_of(call)
  for position in ipairs(words) do
    if names_cmake(words, position) and not runs_without_a_project(words, position) then return true end
  end
  return false
end

local function holds_any(text, patterns)
  for _, pattern in ipairs(patterns) do
    if string.find(text, pattern) ~= nil then return true end
  end
  return false
end

--- Whether a CMake script configures or builds a project, however it spells that.
local function configures_a_project(text)
  local lowered = string.lower(text)
  if holds_any(text, CONFIGURING_WORDS) or holds_any(lowered, CONFIGURING_COMMANDS) then return true end
  for _, command in ipairs(PROGRAM_HOLDING_COMMANDS) do
    for position in string.gmatch(lowered, "()%f[%w_]" .. command .. "%s*%(") do
      if runs_cmake_on_a_project(string.sub(text, position)) then return true end
    end
  end
  return false
end

return { is_self_contained_command = is_self_contained_command, configures_a_project = configures_a_project }
