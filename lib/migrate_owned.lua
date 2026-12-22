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

--- The first directory above a file, from the directory `migrate` runs in, that is a link or holds a repository of
--- its own, else nil.
--- @implNote a submodule and a linked worktree hold a `.git` file rather than a directory.
local function foreign_directory_of(path)
  local parent = "."
  for segment in string.gmatch(path, "([^/]+)/") do
    local directory = within(parent, segment)
    if kind_of(parent, segment) == "link" or kind_of(directory, ".git") ~= nil then return directory end
    parent = directory
  end
  return nil
end

--- The old tool's files core moves aside once the proof passes, and the directories of another repository that
--- hold the rest: every CMake file the read's configure loaded from the project itself, and the preset files
--- beside the root one.
--- @implNote core refuses an owned path at or below build/daukle.
--- @return paths, foreign_directories, each sorted
local function of(context, reply, root)
  local files = {}
  for _, relative in ipairs(removed_cmake_files(reply, root)) do files[#files + 1] = within(context.dir, relative) end
  for _, preset in ipairs(PRESETS) do
    if has_file(context.dir or ".", preset) then files[#files + 1] = within(context.dir, preset) end
  end
  local owned, foreign, seen = {}, {}, {}
  for _, file in ipairs(files) do
    local directory = foreign_directory_of(file)
    if directory == nil then
      owned[#owned + 1] = file
    elseif not seen[directory] then
      seen[directory] = true
      foreign[#foreign + 1] = directory
    end
  end
  table.sort(owned)
  table.sort(foreign)
  return owned, foreign
end

return { of = of, removed_cmake_files = removed_cmake_files }
