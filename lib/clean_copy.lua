local plan = daukle.require("lib/plan")

--- What `daukle migrate` leaves for the proof, and what the proof writes, in the read's build directory.
local DIRECTORY = "clean-copy"
local MOVED, LEFT, BUILT = DIRECTORY .. "/moved.txt", DIRECTORY .. "/left.txt", DIRECTORY .. "/built.txt"
local CARRIED, UNTRACKED = DIRECTORY .. "/carried.txt", DIRECTORY .. "/untracked.txt"
local PLACE, SCRIPT, ARCHIVE = DIRECTORY .. "/place.txt", DIRECTORY .. "/copy.cmake", DIRECTORY .. "/project.tar"
local NEW_RESULTS, OLD_RESULTS = DIRECTORY .. "/new.xml", DIRECTORY .. "/old.xml"

--- @implNote written as a script because the copy lies outside the project, which is as far as core lets a plugin
--- reach. A list of paths goes through `tar --files-from`, since a CMake list splits a name at a `;`. git answers
--- what a fresh clone holds only for a project whose own CMake files it tracks: a project below an unrelated tree is
--- no part of it.
local SCRIPT_TEXT = [[
cmake_minimum_required(VERSION 3.20)
if(STEP STREQUAL "list")
  find_program(GIT git)
  if(GIT)
    execute_process(COMMAND ${GIT} -C "${ROOT}" ls-files --error-unmatch -- "${LISTFILE}"
                    RESULT_VARIABLE code OUTPUT_QUIET ERROR_QUIET)
    if(code EQUAL 0)
      execute_process(COMMAND ${GIT} -C "${ROOT}" -c core.quotepath=off ls-files OUTPUT_FILE "${HERE}/tracked.txt")
      execute_process(COMMAND ${GIT} -C "${ROOT}" -c core.quotepath=off ls-files --others
                      OUTPUT_FILE "${HERE}/untracked.txt")
    endif()
  endif()
elseif(STEP STREQUAL "copy")
  foreach(name TMPDIR TEMP TMP)
    if(NOT parent AND NOT "$ENV{${name}}" STREQUAL "")
      file(TO_CMAKE_PATH "$ENV{${name}}" parent)
    endif()
  endforeach()
  if(NOT parent)
    set(parent /tmp)
  endif()
  string(RANDOM LENGTH 8 ALPHABET abcdefghijklmnopqrstuvwxyz0123456789 suffix)
  set(copy "${parent}/daukle-${suffix}")
  file(MAKE_DIRECTORY "${copy}")
  file(REAL_PATH "${copy}" copy)
  file(WRITE "${HERE}/place.txt" "${copy}")
  execute_process(COMMAND "${CMAKE_COMMAND}" -E tar cf "${HERE}/project.tar" "--files-from=${HERE}/carried.txt"
                  WORKING_DIRECTORY "${ROOT}" COMMAND_ERROR_IS_FATAL ANY)
  execute_process(COMMAND "${CMAKE_COMMAND}" -E tar xf "${HERE}/project.tar" WORKING_DIRECTORY "${copy}"
                  COMMAND_ERROR_IS_FATAL ANY)
  file(REMOVE "${HERE}/project.tar")
  file(MAKE_DIRECTORY "${copy}/${DERIVED}")
  file(COPY_FILE "${ROOT}/${DERIVED}/CMakeLists.txt" "${copy}/${DERIVED}/CMakeLists.txt")
endif()
]]

