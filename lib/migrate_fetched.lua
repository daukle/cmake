local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")

local DEPENDENCIES_ROW = "CMAKE-SURFACE.md: 6. Dependencies"
local CACHE_TYPES = { BOOL = true, STRING = true, PATH = true, FILEPATH = true }
local DIRECTORY = "fetched"

--- The `FetchContent_Declare` keywords a carried fetch may hold, each with whether it takes several values.
--- @implNote an allowlist, so `SOURCE_DIR`, `FIND_PACKAGE_ARGS`, `OVERRIDE_FIND_PACKAGE`, a `PATCH_COMMAND`
--- or `UPDATE_COMMAND`, `SVN`, `HG`, `CVS`, `DOWNLOAD_COMMAND`, `SOURCE_SUBDIR`, `SYSTEM`, `EXCLUDE_FROM_ALL` and
--- anything else block by name: each changes what is fetched or how it is built, which the entry does not carry.
local KEYWORDS = {
  URL = { many = true }, URL_HASH = {}, GIT_REPOSITORY = {}, GIT_TAG = {}, GIT_SHALLOW = {}, GIT_PROGRESS = {},
  DOWNLOAD_EXTRACT_TIMESTAMP = {}, DOWNLOAD_NO_PROGRESS = {},
}

local function is_keyword_shaped(word)
  return string.match(word, "^[A-Z][A-Z0-9_]+$") ~= nil
end

