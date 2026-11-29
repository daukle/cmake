local file_api = daukle.require("lib/file_api")
local plan = daukle.require("lib/plan")
local migrate_tests = daukle.require("lib/migrate_tests")
local trace = daukle.require("lib/trace")

local READ_DIR = "migrate-read"
local CMAKE_VERSION = "4.4"
local BUILD_TYPE = "Debug"

local function climb_of(dir)
  local climb = ""
  for segment in string.gmatch(dir or "", "[^/]+") do
    if segment ~= "." then climb = climb .. "../" end
  end
  return climb
end

local function derived_of(context)
  return "build/daukle/" .. context.instance
end

--- The path from the project's own directory to the read's build directory.
local function read_dir_from_project(context)
  return climb_of(context.dir) .. derived_of(context) .. "/" .. READ_DIR
end

--- The directory every path of the translation is relative to: the instance's own, which CMake
--- reports as the source directory and `daukle/cmake` resolves an instance's paths against.
local function instance_root_of(reply)
  return reply.source_root
end

--- The tests ctest lists in `build_dir`, building it first when ctest cannot name a program yet.
--- @param build_dir relative to the directory the task or migrator runs in
local function tests_of(cmake, ctest, build_dir, configuration)
  local listed = migrate_tests.listed(ctest, build_dir, configuration)
  if migrate_tests.needs_build(listed) then
    daukle.exec(cmake, { "--build", build_dir, "--config", configuration })
    listed = migrate_tests.listed(ctest, build_dir, configuration)
  end
  return listed
end

local function plan_lines(tests)
  local lines = {}
  for _, test in ipairs(tests) do lines[#lines + 1] = migrate_tests.plan_line(test) end
  return lines
end

--- The first paragraph of the first `CMake Error`, on one line: what CMake said stopped the configure.
local function configure_error_of(output, code)
  local lines, inside = {}, false
  for line in string.gmatch(output .. "\n", "([^\n]*)\n") do
    line = string.gsub(line, "\r$", "")
    if inside then
      if string.find(line, "Call Stack", 1, true) == 1 then break end
      if string.match(line, "^%s*$") then
        if #lines > 0 then break end
      else
        lines[#lines + 1] = string.match(line, "^%s*(.-)%s*$")
      end
    elseif string.find(line, "CMake Error", 1, true) == 1 then
      inside = true
    end
  end
  if #lines == 0 then return "cmake exited with code " .. code end
  return table.concat(lines, " ")
end

--- Configures the project's own CMake files once, with a file API query and a trace of what they wrote.
--- @param provision function(context, version, program) -> tool handle of `cmake` or `ctest`
--- @return { reply, root, tests, test_blockers, writes }, or { configure_error } when the configure failed
local function read(context, provision)
  file_api.write_query(READ_DIR)
  local cmake = provision(context, CMAKE_VERSION, "cmake")
  local read_dir = read_dir_from_project(context)
  local configured = daukle.exec(cmake, { "-S", ".", "-B", read_dir, "-DCMAKE_BUILD_TYPE=" .. BUILD_TYPE,
                                          "--trace-expand", "--trace-format=json-v1",
                                          "--trace-redirect=" .. read_dir .. "/" .. trace.FILE },
                                 { cwd = context.dir or ".", capture = true, check = false })
  if configured.code ~= 0 then
    return { configure_error = configure_error_of((configured.stderr or "") .. "\n" .. (configured.stdout or ""),
                                                  configured.code) }
  end
  local read_dir_in_project = derived_of(context) .. "/" .. READ_DIR
  local reply = file_api.read_reply(read_dir_in_project, BUILD_TYPE)
  local root = instance_root_of(reply)
  local traced = daukle.read(read_dir_in_project .. "/" .. trace.FILE)
  local writes = { written = trace.written_files(traced, root, reply.build_root),
                   configured = trace.configured_files(traced, root, reply.build_root),
                   read_dir = read_dir_in_project }
  local listed = tests_of(cmake, provision(context, CMAKE_VERSION, "ctest"), READ_DIR, BUILD_TYPE)
  local tests, test_blockers = migrate_tests.of(listed, reply, root)
  return { reply = reply, root = root, tests = tests, test_blockers = test_blockers, writes = writes }
end

--- The plan's line for each file the translation carries, read back from what the configure wrote.
local function written_lines(read, written_files)
  local lines = {}
  for _, file in ipairs(written_files or {}) do
    local text = daukle.read(read.writes.read_dir .. "/" .. file.path)
    lines[#lines + 1] = trace.plan_line(file.path, trace.parts_of(text, read.reply.build_root, read.root))
  end
  return lines
end

--- Writes the old side of the proof's plan, once the translation has said which files it carries.
local function write_plan(read, written_files)
  daukle.write{ path = READ_DIR .. "/" .. plan.FILE,
                text = plan.text(read.reply, read.root, plan_lines(read.tests), written_lines(read, written_files)) }
end

return { read = read, write_plan = write_plan, tests_of = tests_of, plan_lines = plan_lines, READ_DIR = READ_DIR, CMAKE_VERSION = CMAKE_VERSION, BUILD_TYPE = BUILD_TYPE,
         derived_of = derived_of }
