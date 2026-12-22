local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")
local trace = daukle.require("lib/trace")
local migrate_dependencies = daukle.require("lib/migrate_dependencies")

local SURFACE = "CMAKE-SURFACE.md: "
local TARGETS_ROW = SURFACE .. "2. Targets"
local REQUIREMENTS_ROW = SURFACE .. "3. Usage requirements and target properties"
local DEPENDENCIES_ROW = SURFACE .. "6. Dependencies"
local LOGIC_ROW = SURFACE .. "7. Build logic"

local COMPILED = {
  EXECUTABLE = true, STATIC_LIBRARY = true, SHARED_LIBRARY = true, MODULE_LIBRARY = true, OBJECT_LIBRARY = true,
}

local function blocker(construct, where, why, surface)
  return { construct = construct, where = where, why = why, surface = surface }
end

local function configured_why(what, configured)
  return string.format('%s, and "%s" is written by configure_file from "%s", whose values the migration'
                       .. ' does not carry yet', what, configured.path, configured.template)
end

--- @implNote the read's build directory lies below the project, under `build/`, so a file a
--- configure wrote there is project-relative and would otherwise be carried as a source.
local function is_build_output(relative)
  return relative == "build" or string.sub(relative, 1, 6) == "build/"
end

--- The project-relative file that declared a target: the first node of its backtrace.
local function where_of(target, reply, root)
  local graph = target.backtraceGraph
  if graph == nil or target.backtrace == nil then return "CMakeLists.txt" end
  local node = graph.nodes[target.backtrace + 1]
  local file = node ~= nil and graph.files[node.file + 1] or nil
  if file == nil then return "CMakeLists.txt" end
  return plan.project_relative(file, reply.source_root, root) or file
end

local function is_fetched(target, reply)
  local source = target.paths ~= nil and target.paths.source or nil
  local in_build = source ~= nil and plan.build_relative(source, reply.source_root, reply.build_root) or nil
  return in_build ~= nil and string.sub(in_build, 1, 6) == "_deps/"
end

--- What blocks a target FetchContent produced, or nil when the migration carries the fetch that made it.
local function fetched_target_blocker(target, where, reply, fetched)
  local name = plan.fetched_name_of(target, reply)
  if name ~= nil and fetched.carried[name] ~= nil then return nil end
  local refused = name ~= nil and fetched.refused[name] or nil
  if refused == nil then
    return blocker(target.name, where, "was produced by a FetchContent the project's own files do not make"
                   .. " available", DEPENDENCIES_ROW)
  end
  return blocker(target.name, refused.where, string.format("was produced by FetchContent, and the fetch of %s %s",
                 name, refused.why), DEPENDENCIES_ROW)
end

local function is_a_carried_fetch_directory(directory, writes)
  local name = plan.fetched_place_of(directory)
  return name ~= nil and (writes.carried_fetches or {})[name] == true
end

--- What blocks compiling one source, or nil.
local function source_blocker(target, source, where, reply, root, writes)
  local relative = plan.project_relative(source.path, reply.source_root, root)
  local in_build = plan.build_relative(source.path, reply.source_root, reply.build_root)
  local configured = in_build ~= nil and writes.configured[in_build] or nil
  if configured ~= nil then
    return blocker(target.name, configured.where,
                   configured_why(string.format('compiles "%s"', source.path),
                                  { path = in_build, template = configured.template }), LOGIC_ROW)
  elseif source.isGenerated then
    return blocker(target.name, where, string.format('compiles the generated source "%s"',
                   relative or source.path), LOGIC_ROW)
  elseif relative == nil then
    return blocker(target.name, where, string.format('compiles "%s", outside the project', source.path),
                   TARGETS_ROW)
  elseif is_build_output(relative) then
    return blocker(target.name, where, string.format('compiles "%s", which a configure wrote'
                   .. ' and nothing regenerates', relative), LOGIC_ROW)
  end
  return nil
end

local function properties_of(target, writes)
  return plan.compiled_properties((writes.target_properties or {})[target.name] or {}, target)
end

local function builds_a_unity_build(target, writes)
  local property = properties_of(target, writes).UNITY_BUILD
  return property ~= nil and not values.is_cmake_false(property.value)
end

