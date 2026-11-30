local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")

local TESTING_ROW = "CMAKE-SURFACE.md: 8. Testing"
--- The properties that hold test or fixture names, and the manifest key each is carried as.
local NAME_LIST_PROPERTIES = {
  { property = "DEPENDS", key = "depends" },
  { property = "FIXTURES_SETUP", key = "fixturesSetup" },
  { property = "FIXTURES_REQUIRED", key = "fixturesRequired" },
  { property = "FIXTURES_CLEANUP", key = "fixturesCleanup" },
}

local CARRIED_PROPERTIES = { WORKING_DIRECTORY = true, LABELS = true, TIMEOUT = true, WILL_FAIL = true,
                             ENVIRONMENT = true }
for _, list in ipairs(NAME_LIST_PROPERTIES) do CARRIED_PROPERTIES[list.property] = true end

--- ctest's own description of every test a configured build declares.
--- @param build_dir the build directory, relative to the directory ctest runs in
local function listed(ctest, build_dir, configuration)
  local result = daukle.exec(ctest, { "--show-only=json-v1", "--test-dir", build_dir, "-C", configuration },
                             { capture = true, check = false })
  if result.code ~= 0 then
    error("ctest could not list the tests of " .. build_dir .. ":\n" .. (result.stderr or ""), 0)
  end
  return daukle.json_parse(result.stdout).tests or {}
end

--- @implNote a multi-config generator names a test's program only once that configuration is
--- built, so a listed test without a command means the build has to run first.
local function needs_build(tests)
  for _, test in ipairs(tests) do
    if test.command == nil then return true end
  end
  return false
end

local function target_of_program(program, reply)
  local wanted = plan.normalised(program)
  for name, target in pairs(reply.targets) do
    for _, artifact in ipairs(target.artifacts or {}) do
      local full = plan.normalised(reply.build_root .. "/" .. artifact.path)
      if plan.normalised(artifact.path) == wanted or full == wanted then return name end
    end
  end
  return nil
end

local function property_of(test, name)
  for _, property in ipairs(test.properties or {}) do
    if property.name == name then return property.value end
  end
  return nil
end

local function blocker(test, why)
  return { construct = test.name, where = "CMakeLists.txt", why = why, surface = TESTING_ROW }
end

local function is_build_root(path, build_root)
  return plan.normalised(path) == plan.normalised(build_root)
end

