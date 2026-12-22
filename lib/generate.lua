local values = daukle.require("lib/values")
local fetched = daukle.require("lib/fetched")
local tests = daukle.require("lib/tests")

local RUNTIME_DIRECTORY = "bin"

local NAME_LIST_PROPERTIES = {
  { key = "depends", property = "DEPENDS" },
  { key = "fixturesSetup", property = "FIXTURES_SETUP" },
  { key = "fixturesRequired", property = "FIXTURES_REQUIRED" },
  { key = "fixturesCleanup", property = "FIXTURES_CLEANUP" },
}

--- The line that names the compiler a configure used: id, version and path.
--- @implNote CMake prints "The C compiler identification is ..." only on the
--- configure that detects the compiler and caches it, so every later run's log,
--- cmake:build's included, would otherwise not say which compiler built it (D-186).
local function compiler_report(language)
  return string.format('message(STATUS "daukle: %s compiler ${CMAKE_%s_COMPILER_ID}'
                       .. ' ${CMAKE_%s_COMPILER_VERSION} at ${CMAKE_%s_COMPILER}")',
                       language, language, language, language)
end

--- The non-empty lists of one usage requirement under their CMake keywords, `PRIVATE` first.
local function visibility_groups(private, public, interface)
  local groups = {}
  for _, group in ipairs({ { "PRIVATE", private }, { "PUBLIC", public }, { "INTERFACE", interface } }) do
    if group[2] ~= nil and #group[2] > 0 then
      groups[#groups + 1] = { keyword = group[1], items = group[2] }
    end
  end
  return groups
end

--- @implNote CMake creates a binary directory only for `add_subdirectory`, which the flattened build
--- has none of, so each directory a test or a run target runs in is created by the generated file itself.
local function build_directories_of(programs, seen)
  local directories = {}
  for _, program in ipairs(programs) do
    local directory = type(program.workingDirectory) == "table" and program.workingDirectory.build or nil
    if directory ~= nil and not seen[directory] then
      seen[directory] = true
      directories[#directories + 1] = directory
    end
  end
  return directories
end

--- The variable a written file's project root is spelled from.
--- @implNote resolved once with `get_filename_component(... ABSOLUTE)`, because the generated file
--- reaches the project through `../../..`, and a written text must hold the path the original did.
local PROJECT_ROOT_VARIABLE = "DAUKLE_PROJECT_ROOT"

local ROOT_WORDS = { build = '"${CMAKE_BINARY_DIR}"', project = '"${' .. PROJECT_ROOT_VARIABLE .. '}"' }

--- @implNote the level is the first whose closing bracket ends the text and not earlier, and CMake
--- drops a newline or a `\r\n` directly after the opening bracket, so a text beginning with either gets a
--- newline before it.
local function bracket_argument(text)
  local level = ""
  while string.find(text .. "]" .. level .. "]", "]" .. level .. "]", 1, true) ~= #text + 1 do
    level = level .. "="
  end
  local lead = string.find(text, "^[\r\n]") ~= nil and "\n" or ""
  return "[" .. level .. "[" .. lead .. text .. "]" .. level .. "]"
end

local function merged_parts(parts)
  local merged = {}
  for _, part in ipairs(parts) do
    if type(part) == "string" and type(merged[#merged]) == "string" then
      merged[#merged] = merged[#merged] .. part
    elseif part ~= "" then
      merged[#merged + 1] = part
    end
  end
  return merged
end

local function written_file_line(file)
  local words = {}
  for _, part in ipairs(merged_parts(file.parts)) do
    if type(part) == "table" then words[#words + 1] = ROOT_WORDS[part.root]
    else words[#words + 1] = bracket_argument(part) end
  end
  if #words == 0 then words[1] = '""' end
  return string.format('file(WRITE "${CMAKE_BINARY_DIR}/%s" %s)', file.path, table.concat(words, " "))
end

local function writes_the_project_root(files)
  for _, file in ipairs(files) do
    for _, part in ipairs(file.parts) do
      if type(part) == "table" and part.root == "project" then return true end
    end
  end
  return false
end

local function render(spec)
  local out = {}
  local function put(line) out[#out + 1] = line end
  local function source_path(relative)
    return string.format('"${CMAKE_CURRENT_SOURCE_DIR}/%s/%s"', spec.root, relative)
  end

  local function argument_word(argument)
    if type(argument) ~= "table" then return string.format('"%s"', argument) end
    local place
    if argument.build ~= nil then
      place = "${CMAKE_BINARY_DIR}/" .. argument.build
    elseif argument.target ~= nil then
      place = "$<TARGET_FILE:" .. argument.target .. ">"
    else
      place = string.format("${CMAKE_CURRENT_SOURCE_DIR}/%s/%s", spec.root, argument.path)
    end
    return string.format('"%s%s"', argument.prefix or "", place)
  end

  --- @implNote CMake's own CTest module runs with the project as its source directory, because it
  --- reads `CTestConfig.cmake`, `DartConfig.cmake` and the version control directory from there and
  --- names it as the directory a dashboard updates; the block keeps both variables from leaking.
  local function put_dashboard()
    put("block(SCOPE_FOR VARIABLES)")
    put(string.format('  get_filename_component(PROJECT_SOURCE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/%s" ABSOLUTE)',
                      spec.root))
    put('  set(CMAKE_CURRENT_SOURCE_DIR "${PROJECT_SOURCE_DIR}")')
    put("  include(CTest)")
    put("endblock()")
  end

  --- @implNote one `file(GLOB)` sorts everything it matches, and a target of both languages lists
  --- its compile groups in the order its first source of each language comes, so each glob is
  --- matched in turn to keep the order the manifest gives.
  local function put_ordered_source_globs(target, variable)
    put(string.format("set(%s)", variable))
    for index = 1, #target.sources do
      local part = string.format("%s_GLOB_%d", variable, index)
      put(string.format("file(GLOB %s CONFIGURE_DEPENDS %s)", part, source_path(target.sources[index])))
      put(string.format("list(APPEND %s ${%s})", variable, part))
    end
    put(string.format("list(REMOVE_DUPLICATES %s)", variable))
  end

  --- @implNote CONFIGURE_DEPENDS re-globs at build time. Without it a new
  --- source file is invisible until someone reconfigures, which this project
  --- has on record as a trap rather than a preference.
  --- @implNote the variable is per target, because two targets globbing into
  --- one DAUKLE_SOURCES would each compile the other's files.
  --- @implNote a unity build batches its sources in the order the target lists them, so it keeps the
  --- manifest's order as a target of both languages does.
  local function put_source_glob(target, variable)
    local keeps_order = #spec.languages > 1 or (target.unity ~= nil and target.unity.build == true)
    if keeps_order and #target.sources > 1 then
      put_ordered_source_globs(target, variable)
      return
    end
    put("file(GLOB " .. variable .. " CONFIGURE_DEPENDS")
    for index = 1, #target.sources do
      put("     " .. source_path(target.sources[index]))
    end
    put(")")
  end

  --- Puts every executable at one path whatever the generator, so cmake:run can
  --- name the binary to daukle.built without knowing which generator CMake chose.
  --- @implNote the generator expression is what stops a multi-config generator
  --- appending its per-configuration subdirectory, for every configuration
  --- including one the user defines, which listing the four standard
  --- RUNTIME_OUTPUT_DIRECTORY_<CONFIG> variants would miss.
  local function put_runtime_directory(target)
    put(string.format('set_target_properties(%s PROPERTIES RUNTIME_OUTPUT_DIRECTORY'
                      .. ' "$<1:${CMAKE_BINARY_DIR}/%s>")', target.name, RUNTIME_DIRECTORY))
  end

  local function variable_for(index)
    if index == 1 then return "DAUKLE_SOURCES" end
    return "DAUKLE_SOURCES_" .. index
  end

  local function working_directory_words(directory)
    if type(directory) == "table" then
      return string.format('WORKING_DIRECTORY "${CMAKE_BINARY_DIR}/%s"', directory.build)
    end
    return "WORKING_DIRECTORY " .. source_path(directory)
  end

  local function put_directories(programs, seen)
    for _, directory in ipairs(build_directories_of(programs, seen)) do
      put(string.format('file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/%s")', directory))
    end
  end

  --- @implNote VERBATIM, so each argument reaches the program as one word on every generator.
  local function put_run_target(run_target)
    local words = { run_target.name, "COMMAND", string.format("$<TARGET_FILE:%s>", run_target.target) }
    for _, argument in ipairs(run_target.args) do words[#words + 1] = argument_word(argument) end
    words[#words + 1] = "DEPENDS " .. run_target.target
    if run_target.workingDirectory ~= nil then
      words[#words + 1] = working_directory_words(run_target.workingDirectory)
    end
    words[#words + 1] = "VERBATIM"
    put(string.format("add_custom_target(%s)", table.concat(words, " ")))
  end

  local function put_test_properties(test)
    local properties = {}
    if #test.labels > 0 then
      properties[#properties + 1] = string.format('LABELS "%s"', table.concat(test.labels, ";"))
    end
    if test.timeout ~= nil then properties[#properties + 1] = "TIMEOUT " .. test.timeout end
    if test.willFail then properties[#properties + 1] = "WILL_FAIL ON" end
    if test.runSerial then properties[#properties + 1] = "RUN_SERIAL ON" end
    for _, expressions in ipairs({ { "PASS_REGULAR_EXPRESSION", test.passRegularExpression },
                                   { "FAIL_REGULAR_EXPRESSION", test.failRegularExpression } }) do
      if #expressions[2] > 0 then
        local elements = {}
        for index, expression in ipairs(expressions[2]) do elements[index] = values.quoted_list_element(expression) end
        properties[#properties + 1] = string.format('%s "%s"', expressions[1], table.concat(elements, ";"))
      end
    end
    if test.skipReturnCode ~= nil then properties[#properties + 1] = "SKIP_RETURN_CODE " .. test.skipReturnCode end
    for _, list in ipairs(NAME_LIST_PROPERTIES) do
      local names = test[list.key] or {}
      if #names > 0 then
        properties[#properties + 1] = string.format('%s "%s"', list.property, table.concat(names, ";"))
      end
    end
    if #test.environment > 0 then
      local assignments = {}
      for index, variable in ipairs(test.environment) do assignments[index] = variable.name .. "=" .. variable.value end
      properties[#properties + 1] = string.format('ENVIRONMENT "%s"', table.concat(assignments, ";"))
    end
    if #properties > 0 then
      put(string.format("set_tests_properties(%s PROPERTIES %s)", test.name,
                        table.concat(properties, " ")))
    end
  end

  local function include_word(include)
    if type(include) == "table" and values.names_the_build_root(include.build) then return '"${CMAKE_BINARY_DIR}"' end
    if type(include) == "table" then return string.format('"${CMAKE_BINARY_DIR}/%s"', include.build) end
    return source_path(include)
  end

  local function put_written_files()
    if writes_the_project_root(spec.writtenFiles) then
      put(string.format('get_filename_component(%s "${CMAKE_CURRENT_SOURCE_DIR}/%s" ABSOLUTE)',
                        PROJECT_ROOT_VARIABLE, spec.root))
    end
    for _, file in ipairs(spec.writtenFiles) do put(written_file_line(file)) end
    put("")
  end

  --- A define table as one quoted CMake argument: its value a C string literal, a path absolute.
  local function quoted_define(define)
    local value = define.string
    if define.path ~= nil then
      value = string.format("$<PATH:ABSOLUTE_PATH,NORMALIZE,%s/%s,${CMAKE_CURRENT_SOURCE_DIR}>", spec.root, define.path)
    end
    return string.format('"%s=\\"%s\\""', define.name, value)
  end

  local function quoted_item(item)
    if type(item) == "table" then return quoted_define(item) end
    return string.format('"%s"', item)
  end

  local function directory_settings_of(entry)
    local settings = {}
    for _, setting in ipairs(fetched.DIRECTORY_SETTINGS) do
      local items = entry.directory ~= nil and entry.directory[setting.key] or {}
      if #items > 0 then
        local words = {}
        for index, item in ipairs(items) do
          words[index] = setting.key == "includes" and include_word(item) or quoted_item(item)
        end
        settings[#settings + 1] = { property = setting.property, command = setting.command, words = words }
      end
    end
    return settings
  end

  --- @implNote a `block()` scopes variables and not directory properties, so each property a setting adds to is
  --- cleared after the make-available: the subdirectory took its copy when it was added, and a project target
  --- declared later must not inherit what only the fetched project did in the original. Clearing rather than
  --- restoring holds because nothing the generated file writes before the fetches sets a directory property, and
  --- every earlier entry cleared what it added.
  local function put_directory_make_available(entry)
    local settings = directory_settings_of(entry)
    for _, setting in ipairs(settings) do
      put(string.format("  %s(%s)", setting.command, table.concat(setting.words, " ")))
    end
    put(string.format("  FetchContent_MakeAvailable(%s)", entry.name))
    for _, setting in ipairs(settings) do
      put(string.format('  set_directory_properties(PROPERTIES %s "")', setting.property))
    end
  end

  --- @implNote every declaration comes first, because FetchContent keeps the first declaration of a name and a
  --- fetched project may declare one the manifest pins; then each entry's variables and its make-available in
  --- its own `block()`, so a normal variable reaches no project target and no other entry, while a `FORCE`d
  --- cache variable outlives the block as it outlived the original's call. Every entry is made available before
  --- any `find_package`, which a project that found a package first does not match: a difference that makes
  --- reaches the proof through the targets it changes.
  local function put_fetched()
    for _, entry in ipairs(spec.fetched) do
      put(string.format('FetchContent_Declare(%s URL "%s" URL_HASH "SHA256=%s")', entry.name, entry.url, entry.sha256))
    end
    for _, entry in ipairs(spec.fetched) do
      put("block()")
      for _, variable in ipairs(entry.cacheVariables) do
        put(string.format('  set(%s "%s" CACHE %s "" FORCE)', variable.name, variable.value, variable.type))
      end
      for _, variable in ipairs(entry.variables) do
        put(string.format('  set(%s "%s")', variable.name, variable.value))
      end
      put_directory_make_available(entry)
      put("endblock()")
    end
  end

  local function put_include_groups(target_name, system, groups)
    for group_index, group in ipairs(groups) do
      if group_index == 1 then
        put(string.format("target_include_directories(%s %s%s", target_name, system, group.keyword))
      else
        put("    " .. group.keyword)
      end
      for _, include in ipairs(group.items) do put("     " .. include_word(include)) end
    end
    if #groups > 0 then put(")") end
  end

  local function put_quoted_groups(command, target_name, groups)
    if #groups == 0 then return end
    local words = {}
    for _, group in ipairs(groups) do
      local quoted = {}
      for index, item in ipairs(group.items) do quoted[index] = quoted_item(item) end
      words[#words + 1] = group.keyword .. " " .. table.concat(quoted, " ")
    end
    put(string.format("%s(%s %s)", command, target_name, table.concat(words, " ")))
  end

  local function put_language_compile_options(target)
    if target.languageCompileOptions == nil then return end
    local words = {}
    for _, language in ipairs(spec.languages) do
      for _, option in ipairs(target.languageCompileOptions[language.language] or {}) do
        words[#words + 1] = string.format('"$<$<COMPILE_LANGUAGE:%s>:%s>"', language.cmake, option)
      end
    end
    if #words == 0 then return end
    put(string.format("target_compile_options(%s PRIVATE %s)", target.name, table.concat(words, " ")))
  end

  local function put_declaration(target, variable)
    if target.libraryKeyword == "INTERFACE" then
      put(string.format("add_library(%s INTERFACE)", target.name))
      return
    end
    put_source_glob(target, variable)
    put("")
    if target.kind == "library" then
      local keyword = target.libraryKeyword ~= nil and (target.libraryKeyword .. " ") or ""
      put(string.format("add_library(%s %s${%s})", target.name, keyword, variable))
      -- a DLL is a RUNTIME output, and the loader looks for it beside the executable
      if target.libraryKeyword == "SHARED" or target.libraryKeyword == "MODULE" then
        put_runtime_directory(target)
      end
    else
      put(string.format("add_executable(%s ${%s})", target.name, variable))
      put_runtime_directory(target)
    end
  end

  local function put_unity_build(target)
    local unity = target.unity
    if unity == nil or unity.build == nil then return end
    local words = { unity.build and "UNITY_BUILD ON" or "UNITY_BUILD OFF" }
    if unity.batchSize ~= nil then words[#words + 1] = "UNITY_BUILD_BATCH_SIZE " .. unity.batchSize end
    put(string.format("set_target_properties(%s PROPERTIES %s)", target.name, table.concat(words, " ")))
    if #unity.skipped == 0 then return end
    local paths = {}
    for index, path in ipairs(unity.skipped) do paths[index] = source_path(path) end
    put(string.format("set_source_files_properties(%s PROPERTIES SKIP_UNITY_BUILD_INCLUSION ON)",
                      table.concat(paths, " ")))
  end

  local function put_target(target, index)
    put_declaration(target, variable_for(index))

    local linked = {}
    for index_of_link = 1, #target.links do linked[#linked + 1] = target.links[index_of_link] end
    for index_of_library = 1, #target.systemLinks do
      linked[#linked + 1] = target.systemLinks[index_of_library]
    end
    local link_groups = visibility_groups(linked, target.publicLinks, target.interfaceLinks)
    if #link_groups > 0 then
      local words = {}
      for _, group in ipairs(link_groups) do
        words[#words + 1] = group.keyword .. " " .. table.concat(group.items, " ")
      end
      put(string.format("target_link_libraries(%s %s)", target.name, table.concat(words, " ")))
    end

    put_include_groups(target.name, "",
                       visibility_groups(target.includes, target.publicIncludes, target.interfaceIncludes))
    put_include_groups(target.name, "SYSTEM ",
                       visibility_groups(target.systemIncludes, target.publicSystemIncludes,
                                         target.interfaceSystemIncludes))

    put_quoted_groups("target_compile_definitions", target.name,
                      visibility_groups(target.defines, target.publicDefines, target.interfaceDefines))
    put_quoted_groups("target_compile_options", target.name,
                      visibility_groups(target.compileOptions, target.publicCompileOptions,
                                        target.interfaceCompileOptions))
    put_language_compile_options(target)
    put_quoted_groups("target_link_options", target.name,
                      visibility_groups(target.linkOptions, target.publicLinkOptions,
                                        target.interfaceLinkOptions))

    put_quoted_groups("target_compile_features", target.name,
                      visibility_groups(target.features, target.publicFeatures,
                                        target.interfaceFeatures))

    for _, language in ipairs(spec.languages) do
      local standard = (target.standard or {})[language.language]
      if standard ~= nil then
        put(string.format('set_target_properties(%s PROPERTIES %s "%s" %s_REQUIRED ON)',
                          target.name, language.standard_property, standard,
                          language.standard_property))
      end
    end
    for _, language in ipairs(spec.languages) do
      local extensions = (target.extensions or {})[language.language]
      if extensions ~= nil then
        put(string.format("set_target_properties(%s PROPERTIES %s %s)", target.name,
                          language.extensions_property, extensions and "ON" or "OFF"))
      end
    end
    if target.outputName ~= nil then
      put(string.format('set_target_properties(%s PROPERTIES OUTPUT_NAME "%s")', target.name,
                        target.outputName))
    end
    if target.visibility ~= nil then
      local words = {}
      for _, language in ipairs(spec.languages) do
        words[#words + 1] = string.format("%s_VISIBILITY_PRESET %s", language.cmake, target.visibility)
      end
      put(string.format("set_target_properties(%s PROPERTIES %s)", target.name, table.concat(words, " ")))
    end
    if target.inlinesHidden ~= nil then
      put(string.format("set_target_properties(%s PROPERTIES VISIBILITY_INLINES_HIDDEN %s)", target.name,
                        target.inlinesHidden and "ON" or "OFF"))
    end
    if target.positionIndependent ~= nil then
      put(string.format("set_target_properties(%s PROPERTIES POSITION_INDEPENDENT_CODE %s)", target.name,
                        target.positionIndependent and "ON" or "OFF"))
    end
    put_unity_build(target)
    if #target.dependsOn > 0 then
      put(string.format("add_dependencies(%s %s)", target.name, table.concat(target.dependsOn, " ")))
    end
  end

  put(string.format("cmake_minimum_required(VERSION %s)", spec.minimum_required))
  local version = spec.project_version ~= nil and (" VERSION " .. spec.project_version) or ""
  put(string.format("project(%s%s LANGUAGES %s)", spec.project_name, version, spec.cmake_language))
  for _, language in ipairs(spec.languages) do put(compiler_report(language.cmake)) end
  put("")
  if #spec.writtenFiles > 0 then put_written_files() end

  if spec.dashboard then
    put_dashboard()
    put("")
  end

  if #spec.dependencies > 0 or #spec.fetched > 0 then
    put("include(FetchContent)")
    for index = 1, #spec.dependencies do
      local entry = spec.dependencies[index]
      put(string.format('FetchContent_Declare(%s URL "%s" URL_HASH "SHA256=%s")',
                        entry.package, entry.url, entry.sha256))
      put(string.format("FetchContent_MakeAvailable(%s)", entry.package))
    end
    if #spec.fetched > 0 then put_fetched() end
    put("")
  end

  if #spec.findPackages > 0 then
    for _, package in ipairs(spec.findPackages) do
      local words = { package.name }
      if package.version ~= nil then words[#words + 1] = package.version end
      words[#words + 1] = "REQUIRED"
      if #package.components > 0 then
        words[#words + 1] = "COMPONENTS " .. table.concat(package.components, " ")
      end
      put(string.format("find_package(%s)", table.concat(words, " ")))
    end
    put("")
  end

  for index = 1, #spec.targets do
    if index > 1 then put("") end
    put_target(spec.targets[index], index)
  end

  local created = {}
  if #spec.tests > 0 then
    put("")
    put("enable_testing()")
    put_directories(spec.tests, created)
    for _, test in ipairs(spec.tests) do
      local program = test.program ~= nil and tests.PROGRAMS[test.program] or test.target
      local words = { "NAME", test.name, "COMMAND", program }
      for _, argument in ipairs(test.args) do
        words[#words + 1] = argument_word(argument)
      end
      if test.workingDirectory ~= nil then words[#words + 1] = working_directory_words(test.workingDirectory) end
      put(string.format("add_test(%s)", table.concat(words, " ")))
      put_test_properties(test)
    end
  end

  if #spec.runTargets > 0 then
    put("")
    put_directories(spec.runTargets, created)
    for _, run_target in ipairs(spec.runTargets) do put_run_target(run_target) end
  end

  return table.concat(out, "\n") .. "\n"
end

return { render = render, RUNTIME_DIRECTORY = RUNTIME_DIRECTORY }