--- @implNote a unity source CMake writes again from the `unityBuild` the translation carries.
local function source_blockers(target, where, reply, root, writes, out)
  local unity_build = builds_a_unity_build(target, writes)
  for _, source in ipairs(target.sources or {}) do
    local is_carried_unity_source = unity_build and plan.unity_source_of(source, target, reply) ~= nil
    if plan.object_library_of(source, reply) == nil and not is_carried_unity_source then
      out[#out + 1] = source_blocker(target, source, where, reply, root, writes)
    end
  end
end

--- What blocks an include directory in the read's build, or nil when the translation carries it.
--- @param named_where where every reason is reported, else nil to report the call that wrote the file
local function build_include_blocker(target, where, what, directory, writes, named_where)
  local state = trace.directory_state(writes, directory)
  if state.carried ~= nil then return nil end
  if state.configured ~= nil then
    return blocker(target.name, named_where or state.configured.where, configured_why(what, state.configured),
                   LOGIC_ROW)
  end
  if state.blocked ~= nil then
    return blocker(target.name, named_where or state.blocked.where, string.format('%s, and "%s" %s', what,
                   state.blocked.path, state.blocked.why), LOGIC_ROW)
  end
  if state.unknown ~= nil then
    return blocker(target.name, where, string.format('%s, a directory of the build holding "%s", which the'
                   .. ' migration does not carry', what, state.unknown), LOGIC_ROW)
  end
  return blocker(target.name, where, what .. ", a directory of the build holding files the migration"
                 .. " does not carry", LOGIC_ROW)
end

local function include_blockers(target, where, reply, root, writes, out)
  for _, group in ipairs(target.compileGroups or {}) do
    for _, include in ipairs(group.includes or {}) do
      local directory = plan.build_relative(include.path, reply.source_root, reply.build_root)
      local relative = plan.project_relative(include.path, reply.source_root, root)
      if directory ~= nil then
        if not is_a_carried_fetch_directory(directory, writes) then
          out[#out + 1] = build_include_blocker(target, where, string.format('includes "%s"', include.path),
                                                directory, writes)
        end
      elseif relative == nil or is_build_output(relative) then
        out[#out + 1] = blocker(target.name, where, string.format('includes "%s", outside the project',
                                relative or include.path), REQUIREMENTS_ROW)
      end
    end
  end
end

--- @implNote a per-language option lands inside a generator expression, which ">" ends.
local function escaped_values_blockers(entry, where, out)
  local lists = {}
  for _, key in ipairs({ "defines", "compileOptions", "includes" }) do
    lists[#lists + 1] = { values = entry[key], refuses = values.escapes_cmake }
  end
  for _, language in ipairs({ "c", "c++" }) do
    lists[#lists + 1] = { values = (entry.languageCompileOptions or {})[language], refuses = function(value)
      return values.escapes_cmake(value) or string.find(value, ">", 1, true) ~= nil end }
  end
  for _, list in ipairs(lists) do
    for _, value in ipairs(list.values or {}) do
      if type(value) == "string" and list.refuses(value) then
        out[#out + 1] = blocker(entry.name, where, string.format('carries "%s", which holds a character'
                                .. ' daukle/cmake refuses in a generated file', value), REQUIREMENTS_ROW)
      end
    end
  end
end

local function language_wide_flag_blockers(entry, where, out)
  for _, language in ipairs({ "c", "c++" }) do
    for _, option in ipairs((entry.languageCompileOptions or {})[language] or {}) do
      if values.carries_a_language_wide_flag(option) then
        out[#out + 1] = blocker(entry.name, where, string.format('compiles one language with "%s", a define,'
                                .. ' undefine or include that daukle/cmake cannot keep to one language',
                                option), REQUIREMENTS_ROW)
      end
    end
  end
end

local function file_name_of(path)
  return string.match(string.gsub(path, "\\", "/"), "([^/]+)$") or path
end

--- Whether the read's configure loaded the file `find_package(<package>)` reads, module or config.
local function package_was_found(reply, package)
  local wanted = { ["Find" .. package .. ".cmake"] = true, [package .. "Config.cmake"] = true,
                   [string.lower(package) .. "-config.cmake"] = true }
  for _, input in ipairs(reply.cmake_inputs or {}) do
    if wanted[file_name_of(input.path)] then return true end
  end
  return false
end

