local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")

local FILE = "trace.json"

local WRITES = { WRITE = true, APPEND = true }

local MARKERS = { build = "\\B", project = "\\P" }

local ESCAPES = { ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

--- @implNote a command name is case-insensitive and the trace keeps it as the file spells it, so the
--- filter runs before any line is parsed, which is what keeps a trace of several megabytes cheap.
local function is_traced_command(line)
  return string.find(line, '"cmd":"[Ff][Ii][Ll][Ee]"') ~= nil
      or string.find(line, '"cmd":"[Cc][Oo][Nn][Ff][Ii][Gg][Uu][Rr][Ee]_[Ff][Ii][Ll][Ee]"') ~= nil
end

local function below(path, root)
  if string.sub(path, 1, #root + 1) == root .. "/" then return string.sub(path, #root + 2) end
  return nil
end

local function is_absolute(path)
  return string.match(path, "^/") ~= nil or string.match(path, "^%a:[/\\]") ~= nil
end

--- @implNote on Windows a configure may spell the drive letter of a root in either case.
local function spellings_of(root)
  local drive, rest = string.match(root, "^(%a):(.*)$")
  if drive == nil then return { root } end
  return { string.upper(drive) .. ":" .. rest, string.lower(drive) .. ":" .. rest }
end

local function earliest(text, spellings, start)
  local first, last = nil, nil
  for _, spelling in ipairs(spellings) do
    local at, stop = string.find(text, spelling, start, true)
    if at ~= nil and (first == nil or at < first) then first, last = at, stop end
  end
  return first, last
end

local function split_on(parts, root, name)
  local spellings, out = spellings_of(root), {}
  for _, part in ipairs(parts) do
    if type(part) ~= "string" then
      out[#out + 1] = part
    else
      local start = 1
      while true do
        local at, stop = earliest(part, spellings, start)
        if at == nil then break end
        if at > start then out[#out + 1] = string.sub(part, start, at - 1) end
        out[#out + 1] = { root = name }
        start = stop + 1
      end
      if start <= #part then out[#out + 1] = string.sub(part, start) end
    end
  end
  return out
end

--- A text as parts, every occurrence of the build root and then of the project root a root part.
--- @implNote the build root first, because it lies inside the project.
local function parts_of(text, build_root, project_root)
  local parts = split_on({ text }, plan.normalised(build_root), "build")
  return split_on(parts, plan.normalised(project_root), "project")
end

--- The plan's line for one written file, its text on one line with each root a marker.
local function plan_line(path, parts)
  local words = {}
  for _, part in ipairs(parts) do
    words[#words + 1] = type(part) == "table" and MARKERS[part.root] or (string.gsub(part, "[\\\n\r\t]", ESCAPES))
  end
  return "written " .. path .. " " .. table.concat(words)
end

local function directory_of(path)
  return string.match(path, "^(.*)/[^/]*$") or ""
end

--- @implNote a relative `configure_file` output lies in the current binary directory, which the
--- trace does not name, so it is taken as the one matching the directory of the file that ran it.
local function configured_output(argument, from_relative, build)
  if is_absolute(argument) then return plan.normalised(argument) end
  local directory = directory_of(from_relative)
  if directory == "" then return plan.normalised(build .. "/" .. argument) end
  return plan.normalised(build .. "/" .. directory .. "/" .. argument)
end

local function record_write(files, args, where, build)
  if args[2] == nil or not is_absolute(args[2]) then return end
  local relative = below(plan.normalised(args[2]), build)
  if relative == nil then return end
  local text = table.concat(args, "", 3)
  local current = files[relative]
  if args[1] == "APPEND" and current ~= nil then
    if current.text == nil then return end
    text = current.text .. text
  end
  files[relative] = { text = text, where = where }
end

local function record_configure(files, args, from_relative, where, project, build)
  if args[1] == nil or args[2] == nil then return end
  local relative = below(configured_output(args[2], from_relative, build), build)
  if relative == nil then return end
  local template = is_absolute(args[1]) and below(plan.normalised(args[1]), project) or args[1]
  files[relative] = { template = template, where = where }
end

--- Every file the project's own CMake files wrote into the build, in trace order, the last writer
--- winning: `{ text, where }` for `file(WRITE)` and `file(APPEND)`, `{ template, where }` for
--- `configure_file`.
--- @implNote only a command run from a file below the project and outside the build counts, which
--- leaves out CMake's own modules, a try_compile and everything FetchContent brought.
local function scan(trace_text, project_root, build_root)
  local project, build = plan.normalised(project_root), plan.normalised(build_root)
  local files = {}
  for line in string.gmatch(trace_text, "[^\n]+") do
    if is_traced_command(line) then
      local entry = daukle.json_parse(line)
      local from = plan.normalised(entry.file or "")
      local from_relative = below(from, project)
      if from_relative ~= nil and below(from, build) == nil then
        local where = from_relative .. ":" .. string.format("%d", entry.line or 0)
        local args = entry.args or {}
        if string.lower(entry.cmd) == "file" and WRITES[args[1]] then
          record_write(files, args, where, build)
        elseif string.lower(entry.cmd) == "configure_file" then
          record_configure(files, args, from_relative, where, project, build)
        end
      end
    end
  end
  return files
end

--- @implNote the read asks for both kinds of one trace, so the last scan is kept rather than paid twice.
local last_scan = {}

local function scanned(trace_text, project_root, build_root)
  if last_scan.text ~= trace_text or last_scan.project ~= project_root or last_scan.build ~= build_root then
    last_scan = { text = trace_text, project = project_root, build = build_root,
                  files = scan(trace_text, project_root, build_root) }
  end
  return last_scan.files
end

--- Each file a `file(WRITE)` or `file(APPEND)` left, as `{ parts, where }` by its path in the build.
local function written_files(trace_text, project_root, build_root)
  local out = {}
  for path, file in pairs(scanned(trace_text, project_root, build_root)) do
    if file.text ~= nil then out[path] = { parts = parts_of(file.text, build_root, project_root), where = file.where } end
  end
  return out
end

--- Each file a `configure_file` left, as `{ template, where }` by its path in the build.
local function configured_files(trace_text, project_root, build_root)
  local out = {}
  for path, file in pairs(scanned(trace_text, project_root, build_root)) do
    if file.template ~= nil then out[path] = { template = file.template, where = file.where } end
  end
  return out
end

local function files_below(directory, prefix, out)
  for _, entry in ipairs(daukle.list(directory) or {}) do
    local relative = prefix == "" and entry.name or (prefix .. "/" .. entry.name)
    if entry.kind == "directory" then
      files_below(directory .. "/" .. entry.name, relative, out)
    else
      out[#out + 1] = relative
    end
  end
  return out
end

local function walked_state(writes, directory)
  if values.escapes_cmake(directory) then return {} end
  local paths = {}
  for _, file in ipairs(files_below(writes.read_dir .. "/" .. directory, "", {})) do
    local path = directory .. "/" .. file
    local configured = writes.configured[path]
    if configured ~= nil then
      return { configured = { path = path, template = configured.template, where = configured.where } }
    end
    if writes.written[path] == nil or values.escapes_cmake(path) then return {} end
    paths[#paths + 1] = path
  end
  if #paths == 0 then return {} end
  return { carried = paths }
end

--- What one build directory a target uses holds, as the read's configure left it on disk:
--- `{ carried = paths }` when each file in it is a written file daukle/cmake can name,
--- `{ configured = { path, template, where } }` when a `configure_file` wrote one, else `{}`.
--- @param writes `{ written, configured, read_dir }`, the read's build directory relative to the project
--- @param directory relative to the build directory
--- @implNote kept per directory in `writes`, because the translation and the blockers both ask.
local function directory_state(writes, directory)
  writes.states = writes.states or {}
  if writes.states[directory] == nil then writes.states[directory] = walked_state(writes, directory) end
  return writes.states[directory]
end

return { FILE = FILE, parts_of = parts_of, plan_line = plan_line, written_files = written_files,
         configured_files = configured_files, directory_state = directory_state }
