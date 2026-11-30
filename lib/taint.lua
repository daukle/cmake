local HOST_CHECK = "comes from a host check"

local OUTPUT_KEYWORDS = { OUTPUT_VARIABLE = true, RESULT_VARIABLE = true, ERROR_VARIABLE = true,
                          RESULTS_VARIABLE = true }

local TRY_KEYWORDS = { OUTPUT_VARIABLE = true, COMPILE_OUTPUT_VARIABLE = true, RUN_OUTPUT_VARIABLE = true,
                       RUN_OUTPUT_STDOUT_VARIABLE = true, RUN_OUTPUT_STDERR_VARIABLE = true,
                       COPY_FILE_ERROR = true }

local FINDS = { find_program = true, find_library = true, find_path = true, find_file = true }

local FILE_READS = { READ = "comes from reading a file when the project configures",
                     STRINGS = "comes from reading a file when the project configures",
                     TIMESTAMP = "comes from the clock" }

local STRING_SOURCES = { TIMESTAMP = { why = "comes from the clock", at = 2 },
                         RANDOM = { why = "comes from a random number" } }

--- The commands whose raw text carries a tainted value into the variables it names.
local CARRYING = { set = true, string = true, list = true, math = true }

local function new()
  return { names = {}, prefixes = {} }
end

--- Records that a variable holds a value this host or this moment decided, the first source winning.
--- @implNote by name and never cleared: a later literal `set` of a tainted name may have run in another scope
--- than the template reads, and a value a program printed passes the proof on the host that froze it, so a name
--- once tainted stays tainted and the cost of a wrong guess is a blocker, never a carried value.
local function mark(taint, name, why, where, order)
  if name == nil or name == "" or taint.names[name] ~= nil then return end
  taint.names[name] = { why = why, where = where, order = order }
end

local function is_name(word)
  return string.match(word, "^[%a_][%w_]*$") ~= nil
end

local function program_why(args)
  for index, argument in ipairs(args) do
    if argument == "COMMAND" and args[index + 1] ~= nil then
      local program = string.match(string.gsub(args[index + 1], "\\", "/"), "([^/]+)$") or ""
      if string.lower(program) == "git" or string.lower(program) == "git.exe" then return "comes from running git" end
      return "comes from running a program"
    end
  end
  return "comes from running a program"
end

local function mark_after_keywords(taint, args, keywords, why, where, order)
  for index, argument in ipairs(args) do
    if keywords[argument] then mark(taint, args[index + 1], why, where, order) end
  end
end