--- @implNote a link to an imported target becomes a `findPackages` entry named by its namespace,
--- so one with no namespace, or whose namespace no package file provided, has no translation.
local function imported_link_blockers(target, where, reply, out)
  for _, link in ipairs(target.linkLibraries or {}) do
    local name = link.id ~= nil and plan.name_of_id(link.id) or nil
    local abstract = name ~= nil and reply.abstract[name] or nil
    if abstract ~= nil and abstract.imported then
      local package = string.match(name, "^(.-)::")
      if package == nil then
        out[#out + 1] = blocker(target.name, where, string.format('links the imported target "%s", which no'
                                .. ' package provides by name', name), DEPENDENCIES_ROW)
      elseif not package_was_found(reply, package) then
        out[#out + 1] = blocker(target.name, where, string.format('links "%s", and CMake read no Find%s.cmake'
                                .. ' or %sConfig.cmake for it', name, package, package), DEPENDENCIES_ROW)
      end
    end
  end
end

--- The language a generated build compiles a file of this extension as, which is CMake's default for it.
local EXTENSION_LANGUAGES = { c = "C", cpp = "CXX", cc = "CXX", cxx = "CXX", ["c++"] = "CXX" }

local function settings_of(group)
  local words = {}
  for _, include in ipairs(group.includes or {}) do
    words[#words + 1] = (include.isSystem and "system " or "include ") .. include.path
  end
  for _, define in ipairs(group.defines or {}) do words[#words + 1] = "define " .. define.define end
  return table.concat(words, "\n")
end

local function compiles_each_source_as_its_extension(target)
  local groups = target.compileGroups
  for _, source in ipairs(target.sources or {}) do
    local group = source.compileGroupIndex ~= nil and groups[source.compileGroupIndex + 1] or nil
    local extension = string.match(source.path, "%.([^./\\]+)$")
    if group ~= nil and EXTENSION_LANGUAGES[extension or ""] ~= group.language then return false end
  end
  return true
end

--- @implNote a daukle/cmake target carries one set of includes and defines, and options and a
--- standard per language, so it can hold one group of C and one of C++ that share the rest.
local function is_one_group_per_language(target)
  local groups = target.compileGroups or {}
  if #groups ~= 2 or groups[1].language == groups[2].language then return false end
  for _, group in ipairs(groups) do
    if group.language ~= "C" and group.language ~= "CXX" then return false end
  end
  return settings_of(groups[1]) == settings_of(groups[2]) and compiles_each_source_as_its_extension(target)
end

--- @implNote a dependency no link implies came from `add_dependencies`, which the translation carries as
--- `dependsOn` when it names a target the translation carries too.
local function added_dependency_blockers(target, where, reply, out)
  for _, name in ipairs(migrate_dependencies.added(target, reply)) do
    if not migrate_dependencies.is_carried(name, reply) then
      out[#out + 1] = blocker(target.name, where, string.format("depends on %s through add_dependencies, and"
                              .. " daukle/cmake declares a dependency only on a target it builds", name), LOGIC_ROW)
    end
  end
end

local UTILITY_WHY = "is a UTILITY target, which daukle/cmake does not declare"

--- What blocks a `UTILITY` target the migration does not carry as a run target, or nil when it does.
local function utility_blocker(target, where, run_targets)
  for _, carried in ipairs(run_targets.carried) do
    if carried.name == target.name then return nil end
  end
  local refused = run_targets.refused[target.name]
  if refused == nil then return blocker(target.name, where, UTILITY_WHY, LOGIC_ROW) end
  return blocker(target.name, refused.where, UTILITY_WHY .. ", and it " .. refused.why, LOGIC_ROW)
end

--- What blocks a target's visibility properties: a preset daukle/cmake does not write, or two that differ.
local LANGUAGE_PRESETS = { C = "C_VISIBILITY_PRESET", CXX = "CXX_VISIBILITY_PRESET" }

--- @implNote a manifest's `visibility` sets the preset of every language the project has, so a target that leaves
--- out the preset of a language it compiles would gain flags for it.
local function unset_language_blockers(target, properties, set, out)
  for _, group in ipairs(target.compileGroups or {}) do
    local name = LANGUAGE_PRESETS[group.language or ""]
    if name ~= nil and properties[name] == nil then
      out[#out + 1] = blocker(target.name, set.where, string.format("compiles %s without a %s while it sets %s,"
                              .. " and a daukle/cmake target's visibility is every language's", group.language,
                              name, set.name), REQUIREMENTS_ROW)
      return
    end
  end
end