local function build_relative(path, build_root)
  local full, base = plan.normalised(path), plan.normalised(build_root)
  if string.sub(full, 1, #base + 1) ~= base .. "/" then return nil end
  return string.sub(full, #base + 2)
end

--- A configured working directory as `daukle/cmake` declares one: nil for the build root, `{ build }` for
--- one in the build, a project directory as a string; and why it cannot be carried, else nil.
local function directory_of(directory, reply, root)
  if directory == nil or is_build_root(directory, reply.build_root) then return nil, nil end
  local in_build = build_relative(directory, reply.build_root)
  local relative = in_build or plan.project_relative(directory, reply.source_root, root)
  if relative == nil or (in_build == nil and string.sub(relative, 1, 6) == "build/") then
    return nil, 'runs in "' .. directory .. '", outside the project'
  end
  if values.escapes_cmake(relative) then
    return nil, 'runs in "' .. directory .. '", which holds a character daukle/cmake refuses in a generated file'
  end
  if in_build ~= nil then return { build = in_build }, nil end
  return relative, nil
end

local function working_directory_of(test, reply, root)
  return directory_of(property_of(test, "WORKING_DIRECTORY"), reply, root)
end

--- A list-valued property as ctest reports it: a list, or one `;`-separated string.
local function list_of(test, name)
  local value = property_of(test, name)
  if value == nil then return {} end
  if type(value) == "table" then return value end
  local items = {}
  for item in string.gmatch(value, "[^;]+") do items[#items + 1] = item end
  return items
end

--- Each name list, and a blocker for a name `daukle/cmake` cannot write as one word.
local function name_lists_of(test, blockers)
  local lists = {}
  for _, list in ipairs(NAME_LIST_PROPERTIES) do
    lists[list.key] = list_of(test, list.property)
    for _, name in ipairs(lists[list.key]) do
      if string.match(name, "^[%w_%.%-]+$") == nil then
        blockers[#blockers + 1] = blocker(test, string.format('sets %s to "%s", and daukle/cmake writes only'
                                          .. ' names of letters, digits, ".", "_" and "-"', list.property, name))
      end
    end
  end
  return lists
end

--- Whether a folded text holds a root as a whole path: after its start or a separator of words or of a list,
--- and before its end or a `/`.
--- @implNote a short root such as `/app` would otherwise be found in `/opt/app/bin`, `/application` or `/app2`.
local function holds_a_root(folded, root)
  local from = 1
  while true do
    local at, stop = string.find(folded, root, from, true)
    if at == nil then return false end
    local starts = at == 1 or string.find(string.sub(folded, at - 1, at - 1), "[=:; ]") ~= nil
    local ends = stop == #folded or string.sub(folded, stop + 1, stop + 1) == "/"
    if starts and ends then return true end
    from = at + 1
  end
end

--- Whether a value holds an absolute path below the project or the read's build, in any spelling CMake writes.
local function holds_a_path_into(value, reply, root)
  local folded = string.lower((string.gsub(value, "\\", "/")))
  for _, base in ipairs({ reply.build_root, root }) do
    if holds_a_root(folded, string.lower(plan.normalised(base))) then return true end
  end
  return false
end

--- Whether a value holds the project root's text anywhere, as core's own check of a generated file finds it.
--- @implNote core refuses such a file whether or not the text is a path, as `/app` inside `/opt/app/bin` is not.
local function names_the_project_root(value, root)
  local folded = string.lower((string.gsub(value, "\\", "/")))
  return string.find(folded, string.lower(plan.normalised(root)), 1, true) ~= nil
end

--- Why one `ENVIRONMENT` assignment cannot be carried, else nil.
--- @implNote a path into the project or the read's build would be carried as the literal path of the migration's
--- own read, as a test argument into the old build would be, so it blocks.
local function environment_why(assignment, name, value, seen, reply, root)
  if name == nil then
    return string.format('sets ENVIRONMENT to "%s", which is not a NAME=value daukle/cmake writes', assignment)
  elseif seen[string.upper(name)] then
    return string.format("sets %s twice in ENVIRONMENT, and daukle/cmake gives a test each variable once", name)
  elseif values.escapes_cmake(value) then
    return string.format('sets %s to "%s" in ENVIRONMENT, which holds a character daukle/cmake refuses in a'
                         .. ' generated file', name, value)
  elseif holds_a_path_into(value, reply, root) then
    return string.format('sets %s in ENVIRONMENT to a path in the project or its build, "%s", which daukle/cmake'
                         .. ' does not carry', name, value)
  elseif names_the_project_root(value, root) then
    return string.format('sets %s in ENVIRONMENT to "%s", which holds the text of the project root, and daukle'
                         .. ' refuses a generated file that names it', name, value)
  end
  return nil
end

--- A test's `ENVIRONMENT` as `{ name, value }` pairs sorted by name, and a blocker for an assignment
--- `daukle/cmake` cannot write.
local function environment_of(test, reply, root, blockers)
  local variables, seen = {}, {}
  for _, assignment in ipairs(list_of(test, "ENVIRONMENT")) do
    local name, value = string.match(assignment, "^([%a_][%w_]*)=(.*)$")
    local why = environment_why(assignment, name, value, seen, reply, root)
    if why ~= nil then
      blockers[#blockers + 1] = blocker(test, why)
    else
      seen[string.upper(name)] = true
      variables[#variables + 1] = { name = name, value = value }
    end
  end
  table.sort(variables, function(left, right) return left.name < right.name end)
  return variables
end

local function refused_in_path(text, refuse)
  if not values.escapes_cmake(text) then return false end
  refuse('passes "' .. text .. '", which holds a character daukle/cmake refuses in a generated file')
  return true
end

--- A configured argument as `daukle/cmake` declares one: a string, `{ build }` or `{ path }`.
--- @param refuse function(why), called for what the argument holds that cannot be carried
local function argument_of(text, reply, root, refuse)
  if plan.is_absolute(text) then
    local in_build = build_relative(text, reply.build_root)
    if in_build ~= nil then
      if refused_in_path(in_build, refuse) then return text end
      return { build = in_build .. (string.match(text, "[/\\]$") ~= nil and "/" or "") }
    end
    if is_build_root(text, reply.build_root) then
      refuse('passes "' .. text .. '", which lies in the old build')
      return text
    end
    local relative = plan.project_relative(text, reply.source_root, root)
    if relative ~= nil then
      if refused_in_path(relative, refuse) then return text end
      return { path = relative }
    end
  end
  refused_in_path(text, refuse)
  return text
end

local function test_entry(test, reply, root, blockers)
  local target = target_of_program(test.command[1], reply)
  if target == nil then
    blockers[#blockers + 1] = blocker(test, 'runs "' .. test.command[1] .. '", which is not a target this'
                                      .. ' project builds')
    return nil
  end
  for _, property in ipairs(test.properties or {}) do
    if not CARRIED_PROPERTIES[property.name] then
      blockers[#blockers + 1] = blocker(test, "sets the test property " .. property.name
                                        .. ", which daukle/cmake does not declare")
    end
  end
  local function refuse(why) blockers[#blockers + 1] = blocker(test, why) end
  local args = {}
  for index = 2, #test.command do
    args[#args + 1] = argument_of(test.command[index], reply, root, refuse)
  end
  local directory, outside = working_directory_of(test, reply, root)
  if outside ~= nil then blockers[#blockers + 1] = blocker(test, outside) end
  local timeout = tonumber(property_of(test, "TIMEOUT") or "")
  local will_fail = property_of(test, "WILL_FAIL")
  local entry = { name = test.name, target = target, args = args, workingDirectory = directory,
                  labels = list_of(test, "LABELS"), timeout = timeout,
                  willFail = will_fail == true or will_fail == "ON" or will_fail == "TRUE" or will_fail == "1",
                  environment = environment_of(test, reply, root, blockers) }
  for key, names in pairs(name_lists_of(test, blockers)) do entry[key] = names end
  return entry
end

--- Every listed test as `daukle/cmake` declares one, sorted by name, and what blocks the rest.
--- @return tests, blockers
local function of(listed_tests, reply, root)
  local tests, blockers = {}, {}
  for _, test in ipairs(listed_tests) do
    local entry = test_entry(test, reply, root, blockers)
    if entry ~= nil then tests[#tests + 1] = entry end
  end
  table.sort(tests, function(left, right) return left.name < right.name end)
  return tests, blockers
end

--- A program's arguments as the plan spells them, each root a prefix.
local function plan_words(args)
  local words = {}
  for _, argument in ipairs(args) do
    if type(argument) ~= "table" then
      words[#words + 1] = argument
    elseif argument.build ~= nil then
      words[#words + 1] = "build:" .. argument.build
    else
      words[#words + 1] = "project:" .. argument.path
    end
  end
  return words
end

--- The plan's line for one test, the same on both sides of the proof.
local function plan_line(test)
  local directory = test.workingDirectory
  if type(directory) == "table" then directory = "build:" .. directory.build end
  local line = string.format("test %s %s args=%s directory=%s labels=%s timeout=%s will-fail=%s", test.name,
                             test.target, table.concat(plan_words(test.args), " "), directory or "-",
                             table.concat(test.labels, ";"),
                             test.timeout ~= nil and string.format("%d", test.timeout) or "-",
                             test.willFail and "yes" or "no")
  for _, list in ipairs(NAME_LIST_PROPERTIES) do
    line = line .. " " .. list.key .. "=" .. table.concat(test[list.key], ";")
  end
  local assignments = {}
  for index, variable in ipairs(test.environment) do assignments[index] = variable.name .. "=" .. variable.value end
  return line .. " environment=" .. table.concat(assignments, ";")
end

--- The `tests` entries of the manifest, leaving out every property at its default.
local function manifest_entries(tests)
  local entries = {}
  for _, test in ipairs(tests) do
    entries[#entries + 1] = {
      name = test.name, target = test.target,
      args = #test.args > 0 and test.args or nil,
      workingDirectory = test.workingDirectory,
      labels = #test.labels > 0 and test.labels or nil,
      timeout = test.timeout,
      willFail = test.willFail or nil,
    }
    for _, list in ipairs(NAME_LIST_PROPERTIES) do
      if #test[list.key] > 0 then entries[#entries][list.key] = test[list.key] end
    end
    if #test.environment > 0 then
      entries[#entries].environment = {}
      for _, variable in ipairs(test.environment) do entries[#entries].environment[variable.name] = variable.value end
    end
  end
  return entries
end

return { listed = listed, needs_build = needs_build, of = of, plan_line = plan_line,
         manifest_entries = manifest_entries, argument_of = argument_of, directory_of = directory_of,
         plan_words = plan_words }
