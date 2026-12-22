local function climbs_out(path)
  if string.match(path, "^/") ~= nil or string.match(path, "^%a:") ~= nil then return true end
  if string.find(path, "\\", 1, true) ~= nil then return true end
  if path == ".." or string.match(path, "^%.%./") ~= nil then return true end
  return string.find(path, "/../", 1, true) ~= nil or string.match(path, "/%.%.$") ~= nil
end

-- Everything here is interpolated into a file the user is told not to read, so
-- a character that ends a CMake argument or starts a variable expansion cannot
-- be allowed through. configureArgs is the escape hatch for anything this
-- refuses.
local function escapes_cmake(value)
  return string.find(value, '"', 1, true) ~= nil
      or string.find(value, "\\", 1, true) ~= nil
      or string.find(value, "$", 1, true) ~= nil
      or string.find(value, ")", 1, true) ~= nil
      or string.find(value, ";", 1, true) ~= nil
      or string.find(value, "\n", 1, true) ~= nil
      or string.find(value, "\r", 1, true) ~= nil
end

--- Whether a value cannot stand inside one quoted CMake argument as written.
--- @implNote narrower than escapes_cmake, for a variable's value: inside quotes ";" is a list separator and
--- ")" plain text, and a generator expression such as protobuf's `MultiThreaded$<$<CONFIG:Debug>:Debug>` starts
--- no variable reference, so only a quote, a backslash, a newline and `${`, `$ENV{` or `$CACHE{` are refused.
local function escapes_a_quoted_argument(value)
  return string.find(value, '"', 1, true) ~= nil or string.find(value, "\\", 1, true) ~= nil
      or string.find(value, "\n", 1, true) ~= nil or string.find(value, "\r", 1, true) ~= nil
      or string.find(value, "%$[%w_]*{") ~= nil
end

--- One element of a `;` list inside a quoted CMake argument, whatever it holds but a newline.
local function quoted_list_element(value)
  return (string.gsub(value, '[\\"$;]', "\\%0"))
end

local function count_in(text, character)
  local _, count = string.gsub(text, "%" .. character, "")
  return count
end

--- Whether a `;` after a list element separates it from the next one.
--- @implNote CMake splits a list neither inside an open `[` nor after a backslash, even where the backslash is
--- itself escaped.
local function separates_from_the_next(value)
  return count_in(value, "[") == count_in(value, "]") and string.sub(value, -1) ~= "\\"
end

local function reject_escapes(value, key)
  if escapes_cmake(value) then
    error(string.format('"%s" may not carry a CMake metacharacter, and "%s" does:'
                        .. ' a generated file is one nobody reads, so use "configureArgs"'
                        .. ' for anything this refuses', key, value), 0)
  end
end

local function string_list(value, key, plural, singular)
  if value == nil then return nil end
  if type(value) ~= "table" then
    error('"' .. key .. '" must be a list of ' .. plural .. ', not a ' .. type(value), 0)
  end
  local count = 0
  for _ in pairs(value) do count = count + 1 end
  if count ~= #value then
    error('"' .. key .. '" must be a list of ' .. plural .. ', not a table of named keys', 0)
  end
  for index = 1, #value do
    if type(value[index]) ~= "string" then
      local article = string.match(singular, "^[aeiou]") and "an" or "a"
      error(string.format('"%s" must name %s %s as a string, not a %s',
                          key, article, singular, type(value[index])), 0)
    end
  end
  return value
end

-- Only for a list whose entries are interpolated into the generated file. The
-- three *Args lists are the documented escape hatch and reach daukle.exec as
-- argv, so they must NOT be narrowed this way.
local function cmake_text_list(value, key, plural, singular)
  local list = string_list(value, key, plural, singular)
  if list == nil then return nil end
  for index = 1, #list do
    reject_escapes(list[index], key)
  end
  return list
end

--- @param within what a path may not climb out of, "the project" unless the caller says otherwise
local function path_list(value, key, plural, singular, within)
  local list = cmake_text_list(value, key, plural, singular)
  if list == nil then return nil end
  for index = 1, #list do
    if climbs_out(list[index]) then
      error(string.format('"%s" may not climb out of %s, and "%s" does',
                          key, within or "the project", list[index]), 0)
    end
  end
  return list
end

local function names_the_build_root(path)
  for segment in string.gmatch(path, "[^/]+") do
    if segment ~= "." then return false end
  end
  return true
end

--- A path in the build directory, which the generated build spells from `${CMAKE_BINARY_DIR}`.
--- @param advice what naming the build root itself would amount to, for the refusal
local function checked_build_path(path, key, plural, singular, advice)
  path_list({ path }, key, plural, singular, "the build directory")
  if names_the_build_root(path) then
    error(string.format('"%s" names the build root itself with "%s", which is %s', key, path, advice), 0)
  end
  return path
end

local function is_build_table(value)
  if type(value) ~= "table" or type(value.build) ~= "string" then return false end
  for key in pairs(value) do
    if key ~= "build" then return false end
  end
  return true
end

local function count_of(value)
  local count = 0
  for _ in pairs(value) do count = count + 1 end
  return count
end

--- A list of include directories: each a project directory as a string, or `{ build = "..." }`
--- for one in the build directory.
local function include_list(value, key)
  if value == nil then return nil end
  if type(value) ~= "table" or is_build_table(value) then
    error('"' .. key .. '" must be a list of directories, not a ' .. type(value), 0)
  end
  if count_of(value) ~= #value then
    error('"' .. key .. '" must be a list of directories, not a table of named keys', 0)
  end
  for _, include in ipairs(value) do
    if is_build_table(include) then
      path_list({ include.build }, key, "directories", "directory", "the build directory")
    elseif type(include) == "table" then
      error(string.format('"%s" holds a table, and an include table is { build = "..." } and nothing else',
                          key), 0)
    else
      path_list({ include }, key, "directories", "directory")
    end
  end
  return value