local function visibility_blockers(target, writes, out)
  local properties = properties_of(target, writes)
  local seen = nil
  for _, name in ipairs({ "C_VISIBILITY_PRESET", "CXX_VISIBILITY_PRESET" }) do
    local property = properties[name]
    if property ~= nil and not values.VISIBILITY_PRESETS[property.value] then
      out[#out + 1] = blocker(target.name, property.where, string.format('sets %s to "%s", which is not a preset'
                              .. ' daukle/cmake writes', name, property.value), REQUIREMENTS_ROW)
    elseif property ~= nil and seen ~= nil and seen.value ~= property.value then
      out[#out + 1] = blocker(target.name, property.where, string.format('sets %s to "%s" and %s to "%s", and a'
                              .. ' daukle/cmake target has one visibility', seen.name, seen.value, name,
                              property.value), REQUIREMENTS_ROW)
    elseif property ~= nil then
      seen = seen or { name = name, value = property.value, where = property.where }
    end
  end
  if seen ~= nil then unset_language_blockers(target, properties, seen, out) end
end

--- @implNote the translation names the file by `outputName` alone and lets CMake add the platform's own prefix
--- and suffix, which a target's `PREFIX` or `SUFFIX` replaces differently per platform.
local function affix_blockers(target, writes, out)
  local properties = properties_of(target, writes)
  for _, name in ipairs({ "PREFIX", "SUFFIX" }) do
    if properties[name] ~= nil then
      out[#out + 1] = blocker(target.name, properties[name].where, string.format("sets %s, which daukle/cmake does"
                              .. " not carry", name), TARGETS_ROW)
    end
  end
end

local VERSIONED = { SHARED_LIBRARY = true, EXECUTABLE = true }

--- @implNote both give the file a versioned name, which for a shared library is the name a program loads it by; a
--- static or module library ignores them.
local function version_blockers(target, writes, out)
  if not VERSIONED[target.type] then return end
  local properties = properties_of(target, writes)
  for _, name in ipairs({ "VERSION", "SOVERSION" }) do
    if properties[name] ~= nil then
      out[#out + 1] = blocker(target.name, properties[name].where, string.format('sets %s to "%s", and daukle/cmake'
                              .. " does not name a file by its version yet; remove it to migrate without one", name,
                              properties[name].value), TARGETS_ROW)
    end
  end
end

local function build_command_blocker(target, writes)
  local command = writes.build_commands[target.name]
  if command == nil then return nil end
  return blocker(target.name, command.where, string.format("runs a command at %s, which daukle/cmake does not carry"
                 .. " yet; have a test or a run target do its work", command.step), LOGIC_ROW)
end

local UNITY_PROPERTIES_NOT_CARRIED = { "UNITY_BUILD_CODE_BEFORE_INCLUDE", "UNITY_BUILD_CODE_AFTER_INCLUDE",
                                       "UNITY_BUILD_UNIQUE_ID", "UNITY_BUILD_RELOCATABLE",
                                       "UNITY_BUILD_FILENAME_PREFIX" }

--- What blocks the unity build a target's own `UNITY_BUILD` asks for: a mode other than batches, a batch size
--- that is not a whole number, or a property that changes the unity sources' text.
local function unity_blockers(target, writes, out)
  if not builds_a_unity_build(target, writes) then return end
  local properties = properties_of(target, writes)
  local mode = properties.UNITY_BUILD_MODE
  if mode ~= nil and string.upper(mode.value) ~= "BATCH" then
    out[#out + 1] = blocker(target.name, mode.where, string.format('sets UNITY_BUILD_MODE to "%s", and daukle/cmake'
                            .. ' builds a unity build only in batches', mode.value), TARGETS_ROW)
  end
  local size = properties.UNITY_BUILD_BATCH_SIZE
  local number = size ~= nil and tonumber(size.value) or nil
  if size ~= nil and (number == nil or number ~= math.floor(number) or number < 0) then
    out[#out + 1] = blocker(target.name, size.where, string.format('sets UNITY_BUILD_BATCH_SIZE to "%s", which is'
                            .. ' not a whole number of sources', size.value), TARGETS_ROW)
  end
  for _, name in ipairs(UNITY_PROPERTIES_NOT_CARRIED) do
    if properties[name] ~= nil then
      out[#out + 1] = blocker(target.name, properties[name].where, string.format("sets %s, which daukle/cmake does"
                              .. " not carry", name), TARGETS_ROW)
    end
  end
