local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")

local FILE = "trace.json"

local WRITES = { WRITE = true, APPEND = true }

local MARKERS = { build = "\\B", project = "\\P" }

local ESCAPES = { ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

--- What may follow a root for the match to name the root itself rather than a longer name.
local ROOT_ENDS = "^[/\"';\\%s]"

--- The variables a written text may name: each a root the parts carry, or a value of the project's
--- own `project()` call, which the migration reads rather than a host check or a program.
local SPELLED_VARIABLES = {
  CMAKE_BINARY_DIR = true, CMAKE_SOURCE_DIR = true, CMAKE_CURRENT_SOURCE_DIR = true,
  CMAKE_CURRENT_BINARY_DIR = true, CMAKE_CURRENT_LIST_DIR = true, PROJECT_SOURCE_DIR = true,
  PROJECT_BINARY_DIR = true, PROJECT_NAME = true, PROJECT_VERSION = true, PROJECT_VERSION_MAJOR = true,
  PROJECT_VERSION_MINOR = true, PROJECT_VERSION_PATCH = true, PROJECT_VERSION_TWEAK = true,
}

local function below(path, root)
  if string.sub(path, 1, #root + 1) == root .. "/" then return string.sub(path, #root + 2) end
  return nil
end

local is_absolute = plan.is_absolute

--- @implNote on Windows a configure may spell the drive letter of a root in either case.
local function spellings_of(root)
  local drive, rest = string.match(root, "^(%a):(.*)$")
  if drive == nil then return { root } end
  return { string.upper(drive) .. ":" .. rest, string.lower(drive) .. ":" .. rest }
end

--- The first occurrence of a root that ends where the root does, else nil.
local function earliest(text, spellings, start)
  local first, last = nil, nil
  for _, spelling in ipairs(spellings) do
    local from = start
    while true do
      local at, stop = string.find(text, spelling, from, true)
      if at == nil then break end
      if stop == #text or string.find(text, ROOT_ENDS, stop + 1) ~= nil then
        if first == nil or at < first then first, last = at, stop end
        break
      end
      from = at + 1
    end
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
    words[#words + 1] = type(part) == "table" and MARKERS[part.root]
                        or (string.gsub(part, "[\\\n\r\t]", ESCAPES))
  end
  return "written " .. path .. " " .. table.concat(words)
end

--- Whether a needle starts a name in the text: at its start, or after a character no name holds.
--- @implNote a part right after a root continues that root's path, so its own start is not one;
--- otherwise a short root such as `/src` would be found in the `/src` that follows a project root.
local function holds_at_a_name_start(text, needle, follows_a_root)
  local from = 1
  while true do
    local at = string.find(text, needle, from, true)
    if at == nil then return false end
    if at == 1 and not follows_a_root then return true end
    if at > 1 and string.find(string.sub(text, at - 1, at - 1), "[^%w_%.%-]") ~= nil then return true end
    from = at + 1
  end
end

--- Whether a literal part still names a root, spelled in a way the parts cannot carry: with
--- backslashes, in another case, relative to the project, or running on into a longer name.
local function names_a_root_it_cannot_spell(parts, roots)
  local needles = { string.lower(plan.normalised(roots.build)), string.lower(plan.normalised(roots.project)),
                    string.lower(roots.read_dir) }
  for index, part in ipairs(parts) do
    if type(part) == "string" then
      local folded = string.lower((string.gsub(part, "\\", "/")))
      local follows_a_root = index > 1 and type(parts[index - 1]) == "table"
      for _, needle in ipairs(needles) do
        if holds_at_a_name_start(folded, needle, follows_a_root) then return true end
      end
    end
  end
  return false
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

--- Each `${name}`, `$ENV{name}` and `$CACHE{name}` the text refers to, as it spells it.
local function references_in(text, references)
  for kind, name in string.gmatch(text, "%$(%u*){([^{}%$]*)}") do
    references[#references + 1] = { kind = kind, name = name }
  end
  return references
end

local function end_of_quoted(call, position)
  local at = position + 1
  while at <= #call do
    local char = string.sub(call, at, at)
    if char == "\\" then at = at + 2
    elseif char == '"' then return at
    else at = at + 1 end
  end
  return #call
end

local function end_of_bracket(call, position, level)
  local _, stop = string.find(call, "]" .. level .. "]", position, true)
  return stop or #call
end

--- The arguments of the call that opens the text, each `{ text, expands }`: quoted, bracket and
--- unquoted arguments, with comments and nested parentheses left out; and where the call ends.
--- @param from where the call starts in the text, 1 when nil
local function arguments_of(call, from)
  local opening = string.find(call, "(", from or 1, true)
  local arguments, position, depth = {}, (opening or #call) + 1, 0
  while position <= #call do
    local char = string.sub(call, position, position)
    local level = string.match(call, "^%[(=*)%[", position)
    if string.find(char, "%s") ~= nil then
      position = position + 1
    elseif char == "#" then
      local comment = string.match(call, "^#%[(=*)%[", position)
      position = (comment ~= nil and end_of_bracket(call, position, comment)
                  or string.find(call, "\n", position, true) or #call) + 1
    elseif char == "(" or char == ")" then
      if char == ")" and depth == 0 then break end
      depth = depth + (char == "(" and 1 or -1)
      position = position + 1
    elseif char == '"' then
      local stop = end_of_quoted(call, position)
      arguments[#arguments + 1] = { text = string.sub(call, position, stop), expands = true }
      position = stop + 1
    elseif level ~= nil then
      local stop = end_of_bracket(call, position, level)
      arguments[#arguments + 1] = { text = string.sub(call, position, stop), expands = false }
      position = stop + 1
    else
      local stop = (string.find(call, "[%s()#\"]", position) or #call + 1) - 1
      arguments[#arguments + 1] = { text = string.sub(call, position, stop), expands = true }
      position = stop + 1
    end
  end
  return arguments, position
end

--- Every reference the arguments of a call hold.
local function references_of(call)
  local references = {}
  for _, argument in ipairs(arguments_of(call)) do
    if argument.expands then references_in(argument.text, references) end
  end
  return references
end

--- What the text arguments of a `file(WRITE|APPEND)` call refer to: the mode and the path are
--- left out, because the expanded path is checked to lie in the build.
local function text_references_of(call)
  local references = {}
  for index, argument in ipairs(arguments_of(call)) do
    if index > 2 and argument.expands then references_in(argument.text, references) end
  end
  return references
end

local function lines_of(text)
  local lines = {}
  for line in string.gmatch(text .. "\n", "([^\n]*)\n") do lines[#lines + 1] = line end
  return lines
end

--- The raw text of the call a trace entry ran, read from the project's own file.
local function call_text(entry, from_relative, read_source, sources)
  if sources[from_relative] == nil then sources[from_relative] = lines_of(read_source(from_relative)) end
  local lines = sources[from_relative]
  local first = entry.line or 1
  return table.concat(lines, "\n", first, math.min(entry.line_end or first, #lines))
end

local function record_write(files, args, where, references, build)
  if args[2] == nil or not is_absolute(args[2]) then return end
  local relative = below(plan.normalised(args[2]), build)
  if relative == nil then return end
  local text = table.concat(args, "", 3)
  local current = files[relative]
  if args[1] == "APPEND" and current ~= nil then
    if current.text == nil then return end
    text = current.text .. text
    for _, reference in ipairs(current.references) do references[#references + 1] = reference end
    where = current.where
  end
  files[relative] = { text = text, where = where, references = references }
end

local function record_configure(files, args, from_relative, where, project, build)
  if args[1] == nil or args[2] == nil then return end
  local relative = below(configured_output(args[2], from_relative, build), build)
  if relative == nil then return end
  local template = is_absolute(args[1]) and below(plan.normalised(args[1]), project) or args[1]
  files[relative] = { template = template, where = where }
end

local function is_spelled(reference, projects)
  if reference.kind ~= "" then return false end
  if SPELLED_VARIABLES[reference.name] then return true end
  local project = string.match(reference.name, "^(.+)_SOURCE_DIR$") or string.match(reference.name, "^(.+)_BINARY_DIR$")
  return project ~= nil and projects[project] == true
end

local EVALUATED_WHY = "is written by code that cmake_language(EVAL) runs, which the migration does not read"

--- Why a written file's calls cannot be carried, or nil: code an eval ran, or the first reference
--- to a value that is not the project's own.
local function refused_why(references, projects)
  for _, reference in ipairs(references) do
    if reference.kind == "EVAL" then return EVALUATED_WHY end
    if not is_spelled(reference, projects) then
      return string.format("writes the value of $%s{%s}, which the migration cannot tell from a host check"
                           .. " or a program's output", reference.kind, reference.name)
    end
  end
  return nil
end

--- Where the `cmake_language(EVAL CODE)` call stands that ran an entry, else nil.
--- @implNote such an entry is traced with a `file` of `<file>:<line>:EVAL` and a line of the code
--- string, so it has no source file to read.
local function evaluated_in(from_relative)
  return string.match(from_relative, "^(.*:%d+):EVAL$")
end

--- @implNote only a command run from a file below the project and outside the build counts, which leaves out
--- CMake's own modules, a try_compile and anything FetchContent brought into the build.
local function counted_source(entry, project, build)
  local from = plan.normalised(entry.file or "")
  if below(from, build) ~= nil then return nil end
  return below(from, project)
end

local function fetched_directory_of(relative_to_build)
  local name, place = plan.fetched_place_of(relative_to_build)
  if place == "src" then return name end
  return nil
end

local FETCH_COMMANDS = { fetchcontent_declare = "declared", fetchcontent_makeavailable = "made_available",
                         fetchcontent_populate = "populated" }

local TOUCHING_COMMANDS = { option = true, cmake_dependent_option = true, list = true, string = true }

local DIRECTORY_COMMANDS = {
  include_directories = true, add_compile_options = true, add_definitions = true, add_compile_definitions = true,
  add_link_options = true, remove_definitions = true, link_libraries = true, link_directories = true,
}

local function same_arguments(left, right)
  if #left ~= #right then return false end
  for index = 1, #left do
    if left[index] ~= right[index] then return false end
  end
  return true
end

--- @implNote FetchContent keeps the first declaration of a name, so a later one is recorded only as a conflict
--- when its arguments differ.
local function record_declaration(state, args, where, order)
  if args[1] == nil then return end
  local rest = {}
  for index = 2, #args do rest[#rest + 1] = args[index] end
  local key = string.lower(args[1])
  local first = state.fetch.declared[key]
  if first == nil then
    state.fetch.declared[key] = { name = args[1], args = rest, where = where, order = order }
  elseif first.conflict == nil and not same_arguments(first.args, rest) then
    first.conflict = where
  end
end

local function record_fetch_command(state, kind, args, where, order, scope, directory)
  if kind == "declared" then return record_declaration(state, args, where, order) end
  state.fetch[kind][#state.fetch[kind] + 1] = { names = args, where = where, order = order, scope = scope,
                                                directory = directory }
end

--- The target properties a target entry carries from the trace rather than the file API, which reports only the
--- flags they become on the compilers that have them.
local CARRIED_TARGET_PROPERTIES = { C_VISIBILITY_PRESET = true, CXX_VISIBILITY_PRESET = true,
                                    VISIBILITY_INLINES_HIDDEN = true, PREFIX = true, SUFFIX = true,
                                    UNITY_BUILD = true, UNITY_BUILD_BATCH_SIZE = true, UNITY_BUILD_MODE = true,
                                    UNITY_BUILD_CODE_BEFORE_INCLUDE = true, UNITY_BUILD_CODE_AFTER_INCLUDE = true,
                                    UNITY_BUILD_UNIQUE_ID = true, UNITY_BUILD_RELOCATABLE = true,
                                    UNITY_BUILD_FILENAME_PREFIX = true, POSITION_INDEPENDENT_CODE = true,
                                    VERSION = true, SOVERSION = true }

local function record_target_property(state, targets, name, value, where)
  if not CARRIED_TARGET_PROPERTIES[name] then return end
  for _, target in ipairs(targets) do
    state.target_properties[target] = state.target_properties[target] or {}
    state.target_properties[target][name] = { value = value, where = where }
  end
end

--- The variables that initialise a carried property of each target created after them, by the property.
local INITIALISING_VARIABLES = { CMAKE_C_VISIBILITY_PRESET = "C_VISIBILITY_PRESET",
                                 CMAKE_CXX_VISIBILITY_PRESET = "CXX_VISIBILITY_PRESET",
                                 CMAKE_VISIBILITY_INLINES_HIDDEN = "VISIBILITY_INLINES_HIDDEN",
                                 CMAKE_POSITION_INDEPENDENT_CODE = "POSITION_INDEPENDENT_CODE" }

--- Whether a set's variable is the target's own copy where the target was created.
--- @implNote a directory's variables reach each directory it adds and each function and block in them, and a
--- function's or a block's reach only what runs inside it; a directory added before the set ran before it too,
--- so the trace's order leaves it out.
--- @implNote approximated: a scope names only its innermost function, so a set in a function does not reach a
--- target created in a function it calls, nor in a directory a function or a `block()` that set it adds. Such a
--- target lacks the property, and the proof fails rather than passes.
local function reaches(set, created, parents)
  if set.order >= created.order then return false end
  if set.scope == set.directory then return plan.inherits_from(parents, created.directory, set.directory) end
  return created.scope == set.scope or string.sub(created.scope, 1, #set.scope + 1) == set.scope .. "|"
end

local function is_scoped_elsewhere(set)
  for _, argument in ipairs(set.args) do
    if argument == "CACHE" or argument == "PARENT_SCOPE" then return true end
  end
  return false
end

--- The value the last `set` or `unset` of a variable reaching a target gave it, as `{ value, where }`, else nil.
local function initialised_value(sets, variable, created, parents)
  local found = nil
  for _, set in ipairs(sets) do
    if set.args[1] == variable and not is_scoped_elsewhere(set) and reaches(set, created, parents) then
      local value = table.concat(set.args, ";", 2)
      found = (not set.unset and value ~= "") and { value = value, where = set.where } or nil
    end
  end
  return found
end

--- Gives each target created in the project the property a variable initialised, where it set none of its own.
local function record_initialised_properties(state)
  for name, created in pairs(state.created) do
    for variable, property in pairs(INITIALISING_VARIABLES) do
      local own = state.target_properties[name]
      if own == nil or own[property] == nil then
        local value = initialised_value(state.fetch.sets, variable, created, state.fetch.parents)
        if value ~= nil then
          state.target_properties[name] = own or {}
          state.target_properties[name][property] = value
        end
      end
    end
  end
end

local SET_PROPERTY_MODES = { APPEND = true, APPEND_STRING = true }

--- @implNote an appended value is recorded as the whole value, which is what it is on a property nothing set before.
local function record_target_properties(state, command, args, where)
  local targets = {}
  if command == "set_target_properties" then
    for index, argument in ipairs(args) do
      if argument == "PROPERTIES" then
        for at = index + 1, #args - 1, 2 do record_target_property(state, targets, args[at], args[at + 1], where) end
        return
      end
      targets[#targets + 1] = argument
    end
    return
  end
  if args[1] ~= "TARGET" then return end
  for index = 2, #args do
    if args[index] == "PROPERTY" then
      local value = {}
      for at = index + 2, #args do value[#value + 1] = args[at] end
      return record_target_property(state, targets, args[index + 1], table.concat(value, ";"), where)
    end
    if not SET_PROPERTY_MODES[args[index]] then targets[#targets + 1] = args[index] end
  end
end

--- A generator expression for the directory of one of a target's files, such as `$<TARGET_FILE_DIR:tool>`.
local TARGET_DIRECTORY = "%$<TARGET_[%u_]*DIRS?:[^<>]*>"

--- @implNote ctest lists the evaluated directory, which reads as any other path into the build, so only the call
--- as the trace keeps it still says that a target's file is meant.
local function target_directory_in(args)
  for _, argument in ipairs(args) do
    local expression = string.match(argument, TARGET_DIRECTORY)
    if expression ~= nil then return expression end
  end
  return nil
end

--- The tests a call declares or sets properties of, else an empty list.
local function tests_named_by(command, args)
  if command == "add_test" then return { args[1] == "NAME" and args[2] or args[1] } end
  local names = {}
  for index = command == "set_property" and 2 or 1, #args do
    if args[index] == "PROPERTIES" or args[index] == "PROPERTY" then return names end
    names[#names + 1] = args[index]
  end
  return names
end

local function environment_reference_in(call)
  for _, reference in ipairs(references_of(call)) do
    if reference.kind == "ENV" then return "$ENV{" .. reference.name .. "}" end
  end
  return nil
end

--- @param call the call as the project's file spells it, nil for one no file holds
local function record_test_call(state, command, args, where, call)
  for _, name in ipairs(tests_named_by(command, args)) do
    local test = state.tests[name] or { where = where }
    test.directory = test.directory or target_directory_in(args)
    test.environment = test.environment or (call ~= nil and environment_reference_in(call) or nil)
    state.tests[name] = test
  end
end

local BUILD_STEPS = { PRE_BUILD = true, PRE_LINK = true, POST_BUILD = true }

--- @implNote CMake runs a command that names no step after the build.
local function record_build_command(state, args, where)
  if args[1] ~= "TARGET" or args[2] == nil or state.build_commands[args[2]] ~= nil then return end
  state.build_commands[args[2]] = { step = "POST_BUILD", where = where }
  for _, argument in ipairs(args) do
    if BUILD_STEPS[argument] then state.build_commands[args[2]].step = argument end
  end
end

local CREATING_COMMANDS = { add_library = true, add_executable = true }

local function creates_a_built_target(args)
  for _, argument in ipairs(args) do
    if argument == "ALIAS" or argument == "IMPORTED" then return false end
  end
  return true
end

local function names_tests(command, args)
  return args[1] ~= nil and (command == "add_test" or command == "set_tests_properties"
                             or (command == "set_property" and args[1] == "TEST"))
end

local function visit(entry, from_relative, roots, state, order, scope, listfile)
  local where = from_relative .. ":" .. string.format("%d", entry.line or 0)
  local args = entry.args or {}
  local command = string.lower(entry.cmd)
  if names_tests(command, args) then
    local call = evaluated_in(from_relative) == nil
                 and call_text(entry, from_relative, roots.read_source, state.sources) or nil
    return record_test_call(state, command, args, evaluated_in(from_relative) or where, call)
  end
  if FETCH_COMMANDS[command] ~= nil then
    record_fetch_command(state, FETCH_COMMANDS[command], args, where, order, scope, directory_of(listfile))
  elseif command == "set_target_properties" or command == "set_property" then
    record_target_properties(state, command, args, where)
  elseif command == "add_subdirectory" and args[1] ~= nil then
    state.fetch.parents[plan.absolute(args[1], directory_of(listfile))] = directory_of(listfile)
  elseif DIRECTORY_COMMANDS[command] then
    state.fetch.directory_calls[#state.fetch.directory_calls + 1] = { command = command, args = args, where = where,
                                                                      order = order, directory = directory_of(listfile) }
  elseif (command == "set" or command == "unset") and args[1] ~= nil then
    state.fetch.sets[#state.fetch.sets + 1] = { args = args, unset = command == "unset", where = where,
                                                order = order, scope = scope, directory = directory_of(listfile) }
  elseif TOUCHING_COMMANDS[command] then
    state.fetch.touches[#state.fetch.touches + 1] = { command = command, args = args, where = where, order = order }
  elseif CREATING_COMMANDS[command] and args[1] ~= nil and creates_a_built_target(args) then
    state.created[args[1]] = state.created[args[1]]
                             or { order = order, scope = scope, directory = directory_of(listfile) }
  elseif command == "add_custom_command" then
    record_build_command(state, args, where)
  elseif command == "project" and args[1] ~= nil then
    state.projects[args[1]] = true
  elseif command == "file" and WRITES[args[1]] then
    local evaluated = evaluated_in(from_relative)
    local references = evaluated ~= nil and { { kind = "EVAL" } }
                       or text_references_of(call_text(entry, from_relative, roots.read_source, state.sources))
    record_write(state.files, args, evaluated or where, references, state.build)
  elseif command == "configure_file" then
    record_configure(state.files, args, below(listfile, state.project) or from_relative, where, state.project,
                     state.build)
  elseif command == "add_custom_target" and args[1] ~= nil then
    local words = {}
    for index = 2, #args do words[#words + 1] = args[index] end
    state.custom_targets[args[1]] = { words = words, where = evaluated_in(from_relative) or where }
  end
end

local function written_entry(file, roots, projects)
  local parts = parts_of(file.text, roots.build, roots.project)
  return { parts = parts, where = file.where, refused = refused_why(file.references, projects),
           unspellable = names_a_root_it_cannot_spell(parts, roots) }
end

--- The file a fetched project's own entry wrote, as its arguments name it, and whether a relative one lies in
--- the current binary directory, else nil.
local function fetched_output_of(entry)
  local args, command = entry.args or {}, string.lower(entry.cmd)
  if command == "configure_file" then return args[2], true end
  if command ~= "file" then return nil end
  if WRITES[args[1]] then return args[2], false end
  if (args[1] == "GENERATE" or args[1] == "CONFIGURE") and args[2] == "OUTPUT" then return args[3], true end
  return nil
end

--- @implNote a relative output is taken to lie in the binary directory of the listfile the call ran under, an
--- `include()`d file's being its includer's, as for the project's own `configure_file`; both sides of the
--- proof resolve it the same way.
local function record_fetched_output(state, entry, name, relative_listfile)
  local output, in_binary = fetched_output_of(entry)
  if output == nil then return end
  local full
  if is_absolute(output) then
    full = plan.normalised(output)
  elseif in_binary then
    local _, _, rest = plan.fetched_place_of(relative_listfile or "")
    rest = rest or ""
    local directory = directory_of(rest)
    full = plan.normalised(state.build .. "/_deps/" .. name .. "-build/" .. (directory ~= "" and (directory .. "/") or "")
                           .. output)
  else
    return
  end
  local relative = below(full, state.build)
  if relative ~= nil then state.fetch.writes[relative] = name end
end

local function record_words(words, text)
  for word in string.gmatch(text, "[%a_][%w_]*") do words[word] = true end
end

--- An entry a fetched project's own files ran: the names its call text reads, what it writes and what it
--- declares.
--- @implNote matched on the line before it is parsed, because a fetched project such as abseil runs
--- tens of thousands of traced lines and most are only read for their words, once per call.
local function visit_fetched(line, file, name, roots, state, command, order, listfile)
  local first = tonumber(string.match(line, '"line":(%d+)') or "")
  local from_project = below(file, state.project)
  if first ~= nil and from_project ~= nil then
    local key = from_project .. ":" .. first
    if not state.fetch.seen[key] then
      state.fetch.seen[key] = true
      local last = tonumber(string.match(line, '"line_end":(%d+)') or "") or first
      state.fetch.reads[name] = state.fetch.reads[name] or {}
      record_words(state.fetch.reads[name], call_text({ line = first, line_end = last }, from_project,
                                                      roots.read_source, state.sources))
    end
  end
  if command == "file" or command == "configure_file" then
    record_fetched_output(state, daukle.json_parse(line), name, below(listfile, state.build))
  elseif command == "set" and string.find(line, '"PARENT_SCOPE"', 1, true) ~= nil then
    local variable = string.match(line, '"args":%["([^"]*)"')
    state.fetch.parent_sets[name] = state.fetch.parent_sets[name] or {}
    if variable ~= nil then state.fetch.parent_sets[name][variable] = true end
  elseif command == "add_definitions" then
    state.fetch.own_definitions[name] = state.fetch.own_definitions[name] or {}
    for _, word in ipairs(daukle.json_parse(line).args or {}) do
      table.insert(state.fetch.own_definitions[name], word)
    end
  elseif command == "fetchcontent_declare" then
    local declared = string.lower(string.match(line, '"args":%["([^"]*)"') or "")
    if declared ~= "" and state.fetch.nested_declared[declared] == nil then
      state.fetch.nested_declared[declared] = { by = name, order = order }
    end
  end
end

--- The fetched project a trace line was run from, by its lowercased name, and its file, else nil.
local function fetched_file_of(file, build)
  if string.find(file, "/_deps/", 1, true) == nil then return nil end
  file = plan.normalised(file)
  local relative = below(file, build)
  local name = relative ~= nil and fetched_directory_of(relative) or nil
  if name == nil then return nil end
  return name, file
end

--- @implNote a command name is case-insensitive and the trace keeps it as the file spells it, so each line's
--- command is matched and lowered before the line is parsed, which is what keeps a trace of several megabytes
--- cheap.
local TRACED = { file = true, configure_file = true, project = true, add_custom_target = true, set = true,
                 unset = true, option = true, cmake_dependent_option = true, list = true, string = true,
                 add_subdirectory = true, set_target_properties = true, set_property = true, add_library = true,
                 add_executable = true, add_test = true, set_tests_properties = true,
                 add_custom_command = true }
for command in pairs(DIRECTORY_COMMANDS) do TRACED[command] = true end

local function track_block(state, command, global, order)
  if command == "block" then
    state.blocks[#state.blocks + 1] = { global = global, id = order }
  elseif command == "endblock" and #state.blocks > 0 and state.blocks[#state.blocks].global == global then
    table.remove(state.blocks)
  end
end

--- The variable scope one trace line ran in, and the listfile it ran under: the directory, the call of the
--- innermost function it runs inside, and each `block()` open within that function or listfile.
--- @implNote `global_frame` counts every frame across directories and `frame` restarts at a directory's own
--- listfile, so the listfile of a line sits `frame - 1` global frames below it; a function call and a block
--- open a variable scope, so a macro or an `include` keeps the scope of its caller.
local function scope_of(state, line, command, file, order)
  local frame = tonumber(string.match(line, '"frame":(%d+)') or "")
  local global = tonumber(string.match(line, '"global_frame":(%d+)') or "")
  if frame == nil or global == nil then return "", plan.normalised(file) end
  state.calls[global] = { command = command, file = file, order = order }
  if command == "function" then
    local defined = string.match(line, '"args":%["([^"]*)"')
    if defined ~= nil then state.functions[string.lower(defined)] = true end
  end
  track_block(state, command, global, order)
  local base = global - frame + 1
  local listfile = plan.normalised(state.calls[base] ~= nil and state.calls[base].file or file)
  local scope, floor = directory_of(listfile), base
  for depth = global - 1, base, -1 do
    local call = state.calls[depth]
    if call ~= nil and state.functions[call.command] then
      scope, floor = scope .. "|" .. call.order, depth + 1
      break
    end
  end
  for _, open in ipairs(state.blocks) do
    if open.global >= floor and open.global <= global then scope = scope .. "|block" .. open.id end
  end
  return scope, listfile
end

local function new_state(roots)
  return { files = {}, projects = {}, sources = {}, custom_targets = {}, tests = {}, build_commands = {}, calls = {}, functions = {},
           blocks = {},
           target_properties = {}, created = {},
           fetch = { declared = {}, made_available = {}, populated = {}, sets = {}, touches = {}, reads = {},
                     writes = {}, nested_declared = {}, parent_sets = {}, directory_calls = {}, parents = {},
                     own_definitions = {}, seen = {} },
           project = plan.normalised(roots.project), build = plan.normalised(roots.build) }
end

--- Every file the project's own CMake files wrote into the build, in trace order, the last writer
--- winning: `written` holds `{ parts, where, refused, unspellable }` for `file(WRITE)` and
--- `file(APPEND)`, `configured` holds `{ template, where }` for `configure_file`, and `custom_targets` holds
--- `{ words, where }` by name for `add_custom_target`, its words after the name as the trace expanded them, and
--- `target_properties` holds each target's `CARRIED_TARGET_PROPERTIES` as `{ value, where }` by property name, the
--- last call winning, and the property a variable of `INITIALISING_VARIABLES` gave a target that set none.
--- `tests` holds, by test name, `{ where, directory, environment }`: the call that added it, the generator expression
--- one of its calls names a target file's directory with, and the `$ENV{}` one of them reads; `build_commands` by
--- target the `{ step, where }` of its first `add_custom_command(TARGET)`.
--- `fetch` holds what FetchContent did: `declared` by lowercased name `{ name, args, where, order, conflict }`;
--- `made_available` and `populated` as `{ names, where, order, scope, directory }` in trace order; the project's
--- own `directory_calls` (the commands of `DIRECTORY_COMMANDS`) as `{ command, args, where, order, directory }`;
--- `parents`, by each source directory the project's own `add_subdirectory` added, the directory that added it;
--- the project's own `sets` (`set` and `unset`) as `{ args, unset, where, order, scope, directory }` and
--- `touches` (`option`, `list`, `string`, `cmake_dependent_option`) as `{ command, args, where, order }`; and,
--- by fetched name, `reads` the set of words its own calls spell, `own_definitions` the words its own
--- `add_definitions` calls pass and `parent_sets` the variables its own calls set with `PARENT_SCOPE`; `writes`
--- the build-relative files a fetched project wrote, each with its name; and `nested_declared` the names a
--- fetched project declared, each `{ by, order }`.
--- @param roots `{ project, build, read_dir, read_source }`: the absolute roots, the read's build
--- directory relative to the project, and a reader of a file relative to the project
local function scan(trace_text, roots)
  local state = new_state(roots)
  local order = 0
  for line in string.gmatch(trace_text, "[^\n]+") do
    order = order + 1
    local command = string.lower(string.match(line, '"cmd":"([^"]*)"') or "")
    local file = string.match(line, '"file":"([^"]*)"') or ""
    local scope, listfile = scope_of(state, line, command, file, order)
    local fetched_name, fetched_file = fetched_file_of(file, state.build)
    if fetched_name ~= nil then
      visit_fetched(line, fetched_file, fetched_name, roots, state, command, order, listfile)
    elseif TRACED[command] or FETCH_COMMANDS[command] then
      local entry = daukle.json_parse(line)
      local from_relative = counted_source(entry, state.project, state.build)
      if from_relative ~= nil then
        visit(entry, from_relative, roots, state, order, scope, listfile)
      elseif command == "add_custom_command" then
        record_build_command(state, entry.args or {}, plan.normalised(entry.file or ""))
      end
    end
  end
  local written, configured = {}, {}
  for path, file in pairs(state.files) do
    if file.text ~= nil then written[path] = written_entry(file, roots, state.projects)
    else configured[path] = { template = file.template, where = file.where } end
  end
  state.fetch.seen = nil
  record_initialised_properties(state)
  return { written = written, configured = configured, custom_targets = state.custom_targets, fetch = state.fetch,
           target_properties = state.target_properties, tests = state.tests,
           build_commands = state.build_commands }
end

--- The plan's line for each file a fetched project of `names` wrote, read back from the build that ran it.
--- @implNote compared because a value a fetched project reads only through a file it configures, such as an
--- `@VAR@` in a template, never shows in its call text, so the variable rule cannot see it.
--- @param read_built a reader of a file relative to that build, nil for one that is absent
local function fetched_written_lines(fetch, names, read_built, build_root, project_root)
  local paths = {}
  for path, name in pairs(fetch.writes) do
    if names[name] then paths[#paths + 1] = path end
  end
  table.sort(paths)
  local lines = {}
  for _, path in ipairs(paths) do
    local text = read_built(path)
    lines[#lines + 1] = text == nil and ("fetched-absent " .. path)
                        or ("fetched-" .. plan_line(path, parts_of(text, build_root, project_root)))
  end
  return lines
end

--- What a configure leaves in a build directory that no compiler reads, by build-relative path.
--- @implNote CMake's own bookkeeping is named by the directories and files each generator writes, and a
--- project's package files by extension: pkg-config reads a `.pc` and CMake a `.cmake`. A `.map` is not
--- among them, because a link option may name a linker script, so one a configure wrote is carried or
--- blocks like any other file; protobuf's `cmaketest.map` is removed by the configure that wrote it.
local UNREAD = {
  root_directories = { [".cmake"] = true, _deps = true },
  root_files = { [FILE] = true },
  directories = { CMakeFiles = true, CMakeScripts = true, Testing = true },
  files = { ["CMakeCache.txt"] = true, Makefile = true, [".ninja_deps"] = true, [".ninja_log"] = true,
            ["DartConfiguration.tcl"] = true, ["compile_commands.json"] = true },
  extensions = { cmake = true, pc = true, ninja = true, sln = true, slnx = true, vcxproj = true, filters = true },
  directory_extensions = { xcodeproj = true },
}

local function segments_of(path)
  local segments = {}
  for segment in string.gmatch(path, "[^/]+") do
    if segment ~= "." then segments[#segments + 1] = segment end
  end
  return segments
end

local function is_unread_directory_name(segment, depth)
  return UNREAD.directories[segment] or (depth == 1 and UNREAD.root_directories[segment])
         or UNREAD.directory_extensions[string.match(segment, "%.([^.]+)$") or ""] or false
end

local function is_unread_directory(path)
  for depth, segment in ipairs(segments_of(path)) do
    if is_unread_directory_name(segment, depth) then return true end
  end
  return false
end

local function is_unread_file(path)
  local segments = segments_of(path)
  local name = table.remove(segments)
  if name == nil then return false end
  for depth, segment in ipairs(segments) do
    if is_unread_directory_name(segment, depth) then return true end
  end
  if UNREAD.files[name] or (#segments == 0 and UNREAD.root_files[name]) then return true end
  return UNREAD.extensions[string.match(name, "%.([^.]+)$") or ""] == true
end

local function within(directory, name)
  if directory == "." or directory == "" then return name end
  return directory .. "/" .. name
end

--- @param base the listed directory relative to the build, which decides what is CMake's own
local function files_below(directory, base, prefix, out)
  for _, entry in ipairs(daukle.list(directory) or {}) do
    local relative = prefix == "" and entry.name or (prefix .. "/" .. entry.name)
    if entry.kind ~= "directory" then
      out[#out + 1] = relative
    elseif not is_unread_directory(within(base, relative)) then
      files_below(directory .. "/" .. entry.name, base, relative, out)
    end
  end
  return out
end

--- The files in each build directory, by its path relative to the build, CMake's own directories left out.
--- @param read_dir the read's build directory, relative to the project
local function listings_of(read_dir, directories)
  local listings = {}
  for _, directory in ipairs(directories) do
    listings[directory] = files_below(within(read_dir, directory), directory, "", {})
  end
  return listings
end

--- @implNote the plan compares each such file through `fetched_written_lines`, so a directory holding one, as
--- abseil's `options-pinned.h` sits in protobuf's build root, needs nothing more from this rule.
local function is_written_by_a_carried_fetch(writes, path)
  local name = writes.fetch ~= nil and writes.fetch.writes[path] or nil
  return name ~= nil and (writes.carried_fetches or {})[name] == true
end

--- What one file the read's configure left in a build directory amounts to: `{ carried = path }`, `{ skipped }`
--- for one no compiler reads, or the reason it blocks, `{ blocked }`, `{ configured }` or `{ unknown }`.
local function file_state(writes, path)
  local configured, written = writes.configured[path], writes.written[path]
  if is_unread_file(path) or is_written_by_a_carried_fetch(writes, path) then return { skipped = true } end
  if configured ~= nil then
    return { configured = { path = path, template = configured.template, where = configured.where } }
  end
  if written == nil or values.escapes_cmake(path) then return { unknown = path } end
  if written.refused ~= nil then
    return { blocked = { path = path, where = written.where, why = written.refused } }
  end
  if written.unspellable then
    return { blocked = { path = path, where = written.where,
                         why = "holds a path into the build that the migration cannot spell" } }
  end
  return { carried = path }
end

--- What one build directory a target uses held when the read's configure finished.
--- @param writes `{ written, configured, listings }`, from `scan` and `listings_of`
--- @param directory relative to the build directory, `.` for the build root
--- @return `{ carried = paths }` when each file in it is a written file the migration can carry or one no
--- compiler reads, `{ blocked = { path, where, why } }` naming the first written file that is not,
--- `{ configured = { path, template, where } }` when `configure_file` wrote one, `{ unknown = path }` for a
--- file nothing the trace names wrote, else `{}`
local function directory_state(writes, directory)
  if values.escapes_cmake(directory) or is_unread_directory(directory) then return {} end
  local paths, unknown = {}, nil
  for _, file in ipairs(writes.listings[directory] or {}) do
    local state = file_state(writes, within(directory, file))
    if state.carried ~= nil then
      paths[#paths + 1] = state.carried
    elseif state.unknown ~= nil then
      unknown = unknown or state
    elseif not state.skipped then
      return state
    end
  end
  return unknown or { carried = paths }
end

--- The files of the old build the generated build writes too, as a set: those of a directory a target includes.
--- @param writes `{ written, configured, listings }`, from `scan` and `listings_of`
local function written_again(writes)
  local again = {}
  for directory in pairs(writes.listings) do
    for _, path in ipairs(directory_state(writes, directory).carried or {}) do again[path] = true end
  end
  return again
end

return { FILE = FILE, written_again = written_again, is_unread_file = is_unread_file, arguments_of = arguments_of,
         INITIALISING_VARIABLES = INITIALISING_VARIABLES, is_scoped_elsewhere = is_scoped_elsewhere,
         initialised_value = initialised_value, parts_of = parts_of, plan_line = plan_line, scan = scan,
         listings_of = listings_of, directory_state = directory_state, fetched_written_lines = fetched_written_lines }
