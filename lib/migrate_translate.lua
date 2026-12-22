local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")
local trace = daukle.require("lib/trace")
local migrate_fetched = daukle.require("lib/migrate_fetched")
local migrate_dependencies = daukle.require("lib/migrate_dependencies")

local KINDS = {
  EXECUTABLE = { kind = "executable" },
  STATIC_LIBRARY = { kind = "library", libraryType = "static" },
  SHARED_LIBRARY = { kind = "library", libraryType = "shared" },
  MODULE_LIBRARY = { kind = "library", libraryType = "module" },
  OBJECT_LIBRARY = { kind = "library", libraryType = "object" },
}

local UNVERSIONED = "0.1.0"
local OUTPUT_EXTENSIONS = { "%.exe$", "%.lib$", "%.a$", "%.so$", "%.dll$", "%.dylib$" }

local function trimmed(text)
  return (string.gsub(string.gsub(text or "", "^%s+", ""), "%s+$", ""))
end

local function project_name_of(cache)
  local name = cache.CMAKE_PROJECT_NAME or "project"
  return (string.gsub(name, "[^%w_%-]", "-"))
end

--- The manifest's version: core takes only major.minor.patch, so a shorter one is padded with
--- zeros, and a longer one is dropped and named in `dropped`.
local function version_of(cache, dropped)
  local version = cache.CMAKE_PROJECT_VERSION
  if version == nil or version == "" then return UNVERSIONED end
  local components = {}
  for component in string.gmatch(version, "[^%.]+") do components[#components + 1] = component end
  if #components > 3 then
    dropped[#dropped + 1] = 'project(VERSION ' .. version .. '), which has more than three components'
    return UNVERSIONED
  end
  while #components < 3 do components[#components + 1] = "0" end
  return table.concat(components, ".")
end

--- The root `CMakeLists.txt`'s own floor, as `cmake_minimum_required` names it.
local function minimum_required_of(text)
  local lowered = string.lower(text)
  local floor = string.match(lowered, "cmake_minimum_required%s*%(%s*version%s+([%d%.]+)")
  return floor
end

local MANIFEST_LANGUAGES = { C = "c", CXX = "c++" }

local function language_of(reply)
  local used = {}
  for _, target in pairs(reply.targets) do
    for _, group in ipairs(plan.fetched_name_of(target, reply) == nil and target.compileGroups or {}) do
      if group.language ~= nil then used[group.language] = true end
    end
  end
  if used.C and used.CXX then return { "c", "c++" } end
  if used.CXX then return "c++" end
  return "c"
end

--- @implNote CMake puts the platform's `lib` in front of whatever `outputName` says, so a name carried with it, as
--- one a `DEBUG_POSTFIX` or an `OUTPUT_NAME` changed is, would come out as `liblib...`. A library's file on a
--- platform whose libraries end in `.a`, `.so` or `.dylib` starts with that `lib` unless the target sets its own
--- `PREFIX`, which `migrate_blockers` refuses; a MinGW `libfoo.dll` of a target `foo` takes it too, so a name of
--- `lib` and the target's own is stripped whatever the file ends in.
local function has_the_platform_prefix(target, base, properties)
  if KINDS[target.type].kind ~= "library" or properties.PREFIX ~= nil then return false end
  if string.sub(base, 1, #target.name + 3) == "lib" .. target.name then return true end
  local name = target.nameOnDisk
  if string.match(name, "^lib") == nil then return false end
  return string.match(name, "%.a$") ~= nil or string.match(name, "%.so$") ~= nil or string.match(name, "%.dylib$") ~= nil
end

local function output_name_of(target, properties)
  local base = target.nameOnDisk
  if base == nil then return nil end
  for _, extension in ipairs(OUTPUT_EXTENSIONS) do base = string.gsub(base, extension, "") end
  if has_the_platform_prefix(target, base, properties) then base = string.sub(base, 4) end
  if base == target.name then return nil end
  return base
end

--- @implNote the first fragment is CMake's own default flags when it begins with the cache's
--- `CMAKE_<LANG>_FLAGS` and `CMAKE_<LANG>_FLAGS_<CONFIG>`: the new build gets those again from the
--- same cache, so carrying them would compile with them twice.
local function default_flags_of(cache, language, configuration)
  local prefix = trimmed(trimmed(cache["CMAKE_" .. language .. "_FLAGS"]) .. " "
                         .. trimmed(cache["CMAKE_" .. language .. "_FLAGS_" .. string.upper(configuration)]))
  if prefix == "" then return nil end
  return prefix
end

--- @implNote a fragment is command-line text, and one from `COMPILE_FLAGS` holds several flags;
--- written as one option it would reach the compiler as one argument, so it is carried as
--- `SHELL:`, which CMake splits the way the fragment was written.
local function as_one_option(fragment)
  if string.find(fragment, "%s") == nil then return fragment end
  return "SHELL:" .. fragment
end

--- The backtraces of the calls that link an imported target and nothing of the project's own.
--- @implNote a fragment with one of these came with the imported target's usage requirements, which the
--- new build links again; a project interface library's are flattened into the target, so a call
--- linking both is not among them.
local function imported_link_calls_of(target, reply)
  local imported, project = {}, {}
  for _, link in ipairs(target.linkLibraries or {}) do
    if link.id ~= nil and link.backtrace ~= nil then
      local abstract = reply.abstract[plan.name_of_id(link.id)]
      if abstract ~= nil and abstract.imported then imported[link.backtrace] = true
      else project[link.backtrace] = true end
    end
  end
  for backtrace in pairs(project) do imported[backtrace] = nil end
  return imported
end

local function compile_options_of(group, target, reply, configuration)
  local options = {}
  local defaults = default_flags_of(reply.cache, group.language or "C", configuration)
  local imported_calls = imported_link_calls_of(target, reply)
  for index, fragment in ipairs(group.compileCommandFragments or {}) do
    local is_default = index == 1 and defaults ~= nil
                       and string.sub(fragment.fragment, 1, #defaults) == defaults
    local is_imported = fragment.backtrace ~= nil and imported_calls[fragment.backtrace]
    if not is_default and not is_imported then options[#options + 1] = as_one_option(fragment.fragment) end
  end
  return options
end

--- False when CMake's own first fragment asks for the standard without GNU extensions, as `-std=c11`
--- and `-std=c++11` do against `-std=gnu11`; nil leaves CMake's default.
local function extensions_of(group)
  if group.languageStandard == nil then return nil end
  local first = (group.compileCommandFragments or {})[1]
  if first == nil then return nil end
  for flag in string.gmatch(first.fragment, "%S+") do
    if string.match(flag, "^%-std=c") then return false end
  end
  return nil
end

--- A build directory every file of which the translation carries, as `{ build }`, its files
--- recorded in `carried`; nil for any other path.
local function carried_build_directory(path, reply, writes, carried)
  local directory = plan.build_relative(path, reply.source_root, reply.build_root)
  if directory == nil then return nil end
  local state = trace.directory_state(writes, directory)
  if state.carried == nil then return nil end
  for _, file in ipairs(state.carried) do carried[file] = true end
  return { build = directory }
end

--- A directory of a fetch the migration carries, as `{ build }` below FetchContent's default `_deps`, else nil.
--- @implNote named although the link brings it again, because the plan compares include order: protobuf's
--- `libprotoc` includes abseil's source before a project directory a later link passes on.
local function carried_fetch_directory(path, reply, writes)
  local directory = plan.build_relative(path, reply.source_root, reply.build_root)
  local name = directory ~= nil and plan.fetched_place_of(directory) or nil
  if name == nil or not (writes.carried_fetches or {})[name] then return nil end
  return { build = directory }
end

--- The group's include directories, plain or `SYSTEM` as `system` asks.
local function include_paths(group, reply, root, system, writes, carried)
  local paths = {}
  for _, include in ipairs(group.includes or {}) do
    if (include.isSystem == true) == system then
      local relative = carried_fetch_directory(include.path, reply, writes)
                       or carried_build_directory(include.path, reply, writes, carried)
                       or plan.project_relative(include.path, reply.source_root, root)
      if relative ~= nil then paths[#paths + 1] = relative end
    end
  end
  return paths
end

local function is_own_source(source, target, reply)
  return not source.isGenerated and plan.unity_source_of(source, target, reply) == nil
end

--- @implNote a target of several compile groups keeps them in the order of its sources, so its
--- sources are ordered by group first: the generated build then lists the groups as the original does.
--- @implNote a unity build's sources keep the order the target lists them in, which decides its batches.
local function sources_of(target, reply, root, unity_build)
  local entries = {}
  for _, source in ipairs(target.sources or {}) do
    local path = is_own_source(source, target, reply) and plan.project_relative(source.path, reply.source_root, root)
                 or nil
    if path ~= nil then entries[#entries + 1] = { path = path, group = source.compileGroupIndex or -1 } end
  end
  local by_group = #(target.compileGroups or {}) > 1
  if not unity_build then
    table.sort(entries, function(left, right)
      if by_group and left.group ~= right.group then return left.group < right.group end
      return left.path < right.path
    end)
  end
  local sources = {}
  for index, entry in ipairs(entries) do sources[index] = entry.path end
  return sources
end

--- A `NAME="value"` define as `{ name, path }` when the value is a project file, `{ name, string }`
--- when it needs no escaping, and as written otherwise, which then blocks.
local function define_of(text, reply, root)
  local name, value = string.match(text, '^([%a_][%w_]*)="(.*)"$')
  if name == nil or string.find(value, '"', 1, true) ~= nil then return text end
  local relative = plan.is_absolute(value) and plan.project_relative(value, reply.source_root, root) or nil
  if relative ~= nil and string.find(relative, "[,>]") == nil and not values.escapes_cmake(relative) then
    return { name = name, path = relative }
  end
  if values.escapes_cmake(value) then return text end
  return { name = name, string = value }
end

local function defines_of(group, reply, root)
  local defines, seen = {}, {}
  for _, define in ipairs(group.defines or {}) do
    if not seen[define.define] then
      seen[define.define] = true
      defines[#defines + 1] = define_of(define.define, reply, root)
    end
  end
  return defines
end

local function nonempty(list)
  if list == nil or #list == 0 then return nil end
  return list
end

local function contains(list, wanted)
  for _, item in ipairs(list) do
    if item == wanted then return true end
  end
  return false
end

--- The project object libraries whose objects the target compiles, as `$<TARGET_OBJECTS>` gives
--- them: a link carries the same objects.
local function object_libraries_compiled_by(target, reply)
  local libraries = {}
  for _, source in ipairs(target.sources or {}) do
    local library = plan.object_library_of(source, reply)
    if library ~= nil and not contains(libraries, library) then libraries[#libraries + 1] = library end
  end
  return libraries
end

--- A target's links split by where each name comes from, imported names recorded per namespace and a fetched
--- project's targets per fetch, by their real names, which the file API gives for an alias such as `absl::base`.
local function links_of(target, reply, imported, fetched_links)
  local links, system = {}, {}
  for _, link in ipairs(plan.flattened_links(reply, target)) do
    if link.id ~= nil then
      local name = plan.name_of_id(link.id)
      local abstract = reply.abstract[name]
      local linked = reply.targets[name] or abstract
      local fetch = linked ~= nil and plan.fetched_name_of(linked, reply) or nil
      links[#links + 1] = name
      if abstract ~= nil and abstract.imported then imported[name] = true end
      if fetch ~= nil then
        fetched_links[fetch] = fetched_links[fetch] or {}
        fetched_links[fetch][name] = true
      end
    elseif link.fragment ~= nil then
      system[#system + 1] = link.fragment
    end
  end
  for _, library in ipairs(object_libraries_compiled_by(target, reply)) do
    if not contains(links, library) then links[#links + 1] = library end
  end
  return links, system
end

local function standard_of(group)
  return group.languageStandard ~= nil and group.languageStandard.standard or nil
end

local function per_language(groups, read)
  local out, found = {}, false
  for _, group in ipairs(groups) do
    local language, value = MANIFEST_LANGUAGES[group.language], read(group)
    if language ~= nil and value ~= nil then
      out[language], found = value, true
    end
  end
  if found then return out end
  return nil
end

--- The one preset a target's `<LANG>_VISIBILITY_PRESET` properties give, else nil; `migrate_blockers` names two
--- that differ and a value daukle/cmake does not write.
local function visibility_of(properties)
  local preset = nil
  for _, name in ipairs({ "C_VISIBILITY_PRESET", "CXX_VISIBILITY_PRESET" }) do
    local property = properties[name]
    if property ~= nil then
      if not values.VISIBILITY_PRESETS[property.value] or (preset ~= nil and preset ~= property.value) then
        return nil
      end
      preset = property.value
    end
  end
  return preset
end

local function is_set(property)
  return property ~= nil and not values.is_cmake_false(property.value)
end

--- A whole number of sources a unity build's batch holds, else nil; `migrate_blockers` names any other value.
local function unity_batch_size_of(properties)
  local size = tonumber(properties.UNITY_BUILD_BATCH_SIZE ~= nil and properties.UNITY_BUILD_BATCH_SIZE.value or "")
  if size == nil or size ~= math.floor(size) or size < 0 then return nil end
  return size
end

--- @implNote a source a unity build compiles on its own is one the file API gives a compile group, which a source
--- the unity build includes has not.
local function unity_skipped_of(target, reply, root)
  local skipped = {}
  for _, source in ipairs(target.sources or {}) do
    if source.compileGroupIndex ~= nil and is_own_source(source, target, reply) then
      skipped[#skipped + 1] = plan.project_relative(source.path, reply.source_root, root)
    end
  end
  table.sort(skipped)
  return skipped
end

local function inlines_hidden_of(properties)
  local property = properties.VISIBILITY_INLINES_HIDDEN
  if property == nil then return nil end
  if values.is_cmake_false(property.value) then return nil end
  return true
end

local function position_independent_of(properties)
  local property = properties.POSITION_INDEPENDENT_CODE
  if property == nil then return nil end
  return not values.is_cmake_false(property.value)
end

local function carried_dependencies_of(target, reply)
  local names = {}
  for _, name in ipairs(migrate_dependencies.added(target, reply)) do
    if migrate_dependencies.is_carried(name, reply) then names[#names + 1] = name end
  end
  return names
end

--- @param of_both_languages whether the project compiles C and C++, where a standard and an
--- extensions switch are written per language
--- @param writes what the read's configure wrote, from `migrate_read.read`
--- @param carried the written files the entry's includes need, filled in
--- @param fetched_links the targets of each fetched project the entry links, filled in
local function target_entry(target, reply, root, configuration, imported, of_both_languages, writes, carried,
                            fetched_links)
  local shape = KINDS[target.type]
  local groups = target.compileGroups or {}
  local group = groups[1] or {}
  local links, system = links_of(target, reply, imported, fetched_links)
  local properties = plan.compiled_properties((writes.target_properties or {})[target.name] or {}, target)
  local function options_of(each) return nonempty(compile_options_of(each, target, reply, configuration)) end
  local unity_build = is_set(properties.UNITY_BUILD)
  local entry = {
    name = target.name,
    kind = shape.kind,
    libraryType = shape.libraryType,
    sources = sources_of(target, reply, root, unity_build),
    includes = nonempty(include_paths(group, reply, root, false, writes, carried)),
    systemIncludes = nonempty(include_paths(group, reply, root, true, writes, carried)),
    defines = nonempty(defines_of(group, reply, root)),
    standard = standard_of(group),
    extensions = extensions_of(group),
    outputName = output_name_of(target, properties),
    visibility = visibility_of(properties),
    inlinesHidden = inlines_hidden_of(properties),
    positionIndependent = position_independent_of(properties),
    unityBuild = unity_build or nil,
    unityBatchSize = unity_build and unity_batch_size_of(properties) or nil,
    unitySkipped = unity_build and nonempty(unity_skipped_of(target, reply, root)) or nil,
    links = nonempty(links),
    systemLinks = nonempty(system),
    dependsOn = nonempty(carried_dependencies_of(target, reply)),
  }
  if #groups > 1 then
    entry.languageCompileOptions = per_language(groups, options_of)
  else
    entry.compileOptions = options_of(group)
  end
  if of_both_languages then
    local listed = #groups > 1 and groups or { group }
    entry.standard, entry.extensions = per_language(listed, standard_of), per_language(listed, extensions_of)
  end
  return entry
end

local function find_packages_of(imported)
  local by_package, names = {}, {}
  for name in pairs(imported) do
    local package = string.match(name, "^(.-)::")
    if package ~= nil and by_package[package] == nil then
      by_package[package] = {}
      names[#names + 1] = package
    end
    if package ~= nil then table.insert(by_package[package], name) end
  end
  table.sort(names)
  local packages = {}
  for _, package in ipairs(names) do
    table.sort(by_package[package])
    packages[#packages + 1] = { name = package, targets = by_package[package] }
  end
  return packages
end

--- A written file's text as the manifest spells it: a string when it holds no root.
local function manifest_text_of(parts)
  if #parts == 0 then return "" end
  if #parts == 1 and type(parts[1]) == "string" then return parts[1] end
  return parts
end

local function written_files_of(carried, writes)
  local paths = {}
  for path in pairs(carried) do paths[#paths + 1] = path end
  table.sort(paths)
  local files = {}
  for index, path in ipairs(paths) do
    files[index] = { path = path, text = manifest_text_of(writes.written[path].parts) }
  end
  return files
end

--- Records the written files of each build directory a fetched entry's `directory` includes, when every one of
--- them is carried; `migrate_blockers` names a directory that is not.
local function carry_directory_includes(entries, writes, carried)
  for _, entry in ipairs(entries) do
    for _, include in ipairs(entry.directory ~= nil and entry.directory.includes or {}) do
      if type(include) == "table" then
        for _, file in ipairs(trace.directory_state(writes, include.build).carried or {}) do carried[file] = true end
      end
    end
  end
end

--- The `[toolchains.cmake]` block, project and version a configured build translates into.
--- @param root_text the root `CMakeLists.txt`'s text, for its own floor
--- @param writes what the read's configure wrote, from `migrate_read.read`
--- @param fetched what `migrate_fetched.of` carried and refused
--- @return { config, project, version, dropped }
local function translate(reply, root, configuration, root_text, cmake_version, writes, fetched)
  local names = {}
  for name, target in pairs(reply.targets) do
    if plan.is_listed(target) and KINDS[target.type] ~= nil and plan.fetched_name_of(target, reply) == nil then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  local imported, targets, carried, fetched_links = {}, {}, {}, {}
  local language = language_of(reply)
  for _, name in ipairs(names) do
    targets[#targets + 1] = target_entry(reply.targets[name], reply, root, configuration, imported,
                                         type(language) == "table", writes, carried, fetched_links)
  end
  local fetched_entries = migrate_fetched.manifest_entries(fetched, fetched_links)
  carry_directory_includes(fetched_entries, writes, carried)
  local config = { version = cmake_version, language = language,
                   minimumRequired = minimum_required_of(root_text), targets = targets }
  local written = written_files_of(carried, writes)
  if #written > 0 then config.writtenFiles = written end
  for _, target in pairs(reply.targets) do
    if plan.is_dashboard_target(target) then config.dashboard = true end
  end
  local packages = find_packages_of(imported)
  if #packages > 0 then config.findPackages = packages end
  if #fetched_entries > 0 then config.fetched = fetched_entries end
  local dropped = {}
  return { config = config, project = project_name_of(reply.cache), version = version_of(reply.cache, dropped),
           dropped = dropped }
end

return { translate = translate, UNVERSIONED = UNVERSIONED }