local function mark_string_source(taint, args, where, order)
  local source = STRING_SOURCES[args[1] or ""]
  if source == nil then return end
  if source.at ~= nil then return mark(taint, args[source.at], source.why, where, order) end
  mark(taint, args[#args], source.why, where, order)
end

--- @implNote a `check_*` command names its result where each module puts it, so every name-shaped argument is
--- taken as one: a name that is not a result only blocks a template that reads it.
local function mark_check(taint, args, where, order)
  for _, argument in ipairs(args) do
    if is_name(argument) then mark(taint, argument, HOST_CHECK, where, order) end
  end
end

--- Records what one traced call, of any file the configure ran outside a fetched project, sets from this host.
--- @param command lowercased
local function record_source(taint, command, args, where, order, from_project)
  if command == "execute_process" then
    mark_after_keywords(taint, args, OUTPUT_KEYWORDS, program_why(args), where, order)
  elseif command == "try_compile" or command == "try_run" then
    mark(taint, args[1], HOST_CHECK, where, order)
    if command == "try_run" then mark(taint, args[2], HOST_CHECK, where, order) end
    mark_after_keywords(taint, args, TRY_KEYWORDS, HOST_CHECK, where, order)
  elseif string.match(command, "^check_") ~= nil and from_project then
    mark_check(taint, args, where, order)
  elseif FINDS[command] then
    mark(taint, args[1], "comes from searching this host", where, order)
  elseif command == "find_package" and args[1] ~= nil then
    local why = string.format("comes from finding the package %s on this host", args[1])
    for _, prefix in ipairs({ args[1], string.upper(args[1]) }) do
      taint.prefixes[prefix] = taint.prefixes[prefix] or { why = why, where = where, order = order }
    end
  elseif command == "file" and FILE_READS[args[1] or ""] ~= nil then
    mark(taint, args[3], FILE_READS[args[1]], where, order)
  elseif command == "string" then
    mark_string_source(taint, args, where, order)
  elseif command == "cmake_host_system_information" then
    mark(taint, args[2], "comes from querying this host", where, order)
  elseif command == "site_name" then
    mark(taint, args[1], "comes from querying this host", where, order)
  elseif command == "set" and not from_project and args[1] ~= nil then
    for index = 2, #args - 1 do
      if args[index] == "CACHE" and args[index + 1] == "INTERNAL" then
        mark(taint, args[1], HOST_CHECK, where, order)
      end
    end
  end
end

--- The variables CMake itself sets from what it detected on the host: its compilers, the system and the
--- generator, and the platform switches.
--- @implNote CMake's own modules set these with a plain `set` from what a detection run printed, so no source the
--- trace names marks them.
local DETECTED = { "^CMAKE_[%w_]*COMPILER", "^CMAKE_SYSTEM", "^CMAKE_HOST_", "^CMAKE_SIZEOF_",
                   "^CMAKE_[%w_]*BYTE_ORDER", "^CMAKE_LIBRARY_ARCHITECTURE", "^CMAKE_VS_", "^CMAKE_GENERATOR",
                   "^CMAKE_[%w_]*PLATFORM_ID", "^CMAKE_OSX_", "^MSVC", "^MINGW", "^CYGWIN", "^WIN32$", "^UNIX$",
                   "^APPLE$", "^LINUX$", "^BSD$", "^ANDROID$", "^IOS$" }

local function is_detected(name)
  for _, pattern in ipairs(DETECTED) do
    if string.match(name, pattern) ~= nil then return true end
  end
  return false
end

--- The taint of a name as it stood at `order`, else nil.
local function of(taint, name, order)
  local found = taint.names[name]
  if found ~= nil and found.order < order then return found end
  for prefix, source in pairs(taint.prefixes) do
    if string.sub(name, 1, #prefix + 1) == prefix .. "_" and source.order < order then return source end
  end
  if is_detected(name) then
    return { why = string.format("comes from %s, which CMake detects on each host", name), order = 0 }
  end
  return nil
end

--- The first taint the references carry at `order`: a tainted variable's or the environment's, else nil.
--- @param references each `{ kind, name }`, `kind` being `""`, `ENV` or `CACHE`
local function carried_by(taint, references, where, order)
  for _, reference in ipairs(references) do
    if reference.kind == "ENV" then
      return { why = "comes from the environment", where = where, order = order }
    end
    local found = of(taint, reference.name, order)
    if found ~= nil then return found end
  end
  return nil
end

--- Carries a taint a project's own `set`, `string`, `list` or `math` call reads into the names it writes.
--- @param raw the call's arguments as written, each `{ text, expands }`, from `trace.arguments_of`
--- @param references every reference the raw arguments make, from `trace.references_in`
--- @implNote a `set` writes its first argument; the others write a name somewhere among their arguments, so each
--- bare word is taken as one, which taints a keyword such as `APPEND` too and costs nothing.
local function record_carry(taint, command, args, raw, references, where, order)
  if not CARRYING[command] then return end
  local source = carried_by(taint, references, where, order)
  if source == nil then return end
  if command == "set" then return mark(taint, args[1], source.why, source.where, order) end
  for _, argument in ipairs(raw) do
    if argument.expands and is_name(argument.text) then mark(taint, argument.text, source.why, source.where, order) end
  end
end

--- Taints each name a call that ran inside `cmake_language(EVAL)` writes, whose text the migration does not read.
local function record_evaluated(taint, command, args, where, order)
  if not CARRYING[command] then return end
  local why = "comes from code that cmake_language(EVAL) runs, which the migration does not read"
  if command == "set" then return mark(taint, args[1], why, where, order) end
  for _, argument in ipairs(args) do
    if is_name(argument) then mark(taint, argument, why, where, order) end
  end
end

local function carries(command)
  return CARRYING[command] == true
end

--- The commands whose trace lines the taint reads, before any line is parsed.
local function reads(command)
  return CARRYING[command] or FINDS[command] or command == "execute_process" or command == "try_compile"
         or command == "try_run" or command == "find_package" or command == "file"
         or command == "cmake_host_system_information" or command == "site_name"
         or string.match(command, "^check_") ~= nil
end

return { new = new, of = of, carried_by = carried_by, record_source = record_source, record_carry = record_carry,
         record_evaluated = record_evaluated, reads = reads,
         carries = carries }
