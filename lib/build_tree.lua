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

local function add_files_below(root, directory, depth, files)
  for _, entry in ipairs(daukle.list(root .. (directory ~= "" and "/" .. directory or "")) or {}) do
    local path = within(directory, entry.name)
    if entry.kind ~= "directory" then
      files[#files + 1] = path
    elseif not is_own_directory(entry.name, depth) then
      add_files_below(root, path, depth + 1, files)
    end
  end
  return files
end

--- Every file the configure left in the old build that the generated build does not write, however it came there.
--- @implNote read before anything is built, so a file only a build step makes is not in it.
--- @param writes what `trace.scan` returned, with its `listings`
local function files_left(read_dir, writes)
  local left, written_again = {}, trace.written_again(writes)
  for _, path in ipairs(add_files_below(read_dir, "", 1, {})) do
    if not is_own_file(path) and not written_again[path] then left[#left + 1] = path end
  end
  table.sort(left)
  return left
end

local function is_at_or_below(path, directory)
  return directory == "" or path == directory or string.sub(path, 1, #directory + 1) == directory .. "/"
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

--- Why the generated build does not hold what a place of the old build held, as the end of a sentence, else nil.
--- @param place build-relative, "" for the build itself
--- @param understood `{ left, reply, writes }`
local function why_not_the_same(place, understood)
  local fetched = plan.fetched_place_of(place)
  if fetched ~= nil and (understood.writes.carried_fetches or {})[fetched] then return nil end
  if is_own_file(place) or own_directory_in(place) ~= nil then
    return "CMake keeps for itself in each build; have the test use a file of its own"
  end
  local left = first_at_or_below(understood.left, place)
  if left == place then return "the configure writes and the generated build does not" .. WRITE_ADVICE end
  if left ~= nil then
    return string.format('holds "%s", a file the configure writes and the generated build does not%s', left,
                         WRITE_ADVICE)
  end
  local built, owners = built_files(understood.reply)
  local file = first_at_or_below(built, place)
  if file == nil then return nil end
  return string.format('holds "%s", which the target %s builds and the generated build may place elsewhere; name'
                       .. " the file with $<TARGET_FILE:%s>", file, owners[file], owners[file])
end

--- Whether a directory is one `add_subdirectory` or the project itself gives its targets and tests.
local function is_a_listfiles_directory(place, reply)
  for _, directory in ipairs(reply.directories) do
    local path = plan.build_relative(directory.build, reply.build_root, reply.build_root)
    if path == place or (path == "." and place == "") then return true end
  end
  return false
end

--- Why a program run in a directory of the build may miss a file there, as the end of a sentence, else nil.
--- @implNote ctest runs every test in its listfile's directory, which on some generators also holds the programs, so
--- a program there is no sign that the test opens it. No program reads a package's own `.cmake` or `.pc` file.
local function why_not_run_in(place, understood)
  local left = first_at_or_below(understood.left, place, function(path) return not trace.is_unread_file(path) end)
  if left ~= nil then
    return string.format('holds "%s", a file the configure writes and the generated build does not; run the test in'
                         .. " a directory of its own, or keep the file in the project", left)
  end
  if is_a_listfiles_directory(place, understood.reply) then return nil end
  return why_not_the_same(place, understood)
end

return { files_left = files_left, why_not_the_same = why_not_the_same, why_not_run_in = why_not_run_in }
