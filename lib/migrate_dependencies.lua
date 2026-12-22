local plan = daukle.require("lib/plan")

local COMPILED = {
  EXECUTABLE = true, STATIC_LIBRARY = true, SHARED_LIBRARY = true, MODULE_LIBRARY = true, OBJECT_LIBRARY = true,
}

local function linked_names_of(target, reply)
  local names = {}
  for _, key in ipairs({ "linkLibraries", "interfaceLinkLibraries" }) do
    for _, link in ipairs(target[key] or {}) do
      if link.id ~= nil then names[#names + 1] = plan.name_of_id(link.id) end
    end
  end
  for _, source in ipairs(target.sources or {}) do
    names[#names + 1] = plan.object_library_of(source, reply)
  end
  return names
end

--- @implNote CMake orders a target after the whole static link closure, so `app -> core -> util` gives
--- `app` a dependency on `util` while its own `linkLibraries` names only `core`, and an interface library
--- passes its `interfaceLinkLibraries` on the same way.
local function link_dependencies_of(target, reply)
  local implied, pending = {}, linked_names_of(target, reply)
  while #pending > 0 do
    local name = table.remove(pending)
    if not implied[name] then
      implied[name] = true
      local linked = reply.targets[name] or reply.abstract[name]
      for _, next_name in ipairs(linked ~= nil and linked_names_of(linked, reply) or {}) do
        pending[#pending + 1] = next_name
      end
    end
  end
  return implied
end

--- Every dependency of a target no link implies, which `add_dependencies` added, sorted.
local function added(target, reply)
  local implied, names = link_dependencies_of(target, reply), {}
  for _, name in ipairs(plan.dependency_names(reply, target)) do
    if not implied[name] then names[#names + 1] = name end
  end
  return names
end

--- Whether the translation carries a target as a `targets` entry, so a `dependsOn` may name it.
local function is_carried(name, reply)
  local target = reply.targets[name]
  return target ~= nil and COMPILED[target.type] == true and plan.fetched_name_of(target, reply) == nil
end

return { added = added, is_carried = is_carried }
