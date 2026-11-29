local values = daukle.require("lib/values")
local targets = daukle.require("lib/targets")
local tests = daukle.require("lib/tests")
local run_targets = daukle.require("lib/run_targets")
local find_packages = daukle.require("lib/find_packages")
local fetched = daukle.require("lib/fetched")

local LANGUAGES = { c = "C", ["c++"] = "CXX" }
local STANDARD_PROPERTY = { c = "C_STANDARD", ["c++"] = "CXX_STANDARD" }
local EXTENSIONS_PROPERTY = { c = "C_EXTENSIONS", ["c++"] = "CXX_EXTENSIONS" }
local function config_of(context)
  if context.toolchain ~= nil then return context.toolchain.config end
  return context.config
end

local function version_of(context)
  local version = (context.toolchain ~= nil and context.toolchain.version)
                  or config_of(context).version
  if version == nil then
    error('a cmake toolchain needs a "version": which CMake to provision is not inferred', 0)
  end
  if string.match(version, "^%d+%.%d+$") == nil then
    error('a cmake toolchain version must be an exact major.minor version such as "4.4",'
          .. ' not a range: this plugin pins its releases and does not match ranges', 0)
  end
  return version
end

local function resolved_of(context)
  if context.toolchain ~= nil then return context.toolchain.dependencies end
  return context.dependencies
end

