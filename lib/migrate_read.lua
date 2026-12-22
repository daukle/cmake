local file_api = daukle.require("lib/file_api")
local plan = daukle.require("lib/plan")
local migrate_tests = daukle.require("lib/migrate_tests")
local trace = daukle.require("lib/trace")
local migrate_run_targets = daukle.require("lib/migrate_run_targets")
local migrate_owned = daukle.require("lib/migrate_owned")
local build_tree = daukle.require("lib/build_tree")
local host_paths = daukle.require("lib/host_paths")
local clean_copy = daukle.require("lib/clean_copy")
local migrate_fetched = daukle.require("lib/migrate_fetched")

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
  table.sort(lines)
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

local function within(dir, name)
  if dir == nil or dir == "." then return name end
  return dir .. "/" .. name
end

--- Every include directory a target of the read takes from the build, relative to the build.
local function build_include_directories(reply)
  local directories, seen = {}, {}
  for _, target in pairs(reply.targets) do
    for _, group in ipairs(target.compileGroups or {}) do
      for _, include in ipairs(group.includes or {}) do
        local directory = plan.build_relative(include.path, reply.source_root, reply.build_root)
        if directory ~= nil and not seen[directory] then
          seen[directory] = true
          directories[#directories + 1] = directory
        end
      end
    end
  end
  return directories
end

--- What the read's configure wrote into the build: the trace's files and each include directory's listing.
--- @implNote listed before `tests_of`, which builds on a multi-config generator only, so what is carried does
--- not depend on the generator; a file a build step (`add_custom_command`, `PRE_BUILD`, `POST_BUILD`) writes
--- into a carried directory is a recorded residual, not carried and not blocked.
local function writes_of(context, reply, root, read_dir_in_project)
  local traced = daukle.read(read_dir_in_project .. "/" .. trace.FILE)
  local function read_source(relative) return daukle.read(within(context.dir, relative)) end
  local writes = trace.scan(traced, { project = root, build = reply.build_root, read_dir = read_dir_in_project,
                                      read_source = read_source })
  writes.listings = trace.listings_of(read_dir_in_project, build_include_directories(reply))
  return writes
end

--- Configures the project's own CMake files once, with a file API query and a trace of what they wrote.
--- @param provision function(context, version, program) -> tool handle of `cmake` or `ctest`
--- @return { reply, root, tests, test_blockers, writes, fetched, run_targets }, or { configure_error } when the configure
--- failed; `run_targets` is what `migrate_run_targets.of` returned and `fetched` what `migrate_fetched.of` did
local function read(context, provision)
  local cmake = provision(context, CMAKE_VERSION, "cmake")
  local read_dir = read_dir_from_project(context)
  clean_copy.remove_copy(cmake, derived_of(context))
  daukle.exec(cmake, { "-E", "rm", "-rf", read_dir }, { cwd = context.dir or "." })
  file_api.write_query(READ_DIR)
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
  local writes = writes_of(context, reply, root, read_dir_in_project)
  local left, empty_directories = build_tree.files_left(read_dir_in_project, writes)
  local run_root = plan.normalised(reply.source_root .. "/" .. climb_of(context.dir))
  local implicit_includes = {}
  for _, directory in ipairs(reply.implicit_includes) do implicit_includes[plan.normalised(directory)] = true end
  local fetched = migrate_fetched.of(writes.fetch, {
    cmake = cmake, derived = derived_of(context), read_dir = read_dir_in_project, build = plan.normalised(reply.build_root),
    run_root = run_root, project = plan.normalised(root),
    implicit_includes = implicit_includes })
  writes.carried_fetches = migrate_fetched.carried_names(fetched)
  local listed = tests_of(cmake, provision(context, CMAKE_VERSION, "ctest"), READ_DIR, BUILD_TYPE)
  local moved = migrate_owned.moved_files(context, reply, root)
  local texts = migrate_tests.texts_of(listed)
  for _, text in ipairs(migrate_run_targets.texts_of(writes.custom_targets)) do texts[#texts + 1] = text end
  local found = host_paths.found_among(cmake, derived_of(context), texts,
                                       migrate_owned.directories_to_resolve(context, moved, run_root))
  local understood = { reply = reply, root = root, writes = writes, left = left, found = found, moved = moved,
                       empty_directories = empty_directories,
                       read_source = function(relative)
                         return migrate_owned.read_project_file(within(context.dir, relative))
                       end }
  local tests, test_blockers = migrate_tests.of(listed, reply, root, understood)
  return { reply = reply, root = root, tests = tests, test_blockers = test_blockers, writes = writes, fetched = fetched,
           run_targets = migrate_run_targets.of(writes.custom_targets, reply, root, understood),
           left = left, empty_directories = empty_directories, moved = moved, run_root = run_root, found = found,
           read_dir = read_dir_in_project }
end

--- The plan's line for each file the translation carries, read back from what the configure wrote.
local function written_lines(read, written_files)
  local lines = {}
  for _, file in ipairs(written_files or {}) do
    local text = daukle.read(read.read_dir .. "/" .. file.path)
    lines[#lines + 1] = trace.plan_line(file.path, trace.parts_of(text, read.reply.build_root, read.root))
  end
  return lines
end

--- The plan's line for each file a carried fetch wrote, read back from what the configure wrote.
local function fetched_lines(read)
  local function read_built(path) return plan.read_if_present(read.read_dir .. "/" .. path) end
  return trace.fetched_written_lines(read.writes.fetch, migrate_fetched.carried_names(read.fetched), read_built,
                                     read.reply.build_root, read.root)
end

--- Writes the old side of the proof's plan, once the translation has said which files it carries.
local function write_plan(read, written_files)
  local written = written_lines(read, written_files)
  for _, line in ipairs(fetched_lines(read)) do written[#written + 1] = line end
  daukle.write{ path = READ_DIR .. "/" .. plan.FILE,
                text = plan.text(read.reply, read.root, plan_lines(read.tests), written,
                                 migrate_run_targets.plan_lines(read.run_targets.carried),
                                 function(path) return plan.read_if_present(read.read_dir .. "/" .. path) end) }
end

return { read = read, write_plan = write_plan, tests_of = tests_of, plan_lines = plan_lines, READ_DIR = READ_DIR,
         CMAKE_VERSION = CMAKE_VERSION, BUILD_TYPE = BUILD_TYPE, derived_of = derived_of }
