local FILE = "plan.txt"

local function is_absolute(path)
  return string.match(path, "^/") ~= nil or string.match(path, "^%a:[/\\]") ~= nil
end

--- @implNote both sides of a proof must spell one file one way, and CMake reports a path through
--- the generated file's `../../..` unresolved, with Windows writing either drive-letter case.
local function normalised(path)
  path = string.gsub(path, "\\", "/")
  path = string.gsub(path, "^(%a):", function(drive) return string.lower(drive) .. ":" end)
  local segments = {}
  for segment in string.gmatch(path, "[^/]+") do
    if segment == ".." and #segments > 0 and segments[#segments] ~= ".." then
      segments[#segments] = nil
    elseif segment ~= "." then
      segments[#segments + 1] = segment
    end
  end
  local joined = table.concat(segments, "/")
  if string.match(path, "^/") then return "/" .. joined end
  return joined
end

local function absolute(path, base)
  if is_absolute(path) then return normalised(path) end
  return normalised(base .. "/" .. path)
end

--- A path below the project as relative to it, else nil.
local function below(path, project_root)
  if path == project_root then return "." end
  local prefix = project_root .. "/"
  if string.sub(path, 1, #prefix) == prefix then return string.sub(path, #prefix + 1) end
  return nil
end

--- The FetchContent name a path relative to the build lies below, lowercased as FetchContent names its
--- directories, whether it is the populated source (`src`) or the binary directory (`build`), and the path
--- below that directory, else nil.
local function fetched_place_of(relative_to_build)
  local directory = string.match(relative_to_build, "^_deps/([^/]+)")
  if directory == nil then return nil end
  local rest = string.sub(relative_to_build, #"_deps/" + #directory + 1)
  if rest ~= "" and string.sub(rest, 1, 1) ~= "/" then return nil end
  for _, place in ipairs({ "src", "build" }) do
    local name = string.match(directory, "^(.+)%-" .. place .. "$")
    if name ~= nil then return name, place, string.sub(rest, 2) end
  end
  return nil
end

local FETCHED_PREFIXES = { src = "fetched:", build = "fetched-build:" }

--- A path below a fetched project's directory as `fetched:<name>/...` or `fetched-build:<name>/...`, else nil.
local function fetched_spelling(relative_to_build)
  local name, place, rest = fetched_place_of(relative_to_build)
  if name == nil then return nil end
  return FETCHED_PREFIXES[place] .. name .. (rest ~= "" and ("/" .. rest) or "")
end

--- @implNote the build directory is checked first, because each side's lies inside its project and
--- has its own name there; a fetched project's directories are spelled by its name, so its targets
--- compare between two builds whatever their directories are called.
local function path_line(kind, path, roots)
  local full = absolute(path, roots.base)
  local in_build = below(full, roots.build)
  local fetched = in_build ~= nil and fetched_spelling(in_build) or nil
  if fetched ~= nil then return "  " .. kind .. " " .. fetched end
  if in_build ~= nil then return "  " .. kind .. "-build " .. in_build end
  local relative = below(full, roots.project)
  if relative == nil then return "  " .. kind .. "-outside " .. full end
  return "  " .. kind .. " " .. relative
end

local LANGUAGE_PRESETS = { C = "C_VISIBILITY_PRESET", CXX = "CXX_VISIBILITY_PRESET" }

--- A target's carried properties without the visibility preset of a language it compiles nothing in.
--- @implNote such a preset changes no flag, so a variable that set it for every target does not block one.
local function compiled_properties(properties, target)
  local compiled = {}
  for _, group in ipairs(target.compileGroups or {}) do compiled[group.language or ""] = true end
  local kept = {}
  for name, property in pairs(properties) do kept[name] = property end
  for language, name in pairs(LANGUAGE_PRESETS) do
    if not compiled[language] then kept[name] = nil end
  end
  return kept
end

--- Whether a directory is an ancestor of another, or the directory itself.
--- @implNote along the directories `add_subdirectory` added, not their paths: a sibling `a` of `a/b` is no
--- ancestor of it, and `add_subdirectory(../shared bin)` adds a child.
--- @param parents by each directory `add_subdirectory` added, the directory that added it
local function inherits_from(parents, directory, ancestor)
  while directory ~= nil do
    if directory == ancestor then return true end
    directory = parents[directory]
  end
  return false
end

--- The name a file API id gives a target, without its directory hash.
local function name_of_id(id)
  return (string.gsub(id, "::@[%x]+$", ""))
end

local function fetched_name_of(target, reply)
  local source = target.paths ~= nil and target.paths.source or nil
  if source == nil then return nil end
  local in_build = below(absolute(source, reply.source_root), normalised(reply.build_root))
  if in_build == nil then return nil end
  local name, place = fetched_place_of(in_build)
  if place ~= "src" then return nil end
  return name
end

--- @implNote a fetched project's interface library is linked by name rather than flattened, because the
--- generated build links the fetched project's targets as they are.
local function is_project_interface(reply, name)
  local abstract = reply.abstract[name]
  return abstract ~= nil and not abstract.imported and fetched_name_of(abstract, reply) == nil
end

local function is_object_library(reply, name)
  local target = reply.targets[name]
  return target ~= nil and target.type == "OBJECT_LIBRARY"
end

--- The project `OBJECT` library a compiled source is an object file of, else nil.
--- @implNote a Visual Studio build spells the configuration directory `$(Configuration)` in a
--- source path and resolves it in the library's artifacts.
local function object_library_of(source, reply)
  if not source.isGenerated then return nil end
  local path = string.gsub(source.path, "%$%(Configuration%)", reply.configuration or "")
  local full = absolute(path, reply.source_root)
  for name, target in pairs(reply.targets) do
    if target.type == "OBJECT_LIBRARY" then
      for _, artifact in ipairs(target.artifacts or {}) do
        if absolute(artifact.path, reply.build_root) == full then return name end
      end
    end
  end
  return nil
end

--- A source CMake wrote for a target's unity build as `{ batch, language, path }`, its path relative to the
--- build, else nil.
local function unity_source_of(source, target, reply)
  local in_build = below(absolute(source.path, reply.source_root), normalised(reply.build_root))
  if in_build == nil then return nil end
  local owner, batch, language = string.match(in_build, "^.-CMakeFiles/([^/]+)%.dir/Unity/unity_(.-)_(%w+)%.[^/.]+$")
  if owner ~= target.name then return nil end
  return { batch = batch, language = language, path = in_build }
end

--- An included path as a unity source spells it: an absolute one by its root, a relative one as written.
--- @implNote a relative include is kept as written, so a property that makes CMake write one, such as
--- `UNITY_BUILD_RELOCATABLE`, changes the line rather than resolving to the same file.
local function included_spelling(included, roots)
  if not is_absolute(included) then return "includes-as-written " .. string.gsub(included, "\\", "/") end
  return string.sub(path_line("includes", included, roots), 3)
end

--- @implNote a unity source lies in each build's own target directory, so it is named by its target and
--- batch, and each file it includes is compared in order: which sources share a batch decides what one
--- translation unit sees.
local function unity_lines(unity, target, roots)
  local prefix = string.format("  unity-source %s %s %s", target.name, unity.batch, unity.language)
  local text = roots.read_built ~= nil and roots.read_built(unity.path) or nil
  if text == nil then return { prefix .. " absent" } end
  local lines = {}
  for included in string.gmatch(text, '#include "([^"\n]*)"') do
    lines[#lines + 1] = string.format("%s %d %s", prefix, #lines + 1, included_spelling(included, roots))
  end
  return lines
end

--- @implNote an object library's objects are named by the library, because their paths lie in
--- each build's own directory.
local function source_lines(reply, target, roots)
  local lines = {}
  for _, source in ipairs(target.sources or {}) do
    local library = object_library_of(source, reply)
    local unity = unity_source_of(source, target, reply)
    if unity ~= nil then
      for _, line in ipairs(unity_lines(unity, target, roots)) do lines[#lines + 1] = line end
    elseif library ~= nil then
      lines[#lines + 1] = "  objects-of " .. library
    else
      local kind = source.isGenerated and "source-generated" or "source"
      lines[#lines + 1] = path_line(kind, source.path, roots)
    end
  end
  table.sort(lines)
  return lines
end

--- @implNote flags are listed one per line rather than per fragment, because CMake groups the
--- same flags into fragments differently: `COMPILE_FLAGS` gives one fragment, the `SHELL:` option
--- the migration carries it as gives one per flag, and the compiler sees the same command line.
local function group_lines(group, roots)
  local standard = group.languageStandard ~= nil and group.languageStandard.standard or "-"
  local lines = { string.format("  group %s standard %s", group.language or "-", standard) }
  for _, include in ipairs(group.includes or {}) do
    lines[#lines + 1] = path_line(include.isSystem and "include-system" or "include", include.path, roots)
  end
  local seen = {}
  for _, define in ipairs(group.defines or {}) do
    if not seen[define.define] then
      seen[define.define] = true
      lines[#lines + 1] = "  define " .. define.define
    end
  end
  for _, fragment in ipairs(group.compileCommandFragments or {}) do
    for flag in string.gmatch(fragment.fragment, "%S+") do lines[#lines + 1] = "  fragment " .. flag end
  end
  return lines
end

local function link_key(link)
  return link.id ~= nil and ("id " .. link.id) or ("fragment " .. tostring(link.fragment))
end

local function flatten_into(reply, links, out, seen)
  for _, link in ipairs(links or {}) do
    local name = link.id ~= nil and name_of_id(link.id) or nil
    if not seen[link_key(link)] then
      seen[link_key(link)] = true
      if name ~= nil and is_project_interface(reply, name) then
        flatten_into(reply, reply.abstract[name].interfaceLinkLibraries, out, seen)
      else
        out[#out + 1] = link
      end
    end
  end
  return out
end

--- A target's link items, each project interface library replaced by the items it passes on, each once.
--- @implNote the translation flattens a project interface library into what links it, so both sides of the
--- proof spell a link through one the way the generated build, which links the items directly, reports it.
local function flattened_links(reply, target)
  return flatten_into(reply, target.linkLibraries, {}, {})
end

--- @implNote a link to an object library adds its objects, which the source lines already name,
--- and its usage requirements, which the group lines already compare; `$<TARGET_OBJECTS>` adds
--- the same objects with no link, so leaving the link out lets the two spellings compare equal.
local function link_lines(reply, target)
  local lines = {}
  for _, link in ipairs(flattened_links(reply, target)) do
    if link.id ~= nil then
      local name = name_of_id(link.id)
      if not is_project_interface(reply, name) and not is_object_library(reply, name) then
        lines[#lines + 1] = "  link " .. name
      end
    elseif link.fragment ~= nil then
      lines[#lines + 1] = "  link-fragment " .. link.fragment
    end
  end
  return lines
end

--- @implNote every flag of the link and archive lines, one per line as compile flags are,, CMake's defaults included: the
--- translation carries no link options, so a project that sets one differs here and the proof fails
--- rather than passing on a different binary.
local function flag_lines(target)
  local lines = {}
  for _, step in ipairs({ { "link-flag", target.link }, { "archive-flag", target.archive } }) do
    local fragments = step[2] ~= nil and step[2].commandFragments or {}
    for _, fragment in ipairs(fragments) do
      if fragment.role == "flags" then
        for flag in string.gmatch(fragment.fragment, "%S+") do lines[#lines + 1] = "  " .. step[1] .. " " .. flag end
      end
    end
  end
  return lines
end

--- A dashboard target `include(CTest)` adds (`Nightly`, `ExperimentalSubmit` and the rest), which
--- CMake's own `CTestTargets.cmake` declares.
local function is_dashboard_target(target)
  if target.type ~= "UTILITY" or target.backtraceGraph == nil or target.backtrace == nil then return false end
  local graph = target.backtraceGraph
  local node = graph.nodes[target.backtrace + 1]
  local file = node ~= nil and graph.files[node.file + 1] or ""
  return string.match(string.gsub(file, "\\", "/"), "/Modules/CTestTargets%.cmake$") ~= nil
end

local function is_listed(target)
  return not target.isGeneratorProvided and target.name ~= "ALL_BUILD" and target.name ~= "ZERO_CHECK"
end

local function dependency_names(reply, target)
  local names = {}
  for _, dependency in ipairs(target.dependencies or {}) do
    local name = name_of_id(dependency.id)
    if reply.targets[name] ~= nil and is_listed(reply.targets[name]) then names[#names + 1] = name end
  end
  table.sort(names)
  return names
end

local function dependency_lines(reply, target)
  local lines = {}
  for index, name in ipairs(dependency_names(reply, target)) do lines[index] = "  dependency " .. name end
  return lines
end

local function append(lines, more)
  for _, line in ipairs(more) do lines[#lines + 1] = line end
end

--- @implNote a `UTILITY` target is named and nothing more: its sources are the rule files each build
--- names by its own directory, and what a run target runs is compared by its own line.
local function target_block(reply, target, project_root, read_built)
  local roots = { base = reply.source_root, project = project_root, build = normalised(reply.build_root),
                  read_built = read_built }
  local lines = { string.format("target %s %s", target.name, target.type),
                  "  output " .. (target.nameOnDisk or "-") }
  if target.type == "UTILITY" then
    append(lines, dependency_lines(reply, target))
    return table.concat(lines, "\n")
  end
  append(lines, source_lines(reply, target, roots))
  for _, group in ipairs(target.compileGroups or {}) do append(lines, group_lines(group, roots)) end
  append(lines, link_lines(reply, target))
  append(lines, flag_lines(target))
  append(lines, dependency_lines(reply, target))
  return table.concat(lines, "\n")
end

--- The canonical description of a configured build that both sides of a migration's proof write.
--- @param reply what `file_api.read_reply` returned
--- @param project_root the project's absolute path, in any spelling CMake might use
--- @param test_lines one line per test, already sorted, from `migrate_tests.plan_line`
--- @param written_lines one line per written file, from `trace.plan_line`
--- @param run_lines one line per run target, already sorted, from `migrate_run_targets.plan_lines`
--- @param read_built a reader of a file relative to the build, nil for one that is absent
local function text(reply, project_root, test_lines, written_lines, run_lines, read_built)
  local root = normalised(project_root)
  local names = {}
  for name, target in pairs(reply.targets) do
    if is_listed(target) then names[#names + 1] = name end
  end
  table.sort(names)
  local blocks = {}
  for _, name in ipairs(names) do blocks[#blocks + 1] = target_block(reply, reply.targets[name], root, read_built) end
  if test_lines ~= nil and #test_lines > 0 then blocks[#blocks + 1] = table.concat(test_lines, "\n") end
  if written_lines ~= nil and #written_lines > 0 then
    local sorted = {}
    for index, line in ipairs(written_lines) do sorted[index] = line end
    table.sort(sorted)
    blocks[#blocks + 1] = table.concat(sorted, "\n")
  end
  if run_lines ~= nil and #run_lines > 0 then blocks[#blocks + 1] = table.concat(run_lines, "\n") end
  return table.concat(blocks, "\n\n") .. "\n"
end

--- A file's text, or nil when no file is at the path.
--- @implNote `daukle.read` raises on a missing file and a plugin has no `pcall`, so the parent is listed first.
local function read_if_present(path)
  local parent, name = string.match(path, "^(.*)/([^/]+)$")
  for _, entry in ipairs(daukle.list(parent or ".") or {}) do
    if entry.name == (name or path) and entry.kind ~= "directory" then return daukle.read(path) end
  end
  return nil
end

--- A path the reply gives, relative to the build directory, or nil when it lies outside it.
local function build_relative(path, base, build_root)
  return below(absolute(path, base), normalised(build_root))
end

--- A path the reply gives, relative to the project, or nil when it lies outside it.
local function project_relative(path, base, project_root)
  return below(absolute(path, base), normalised(project_root))
end

return { FILE = FILE, text = text, is_absolute = is_absolute, normalised = normalised,
         project_relative = project_relative, absolute = absolute,
         build_relative = build_relative, read_if_present = read_if_present, fetched_place_of = fetched_place_of, fetched_name_of = fetched_name_of,
         name_of_id = name_of_id, is_project_interface = is_project_interface, is_listed = is_listed,
         dependency_names = dependency_names, flattened_links = flattened_links,
         is_dashboard_target = is_dashboard_target, object_library_of = object_library_of,
         unity_source_of = unity_source_of, inherits_from = inherits_from,
         compiled_properties = compiled_properties }