local function lines_of(text)
  local lines = {}
  for line in string.gmatch(text or "", "[^\r\n]+") do lines[#lines + 1] = line end
  return lines
end

local function set_of(items)
  local set = {}
  for _, item in ipairs(items) do set[item] = true end
  return set
end

local function text_of(items)
  return table.concat(items, "\n") .. "\n"
end

--- Leaves what the proof needs to know of the old build.
--- @param read_dir_name the read's build directory in the derived one
--- @param moved the files the migration moves aside, relative to the directory `migrate` runs in
--- @param left the files and directories only the old configure makes, and `built` the files its targets build, both
--- relative to the old build
local function leave(read_dir_name, moved, left, built)
  for path, items in pairs({ [MOVED] = moved, [LEFT] = left, [BUILT] = built }) do
    daukle.write{ path = read_dir_name .. "/" .. path, text = text_of(items) }
  end
end

local function is_a_build_directory(entries)
  for _, entry in ipairs(entries) do
    if entry.name == "CMakeCache.txt" then return true end
  end
  return false
end

--- Every file below a directory of the project but those of a build, of git and of daukle's derived directory.
local function add_project_files(directory, files)
  local entries = daukle.list(directory) or {}
  if is_a_build_directory(entries) then return files end
  for _, entry in ipairs(entries) do
    local path = directory == "." and entry.name or (directory .. "/" .. entry.name)
    if entry.kind ~= "directory" then
      files[#files + 1] = path
    elseif entry.name ~= ".git" and path ~= "build/daukle" then
      add_project_files(path, files)
    end
  end
  return files
end

--- @implNote git still lists a tracked file that was deleted; and it quotes a name holding a quote or a control
--- character, so such a file is left out and a test that needs it fails by name.
local function without_missing(paths)
  local present, names_in = {}, {}
  for _, path in ipairs(paths) do
    local directory, name = string.match(path, "^(.*)/([^/]+)$")
    directory, name = directory or ".", name or path
    if names_in[directory] == nil then
      names_in[directory] = {}
      for _, entry in ipairs(daukle.list(directory) or {}) do names_in[directory][entry.name] = true end
    end
    if names_in[directory][name] then present[#present + 1] = path end
  end
  return present
end

local function read_lines(directory, name)
  return lines_of(plan.read_if_present(directory .. "/" .. name))
end

--- @param proof `{ cmake, ctest, configuration, old_configuration, derived, read_dir, read_dir_name, root,
--- configure }`: `root` is the directory `migrate` runs in, absolute; `derived` and `read_dir` lie relative to it,
--- `read_dir_name` relative to `derived`; `configure` is a function(source, build) that configures the generated
--- build; and `list` a function(build, copy) that lists the tests of a build of the copy
local function script_arguments(proof, step)
  return { "-DSTEP=" .. step, "-DROOT=" .. proof.root,
           "-DHERE=" .. proof.root .. "/" .. proof.read_dir .. "/" .. DIRECTORY,
           "-DDERIVED=" .. proof.derived, "-DLISTFILE=" .. (proof.moved[1] or "CMakeLists.txt"),
           "-P", proof.read_dir_name .. "/" .. SCRIPT }
end

--- Copies what the project keeps to a new directory, and returns that directory and what git does not track.
local function copied(proof)
  daukle.write{ path = proof.read_dir_name .. "/" .. SCRIPT, text = SCRIPT_TEXT }
  for _, name in ipairs({ "tracked.txt", "untracked.txt" }) do
    daukle.write{ path = proof.read_dir_name .. "/" .. DIRECTORY .. "/" .. name, text = "" }
  end
  daukle.exec(proof.cmake, script_arguments(proof, "list"))
  local tracked = read_lines(proof.read_dir, DIRECTORY .. "/tracked.txt")
  local kept = #tracked > 0 and without_missing(tracked) or add_project_files(".", {})
  local moved, carried = set_of(proof.moved), {}
  for _, path in ipairs(kept) do
    if not moved[path] and string.sub(path, 1, 13) ~= "build/daukle/" then carried[#carried + 1] = path end
  end
  if #tracked > 0 and not set_of(tracked)["daukle.toml"] then carried[#carried + 1] = "daukle.toml" end
  daukle.write{ path = proof.read_dir_name .. "/" .. CARRIED, text = text_of(carried) }
  daukle.exec(proof.cmake, script_arguments(proof, "copy"))
  return plan.read_if_present(proof.read_dir .. "/" .. PLACE), read_lines(proof.read_dir, UNTRACKED)
end

local ENTITIES = { lt = "<", gt = ">", quot = '"', apos = "'", amp = "&" }

--- Each test's outcome as ctest wrote it: `{ [name] = { passed, output } }`.
local function results_in(text)
  local results = {}
  for name, attributes, body in string.gmatch(text or "", '<testcase name="([^"]*)"([^>]*)>(.-)</testcase>') do
    local output = string.match(body, "<system%-out>(.-)</system%-out>") or ""
    results[name] = { passed = string.match(attributes, 'status="run"') ~= nil,
                      output = string.gsub(output, "&(%a+);", ENTITIES) }
  end
  return results
end

--- @param only the names of the tests to run, nil for all
local function run_tests(proof, build, results, only)
  daukle.write{ path = proof.read_dir_name .. "/" .. results, text = "" }
  local arguments = { "--test-dir", build, "-C", proof.configuration, "--output-on-failure", "--output-junit",
                      proof.root .. "/" .. proof.read_dir .. "/" .. results }
  if only ~= nil then
    arguments[#arguments + 1] = "-R"
    arguments[#arguments + 1] = "^(" .. string.gsub(table.concat(only, "|"), "%.", "\\.") .. ")$"
  end
  daukle.exec(proof.ctest, arguments, { check = false })
  return results_in(plan.read_if_present(proof.read_dir .. "/" .. results))
end

local function not_passed(names, results)
  local failing = {}
  for _, name in ipairs(names) do
    if results[name] == nil or not results[name].passed then failing[#failing + 1] = name end
  end
  return failing
end

--- The tests of these that pass in the old project, which is built only to answer this.
local function passing_before(proof, names)
  local built = daukle.exec(proof.cmake, { "--build", proof.read_dir_name, "--config", proof.old_configuration },
                            { check = false })
  if built.code ~= 0 then
    return nil
  end
  local before = {}
  local results = run_tests(proof, proof.read_dir_name, OLD_RESULTS, names)
  for _, name in ipairs(names) do
    if results[name] == nil or results[name].passed then before[#before + 1] = name end
  end
  return before
end

local function file_name_of(path)
  return string.match(path, "([^/]+)$") or path
end

--- Whether a text holds a name with nothing beside it that could be a part of one.
local function holds_name(text, name)
  local from = 1
  while true do
    local start, stop = string.find(text, name, from, true)
    if start == nil then return false end
    if string.find(string.sub(text, start - 1, start - 1), "[%w_%-]") == nil
       and string.find(string.sub(text, stop + 1, stop + 1), "[%w_%-]") == nil then return true end
    from = start + 1
  end
end

local function whole(path)
  return path
end

--- The longest path a text names in a spelling, and its kind, else nil.
--- @param spelling function(path) -> the text to look for
local function longest_named(kinds, spelling, text)
  local longest, found = nil, nil
  for _, kind in ipairs(kinds) do
    for _, path in ipairs(kind.paths) do
      local counts = spelling == whole or not kind.is_named_whole
      if counts and (longest == nil or #path > #longest) and holds_name(text, spelling(path)) then
        longest, found = path, kind
      end
    end
  end
  return longest, found
end

local function in_a_directory(paths)
  local kept = {}
  for _, path in ipairs(paths) do
    if string.find(path, "/", 1, true) ~= nil then kept[#kept + 1] = path end
  end
  return kept
end

--- What a failing test could not find, as the end of a sentence, else nil.
--- @implNote a built file counts by its whole path in a directory alone, because its name is any program's.
local function what_is_missing(proof, untracked, text)
  local kinds = {
    { paths = read_lines(proof.read_dir, LEFT), why = "which only the old configure makes" },
    { paths = in_a_directory(read_lines(proof.read_dir, BUILT)), is_named_whole = true,
      why = "where only the old build puts it" },
    { paths = proof.moved, why = "a CMake file the migration removes" },
    { paths = untracked, why = "which git does not track, so a fresh clone lacks it" },
  }
  for _, spelling in ipairs({ whole, file_name_of }) do
    local path, kind = longest_named(kinds, spelling, text)
    if path ~= nil then return string.format('it names "%s", %s', path, kind.why) end
  end
  return nil
end

--- @implNote core ends an error after a few hundred characters, and all of the output stands above it.
local OUTPUT_SHOWN = 140

local function start_of(output)
  local shown = string.gsub(string.gsub(output, "^%s+", ""), "%s+", " ")
  if shown == "" then return "it printed nothing" end
  return "it printed: " .. string.sub(shown, 1, OUTPUT_SHOWN)
end

--- Why the copy is no proof of the migration, else nil.
--- @param tests every test of the manifest, each `{ name, text }`, its text being all it is run with
local function why_unproved(proof, copy, untracked, tests)
  local build = copy .. "/" .. proof.derived .. "/_b"
  if proof.configure(copy .. "/" .. proof.derived, build).code ~= 0 then
    return "does not configure; what CMake said is above"
  end
  if daukle.exec(proof.cmake, { "--build", build, "--config", proof.configuration }, { check = false }).code ~= 0 then
    return "does not build; what the compiler said is above"
  end
  if #tests == 0 then return nil end
  local names, texts = {}, {}
  for index, test in ipairs(tests) do names[index], texts[test.name] = test.name, test.text end
  local results = run_tests(proof, build, NEW_RESULTS)
  local failing = not_passed(names, results)
  if #failing == 0 then return nil end
  local broken = passing_before(proof, failing)
  if broken == nil then return "fails tests, and the project as it was does not build, so nothing says they passed" end
  if #broken == 0 then return nil end
  local name = broken[1]
  local output = results[name] ~= nil and results[name].output or ""
  local missing = what_is_missing(proof, untracked, texts[name] .. "\n" .. output)
  return string.format('fails the test "%s"%s, which passes before the migration; %s%s', name,
                       #broken > 1 and string.format(" and %d more", #broken - 1) or "",
                       missing ~= nil and missing .. "; " or "", start_of(output))
end

--- Builds and tests the migrated project in a new directory that holds only what the project keeps, and raises when it
--- does not do there what the project did before.
--- @return every test ctest lists in the copy, as it would list it in the project
--- @implNote a test that failed before may fail after, so the old project is built and run only for the tests that
--- fail.
local function check(proof, tests)
  proof.moved = read_lines(proof.read_dir, MOVED)
  if #proof.moved == 0 then error("only daukle migrate runs this task, as the proof of a migration", 0) end
  local copy, untracked = copied(proof)
  local why = why_unproved(proof, copy, untracked, tests)
  local listed = why == nil and proof.list(copy .. "/" .. proof.derived .. "/_b", copy) or nil
  daukle.exec(proof.cmake, { "-E", "rm", "-rf", copy }, { check = false })
  if why ~= nil then error("a clean copy of the migrated project " .. why, 0) end
  return listed
end

return { leave = leave, check = check }