local function dependencies_of(context)
  local resolved = resolved_of(context)
  local out = {}
  if resolved == nil then return out end
  for index = 1, #resolved do
    local entry = resolved[index]
    local block = entry.block or {}
    if type(block.package) ~= "string" or type(block.url) ~= "string" then
      error(string.format('modules.%s.cmake needs "package" and "url"', entry.module), 0)
    end
    -- Required here where daukle/c leaves it optional: that plugin edits a file
    -- the user reads, and this one writes a file they are told not to.
    if type(block.sha256) ~= "string" then
      error(string.format('modules.%s.cmake needs a "sha256": a generated file is one'
                          .. ' nobody reads, so an unverified download would be invisible',
                          entry.module), 0)
    end
    if string.match(block.package, "^[%w_%-]+$") == nil then
      error(string.format('the package "%s" is not usable as a CMake target name',
                          block.package), 0)
    end
    -- The digest and the url land in the same generated statement the package
    -- name does, so validating only the name closes one field of three.
    if string.match(block.sha256, "^%x+$") == nil or #block.sha256 ~= 64 then
      error(string.format('modules.%s.cmake has a "sha256" that is not 64 hex digits: "%s"',
                          entry.module, block.sha256), 0)
    end
    if values.escapes_cmake(block.url) then
      error(string.format('modules.%s.cmake has a "url" carrying a CMake metacharacter: "%s"',
                          entry.module, block.url), 0)
    end
    out[#out + 1] = { package = block.package, url = block.url, sha256 = block.sha256 }
  end
  return out
end

--- @implNote the generated file sets RUNTIME_OUTPUT_DIRECTORY on every
--- executable so cmake:run can find it, and a target property beats the
--- variable, so this argument would be ignored in silence rather than obeyed.
--- A project of libraries alone keeps it, since there it still places DLLs.
local function refuse_a_runtime_directory(configure_args, project_targets)
  if configure_args == nil then return end
  local has_executable = false
  for index = 1, #project_targets do
    if project_targets[index].kind == "executable" then has_executable = true end
  end
  if not has_executable then return end
  for index = 1, #configure_args do
    if string.find(configure_args[index], "CMAKE_RUNTIME_OUTPUT_DIRECTORY", 1, true) ~= nil then
      error('"configureArgs" sets CMAKE_RUNTIME_OUTPUT_DIRECTORY, which this toolchain owns for'
            .. ' every executable: it places them in _b/bin so cmake:run can find the binary'
            .. ' whatever the generator, and would silently override yours. Remove "'
            .. configure_args[index] .. '"', 0)
    end
  end
end

local DEFAULT_MINIMUM = "3.20"

--- The floor CMake 4 still accepts; a lower `cmake_minimum_required` is an error there.
local FLOOR_OF_CMAKE_4 = { major = 3, minor = 5 }

local function major_minor_of(version)
  local major, minor = string.match(version, "^(%d+)%.(%d+)")
  return { major = tonumber(major), minor = tonumber(minor) }
end

local function is_below(version, floor)
  return version.major < floor.major or (version.major == floor.major and version.minor < floor.minor)
end

--- The project's own `cmake_minimum_required`, which sets the policies CMake builds it under.
local function minimum_required_of(value, cmake_version)
  if value == nil then return DEFAULT_MINIMUM end
  local shape = "^%d+%.%d+[%.%d]*$"
  local floor, ceiling = nil, nil
  if type(value) == "string" then
    floor, ceiling = string.match(value, "^(.-)%.%.%.(.+)$")
    if floor == nil then floor = value end
  end
  if floor == nil or string.match(floor, shape) == nil
     or (ceiling ~= nil and string.match(ceiling, shape) == nil) then
    error('"minimumRequired" must be a version such as "3.10" or a range such as "3.10...3.21",'
          .. ' not "' .. tostring(value) .. '"', 0)
  end
  if string.sub(cmake_version, 1, 2) == "4." and is_below(major_minor_of(floor), FLOOR_OF_CMAKE_4) then
    error(string.format('"minimumRequired" is "%s", below 3.5, which CMake %s refuses: pin "3.31"'
                        .. ' or raise the floor', value, cmake_version), 0)
  end
  return value
end

local function dashboard_of(value)
  if value ~= nil and type(value) ~= "boolean" then
    error(string.format('"dashboard" must be true or false, not a %s', type(value)), 0)
  end
  return value == true
end

local ROOT_PARTS = { build = true, project = true }
local WRITTEN_FILE_KEYS = { path = true, text = true }

local function text_part_of(part, at)
  if type(part) == "string" then return part end
  if type(part) == "table" and values.count_of(part) == 1 and ROOT_PARTS[part.root] then
    return { root = part.root }
  end
  error(string.format('"%s" holds a part that is neither text nor { root = "build" } or { root = "project" }',
                      at), 0)
end

--- A written file's text as a list of parts, each a string or a root.
local function text_parts_of(value, at)
  if type(value) == "string" then return { value } end
  if type(value) ~= "table" or values.count_of(value) ~= #value then
    error(string.format('"%s" must be text, or a list of text and { root = "build" } or { root = "project" }',
                        at), 0)
  end
  local parts = {}
  for index, part in ipairs(value) do parts[index] = text_part_of(part, at) end
  return parts
end

local function written_path_of(value, at)
  values.checked_build_path(value, at, "paths", "path", "no file, so name one in it")
  if string.match(value, "/$") ~= nil then
    error(string.format('"%s" names "%s", a directory, and a written file needs a file name', at, value), 0)
  end
  return value
end

--- The files the generated build writes into its build directory when it configures.
local function written_files_of(value)
  if value == nil then return {} end
  if type(value) ~= "table" or #value == 0 or values.count_of(value) ~= #value then
    error('"writtenFiles" must be a list of tables of a "path" and a "text", and an empty one writes'
          .. ' nothing: omit the key when the build writes no file', 0)
  end
  local files, seen = {}, {}
  for index, entry in ipairs(value) do
    local at = "writtenFiles[" .. index .. "]"
    if type(entry) ~= "table" then
      error(string.format("%s must be a table of a path and a text, not a %s", at, type(entry)), 0)
    end
    for key in pairs(entry) do
      if WRITTEN_FILE_KEYS[key] == nil then
        error(string.format('"%s" is not a key a written file knows, in %s', tostring(key), at), 0)
      end
    end
    local path = written_path_of(entry.path, at .. ".path")
    if seen[path] ~= nil then
      error(string.format('%s and %s both write "%s": a file has one text', seen[path], at, path), 0)
    end
    seen[path] = at
    files[index] = { path = path, parts = text_parts_of(entry.text, at .. ".text") }
  end
  return files
end

local function reject_unknown_keys(config)
  for key in pairs(config) do
    if targets.KNOWN_KEYS[key] == nil then
      error(string.format('"%s" is not a key this toolchain knows: a misspelled key would'
                          .. ' otherwise be ignored and build the wrong thing silently', key), 0)
    end
  end
end

local function languages_of(value)
  if value == nil then return { "c" } end
  if type(value) ~= "table" then
    if LANGUAGES[value] == nil then
      error('"language" must be "c" or "c++", not "' .. tostring(value) .. '"', 0)
    end
    return { value }
  end
  local listed = {}
  for _, language in ipairs(values.string_list(value, "language", "languages", "language")) do
    if LANGUAGES[language] == nil then
      error(string.format('"language" lists "%s", and each language must be "c" or "c++"', language), 0)
    end
    if listed[language] then
      error(string.format('"language" lists "%s" twice', language), 0)
    end
    listed[language] = true
  end
  if #value == 0 then
    error('"language" is an empty list: write "c", "c++" or ["c", "c++"]', 0)
  end
  if #value == 1 then
    error(string.format('"language" names one language: write it as language = "%s"', value[1]), 0)
  end
  local languages = {}
  for _, language in ipairs(targets.LANGUAGE_ORDER) do
    if listed[language] then languages[#languages + 1] = language end
  end
  return languages
end

local function cmake_languages_of(languages)
  local out = {}
  for index, language in ipairs(languages) do
    out[index] = { language = language, cmake = LANGUAGES[language],
                   standard_property = STANDARD_PROPERTY[language],
                   extensions_property = EXTENSIONS_PROPERTY[language] }
  end
  return out
end

local function cmake_words_of(languages)
  local words = {}
  for index, language in ipairs(languages) do words[index] = LANGUAGES[language] end
  return table.concat(words, " ")
end

local function compiles(languages, wanted)
  for _, language in ipairs(languages) do
    if language == wanted then return true end
  end
  return false
end

local function read(context)
  local config = config_of(context)
  reject_unknown_keys(config)

  local languages = languages_of(config.language)

  local dependencies = dependencies_of(context)
  local found = find_packages.find_packages_of(config)
  local package_names = {}
  for index = 1, #dependencies do package_names[index] = dependencies[index].package end
  for _, name in ipairs(find_packages.imported_targets_of(found)) do
    package_names[#package_names + 1] = name
  end
  local fetched_projects = fetched.fetched_of(config)
  for _, name in ipairs(fetched.target_names_of(fetched_projects)) do
    package_names[#package_names + 1] = name
  end

  local project_target = targets.target_of(context.project)
  local project_targets = targets.targets_of(config, languages, project_target, package_names)

  local build_type = config.buildType
  if build_type ~= nil then
    if type(build_type) ~= "string" then
      error('"buildType" must be a string such as "Debug", not a ' .. type(build_type), 0)
    end
  end

  local generator = config.generator
  if generator ~= nil and type(generator) ~= "string" then
    error('"generator" must be a string, not a ' .. type(generator), 0)
  end

  local compiler = values.scalar_version(config.compiler, "compiler")
  -- Refused rather than resolved in the plugin's favour: Ninja is the only
  -- generator that both honours CMAKE_C_COMPILER and needs no build program
  -- the host must supply, so there is no generator left to honour. Visual
  -- Studio accepts the variable and silently compiles with MSVC instead, which
  -- is the defect this whole key exists around.
  if compiler ~= nil and generator ~= nil then
    error('"compiler" provisions a compiler and drives it with Ninja, so it cannot also honour'
          .. ' "generator": CMake\'s Visual Studio generator ignores the compiler it is given,'
          .. ' and the others need a build program this plugin does not provision.'
          .. ' Remove one of the two keys', 0)
  end
  -- The provisioned clang++ links libc++ and libunwind out of the toolchain's
  -- own directory, so the binary runs only where that directory is. Refused
  -- until someone decides whether this plugin may link them statically, which
  -- changes what the user's artifact is.
  if compiler ~= nil and compiles(languages, "c++") then
    error('"compiler" cannot be used with C++: the provisioned clang++ links its C++'
          .. ' runtime from inside daukle\'s cache, so the binary it produces does not start'
          .. ' anywhere else. Use language "c", or drop "compiler" and build with the'
          .. ' host\'s compiler', 0)
  end

  local configure_args = values.string_list(config.configureArgs, "configureArgs", "arguments",
                                            "argument")
  refuse_a_runtime_directory(configure_args, project_targets)

  local cmake_version = version_of(context)
  return {
    version = cmake_version,
    minimum_required = minimum_required_of(config.minimumRequired, cmake_version),
    languages = cmake_languages_of(languages),
    cmake_language = cmake_words_of(languages),
    project_name = project_target,
    -- core accepts only major.minor.patch, which is already what project(VERSION) takes
    project_version = context.version,
    targets = project_targets,
    default = targets.default_target(config, project_targets),
    buildType = build_type or "Debug",
    generator = generator,
    compiler = compiler,
    configureArgs = configure_args,
    buildArgs = values.string_list(config.buildArgs, "buildArgs", "arguments", "argument"),
    runArgs = values.string_list(config.runArgs, "runArgs", "arguments", "argument"),
    tests = tests.tests_of(config, project_targets),
    runTargets = run_targets.run_targets_of(config, project_targets),
    dashboard = dashboard_of(config.dashboard),
    writtenFiles = written_files_of(config.writtenFiles),
    testArgs = values.string_list(config.testArgs, "testArgs", "arguments", "argument"),
    dependencies = dependencies,
    findPackages = found,
    fetched = fetched_projects,
    root = context.root,
  }
end

return { read = read, task_name_of = targets.task_name_of, task_targets = targets.task_targets,
         TEST_TASK = tests.TEST_TASK }