end

local function is_define_table(value)
  if type(value) ~= "table" or type(value.name) ~= "string" then return false end
  local fields = 0
  for key in pairs(value) do
    if key ~= "name" and key ~= "string" and key ~= "path" then return false end
    fields = fields + 1
  end
  return fields == 2 and (type(value.string) == "string" or type(value.path) == "string")
end

--- @implNote a path lands inside `$<PATH:...>`, where "," separates its arguments and ">" ends it.
local function check_define_table(define, key)
  if string.match(define.name, "^[%a_][%w_]*$") == nil then
    error(string.format('"%s" names a define "%s", and a define name is a C identifier', key, define.name), 0)
  end
  if define.string ~= nil then
    reject_escapes(define.string, key)
    return
  end
  path_list({ define.path }, key, "paths", "path")
  if string.find(define.path, "[,>]") ~= nil then
    error(string.format('"%s" may not carry "," or ">" in a define path, and "%s" does', key, define.path), 0)
  end
end

--- A list of defines: each a string as written, `{ name, string }`, a C string literal, or
--- `{ name, path }`, a project file's absolute path as a C string.
local function define_list(value, key)
  if value == nil then return nil end
  if type(value) ~= "table" then
    error('"' .. key .. '" must be a list of definitions, not a ' .. type(value), 0)
  end
  for _, define in ipairs(value) do
    if type(define) == "string" then
      reject_escapes(define, key)
    elseif is_define_table(define) then
      check_define_table(define, key)
    elseif type(define) == "table" then
      error(string.format('%s holds a table, and a define table is { name, string } or { name, path }', key), 0)
    else
      error(string.format('"%s" must name a definition as a string or a table, not a %s', key, type(define)), 0)
    end
  end
  return value
end

--- @implNote an allowlist rather than escapes_cmake, because an entry lands
--- UNQUOTED on the link line, where whitespace, "(" and "#" also end it.
local SYSTEM_LIBRARY_SHAPE = "^[%w_%.%+%-/:]+$"

--- Words target_link_libraries reads as keywords, so an entry spelled like one
--- would change how the rest of the line is read rather than name a library.
local LINK_KEYWORDS = {
  PRIVATE = true, PUBLIC = true, INTERFACE = true, LINK_PRIVATE = true, LINK_PUBLIC = true,
  LINK_INTERFACE_LIBRARIES = true, debug = true, optimized = true, general = true,
}

local function system_library_list(value, key)
  local list = string_list(value, key, "library names", "library name")
  if list == nil then return nil end
  for index = 1, #list do
    local library = list[index]
    if library == "" then
      error(string.format('"%s" holds an empty library name', key), 0)
    end
    if string.match(library, SYSTEM_LIBRARY_SHAPE) == nil then
      error(string.format('"%s" may name a library with only letters, digits and "_", ".", "+",'
                          .. ' "-", "/", ":", and "%s" is not one: it lands unquoted on the'
                          .. ' generated link line, where anything else could end or rewrite it',
                          key, library), 0)
    end
    if LINK_KEYWORDS[library] then
      error(string.format('"%s" names "%s", which target_link_libraries reads as a keyword'
                          .. ' and not as a library', key, library), 0)
    end
  end
  return list
end

local function scalar_version(value, key)
  if value == nil then return nil end
  local kind = type(value)
  if kind == "number" then
    -- A TOML integer reaches Lua as a float, and tostring would append ".0",
    -- which is how "release = 17" became "--release 17.0" on the java branch.
    if value ~= math.floor(value) then
      error('"' .. key .. '" must be a whole version such as 17, not ' .. tostring(value), 0)
    end
    return string.format("%d", value)
  end
  if kind ~= "string" then
    error('"' .. key .. '" must be a version such as "17", not a ' .. kind, 0)
  end
  if string.match(value, "^[%w%.%+%-]+$") == nil then
    error(string.format('"%s" must be a version such as "17", and "%s" is not', key, value), 0)
  end
  return value
end

--- @implNote a Visual Studio generator turns a define, an undefine and an include directory into a
--- setting of the whole target, so one of these written for one language reaches every language
--- with the last language's evaluation, and a C-only define vanishes from the C sources.
local function carries_a_language_wide_flag(option)
  for flag in string.gmatch((string.gsub(option, "^SHELL:", "")), "%S+") do
    if string.match(flag, "^[%-/][DUI]") ~= nil then return true end
  end
  return false
end

local VISIBILITY_PRESETS = { default = true, hidden = true, protected = true, internal = true }

local FALSE_WORDS = { [""] = true, ["0"] = true, OFF = true, NO = true, FALSE = true, N = true, IGNORE = true,
                      NOTFOUND = true }

local function is_cmake_false(word)
  local upper = string.upper(word)
  return FALSE_WORDS[upper] == true or string.match(upper, "%-NOTFOUND$") ~= nil
end

return {
  VISIBILITY_PRESETS = VISIBILITY_PRESETS,
  is_cmake_false = is_cmake_false,
  carries_a_language_wide_flag = carries_a_language_wide_flag,
  escapes_cmake = escapes_cmake,
  quoted_list_element = quoted_list_element,
  separates_from_the_next = separates_from_the_next,
  escapes_a_quoted_argument = escapes_a_quoted_argument,
  string_list = string_list,
  cmake_text_list = cmake_text_list,
  path_list = path_list,
  checked_build_path = checked_build_path,
  names_the_build_root = names_the_build_root,
  is_build_table = is_build_table,
  count_of = count_of,
  include_list = include_list,
  define_list = define_list,
  system_library_list = system_library_list,
  scalar_version = scalar_version,
}