end

--- What each variable that initialises a carried property gives the targets declared after it.
local INITIALISED = { CMAKE_C_VISIBILITY_PRESET = "gives a visibility to",
                      CMAKE_CXX_VISIBILITY_PRESET = "gives a visibility to",
                      CMAKE_VISIBILITY_INLINES_HIDDEN = "gives a visibility to",
                      CMAKE_POSITION_INDEPENDENT_CODE = "makes position independent" }

local UNITY_VARIABLES = { CMAKE_UNITY_BUILD = true, CMAKE_UNITY_BUILD_BATCH_SIZE = true, CMAKE_UNITY_BUILD_MODE = true,
                          CMAKE_UNITY_BUILD_UNIQUE_ID = true, CMAKE_UNITY_BUILD_RELOCATABLE = true }

--- The project's own `FetchContent_MakeAvailable` and `FetchContent_Populate` calls.
local function fetch_calls_of(fetch)
  local calls = {}
  for _, kind in ipairs({ "made_available", "populated" }) do
    for _, call in ipairs(fetch[kind] or {}) do calls[#calls + 1] = call end
  end
  return calls
end

--- @implNote the variable reaches the fetched project's own targets too, which the generated build declares
--- without it, as `migrate_fetched` refuses a `CMAKE_INCLUDE_DIRECTORIES_BEFORE` in force at a fetch.
local function visibility_reaching_a_fetch_blockers(fetch, out)
  local seen = {}
  for _, call in ipairs(fetch_calls_of(fetch)) do
    for variable in pairs(trace.INITIALISING_VARIABLES) do
      local value = trace.initialised_value(fetch.sets, variable, call, fetch.parents)
      local key = value ~= nil and (variable .. " " .. value.where .. " " .. call.where) or nil
      if key ~= nil and not seen[key] then
        seen[key] = true
        out[#out + 1] = blocker("set(" .. variable .. ")", value.where, string.format("%s the targets of %s, which"
                                .. " FetchContent made available after it, and daukle/cmake does not carry it into a"
                                .. " fetched project", INITIALISED[variable], table.concat(call.names, " ")),
                                REQUIREMENTS_ROW)
      end
    end
  end
end

--- @implNote such a variable initialises the property of every target declared after it in its scope; the trace
--- gives each target the visibility one set in a directory, function or block gave it, and follows no unity one.
local function initialising_variable_blockers(writes, out)
  if writes.fetch ~= nil then visibility_reaching_a_fetch_blockers(writes.fetch, out) end
  for _, set in ipairs(writes.fetch ~= nil and writes.fetch.sets or {}) do
    local construct = "set(" .. set.args[1] .. ")"
    if INITIALISED[set.args[1]] ~= nil and trace.is_scoped_elsewhere(set) then
      out[#out + 1] = blocker(construct, set.where, string.format("%s the targets declared after it from the cache"
                              .. " or a parent scope, which daukle/cmake does not follow", INITIALISED[set.args[1]]),
                              REQUIREMENTS_ROW)
    elseif UNITY_VARIABLES[set.args[1]] then
      out[#out + 1] = blocker(construct, set.where, "gives the targets declared after it a unity build, which"
                              .. " daukle/cmake carries only from a target's own property", TARGETS_ROW)
    end
  end
end

