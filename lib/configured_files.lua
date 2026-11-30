local values = daukle.require("lib/values")

local KEYS = { path = true, template = true, values = true, atOnly = true }

--- The characters CMake's `configure_file` accepts in an `@NAME@` reference, which also keep a name one
--- unquoted word in the generated `set()`.
local NAME_SHAPE = "^[%w_/%.%+%-]+$"

local function template_of(value, at)
  values.path_list({ value }, at, "paths", "path")
  if values.names_the_build_root(value) or string.match(value, "/$") ~= nil then
    error(string.format('"%s" names "%s", which is no file, and a template is one', at, value), 0)
  end
  return value
end

--- Each value by name, as `{ name, value }` sorted by name, so the generated file is the same on every read.
local function values_of(value, at)
  if value == nil then return {} end
  if type(value) ~= "table" or (#value > 0 and values.count_of(value) == #value) then
    error(string.format('"%s" must be a table of names and their values as text', at), 0)
  end
  local out = {}
  for name, text in pairs(value) do
    if type(name) ~= "string" or string.match(name, NAME_SHAPE) == nil then
      error(string.format('"%s" holds the name "%s", and a name holds only letters, digits and _ / . + -',
                          at, tostring(name)), 0)
    end
    if type(text) ~= "string" then
      error(string.format('"%s.%s" must be text, not a %s', at, name, type(text)), 0)
    end
    out[#out + 1] = { name = name, value = text }
  end
  table.sort(out, function(left, right) return left.name < right.name end)
  return out
end

local function at_only_of(value, at)
  if value ~= nil and type(value) ~= "boolean" then
    error(string.format('"%s" must be true or false, not a %s', at, type(value)), 0)
  end
  return value == true
end

local function entry_of(entry, at)
  if type(entry) ~= "table" then
    error(string.format("%s must be a table of a path, a template and its values, not a %s", at, type(entry)), 0)
  end
  for key in pairs(entry) do
    if KEYS[key] == nil then
      error(string.format('"%s" is not a key a configured file knows, in %s', tostring(key), at), 0)
    end
  end
  return { path = values.checked_build_file(entry.path, at .. ".path"),
           template = template_of(entry.template, at .. ".template"),
           values = values_of(entry.values, at .. ".values"),
           atOnly = at_only_of(entry.atOnly, at .. ".atOnly") }
end

--- The files the generated build configures from a project template into its build directory.
--- @param written the manifest's written files, whose paths a configured file may not take
local function configured_files_of(value, written)
  if value == nil then return {} end
  if type(value) ~= "table" or #value == 0 or values.count_of(value) ~= #value then
    error('"configuredFiles" must be a list of tables of a "path", a "template" and its "values", and an empty'
          .. ' one configures nothing: omit the key when the build configures no file', 0)
  end
  local seen = {}
  for index, file in ipairs(written) do seen[file.path] = "writtenFiles[" .. index .. "]" end
  local files = {}
  for index, entry in ipairs(value) do
    local at = "configuredFiles[" .. index .. "]"
    local file = entry_of(entry, at)
    if seen[file.path] ~= nil then
      error(string.format('%s and %s both write "%s": a file has one text', seen[file.path], at, file.path), 0)
    end
    seen[file.path] = at
    files[index] = file
  end
  return files
end

return { configured_files_of = configured_files_of }
