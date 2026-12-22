local plan = daukle.require("lib/plan")

--- The programs CMake itself is, which the cache records as `INTERNAL`.
local CMAKE_PROGRAMS = { "CMAKE_COMMAND", "CMAKE_CTEST_COMMAND", "CMAKE_CPACK_COMMAND" }

--- Every tool the read's configure found on this machine, as a set of normalised paths: CMake's own programs, each
--- language's compiler, and what a `find_program` or another cached file path names.
--- @param cache_entries the cache reply's entries
--- @param toolchains the toolchains reply's list
local function tools_of(cache, cache_entries, toolchains)
  local tools = {}
  local function add(path)
    if path ~= nil and plan.is_absolute(path) then tools[plan.normalised(path)] = true end
  end
  for _, name in ipairs(CMAKE_PROGRAMS) do add(cache[name]) end
  for _, entry in ipairs(cache_entries) do
    if entry.type == "FILEPATH" then add(entry.value) end
  end
  for _, toolchain in ipairs(toolchains) do add((toolchain.compiler or {}).path) end
  return tools
end

--- Whether a path is a tool of the machine the migration ran on, which a manifest cannot name for another.
local function is_tool(path, reply)
  return plan.is_absolute(path) and reply.tools[plan.normalised(path)] == true
end

return { tools_of = tools_of, is_tool = is_tool }
