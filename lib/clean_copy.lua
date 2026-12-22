local plan = daukle.require("lib/plan")

--- What `daukle migrate` leaves for the proof, and what the proof writes, in the read's build directory.
local DIRECTORY = "clean-copy"
local MOVED, LEFT, BUILT = DIRECTORY .. "/moved.txt", DIRECTORY .. "/left.txt", DIRECTORY .. "/built.txt"
local CARRIED, UNTRACKED = DIRECTORY .. "/carried.txt", DIRECTORY .. "/untracked.txt"
local TRACKED, DELETED, SCRIPT = DIRECTORY .. "/tracked.txt", DIRECTORY .. "/deleted.txt", DIRECTORY .. "/copy.cmake"
local NEW_RESULTS, OLD_RESULTS = DIRECTORY .. "/new.xml", DIRECTORY .. "/old.xml"

--- Names the copy, in the derived directory, where the next migration finds one a killed migration left.
local PLACE = "clean-copy.txt"

--- @implNote written as a script because the copy lies outside the project, which is as far as core lets a plugin
--- reach. A list of paths goes through `tar --files-from`, since a CMake list splits a name at a `;`. git answers
--- what a fresh clone holds only for a project whose own CMake files it tracks: a project below an unrelated tree is
--- no part of it. git also says which tracked files are gone, because on Windows core lists names in the ANSI code
--- page and git in UTF-8.
local SCRIPT_TEXT = [[
cmake_minimum_required(VERSION 3.20)

function(find_repository result)
  set(directory "${ROOT}")
  while(TRUE)
    if(EXISTS "${directory}/.git")
      set(${result} TRUE PARENT_SCOPE)
      return()
    endif()
    get_filename_component(parent "${directory}" DIRECTORY)
    if(parent STREQUAL directory)
      set(${result} FALSE PARENT_SCOPE)
      return()
    endif()
    set(directory "${parent}")
  endwhile()
endfunction()

function(say_git_did_not_answer why)
  message(NOTICE "daukle migrate: ${why}, so the clean copy holds every file of the project, "
                 "not only what a fresh clone would")
endfunction()

function(list_files)
  find_repository(in_a_repository)
  if(NOT in_a_repository)
    return()
  endif()
  find_program(GIT git)
  if(NOT GIT)
    say_git_did_not_answer("git was not found")
    return()
  endif()
  set(ask "${GIT}" -C "${ROOT}" -c core.quotepath=off ls-files)
  execute_process(COMMAND ${ask} OUTPUT_FILE "${HERE}/tracked.txt" RESULT_VARIABLE code ERROR_VARIABLE said)
  if(NOT code EQUAL 0)
    string(REGEX REPLACE "[\r\n].*" "" said "${said}")
    say_git_did_not_answer("git does not answer for this project (${said})")
    file(WRITE "${HERE}/tracked.txt" "")
    return()
  endif()
  execute_process(COMMAND ${ask} --error-unmatch -- "${LISTFILE}" RESULT_VARIABLE code OUTPUT_QUIET ERROR_QUIET)
  if(NOT code EQUAL 0)
    say_git_did_not_answer("git does not track ${LISTFILE}")
    file(WRITE "${HERE}/tracked.txt" "")
    return()
  endif()
  execute_process(COMMAND ${ask} --deleted OUTPUT_FILE "${HERE}/deleted.txt")
  execute_process(COMMAND ${ask} --others OUTPUT_FILE "${HERE}/untracked.txt")
endfunction()

function(copy_files)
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
  file(WRITE "${PLACE}" "${copy}")
  set(archive "${HERE}/project.tar")
  execute_process(COMMAND "${CMAKE_COMMAND}" -E tar cf "${archive}" "--files-from=${HERE}/carried.txt"
                  WORKING_DIRECTORY "${ROOT}" RESULT_VARIABLE code)
  if(code EQUAL 0)
    execute_process(COMMAND "${CMAKE_COMMAND}" -E tar xf "${archive}" WORKING_DIRECTORY "${copy}"
                    RESULT_VARIABLE code)
  endif()
  file(REMOVE "${archive}")
  if(NOT code EQUAL 0)
    message(FATAL_ERROR "the files of the project could not be copied to ${copy}")
  endif()
  file(MAKE_DIRECTORY "${copy}/${DERIVED}")
  file(COPY_FILE "${ROOT}/${DERIVED}/CMakeLists.txt" "${copy}/${DERIVED}/CMakeLists.txt")
endfunction()

if(STEP STREQUAL "list")
  list_files()
else()
  copy_files()
endif()
]]

