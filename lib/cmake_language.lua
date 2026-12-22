local trace = daukle.require("lib/trace")

local function end_of_comment(text, position)
  local level = string.match(text, "^#%[(=*)%[", position)
  if level ~= nil then
    local _, stop = string.find(text, "]" .. level .. "]", position, true)
    return stop or #text
  end
  return string.find(text, "\n", position, true) or #text
end

--- Every command of a CMake file in order, each `{ name, arguments }` with its name in lower case, comments left
--- out; nil for a text that is not CMake's language.
local function commands_of(text)
  local commands, position = {}, 1
  while true do
    position = string.find(text, "%S", position)
    if position == nil then return commands end
    if string.sub(text, position, position) == "#" then
      position = end_of_comment(text, position) + 1
    else
      local name = string.match(text, "^([%a_][%w_]*)[ \t]*%(", position)
      if name == nil then return nil end
      local arguments, stop = trace.arguments_of(text, position)
      commands[#commands + 1] = { name = string.lower(name), arguments = arguments }
      position = stop + 1
    end
  end
end

local function without_quotes(argument)
  if not argument.expands then return (string.gsub(argument.text, "^%[(=*)%[(.*)%]%1%]$", "%2")) end
  return (string.gsub(argument.text, '^"(.*)"$', "%1"))
end

--- What stands in an expanded text where a reference could not be followed.
local UNKNOWN = "\0"

--- A text with each `${name}` replaced by its one value, and whether every reference was followed.
--- @param values `{ [name] = list of words }`
local function expanded(text, values)
  local followed = true
  local out = string.gsub(text, "%$%u*{([^{}%$]*)}", function(name)
    local words = string.find(text, "$ENV{" .. name .. "}", 1, true) == nil and values[name] or nil
    if words == nil then
      followed = false
      return UNKNOWN
    end
    return table.concat(words, ";")
  end)
  if string.find(out, "${", 1, true) ~= nil then return string.gsub(out, "%$%b{}", UNKNOWN), false end
  return string.gsub(out, '\\(["\\$; ])', "%1"), followed
end

--- The words arguments give a command, each `{ text, followed, raw }`: an unquoted list gives each of its elements.
local function words_of(arguments, values)
  local words = {}
  for _, argument in ipairs(arguments) do
    local raw = without_quotes(argument)
    if not argument.expands then
      words[#words + 1] = { text = raw, followed = true, raw = raw }
    else
      local text, followed = expanded(raw, values)
      if string.sub(argument.text, 1, 1) == '"' then
        words[#words + 1] = { text = text, followed = followed, raw = raw }
      else
        for word in string.gmatch(text, "[^;]+") do
          words[#words + 1] = { text = word, followed = followed, raw = raw }
        end
      end
    end
  end
  return words
end

return { commands_of = commands_of, words_of = words_of }
