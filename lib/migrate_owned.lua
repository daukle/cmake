local plan = daukle.require("lib/plan")

local PRESETS = { "CMakePresets.json", "CMakeUserPresets.json" }

local function within(dir, name)
  if dir == nil or dir == "." then return name end
  return dir .. "/" .. name
end

local function has_file(directory, name)
  for _, entry in ipairs(daukle.list(directory) or {}) do
    if entry.name == name and entry.kind == "file" then return true end
  end
  return false
end

--- Whether a file holds CMake's language: a `CMakeLists.txt` or a `.cmake` script or module.
--- @implNote the read's configure also lists every file it read as data, a `configure_file` template or input
--- included, which the migrated build or the project's tests still read.
local function is_cmake_language_file(path)
  local name = string.match(path, "([^/\\]+)$") or path
  return name == "CMakeLists.txt" or string.match(string.lower(name), "%.cmake$") ~= nil
end

--- Every CMake file the read's configure loaded from the project itself, project-relative.
--- @implNote an input under build/ is a file the read's own configure wrote or fetched, never the project's.
local function removed_cmake_files(reply, root)
  local files, seen = {}, {}
  for _, input in ipairs(reply.cmake_inputs or {}) do
    if not input.isExternal and not input.isCMake and not input.isGenerated and is_cmake_language_file(input.path) then
      local relative = plan.project_relative(input.path, reply.source_root, root)
      if relative ~= nil and relative ~= "build" and string.sub(relative, 1, 6) ~= "build/" and not seen[relative] then
        seen[relative] = true
        files[#files + 1] = relative
      end
    end
  end
  return files
end

--- @implNote compared in lower case, because on a case-insensitive disk CMake keeps the case its own files spell.
local function kind_of(directory, name)
  for _, entry in ipairs(daukle.list(directory) or {}) do
    if string.lower(entry.name) == string.lower(name) then return entry.kind end
  end
  return nil
end

--- Every file the migration moves aside, relative to the instance: the CMake files the read's configure loaded from
--- the project itself, and the preset files beside the root one.
local function moved_files(context, reply, root)
  local files = removed_cmake_files(reply, root)
  for _, preset in ipairs(PRESETS) do
    if has_file(context.dir or ".", preset) then files[#files + 1] = preset end
  end
  return files
end

--- The first directory above a path, from the directory `migrate` runs in, that is a link or holds a repository of
--- its own, and whether it is a link; else nil.
--- @implNote the walk ends at a link, because core lists nothing a link leads to outside the project. A submodule and a
--- linked worktree hold a `.git` file rather than a directory.
local function boundary_above(path)
  local parent = "."
  for segment in string.gmatch(path, "([^/]+)/") do
    local directory = within(parent, segment)
    if kind_of(parent, segment) == "link" then return directory, true end
    if kind_of(directory, ".git") ~= nil then return directory, false end
    parent = directory
  end
  return nil, false
end

--- The directory by which a file belongs to another repository, else nil.
--- @implNote a link inside the project is another name for one of its own directories, so what counts is where it
--- leads.
--- @param real_directory where the file's directory leads, absolute, and `real_root` where the project does
local function foreign_directory_of(path, real_directory, real_root)
  local boundary, is_link = boundary_above(path)
  if not is_link then return boundary end
  local real = real_directory ~= nil and plan.project_relative(real_directory, real_root, real_root) or nil
  if real == nil or boundary_above(real .. "/") ~= nil then return boundary end
  return nil
end

--- The text of a file of the project, or nil when there is none or a link stands before it.
local function read_project_file(path)
  local _, is_link = boundary_above(path)
  if is_link then return nil end
  return plan.read_if_present(path)
end

local function directory_of(path)
  return string.match(path, "^(.*)/[^/]*$") or "."
end

--- The absolute directories `of` needs to know the true place of.
--- @param run_root the directory `migrate` runs in, absolute
local function directories_to_resolve(context, files, run_root)
  local directories = { run_root }
  for _, file in ipairs(files) do
    directories[#directories + 1] = plan.absolute(directory_of(within(context.dir, file)), run_root)
  end
  return directories
end

--- The old tool's files core moves aside once the proof passes, each under one name, and the directories of another
--- repository that hold the rest.
--- @implNote core refuses an owned path at or below build/daukle.
--- @param files what `moved_files` returned
--- @param found where each of `directories_to_resolve` leads, by its absolute path
--- @return paths, foreign_directories, each sorted
local function of(context, files, run_root, found)
  local owned, foreign, seen = {}, {}, {}
  for _, relative in ipairs(files) do
    local file = within(context.dir, relative)
    local real_directory = found[plan.absolute(directory_of(file), run_root)]
    local directory = foreign_directory_of(file, real_directory, found[run_root])
    local real_file = (real_directory or directory_of(file)) .. "/" .. (string.match(file, "([^/]+)$") or file)
    if directory == nil and not seen[real_file] then
      seen[real_file] = true
      owned[#owned + 1] = file
    elseif directory ~= nil and not seen[directory] then
      seen[directory] = true
      foreign[#foreign + 1] = directory
    end
  end
  table.sort(owned)
  table.sort(foreign)
  return owned, foreign
end

return { of = of, read_project_file = read_project_file, moved_files = moved_files,
         directories_to_resolve = directories_to_resolve }