--- Where daukle keeps what it makes, which no copy holds.
local DERIVED_ROOT = "build/daukle/"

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
           "-DPLACE=" .. proof.root .. "/" .. proof.derived .. "/" .. PLACE,
           "-DDERIVED=" .. proof.derived, "-DLISTFILE=" .. (proof.moved[1] or "CMakeLists.txt"),
           "-P", proof.read_dir_name .. "/" .. SCRIPT }
end

--- The files of the project a fresh clone would hold, or every one of them when git does not say; and what git does
--- not track, nil when it does not say.
--- @implNote git quotes a name holding a quote or a control character, so such a file is left out and what needs it
--- fails.
local function kept_files(proof)
  for _, path in ipairs({ TRACKED, DELETED, UNTRACKED }) do
    daukle.write{ path = proof.read_dir_name .. "/" .. path, text = "" }
  end
  daukle.exec(proof.cmake, script_arguments(proof, "list"))
  local tracked = read_lines(proof.read_dir, TRACKED)
  if #tracked == 0 then return add_project_files(".", {}), nil end
  local deleted, kept, untracked = set_of(read_lines(proof.read_dir, DELETED)), {}, {}
  for _, path in ipairs(tracked) do
    if not deleted[path] and string.sub(path, 1, 1) ~= '"' then kept[#kept + 1] = path end
  end
  if not set_of(tracked)["daukle.toml"] then kept[#kept + 1] = "daukle.toml" end
  for _, path in ipairs(read_lines(proof.read_dir, UNTRACKED)) do
    if string.sub(path, 1, #DERIVED_ROOT) ~= DERIVED_ROOT then untracked[#untracked + 1] = path end
  end
  return kept, untracked
end

--- A path as `tar --files-from` reads it, which takes a line starting with `-` for an option.
local function tar_line(path)
  return (string.sub(path, 1, 1) == "-" and "--add-file=" or "") .. path
end

--- Lists what the project keeps for the copy.
--- @return the files, and what git does not track, nil when it does not say
local function carried_files(proof)
  daukle.write{ path = proof.read_dir_name .. "/" .. SCRIPT, text = SCRIPT_TEXT }
  local kept, untracked = kept_files(proof)
  local moved, carried, lines = set_of(proof.moved), {}, {}
  for _, path in ipairs(kept) do
    if not moved[path] and string.sub(path, 1, #DERIVED_ROOT) ~= DERIVED_ROOT then
      carried[#carried + 1] = path
      lines[#lines + 1] = tar_line(path)
    end
  end
  daukle.write{ path = proof.read_dir_name .. "/" .. CARRIED, text = text_of(lines) }
  return carried, untracked
end

--- Removes the copy the derived directory names, if there is one.
--- @implNote only a directory of the name `copy_files` gives is removed, whatever the file says.
--- @param derived relative to the directory `migrate` runs in
local function remove_copy(cmake, derived)
  local copy = plan.read_if_present(derived .. "/" .. PLACE) or ""
  if string.match(copy, "/daukle%-[a-z0-9]+$") == nil then return end
  daukle.exec(cmake, { "-E", "rm", "-rf", copy }, { check = false })
  daukle.write{ path = PLACE, text = "" }
end

--- Copies the listed files to a new directory, and returns it, or nil when that failed.
local function copied(proof)
  if daukle.exec(proof.cmake, script_arguments(proof, "copy"), { check = false }).code ~= 0 then return nil end
  return plan.read_if_present(proof.derived .. "/" .. PLACE)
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

local function run_tests(proof, build, results)
  daukle.write{ path = proof.read_dir_name .. "/" .. results, text = "" }
  local arguments = { "--test-dir", build, "-C", proof.configuration, "--output-on-failure", "--output-junit",
                      proof.root .. "/" .. proof.read_dir .. "/" .. results }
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

--- The tests of these that pass in the old project, nil when it does not build.
--- @implNote every test runs, because one may need what an earlier one left.
local function passing_before(proof, names)
  local built = daukle.exec(proof.cmake, { "--build", proof.read_dir_name, "--config", proof.old_configuration },
                            { check = false })
  if built.code ~= 0 then return nil end
  local before = {}
  local results = run_tests(proof, proof.read_dir_name, OLD_RESULTS)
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

local GIT_WHY = "which git does not track, so a fresh clone lacks it"

--- What a failing test or build could not find, as the end of a sentence, else nil.
--- @implNote a built file counts by its whole path in a directory alone, because its name is any program's.
local function what_is_missing(proof, untracked, text)
  local kinds = {
    { paths = read_lines(proof.read_dir, LEFT), why = "which only the old configure makes" },
    { paths = in_a_directory(read_lines(proof.read_dir, BUILT)), is_named_whole = true,
      why = "where only the old build puts it" },
    { paths = proof.moved, why = "a CMake file the migration removes" },
    { paths = untracked or {}, why = GIT_WHY },
  }
  for _, spelling in ipairs({ whole, file_name_of }) do
    local path, kind = longest_named(kinds, spelling, text)
    if path ~= nil then return string.format('it names "%s", %s', path, kind.why) end
  end
  return nil
end

--- Why the copy lacks a source of the manifest, else nil.
--- @implNote the generated build finds its sources with `file(GLOB)`, which leaves out a missing one without a word. A
--- glob the manifest itself holds names no one file. Compared in lower case, because some disks fold it.
--- @param sources relative to the directory `migrate` runs in
local function missing_source_why(sources, carried, untracked)
  local present = {}
  for _, path in ipairs(carried) do present[string.lower(path)] = true end
  local tracked_nowhere = set_of(untracked or {})
  for _, source in ipairs(sources) do
    if string.find(source, "[%*%?%[]") == nil and not present[string.lower(source)] then
      return string.format('lacks the source "%s"%s', source, tracked_nowhere[source] and ", " .. GIT_WHY or "")
    end
  end
  return nil
end

local function error_lines_of(output)
  local lines = {}
  for _, line in ipairs(lines_of(output)) do
    if string.find(line, "[Ee][Rr][Rr][Oo][Rr]") ~= nil then lines[#lines + 1] = line end
  end
  return table.concat(lines, "\n")
end

--- Why the copy does not build, else nil.
--- @implNote a failed build runs again to read what it says, since a captured one shows the user nothing meanwhile.
local function build_why(proof, build, untracked)
  local arguments = { "--build", build, "--config", proof.configuration }
  if daukle.exec(proof.cmake, arguments, { check = false }).code == 0 then return nil end
  local again = daukle.exec(proof.cmake, arguments, { check = false, capture = true })
  local said = error_lines_of((again.stdout or "") .. "\n" .. (again.stderr or ""))
  local missing = what_is_missing(proof, untracked, said)
  return "does not build; " .. (missing ~= nil and missing .. "; " or "") .. "what the compiler said is above"
end

--- @implNote core ends an error after a few hundred characters, and all of the output stands above it.
local OUTPUT_SHOWN = 140

--- @implNote core keeps the manifest of a failed proof, and refuses the next migration while it is there.
local RETRY_ADVICE = "delete daukle.toml before trying again; "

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
  local unbuilt = build_why(proof, build, untracked)
  if unbuilt ~= nil or #tests == 0 then return unbuilt end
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
  return string.format('fails the test "%s"%s, which passes before the migration; %s%s%s', name,
                       #broken > 1 and string.format(" and %d more", #broken - 1) or "",
                       missing ~= nil and missing .. "; " or "", RETRY_ADVICE, start_of(output))
end

local function why_not_proved(proof, tests, sources)
  local carried, untracked = carried_files(proof)
  local lacking = missing_source_why(sources, carried, untracked)
  if lacking ~= nil then return lacking, nil end
  local copy = copied(proof)
  if copy == nil then return "could not be made; what CMake said is above", nil end
  local why = why_unproved(proof, copy, untracked, tests)
  return why, why == nil and proof.list(copy .. "/" .. proof.derived .. "/_b", copy) or nil
end

--- Builds and tests the migrated project in a new directory that holds only what the project keeps, and raises when it
--- does not do there what the project did before.
--- @implNote a test that failed before may fail after, so the old project's tests run only when one fails here.
--- @param sources every source the manifest names, relative to the directory `migrate` runs in
--- @return every test ctest lists in the copy, as it would list it in the project
local function check(proof, tests, sources)
  proof.moved = read_lines(proof.read_dir, MOVED)
  if #proof.moved == 0 then error("only daukle migrate runs this task, as the proof of a migration", 0) end
  local why, listed = why_not_proved(proof, tests, sources)
  remove_copy(proof.cmake, proof.derived)
  if why == nil then return listed end
  error("a clean copy of the migrated project " .. why
        .. (string.find(why, RETRY_ADVICE, 1, true) == nil and "; delete daukle.toml before trying again" or ""), 0)
end

return { leave = leave, check = check, remove_copy = remove_copy }