local function target_blockers(target, reply, root, translated_entry, writes, run_targets, fetched, out)
  local where = where_of(target, reply, root)
  if plan.is_dashboard_target(target) then return end
  if target.type == "UTILITY" then
    out[#out + 1] = utility_blocker(target, where, run_targets)
    return
  end
  if not COMPILED[target.type] then return end
  if is_fetched(target, reply) then
    out[#out + 1] = fetched_target_blocker(target, where, reply, fetched)
    return
  end
  source_blockers(target, where, reply, root, writes, out)
  visibility_blockers(target, writes, out)
  affix_blockers(target, writes, out)
  version_blockers(target, writes, out)
  out[#out + 1] = build_command_blocker(target, writes)
  unity_blockers(target, writes, out)
  include_blockers(target, where, reply, root, writes, out)
  imported_link_blockers(target, where, reply, out)
  added_dependency_blockers(target, where, reply, out)
  if #(target.compileGroups or {}) > 1 and not is_one_group_per_language(target) then
    out[#out + 1] = blocker(target.name, where, "compiles its sources with different settings, and a"
                            .. " daukle/cmake target has one set", REQUIREMENTS_ROW)
  end
  if translated_entry ~= nil then
    escaped_values_blockers(translated_entry, where, out)
    language_wide_flag_blockers(translated_entry, where, out)
  end
end

--- @implNote an interface library is folded into the targets that use it, which would copy another project's
--- settings into this one's manifest.
local function outside_interface_blockers(reply, root, out)
  local names = {}
  for name, target in pairs(reply.abstract) do
    local source = target.paths ~= nil and target.paths.source or nil
    if source ~= nil and not target.imported and plan.project_relative(source, reply.source_root, root) == nil then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  for _, name in ipairs(names) do
    out[#out + 1] = blocker(name, where_of(reply.abstract[name], reply, root), "is declared outside the project, and"
                            .. " daukle/cmake does not yet carry another project as a dependency", DEPENDENCIES_ROW)
  end
end

--- What blocks a build directory a fetched entry's `directory` includes, as a target's include of it would block.
local function directory_include_blockers(fetched, writes, out)
  for _, key in ipairs(fetched.order) do
    local entry = fetched.carried[key] or {}
    for _, include in ipairs(entry.directory ~= nil and entry.directory.includes or {}) do
      if type(include) == "table" and not is_a_carried_fetch_directory(include.build, writes) then
        local where = fetched.include_wheres[key][include.build]
        out[#out + 1] = build_include_blocker({ name = entry.name }, where,
                                              string.format('inherits the include of the build directory "%s" from %s',
                                                            include.build, where), include.build, writes, where)
      end
    end
  end
end

--- What blocks a project holding CMake files of another repository.
--- @param directories the second result of `migrate_owned.of`
local function foreign_directory_blockers(directories)
  local out = {}
  for _, directory in ipairs(directories) do
    out[#out + 1] = blocker(directory, "CMakeLists.txt", "is another repository, and daukle/cmake does not yet carry"
                            .. " one as a dependency; migrate the project without it, or once [sources] can name it",
                            DEPENDENCIES_ROW)
  end
  return out
end

--- Every construct of the read model a migration cannot carry, in core's blocker shape.
--- @param translated what `migrate_translate.translate` returned
--- @param writes what the read's configure wrote, from `migrate_read.read`
--- @param run_targets what `migrate_run_targets.of` carried and refused
--- @param fetched what `migrate_fetched.of` carried and refused
local function of(reply, root, translated, writes, run_targets, fetched)
  local entries = {}
  for _, entry in ipairs(translated.config.targets or {}) do entries[entry.name] = entry end
  local names = {}
  for name, target in pairs(reply.targets) do
    if plan.is_listed(target) then names[#names + 1] = name end
  end
  table.sort(names)
  local out = {}
  for _, name in ipairs(names) do
    target_blockers(reply.targets[name], reply, root, entries[name], writes, run_targets, fetched, out)
  end
  outside_interface_blockers(reply, root, out)
  directory_include_blockers(fetched, writes, out)
  initialising_variable_blockers(writes, out)
  return out
end

--- The keys whose paths into the old build `include_blockers` reports with the call that wrote what they hold.
local INCLUDE_KEYS = { includes = true, systemIncludes = true }

--- @implNote a path the translation takes from the old build reads as one of the project, because the read's build lies
--- inside it, and it works until that directory is deleted.
local function add_scratch_paths(value, construct, derived, out)
  if type(value) == "table" then
    for key, item in pairs(value) do
      if not INCLUDE_KEYS[key] then add_scratch_paths(item, value.name or construct, derived, out) end
    end
  elseif type(value) == "string" and string.find(string.lower(value), string.lower(derived), 1, true) ~= nil then
    out[#out + 1] = blocker(construct, "CMakeLists.txt", string.format('names "%s", which lies in the old build; keep'
                            .. " the file in the project", value), LOGIC_ROW)
  end
end

--- What blocks a manifest that names a path of the migration's own directory.
--- @param derived that directory, relative to the project
local function scratch_path_blockers(config, derived)
  local out = {}
  add_scratch_paths(config, "manifest", derived, out)
  table.sort(out, function(left, right) return left.why < right.why end)
  return out
end

return { of = of, scratch_path_blockers = scratch_path_blockers,
         foreign_directory_blockers = foreign_directory_blockers }
