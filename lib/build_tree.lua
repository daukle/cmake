local plan = daukle.require("lib/plan")
local trace = daukle.require("lib/trace")

--- The directories of a build that hold only what CMake and ctest keep for themselves.
local OWN_DIRECTORIES = { CMakeFiles = true, CMakeScripts = true, Testing = true, [".cmake"] = true }
local OWN_FILES = {
  ["CMakeCache.txt"] = true, ["cmake_install.cmake"] = true, ["CTestTestfile.cmake"] = true, Makefile = true,
  ["build.ninja"] = true, [".ninja_deps"] = true, [".ninja_log"] = true, ["DartConfiguration.tcl"] = true,
  [trace.FILE] = true,
}
local OWN_EXTENSIONS = { sln = true, slnx = true, vcxproj = true, filters = true }

local function within(directory, name)
  if directory == "" then return name end
  return directory .. "/" .. name
end

local function is_own_directory(name, depth)
  return OWN_DIRECTORIES[name] or (depth == 1 and name == "_deps") or string.match(name, "%.xcodeproj$") ~= nil
end

local function is_own_file(path)
  local name = string.match(path, "([^/]+)$") or ""
  return OWN_FILES[name] or OWN_EXTENSIONS[string.match(name, "%.([^.]+)$") or ""] or false
end

local function add_entries_below(root, directory, depth, files, empty_directories)
  local entries = daukle.list(root .. (directory ~= "" and "/" .. directory or "")) or {}
  if #entries == 0 then empty_directories[#empty_directories + 1] = directory end
  for _, entry in ipairs(entries) do
    local path = within(directory, entry.name)
    if entry.kind ~= "directory" then
      files[#files + 1] = path
    elseif not is_own_directory(entry.name, depth) then
      add_entries_below(root, path, depth + 1, files, empty_directories)
    end
  end
end

--- Every file or link the configure left in the old build that the generated build does not write, however it came
--- there, and every directory it left empty.
--- @implNote read before anything is built, so a file only a build step makes is not in it.
--- @param writes what `trace.scan` returned, with its `listings`
--- @return files, empty_directories, each sorted
local function files_left(read_dir, writes)
  local files, empty_directories = {}, {}
  add_entries_below(read_dir, "", 1, files, empty_directories)
  local left, written_again = {}, trace.written_again(writes)
  for _, path in ipairs(files) do
    if not is_own_file(path) and not written_again[path] then left[#left + 1] = path end
  end
  table.sort(left)
  table.sort(empty_directories)
  return left, empty_directories
end

--- @implNote compared in lower case, because some disks fold it and a folded comparison only ever blocks more.
local function is_at_or_below(path, directory)
  path, directory = string.lower(path), string.lower(directory)
  return directory == "" or path == directory or string.sub(path, 1, #directory + 1) == directory .. "/"
end

--- The entry a place is, or lies behind when the entry is a link or a directory, else nil.
local function entry_above(entries, place)
  for _, entry in ipairs(entries) do
    if place ~= "" and is_at_or_below(place, entry) then return entry end
  end
  return nil
end

local function first_at_or_below(paths, directory, counts)
  for _, path in ipairs(paths) do
    if is_at_or_below(path, directory) and (counts == nil or counts(path)) then return path end
  end
  return nil
end

--- The build-relative place of every file a target builds, sorted, each with its target's name.
local function built_files(reply)
  local files, owners = {}, {}
  for name, target in pairs(reply.targets) do
    for _, artifact in ipairs(target.type ~= "OBJECT_LIBRARY" and target.artifacts or {}) do
      local path = plan.build_relative(artifact.path, reply.build_root, reply.build_root)
      if path ~= nil then
        files[#files + 1] = path
        owners[path] = name
      end
    end
  end
  table.sort(files)
  return files, owners
end

local function own_directory_in(path)
  local depth = 0
  for segment in string.gmatch(path, "[^/]+") do
    depth = depth + 1
    if is_own_directory(segment, depth) then return segment end
  end
  return nil
end

local WRITE_ADVICE = "; keep it as a file of the project, or have the test write it"

local function built_file_why(built, owners, place)
  local file = first_at_or_below(built, place)
  if file == nil then return nil end
  return string.format('holds "%s", which the target %s builds and the generated build may place elsewhere; name'
                       .. " the file with $<TARGET_FILE:%s>", file, owners[file], owners[file])
end

--- Why the generated build does not hold what a place of the old build held, as the end of a sentence, else nil.
--- @param place build-relative, "" for the build itself
--- @param understood `{ left, empty_directories, reply, writes }`
local function why_not_the_same(place, understood)
  local fetched = plan.fetched_place_of(place)
  if fetched ~= nil and (understood.writes.carried_fetches or {})[fetched] then return nil end
  if is_own_file(place) or own_directory_in(place) ~= nil then
    return "CMake keeps for itself in each build; have the test use a file of its own"
  end
  local above = entry_above(understood.left, place)
  if above ~= nil and #above == #place then
    return "the configure writes and the generated build does not" .. WRITE_ADVICE
  elseif above ~= nil then
    return string.format('lies behind "%s", which the configure makes and the generated build does not%s', above,
                         WRITE_ADVICE)
  end
  local directory = entry_above(understood.empty_directories, place)
  if directory ~= nil then
    return string.format('needs the directory "%s", which the configure makes and the generated build does not; have'
                         .. " the test make it", directory)
  end
  local left = first_at_or_below(understood.left, place)
  if left ~= nil then
    return string.format('holds "%s", a file the configure writes and the generated build does not%s', left,
                         WRITE_ADVICE)
  end
  local built, owners = built_files(understood.reply)
  return built_file_why(built, owners, place)
end

--- Whether a directory is one `add_subdirectory` or the project itself gives its targets and tests.
local function is_a_listfiles_directory(place, reply)
  for _, directory in ipairs(reply.directories) do
    local path = plan.build_relative(directory.build, reply.build_root, reply.build_root)
    if path == place or (path == "." and place == "") then return true end
  end
  return false
end

--- Why a directory of the build is where only the old build puts a target's file, as the end of a sentence, else nil.
--- @implNote ctest runs every test in its listfile's directory, which on some generators also holds the programs, so
--- a program there is no sign that the test opens it.
local function why_not_beside_a_target(place, understood)
  if is_a_listfiles_directory(place, understood.reply) then return nil end
  local built, owners = built_files(understood.reply)
  return built_file_why(built, owners, place)
end

--- Why a program run in a directory of the build may miss a file there, as the end of a sentence, else nil.
--- @implNote no program reads a package's own `.cmake` or `.pc` file.
local function why_not_run_in(place, understood)
  local left = first_at_or_below(understood.left, place, function(path) return not trace.is_unread_file(path) end)
  if left ~= nil then
    return string.format('holds "%s", a file the configure writes and the generated build does not; run it in a'
                         .. " directory of its own, or keep the file in the project", left)
  end
  return why_not_beside_a_target(place, understood)
end

return { files_left = files_left, built_files = built_files, why_not_the_same = why_not_the_same,
         why_not_run_in = why_not_run_in, why_not_beside_a_target = why_not_beside_a_target }
