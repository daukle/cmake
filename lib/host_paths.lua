local plan = daukle.require("lib/plan")

local QUERY = "host-paths.cmake"
local ASKED = "host-paths.txt"
local ANSWERED = "host-paths-found.txt"

--- @implNote written per line, because a path CMake would split at a `;` or a `[` is never asked for.
local QUERY_TEXT = [[
file(STRINGS "]] .. ASKED .. [[" asked ENCODING UTF-8)
set(found "")
foreach(path IN LISTS asked)
  if(EXISTS "${path}")
    file(REAL_PATH "${path}" real)
    string(APPEND found "${path}|${real}\n")
  endif()
endforeach()
file(WRITE "]] .. ANSWERED .. [[" "${found}")
]]

--- Where the first path of a value may start: at its start, or glued to an option as in `-I/usr`.
local LEADING_STARTS = { "^()/", "^()%a:[/\\]", "^%-%-?%a[%w_%-]*()/", "^%-%-?%a()%a:[/\\]" }

--- Where a further path may start: after a separator.
local INNER_STARTS = { "[%s=:;,|\"'(<]()/", "[%s=:;,|\"'(<]()%a:[/\\]" }

--- @implNote the device files are the same on every host that has them.
local function is_device(path)
  return string.match(path, "^/dev/") ~= nil
end

local function trimmed(path)
  return (string.gsub(path, "[/\\%s]+$", ""))
end

--- @implNote a path may hold a space, so what stands before the first one is a path of its own too.
local function add_spellings(text, position, add)
  local rest = string.sub(text, position)
  local drive = string.match(rest, "^%a:") or ""
  local whole = drive .. string.match(string.sub(rest, #drive + 1), "^[^:;,|\"]*")
  add(trimmed(whole))
  add(trimmed(string.match(whole, "^%S*")))
end

--- Every absolute path a value may hold, in the spelling the host is asked for.
local function paths_in(text)
  local paths, seen = {}, {}
  local function add(path)
    if path == "" or string.match(path, "^//") or string.match(path, "[%[%]\r\n]") or is_device(path .. "/")
       or seen[path] then return end
    seen[path] = true
    paths[#paths + 1] = path
  end
  for _, start in ipairs(LEADING_STARTS) do
    local position = string.match(text, start)
    if position ~= nil then add_spellings(text, position, add) end
  end
  for _, start in ipairs(INNER_STARTS) do
    for position in string.gmatch(text, start) do add_spellings(text, position, add) end
  end
  return paths
end

--- The directory at the host's root a longer path starts with, else nil for a path of one name.
local function top_of(path)
  return string.match(path, "^(/[^/]+)/.") or string.match(path, "^(%a:[/\\][^/\\]+)[/\\].")
end

--- Which of the paths these values may hold exist here, and where each leads.
--- @implNote CMake ends the lines of a file it writes as the host does.
--- @param texts values as a test or run target gives them
--- @param directories project directories to resolve, absolute
--- @return `{ [path] = real path }`
local function found_among(cmake, derived, texts, directories)
  local lines, asked = {}, {}
  local function ask(path)
    if path ~= nil and not asked[path] then
      asked[path] = true
      lines[#lines + 1] = path
    end
  end
  for _, text in ipairs(texts) do
    for _, path in ipairs(paths_in(text)) do
      ask(path)
      ask(top_of(path))
    end
  end
  for _, directory in ipairs(directories) do ask(directory) end
  daukle.write{ path = QUERY, text = QUERY_TEXT }
  daukle.write{ path = ASKED, text = table.concat(lines, "\n") .. "\n" }
  daukle.exec(cmake, { "-P", QUERY })
  local found = {}
  for line in string.gmatch(daukle.read(derived .. "/" .. ANSWERED), "[^\r\n]+") do
    local path, real = string.match(line, "^(.-)|(.*)$")
    found[path] = plan.normalised(real)
  end
  return found
end

--- The first path of this machine a value holds, else nil.
--- @implNote `/W4` and `/api/v1` start with a `/` and are no paths, which only the host can tell; a path whose top
--- directory exists is one even where the rest does not yet, and a drive letter always starts one.
--- @param found what `found_among` returned
local function first_in(text, found)
  for _, path in ipairs(paths_in(text)) do
    if found[path] ~= nil or found[top_of(path) or ""] ~= nil or string.match(path, "^%a:") then return path end
  end
  return nil
end

--- What to say of a path of this machine, as the end of a sentence.
--- @param cmake_root where CMake keeps its own modules, nil when unknown
local function why_of(path, cmake_root)
  if cmake_root ~= nil and string.sub(plan.normalised(path), 1, #cmake_root + 1) == cmake_root .. "/" then
    return string.format('names "%s", a file of CMake\'s own, which a module put there; daukle/cmake does not carry'
                         .. " what that module declares", path)
  end
  return string.format('names "%s", a path of this machine: it exists here, and another machine may not have it or may'
                       .. " answer otherwise; have the test find it, or keep it in the project", path)
end

return { why_of = why_of, found_among = found_among, first_in = first_in }
