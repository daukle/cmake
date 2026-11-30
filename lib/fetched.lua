local values = daukle.require("lib/values")

local ENTRY_KEYS = {
  name = true, url = true, sha256 = true, targets = true, variables = true, cacheVariables = true, directory = true,
}

local function option_list(value, at) return values.cmake_text_list(value, at, "options", "option") end

--- The keys of a fetched entry's `directory`, in the order they render.
local DIRECTORY_SETTINGS = {
  { key = "includes", read = values.include_list, command = "include_directories", property = "INCLUDE_DIRECTORIES" },
  { key = "compileOptions", read = option_list, command = "add_compile_options", property = "COMPILE_OPTIONS" },
  { key = "defines", read = values.define_list, command = "add_compile_definitions", property = "COMPILE_DEFINITIONS" },
  { key = "linkOptions", read = option_list, command = "add_link_options", property = "LINK_OPTIONS" },
}
local CACHE_VARIABLE_KEYS = { value = true, type = true }
local CACHE_TYPES = { BOOL = true, STRING = true, PATH = true, FILEPATH = true }

local function checked_name(value, at)
  if type(value) ~= "string" or string.match(value, "^[%w_%.%-]+$") == nil then
    error(string.format('%s needs a "name", the CMake project name FetchContent declares, of letters, digits,'
                        .. ' "_", "-" and ".", not "%s"', at, tostring(value)), 0)
  end
  return value
end

local function checked_url(value, at)
  if type(value) ~= "string" or value == "" then
    error(string.format('%s needs a "url" as a string, not a %s', at, type(value)), 0)
  end
  if values.escapes_cmake(value) then
    error(string.format('%s has a "url" carrying a CMake metacharacter: "%s"', at, value), 0)
  end
  return value
end

--- @implNote required, as `dependencies` requires one: a generated file is one nobody reads, so an
--- unverified download would be invisible.
local function checked_digest(value, at)
  if type(value) ~= "string" then
    error(string.format('%s needs a "sha256": a generated file is one nobody reads, so an unverified'
                        .. ' download would be invisible', at), 0)
  end
  if string.match(value, "^%x+$") == nil or #value ~= 64 then
    error(string.format('%s has a "sha256" that is not 64 hex digits: "%s"', at, value), 0)
  end
  return value
end

--- @implNote declared rather than discovered, because which targets a fetched project declares is known
--- only once CMake has configured it: naming them keeps the typo check a link to a declared target has.
local function checked_targets(value, at)
  local list = values.cmake_text_list(value, at .. ".targets", "target names", "target name") or {}
  for _, name in ipairs(list) do
    if string.match(name, "^[%w_%.%-]+$") == nil and string.match(name, "^[%w_%.%-]+::[%w_%.%-]+$") == nil then
      error(string.format('%s.targets names "%s", which is not a CMake target name', at, name), 0)
    end
  end
  return list
end

local function checked_variable_name(name, at)
  if type(name) ~= "string" or string.match(name, "^[%a_][%w_]*$") == nil then
    error(string.format('%s names a variable "%s", and a variable name is letters, digits and "_"', at,
                        tostring(name)), 0)
  end
end

local function checked_value(value, at)
  if type(value) ~= "string" then
    error(string.format('%s must be a string, not a %s', at, type(value)), 0)
  end
  if values.escapes_a_quoted_argument(value) then
    error(string.format('%s may not carry a quote, a backslash, a newline or a variable reference, and "%s"'
                        .. ' does: it lands in one quoted argument', at, value), 0)
  end
  return value
end