--- The declaration's keywords and their values, or nil and the first keyword that is not carried.
local function keywords_of(args)
  local found, index = {}, 1
  while index <= #args do
    local keyword = args[index]
    local shape = KEYWORDS[keyword]
    if shape == nil then return nil, keyword end
    local taken = {}
    index = index + 1
    while index <= #args and (#taken == 0 or (shape.many and not is_keyword_shaped(args[index]))) do
      taken[#taken + 1] = args[index]
      index = index + 1
    end
    found[keyword] = taken
  end
  return found
end

local function is_commit(ref)
  return string.match(ref, "^%x+$") ~= nil and (#ref == 40 or #ref == 64)
end

--- The archive url GitHub serves for a repository at a tag or a commit, else nil.
--- @implNote a tag is asked for under `refs/tags/`, because `/archive/<ref>` would take a branch of the same
--- name, and a branch moves; measured 2026-11-29, abseil's `refs/tags/20250512.1` archive is byte-identical
--- to `/archive/20250512.1` and its contents to the git checkout.
local function github_archive(repository, ref)
  local trimmed = string.gsub(string.gsub(repository, "/$", ""), "%.git$", "")
  local owner, name = string.match(trimmed, "^https://github%.com/([%w_%.%-]+)/([%w_%.%-]+)$")
  if owner == nil or ref == nil or string.match(ref, "^[%w_%.%-/]+$") == nil then return nil end
  local base = "https://github.com/" .. owner .. "/" .. name .. "/archive/"
  if is_commit(ref) then return base .. ref .. ".tar.gz" end
  return base .. "refs/tags/" .. ref .. ".tar.gz"
end

--- @return `{ url, sha256, expected, from_git }`, `sha256` set when the declaration pins one and `expected` the
--- `ALGO=value` it declares otherwise, or `{ why }`
local function source_of(keywords)
  if keywords.GIT_REPOSITORY ~= nil and keywords.URL ~= nil then
    return { why = "names both a URL and a GIT_REPOSITORY" }
  end
  if keywords.GIT_REPOSITORY ~= nil then
    local repository, ref = keywords.GIT_REPOSITORY[1], (keywords.GIT_TAG or {})[1]
    if ref == nil then return { why = "names no GIT_TAG, so it fetches a branch that moves" } end
    local url = github_archive(repository, ref)
    if url == nil then
      return { why = string.format('fetches the git repository "%s", which the migration pins only on GitHub,'
                                   .. ' as the archive of a tag or a commit', repository) }
    end
    return { url = url, from_git = true }
  end
  local urls = keywords.URL or {}
  if #urls ~= 1 then return { why = "names no single URL or GIT_REPOSITORY" } end
  local declared = (keywords.URL_HASH or {})[1]
  local algorithm, digest = string.match(declared or "", "^(%w+)=(%x+)$")
  if algorithm ~= nil and string.upper(algorithm) == "SHA256" and #digest == 64 then
    return { url = urls[1], sha256 = string.lower(digest) }
  end
  if declared ~= nil and algorithm == nil then return { why = 'declares URL_HASH "' .. declared .. '"' } end
  return { url = urls[1], expected = declared }
end

local function base_name_of(url)
  return string.match((string.gsub(url, "[?#].*$", "")), "([^/]+)$")
end

--- The archive the read's own FetchContent downloaded for a url, relative to the directory `migrate` runs in.
local function downloaded_by_the_read(directory, wanted)
  for _, entry in ipairs(daukle.list(directory) or {}) do
    local path = directory .. "/" .. entry.name
    if entry.kind == "directory" then
      local found = downloaded_by_the_read(path, wanted)
      if found ~= nil then return found end
    elseif entry.name == wanted then
      return path
    end
  end
  return nil
end

--- The checks that an archive's entries all land inside the directory it is extracted to.
local ENTRY_CHECKS = [[
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar tf "${archive}" OUTPUT_VARIABLE names RESULT_VARIABLE code)
execute_process(COMMAND "${CMAKE_COMMAND}" -E tar tvf "${archive}" OUTPUT_VARIABLE listing)
if(NOT code EQUAL 0)
  file(WRITE "${result}" "error is not an archive the migration can list")
  return()
endif()
string(REPLACE "\n" ";" entries "${names}")
foreach(entry IN LISTS entries)
  if(entry MATCHES "^/" OR entry MATCHES "^[A-Za-z]:" OR entry MATCHES "(^|/)\\.\\.(/|$)")
    file(WRITE "${result}" "error holds the entry ${entry}, which lands outside the directory it is extracted to")
    return()
  endif()
endforeach()
if("\n${listing}" MATCHES "\n[lh]")
  file(WRITE "${result}" "error holds a link, which the migration does not extract")
  return()
endif()
]]

--- The comparison of the archive's files with the blobs the read's checkout committed, by path and blob id.
--- @implNote `hash-object --stdin-paths` takes a relative path from the top of whatever repository encloses
--- its directory, and the migrated project is usually one, so every path is given absolute and git runs in
--- the read's checkout, the same repository `ls-files` reads.
local BLOB_COMPARISON = [[
execute_process(COMMAND git -C "${checked_out}" ls-files -s OUTPUT_VARIABLE index RESULT_VARIABLE code)
if(NOT code EQUAL 0)
  file(WRITE "${result}" "error was not checked out where the migration can read its index")
  return()
endif()
string(REGEX REPLACE "[0-7]+ ([0-9a-f]+) [0-9]+\t([^\n]*)\n" "\\2 \\1;" in_checkout "${index}")
list(REMOVE_ITEM in_checkout "")
list(SORT in_checkout)
file(GLOB_RECURSE files RELATIVE "${extracted_root}" "${extracted_root}/*")
list(SORT files)
list(TRANSFORM files PREPEND "${extracted_root}/" OUTPUT_VARIABLE absolute_files)
string(REPLACE ";" "\n" paths "${absolute_files}")
file(WRITE "${extracted_root}.paths" "${paths}\n")
execute_process(COMMAND git -C "${checked_out}" hash-object --no-filters --stdin-paths
                INPUT_FILE "${extracted_root}.paths" OUTPUT_VARIABLE ids RESULT_VARIABLE code
                OUTPUT_STRIP_TRAILING_WHITESPACE)
if(NOT code EQUAL 0)
  file(WRITE "${result}" "error could not be hashed by git: hash-object exited ${code}")
  return()
endif()
string(REPLACE "\n" ";" ids "${ids}")
set(in_archive "")
foreach(file id IN ZIP_LISTS files ids)
  list(APPEND in_archive "${file} ${id}")
endforeach()
list(SORT in_archive)
if(NOT "${in_archive}" STREQUAL "${in_checkout}")
  file(WRITE "${result}" "error holds other files than the commit the read checked out")
  return()
endif()
]]

--- @implNote compared by git blob id rather than bytes, because a checkout on Windows with git's default
--- `core.autocrlf=true` writes CRLF where the archive, like the commit, holds LF; so a submodule or an
--- `export-ignore` path GitHub leaves out of the archive blocks, and a line ending does not.
local function comparison_lines(name, checked_out)
  local extracted = "${CMAKE_CURRENT_LIST_DIR}/" .. name .. ".extracted"
  local lines = { string.format('set(checked_out "%s")', checked_out) }
  for line in string.gmatch(ENTRY_CHECKS, "[^\n]+") do lines[#lines + 1] = line end
  for _, line in ipairs({
    string.format('file(REMOVE_RECURSE "%s")', extracted),
    string.format('file(ARCHIVE_EXTRACT INPUT "${archive}" DESTINATION "%s")', extracted),
    string.format('file(GLOB top LIST_DIRECTORIES true "%s/*")', extracted),
    "list(LENGTH top count)",
    'if(count EQUAL 1 AND IS_DIRECTORY "${top}")',
    '  set(extracted_root "${top}")',
    "else()",
    string.format('  set(extracted_root "%s")', extracted),
    "endif()",
  }) do lines[#lines + 1] = line end
  for line in string.gmatch(BLOB_COMPARISON, "[^\n]+") do lines[#lines + 1] = line end
  return lines
end

--- The script that hashes one archive, downloading it first when the read left none, and writes `ok <digest>`
--- or `error <message>` beside itself.
--- @param how `{ name, local_file, download, expected, checked_out }`
local function digest_script(how)
  local lines = {
    "cmake_policy(VERSION 3.20)",
    string.format('set(result "${CMAKE_CURRENT_LIST_DIR}/%s.result")', how.name),
    'file(REMOVE "${result}")',
  }
  if how.local_file ~= nil then
    lines[#lines + 1] = string.format('set(archive "%s")', how.local_file)
  else
    lines[#lines + 1] = string.format('set(archive "${CMAKE_CURRENT_LIST_DIR}/%s.archive")', how.name)
    local expected = how.expected ~= nil and string.format(' EXPECTED_HASH "%s"', how.expected) or ""
    lines[#lines + 1] = string.format('file(DOWNLOAD "%s" "${archive}" STATUS status%s)', how.download, expected)
    lines[#lines + 1] = "list(GET status 0 code)"
    lines[#lines + 1] = "if(NOT code EQUAL 0)"
    lines[#lines + 1] = "  list(GET status 1 message)"
    lines[#lines + 1] = '  file(WRITE "${result}" "error ${message}")'
    lines[#lines + 1] = "  return()"
    lines[#lines + 1] = "endif()"
  end
  lines[#lines + 1] = 'if(IS_DIRECTORY "${archive}" OR NOT EXISTS "${archive}")'
  lines[#lines + 1] = '  file(WRITE "${result}" "error names no file")'
  lines[#lines + 1] = "  return()"
  lines[#lines + 1] = "endif()"
  if how.checked_out ~= nil then
    for _, line in ipairs(comparison_lines(how.name, how.checked_out)) do lines[#lines + 1] = line end
  end
  lines[#lines + 1] = 'file(SHA256 "${archive}" digest)'
  lines[#lines + 1] = 'file(WRITE "${result}" "ok ${digest}")'
  return table.concat(lines, "\n") .. "\n"
end

--- The SHA-256 of the bytes the read fetched, or nil and why not.
--- @implNote hashed from what the read itself used when it is on disk, a local archive or the one the read's
--- FetchContent downloaded, so the pin is the read's bytes; otherwise downloaded once, checked against the
--- declared hash, and for a git source compared with the read's checkout.
--- @param place `{ cmake, derived, read_dir, build, run_root }`: the provisioned cmake, the instance's derived
--- directory and the read's build directory relative to the directory `migrate` runs in, the read's absolute
--- build directory, and the absolute directory `migrate` runs in
local function pinned_digest(source, key, place)
  local how = { name = key, expected = source.expected }
  if plan.is_absolute(source.url) then
    how.local_file = source.url
  else
    local deps = place.read_dir .. "/_deps/" .. key
    how.local_file = downloaded_by_the_read(deps .. "-subbuild", base_name_of(source.url))
                     or downloaded_by_the_read(deps .. "-tmp", base_name_of(source.url))
    how.download = source.url
    if source.from_git then
      how.local_file = nil
      how.checked_out = place.build .. "/_deps/" .. key .. "-src"
    end
  end
  if how.local_file ~= nil and not plan.is_absolute(how.local_file) then
    how.local_file = place.run_root .. "/" .. how.local_file
  end
  daukle.write{ path = DIRECTORY .. "/" .. key .. ".cmake", text = digest_script(how) }
  local directory = place.derived .. "/" .. DIRECTORY
  daukle.exec(place.cmake, { "-P", directory .. "/" .. key .. ".cmake" }, { cwd = ".", capture = true, check = false })
  local result = plan.read_if_present(directory .. "/" .. key .. ".result") or ""
  local digest = string.match(result, "^ok (%x+)%s*$")
  if digest ~= nil and #digest == 64 then return string.lower(digest) end
  return nil, string.format('could not be pinned from "%s": %s', source.url,
                            string.match(result, "^error (.*)$") or "the digest script wrote no result")
end

--- One variable `set()` or `unset()` leaves, as `{ name, value, cache_type }` with a nil value for one it
--- removes, or nil for one that sets nothing in this scope.
local function variable_of(set)
  local args = set.args
  if set.unset then return { name = args[1] } end
  local values_of, cache_type = {}, nil
  for index = 2, #args do
    if args[index] == "PARENT_SCOPE" then return nil end
    if args[index] == "CACHE" then
      cache_type = args[index + 1]
      break
    end
    values_of[#values_of + 1] = args[index]
  end
  if #values_of == 0 then return { name = args[1] } end
  return { name = args[1], value = table.concat(values_of, ";"), cache_type = cache_type }
end

--- The project's own variables the fetched project reads, each as its last `set()` before the call left it.
--- @implNote a variable is carried when the fetched project's own calls spell its name, as `${NAME}` or a
--- bare word, and it was set in the scope the `FetchContent_MakeAvailable` ran in; anything this misses the
--- proof reports, through the targets and the files the fetched project writes.
local function variables_before(fetch, made_available, reads)
  local by_name = {}
  for _, set in ipairs(fetch.sets) do
    if set.order < made_available.order and set.scope == made_available.scope and reads[set.args[1]] then
      local variable = variable_of(set)
      if variable ~= nil then
        variable.where = set.where
        by_name[variable.name] = variable.value ~= nil and variable or nil
      end
    end
  end
  return by_name
end

--- Where `string(<mode>)` names the variable it writes, by mode; `last` for the final argument.
local STRING_OUTPUTS = {
  APPEND = 2, PREPEND = 2, CONCAT = 2, JSON = 2, TIMESTAMP = 2, UUID = 2, MD5 = 2, SHA1 = 2, SHA224 = 2,
  SHA256 = 2, SHA384 = 2, SHA512 = 2, SHA3_224 = 2, SHA3_256 = 2, SHA3_384 = 2, SHA3_512 = 2, JOIN = 3,
  CONFIGURE = 3, TOLOWER = 3, TOUPPER = 3, LENGTH = 3, STRIP = 3, GENEX_STRIP = 3, MAKE_C_IDENTIFIER = 3,
  HEX = 3, REPLACE = 4, FIND = 4, REPEAT = 4, SUBSTRING = 5, COMPARE = 5, ASCII = "last", RANDOM = "last",
}

--- The `list(<mode>)` modes that change the list they name rather than writing an output variable last.
local LIST_CHANGES = {
  APPEND = true, PREPEND = true, INSERT = true, REMOVE_ITEM = true, REMOVE_AT = true, REMOVE_DUPLICATES = true,
  POP_BACK = true, POP_FRONT = true, REVERSE = true, SORT = true, FILTER = true, TRANSFORM = true,
}

local function argument_at(args, position)
  if position == "last" then return args[#args] end
  return args[position]
end

local function list_writes(args)
  if args[1] == "POP_BACK" or args[1] == "POP_FRONT" then
    local names = {}
    for index = 2, #args do names[#names + 1] = args[index] end
    return names
  end
  if args[1] == "TRANSFORM" then
    for index = 3, #args - 1 do
      if args[index] == "OUTPUT_VARIABLE" then return { args[index + 1] } end
    end
    return { args[2] }
  end
  return { LIST_CHANGES[args[1] or ""] and args[2] or args[#args] }
end

local function touched_names(touch)
  local args = touch.args
  if touch.command == "option" or touch.command == "cmake_dependent_option" then return { args[1] } end
  if touch.command == "list" then return list_writes(args) end
  if args[1] == "REGEX" then return { args[2] == "REPLACE" and args[5] or args[4] } end
  local position = STRING_OUTPUTS[args[1] or ""]
  return { position ~= nil and argument_at(args, position) or nil }
end

--- Why the project changes a variable the fetched project reads other than by `set`, before the call, or nil.
local function touched_why(fetch, made_available, reads)
  for _, touch in ipairs(fetch.touches) do
    for _, name in ipairs(touch.order < made_available.order and touched_names(touch) or {}) do
      if reads[name] then
        return string.format("is read with %s, which %s changes with %s(), and the migration carries only"
                             .. " set()", name, touch.where, touch.command), touch.where
      end
    end
  end
  return nil
end

--- The manifest's `variables` and `cacheVariables` of one fetch, or nil and why one cannot be carried.
local function manifest_variables(by_name)
  local normal, cache = {}, {}
  for name, variable in pairs(by_name) do
    if values.escapes_a_quoted_argument(variable.value) then
      return nil, string.format('is read with %s, which %s sets to "%s", holding a character daukle/cmake'
                                .. ' refuses in a generated file', name, variable.where, variable.value)
    end
    if variable.cache_type == nil then
      normal[name] = variable.value
    elseif CACHE_TYPES[variable.cache_type] then
      cache[name] = { value = variable.value, type = variable.cache_type }
    else
      return nil, string.format("is read with %s, which %s caches as %s, a type daukle/cmake does not write",
                                name, variable.where, tostring(variable.cache_type))
    end
  end
  return { variables = next(normal) ~= nil and normal or nil, cacheVariables = next(cache) ~= nil and cache or nil }
end

local REFUSED_DIRECTORY_COMMANDS = { remove_definitions = true, link_libraries = true, link_directories = true }

--- @implNote only a first word orders the call's includes, while `SYSTEM` anywhere makes every include after it a
--- system one.
local ORDER_KEYWORDS = { BEFORE = true, AFTER = true }

local SETTING_OF_COMMAND = {
  add_compile_options = "compileOptions", add_link_options = "linkOptions", add_compile_definitions = "defines",
}

--- @implNote along the directories `add_subdirectory` added, not their paths: a sibling `a` of `a/b` is no
--- ancestor of it, and `add_subdirectory(../shared bin)` adds a child.
local function inherits_from(parents, directory, ancestor)
  while directory ~= nil do
    if directory == ancestor then return true end
    directory = parents[directory]
  end
  return false
end

local function words_of(args)
  local words = {}
  for _, argument in ipairs(args) do
    for word in string.gmatch(argument, "[^;]+") do words[#words + 1] = word end
  end
  return words
end

--- The definition an `add_definitions` word adds to `COMPILE_DEFINITIONS`, else nil for a word CMake keeps as a flag.
--- @implNote CMake's own test: `-D` or `/D`, a C identifier, then nothing or `=`.
local function definition_of_flag(word)
  local define = string.match(word, "^[-/]D([%a_].*)$")
  if define == nil then return nil end
  local rest = string.match(define, "^[%w_]*(.*)$")
  if rest ~= "" and string.sub(rest, 1, 1) ~= "=" then return nil end
  return define
end

local function setting_of(command, word)
  if command == "add_definitions" then
    local define = definition_of_flag(word)
    if define ~= nil then return "defines", define end
    return "defineFlags", word
  end
  if command == "add_compile_definitions" then return "defines", (string.gsub(word, "^%-D", "")) end
  return SETTING_OF_COMMAND[command], word
end

--- An include directory as the manifest spells it, false for one CMake drops, or nil and why not.
--- @implNote judged on the expanded path alone, unlike a written text's references: a directory is a path the forms
--- check, below the project, below the build, or a compiler's own, while a written text can hold anything.
local function include_of(path, call, place)
  if string.find(path, "$<", 1, true) ~= nil then
    return nil, string.format('inherits the include "%s" from %s, a generator expression daukle/cmake does not carry',
                              path, call.where)
  end
  local include = plan.build_relative(path, call.directory, place.build)
  if include ~= nil then
    include = { build = include }
  else
    include = plan.project_relative(path, call.directory, place.project)
  end
  if include == nil and (place.implicit_includes or {})[plan.absolute(path, call.directory)] then return false end
  if include == nil then
    return nil, string.format('inherits the include "%s" from %s, an include from a host package, which the'
                              .. ' migration cannot carry', path, call.where)
  end
  if values.escapes_cmake(type(include) == "table" and include.build or include) then
    return nil, string.format('inherits the include "%s" from %s, which holds a character daukle/cmake refuses in a'
                              .. ' generated file', path, call.where)
  end
  return include
end

local function add_directory_call(settings, call, place)
  if REFUSED_DIRECTORY_COMMANDS[call.command] then
    return string.format("inherits %s() from %s, which daukle/cmake does not carry", call.command, call.where)
  end
  local words = words_of(call.args)
  if call.command == "include_directories" then
    local keyword = ORDER_KEYWORDS[words[1] or ""] and words[1] or nil
    for _, word in ipairs(words) do
      if word == "SYSTEM" then keyword = keyword or word end
    end
    if keyword ~= nil then
      return string.format("inherits include_directories(%s) from %s, which daukle/cmake does not carry", keyword,
                           call.where)
    end
    for _, path in ipairs(words) do
      local include, why = include_of(path, call, place)
      if include == nil then return why end
      if include then settings.includes[#settings.includes + 1] = include end
      if type(include) == "table" then settings.include_wheres[include.build] = call.where end
    end
    return nil
  end
  for _, word in ipairs(words) do
    local key, value = setting_of(call.command, word)
    if values.escapes_cmake(value) then
      return string.format('inherits "%s" from %s() at %s, which holds a character daukle/cmake refuses in a'
                           .. ' generated file', word, call.command, call.where)
    end
    if value ~= "" then settings[key][#settings[key] + 1] = value end
  end
  return nil
end

local function includes_first_set(fetch, made_available)
  for _, set in ipairs(fetch.sets) do
    if set.args[1] == "CMAKE_INCLUDE_DIRECTORIES_BEFORE" and not set.unset and set.order < made_available.order
       and inherits_from(fetch.parents, made_available.directory, set.directory)
       and not values.is_cmake_false(set.args[2] or "") then
      return set
    end
  end
  return nil
end

--- A word of the fetched project's own `add_definitions` calls that CMake keeps as a flag, else nil.
local function own_define_flag(fetch, key)
  for _, word in ipairs(fetch.own_definitions[key] or {}) do
    if definition_of_flag(word) == nil then return word end
  end
  return nil
end

--- The directory settings in force where the project made the fetch available, as the entry's `directory`, nil
--- when there are none, or nil, why one cannot be carried and where.
--- @implNote a call counts when it ran before the make-available in its directory or an ancestor: an ancestor's
--- call that ran before it ran before the directory was added, and a directory's settings are not scoped by a
--- function or a `block()`.
--- @implNote an `add_definitions` word that is not a definition goes in front of every compile option, because CMake
--- writes a directory's define flags right after `CMAKE_<LANG>_FLAGS` and ahead of its `COMPILE_OPTIONS`: measured
--- with MSVC, `add_compile_options(/W3)`, `add_definitions(/GR- -DX=1)`, `add_compile_options(/Zc:wchar_t)` compile
--- with `-MD /GR-`, then `/W3`, then `/Zc:wchar_t`. A fetched project's own such word stays among its define flags
--- and so would come before the inherited ones, which the generated build passes as compile options, so the two
--- together block.
local function directory_settings_of(fetch, key, made_available, place)
  local settings = { includes = {}, defineFlags = {}, compileOptions = {}, defines = {}, linkOptions = {},
                     include_wheres = {} }
  local ordering = includes_first_set(fetch, made_available)
  if ordering ~= nil then
    return nil, string.format("inherits CMAKE_INCLUDE_DIRECTORIES_BEFORE from %s, which daukle/cmake does not carry",
                              ordering.where), ordering.where
  end
  for _, call in ipairs(fetch.directory_calls) do
    if call.order < made_available.order and inherits_from(fetch.parents, made_available.directory, call.directory) then
      local flags = #settings.defineFlags
      local why = add_directory_call(settings, call, place)
      if why ~= nil then return nil, why, call.where end
      settings.flag_where = settings.flag_where or (#settings.defineFlags > flags and call.where or nil)
    end
  end
  local own_flag = #settings.defineFlags > 0 and own_define_flag(fetch, key) or nil
  if own_flag ~= nil then
    return nil, string.format('inherits the define flag "%s" from %s, and its own add_definitions(%s) would come'
                              .. " before it in CMake and after it in the generated build", settings.defineFlags[1],
                              settings.flag_where, own_flag), settings.flag_where
  end
  settings.flag_where = nil
  local options = settings.defineFlags
  for _, option in ipairs(settings.compileOptions) do options[#options + 1] = option end
  settings.compileOptions, settings.defineFlags = options, {}
  local include_wheres = settings.include_wheres
  settings.include_wheres = nil
  local directory = {}
  for key, list in pairs(settings) do
    if #list > 0 then directory[key] = list end
  end
  return next(directory) ~= nil and directory or nil, nil, nil, include_wheres
end

--- Why the project's declaration is not the one FetchContent used, or nil.
local function declaration_why(fetch, key, declared)
  if declared.conflict ~= nil then
    return string.format("is declared again at %s with other arguments, and FetchContent keeps the first, which"
                         .. " a second carried declaration could not tell apart", declared.conflict)
  end
  local nested = fetch.nested_declared[key]
  if nested ~= nil and nested.order < declared.order then
    return string.format("was declared first by the fetched project %s, whose declaration FetchContent keeps", nested.by)
  end
  return nil
end

local function local_source_why(url, place)
  local path = string.gsub(string.gsub(url, "^file://", ""), "^/(%a:)", "%1")
  if not plan.is_absolute(path) then return nil end
  if plan.project_relative(path, place.project, place.project) ~= nil then
    return string.format('reads "%s" from inside the project, which a generated file may not name', url)
  end
  return nil
end

--- One fetch the project made available, as its manifest entry without `targets`, or `{ why, where }`.
local function carried_of(fetch, key, made_available, place)
  local declared = fetch.declared[key]
  if declared == nil then
    return { where = made_available.where, why = "is made available with no FetchContent_Declare the project's"
             .. " own files run" }
  end
  local conflict = declaration_why(fetch, key, declared)
  if conflict ~= nil then return { where = declared.where, why = conflict } end
  local keywords, refused_keyword = keywords_of(declared.args)
  if keywords == nil then
    return { where = declared.where, why = "declares " .. refused_keyword .. ", which daukle/cmake does not carry" }
  end
  local source = source_of(keywords)
  if source.why ~= nil then return { where = declared.where, why = source.why } end
  if values.escapes_cmake(source.url) then
    return { where = declared.where, why = string.format('fetches "%s", which holds a character daukle/cmake'
                                                         .. ' refuses in a generated file', source.url) }
  end
  local inside = local_source_why(source.url, place)
  if inside ~= nil then return { where = declared.where, why = inside } end
  local reads = fetch.reads[key] or {}
  local touched, touched_where = touched_why(fetch, made_available, reads)
  if touched ~= nil then return { where = touched_where, why = touched } end
  local variables, refused = manifest_variables(variables_before(fetch, made_available, reads))
  if variables == nil then return { where = declared.where, why = refused } end
  local directory, directory_why, directory_where, include_wheres = directory_settings_of(fetch, key, made_available,
                                                                                         place)
  if directory_why ~= nil then return { where = directory_where, why = directory_why } end
  local digest, failed = source.sha256, nil
  if digest == nil then digest, failed = pinned_digest(source, key, place) end
  if digest == nil then return { where = declared.where, why = failed } end
  return { entry = { name = declared.name, url = source.url, sha256 = digest, variables = variables.variables,
                     cacheVariables = variables.cacheVariables, directory = directory }, reads = reads,
           include_wheres = include_wheres }
end

local function value_in(entry, name)
  if entry.variables ~= nil and entry.variables[name] ~= nil then return entry.variables[name] end
  if entry.cacheVariables ~= nil and entry.cacheVariables[name] ~= nil then return entry.cacheVariables[name].value end
  return nil
end

--- The normal variables an earlier fetch left for what came after it in the original, which its block now hides.
local function left_behind(fetch, earlier)
  local names = {}
  for name in pairs(fetch.parent_sets[earlier.key] or {}) do names[#names + 1] = name end
  for _, prefix in ipairs({ earlier.entry.name, earlier.key }) do
    for _, suffix in ipairs({ "_SOURCE_DIR", "_BINARY_DIR", "_POPULATED" }) do names[#names + 1] = prefix .. suffix end
  end
  return names
end

--- Why a later fetch would read another value than the original gave it, or nil.
--- @implNote a cache variable an earlier entry sets with `FORCE` outlives that entry's block, so a later entry
--- reading the name sees it unless it carries the same name itself; a normal variable the earlier fetch set
--- for its caller, with `PARENT_SCOPE` or as FetchContent's `<name>_SOURCE_DIR`, stays inside its block.
local function disagreement_why(fetch, earlier, later)
  for _, name in ipairs(left_behind(fetch, earlier)) do
    if later.reads[name] then
      return string.format("reads %s, which the fetch of %s sets for what follows it, and its block in the"
                           .. " generated build keeps it there", name, earlier.entry.name)
    end
  end
  for name, variable in pairs(earlier.entry.cacheVariables or {}) do
    if later.reads[name] and value_in(later.entry, name) ~= variable.value then
      return string.format("reads %s, which the fetch of %s caches as \"%s\" before it, while the original gave it"
                           .. " %s", name, earlier.entry.name, variable.value,
                           value_in(later.entry, name) ~= nil and ('"' .. value_in(later.entry, name) .. '"')
                           or "no value")
    end
  end
  return nil
end

local function fetchcontent_blockers(fetch, out)
  for _, set in ipairs(fetch.sets) do
    if string.match(set.args[1], "^FETCHCONTENT_") then
      out[#out + 1] = { construct = "set(" .. set.args[1] .. ")", where = set.where, why = "changes how FetchContent"
                        .. " fetches, which a carried fetch does not declare", surface = DEPENDENCIES_ROW }
    end
  end
end

local function refuse_disagreements(fetch, out, ordered)
  for later_index, later in ipairs(ordered) do
    for earlier_index = 1, later_index - 1 do
      local why = disagreement_why(fetch, ordered[earlier_index], later)
      if why ~= nil and out.carried[later.key] ~= nil then
        out.carried[later.key] = nil
        out.refused[later.key] = { where = later.where, why = why }
      end
    end
  end
end

--- What the read's FetchContent calls amount to: each fetch the project's own files made available, carried or
--- refused, by lowercased name, the carried ones in the order they were made available, and a blocker for each
--- `FetchContent_Populate` they ran and each `FETCHCONTENT_*` variable they set.
--- @param fetch the `fetch` field `trace.scan` returned
--- @param place `{ cmake, derived, read_dir, build, run_root, project, implicit_includes }`, for a digest the
--- declaration does not give, the project root a local url may not lie in, and the set of the compilers' own
--- include directories, which an inherited include drops as CMake does
--- @return `{ carried = { [name] = entry }, order = names, refused = { [name] = { where, why } }, blockers,
--- include_wheres = { [name] = { [build directory] = where } } }`, the last naming the call each carried build
--- include of an entry's `directory` came from
local function of(fetch, place)
  local out = { carried = {}, order = {}, refused = {}, blockers = {}, include_wheres = {} }
  local ordered = {}
  for _, made_available in ipairs(fetch.made_available) do
    for _, name in ipairs(made_available.names) do
      local key = string.lower(name)
      if out.carried[key] == nil and out.refused[key] == nil then
        local result = carried_of(fetch, key, made_available, place)
        if result.entry ~= nil then
          out.carried[key] = result.entry
          out.include_wheres[key] = result.include_wheres
          out.order[#out.order + 1] = key
          ordered[#ordered + 1] = { key = key, entry = result.entry, reads = result.reads,
                                    where = made_available.where }
        else
          out.refused[key] = result
        end
      end
    end
  end
  refuse_disagreements(fetch, out, ordered)
  for _, populated in ipairs(fetch.populated) do
    out.blockers[#out.blockers + 1] = { construct = "FetchContent_Populate(" .. table.concat(populated.names, " ") .. ")",
                                        where = populated.where, why = "populates a project by hand, which"
                                        .. " daukle/cmake does not declare", surface = DEPENDENCIES_ROW }
  end
  if #fetch.made_available > 0 then fetchcontent_blockers(fetch, out.blockers) end
  return out
end

--- The `fetched` entries of the manifest in the order the project made them available, each listing the
--- targets the translation links, sorted by name.
--- @param linked `{ [name] = { [target] = true } }`, from the translation
local function manifest_entries(fetched, linked)
  local entries = {}
  for _, key in ipairs(fetched.order) do
    local carried = fetched.carried[key]
    if carried ~= nil then
      local entry, targets = {}, {}
      for field, value in pairs(carried) do entry[field] = value end
      for target in pairs(linked[key] or {}) do targets[#targets + 1] = target end
      table.sort(targets)
      if #targets > 0 then entry.targets = targets end
      entries[#entries + 1] = entry
    end
  end
  return entries
end

--- The set of carried fetches by lowercased name, which `trace.directory_state` reads as `carried_fetches`.
local function carried_names(fetched)
  local names = {}
  for key in pairs(fetched.carried) do names[key] = true end
  return names
end

return { of = of, manifest_entries = manifest_entries, carried_names = carried_names, github_archive = github_archive }