local function sorted_names(table_of)
  local names = {}
  for name in pairs(table_of) do names[#names + 1] = name end
  table.sort(names)
  return names
end

local function checked_table(value, at)
  if type(value) ~= "table" or (#value > 0 and values.count_of(value) == #value) then
    error(string.format('%s must be a table of variable names, not a %s', at,
                        type(value) == "table" and "list" or type(value)), 0)
  end
  return value
end

--- The normal variables, sorted by name, as `{ name, value }`.
local function variables_of(value, at)
  if value == nil then return {} end
  local out = {}
  for _, name in ipairs(sorted_names(checked_table(value, at))) do
    checked_variable_name(name, at)
    out[#out + 1] = { name = name, value = checked_value(value[name], at .. "." .. name) }
  end
  return out
end

--- The cache variables, sorted by name, as `{ name, value, type }`.
local function cache_variables_of(value, at)
  if value == nil then return {} end
  local out = {}
  for _, name in ipairs(sorted_names(checked_table(value, at))) do
    checked_variable_name(name, at)
    local entry, where = value[name], at .. "." .. name
    if type(entry) ~= "table" then
      error(string.format('%s must be a table of a "value" and a "type", not a %s', where, type(entry)), 0)
    end
    for key in pairs(entry) do
      if CACHE_VARIABLE_KEYS[key] == nil then
        error(string.format('"%s" is not a key a cache variable knows, in %s', tostring(key), where), 0)
      end
    end
    if not CACHE_TYPES[entry.type] then
      error(string.format('%s.type must be "BOOL", "STRING", "PATH" or "FILEPATH", not "%s"', where,
                          tostring(entry.type)), 0)
    end
    out[#out + 1] = { name = name, value = checked_value(entry.value, where .. ".value"), type = entry.type }
  end
  return out
end

--- @implNote a name set both ways would leave which value the fetched project reads to policy CMP0126.
local function refuse_a_variable_set_twice(entry, at)
  local normal = {}
  for _, variable in ipairs(entry.variables) do normal[variable.name] = true end
  for _, variable in ipairs(entry.cacheVariables) do
    if normal[variable.name] then
      error(string.format('%s sets "%s" in both "variables" and "cacheVariables": set it once', at,
                          variable.name), 0)
    end
  end
end

--- The settings in force in the directory the original made the project available in, by key, or nil.
local function directory_of(value, at)
  if value == nil then return nil end
  if type(value) ~= "table" or values.count_of(value) == 0 or #value > 0 then
    error(string.format('%s must be a table of "includes", "compileOptions", "defines" and "linkOptions", and an'
                        .. ' empty one sets nothing: omit the key when the project inherits no setting', at), 0)
  end
  local known = {}
  for _, setting in ipairs(DIRECTORY_SETTINGS) do known[setting.key] = true end
  for key in pairs(value) do
    if not known[key] then
      error(string.format('"%s" is not a key a fetched project\'s directory knows, in %s', tostring(key), at), 0)
    end
  end
  local out = {}
  for _, setting in ipairs(DIRECTORY_SETTINGS) do
    out[setting.key] = setting.read(value[setting.key], at .. "." .. setting.key) or {}
  end
  return out
end

local function entry_of(value, at)
  if type(value) ~= "table" then
    error(string.format("%s must be a table, not a %s", at, type(value)), 0)
  end
  for key in pairs(value) do
    if ENTRY_KEYS[key] == nil then
      error(string.format('"%s" is not a key a fetched project knows, in %s', tostring(key), at), 0)
    end
  end
  local entry = {
    name = checked_name(value.name, at),
    url = checked_url(value.url, at),
    sha256 = checked_digest(value.sha256, at),
    targets = checked_targets(value.targets, at),
    variables = variables_of(value.variables, at .. ".variables"),
    cacheVariables = cache_variables_of(value.cacheVariables, at .. ".cacheVariables"),
    directory = directory_of(value.directory, at .. ".directory"),
  }
  refuse_a_variable_set_twice(entry, at)
  return entry
end

--- Every third-party CMake project the generated build fetches by url and digest, as
--- `{ name, url, sha256, targets, variables, cacheVariables, directory }`, `directory` nil or a list per setting.
--- @implNote two names are compared folded, because FetchContent lowercases a name for its directories.
local function fetched_of(config)
  local declared = config.fetched
  if declared == nil then return {} end
  if type(declared) ~= "table" or #declared == 0 or values.count_of(declared) ~= #declared then
    error('"fetched" must be a list of tables of a "name", a "url" and a "sha256", and an empty one fetches'
          .. ' nothing: omit the key when the build fetches no project', 0)
  end
  local out, seen = {}, {}
  for index, value in ipairs(declared) do
    local at = "fetched[" .. index .. "]"
    local entry = entry_of(value, at)
    local folded = string.lower(entry.name)
    if seen[folded] ~= nil then
      error(string.format('%s and %s both fetch "%s"', seen[folded], at, entry.name), 0)
    end
    seen[folded] = at
    out[index] = entry
  end
  return out
end

local function target_names_of(fetched)
  local names = {}
  for _, entry in ipairs(fetched) do
    for _, name in ipairs(entry.targets) do names[#names + 1] = name end
  end
  return names
end

return { fetched_of = fetched_of, target_names_of = target_names_of, DIRECTORY_SETTINGS = DIRECTORY_SETTINGS }
