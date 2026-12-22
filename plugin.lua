daukle.plugin{
  api = 1,
  uses = { "provision", "exec", "built", "read", "parse", "write", "list", "json_parse" },
  requires = {
    lifecycle = {
      url = "https://github.com/daukle/lifecycle/releases/download/1.0.0/plugin.lua",
      sha256 = "cc6b7bded429c0259db4c84f450b5f47f8202a75fe5944188037475d77d3d60d",
    },
    -- "cc" and not "c": core refuses a one-letter alias, because a letter
    -- before a colon is a Windows drive letter and daukle.require("c:...")
    -- could never reach it. It is also what the architecture calls this
    -- toolchain.
    cc = {
      url = "https://github.com/daukle/c/releases/download/1.0.0/plugin.lua",
      sha256 = "e87dcffd52e768b0edc736c5727de15b52574d822818840ff0d8e467cfc3f57e",
    },
  },
}

-- A base and its dependents release in lockstep: this digest is the whole of
-- the pin, so any lifecycle release that changes lib/names needs a release
-- here to adopt it. See AUTHORING.md.
local names = daukle.require("lifecycle:lib/names")
local compilers = daukle.require("cc:lib/compilers")
local manifest = daukle.require("lib/manifest")
local cmakes = daukle.require("lib/cmakes")
local drivers = daukle.require("lib/drivers")
local generate = daukle.require("lib/generate")
local file_api = daukle.require("lib/file_api")
local plan = daukle.require("lib/plan")
local migrator = daukle.require("lib/migrator")
local migrate_read = daukle.require("lib/migrate_read")
local clean_copy = daukle.require("lib/clean_copy")
local migrate_tests = daukle.require("lib/migrate_tests")
local trace = daukle.require("lib/trace")
local run_targets = daukle.require("lib/run_targets")
local migrate_run_targets = daukle.require("lib/migrate_run_targets")

daukle.toolchain{
  name = "cmake",
  generate = function(context)
    local spec = manifest.read(context)
    cmakes.assert_host{ os = context.host.os, arch = context.host.arch, version = spec.version }
    -- Both are pure table lookups, and both raise here rather than at configure
    -- time, so a host this plugin cannot serve is named by sync and not by a
    -- CMake invocation several steps later.
    if spec.compiler ~= nil then
      compilers.for_host{ os = context.host.os, arch = context.host.arch, version = spec.compiler }
      drivers.for_host{ os = context.host.os, arch = context.host.arch }
    end
    return { ["CMakeLists.txt"] = generate.render(spec) }
  end,
}

--- One of the programs a CMake release ships beside `cmake` in its `bin`, such as `ctest`.
local function provision_cmake_program(context, spec, program)
  local pick = cmakes.assert_host{ os = context.host.os, arch = context.host.arch,
                                   version = spec.version }
  local root = daukle.provision{
    url = pick.url,
    sha256 = pick.sha256,
    as = "cmake " .. pick.full,
  }
  local suffix = context.host.os == "windows" and ".exe" or ""
  return root:tool(pick.home .. "/bin/" .. program .. suffix)
end

local function provision_cmake(context, spec)
  return provision_cmake_program(context, spec, "cmake")
end

daukle.migrator{
  tool = "cmake",
  toolchain = "cmake",
  run = migrator.run_with(function(context, version, program)
    return provision_cmake_program(context, { version = version }, program)
  end),
}

local function append(argv, extra)
  if extra == nil then return argv end
  for index = 1, #extra do argv[#argv + 1] = extra[index] end
  return argv
end

local function executable_suffix(context)
  return context.host.os == "windows" and ".exe" or ""
end

-- root:path and not root:tool: a tool handle is opaque and only ever
-- executable, and these two are NAMED to CMake as arguments rather than run by
-- daukle. CMake reads a cache value with backslashes as escapes, so a Windows
-- path is spelled the way CMake spells its own.
local function named_path(root, member)
  return (string.gsub(root:path(member), "\\", "/"))
end

local function provision_compiler(context, spec)
  local pick = compilers.for_host{ os = context.host.os, arch = context.host.arch,
                                   version = spec.compiler }
  local root = daukle.provision{
    url = pick.url,
    sha256 = pick.sha256,
    -- The same label daukle/c uses, so a project with both toolchains
    -- provisions one clang rather than two identical trees.
    as = "clang " .. spec.compiler,
  }
  return named_path(root, pick.home .. "/bin/clang" .. executable_suffix(context))
end

local function provision_ninja(context)
  local pick = drivers.for_host{ os = context.host.os, arch = context.host.arch }
  local root = daukle.provision{ url = pick.url, sha256 = pick.sha256,
                                 as = "ninja " .. pick.full }
  return named_path(root, pick.executable .. executable_suffix(context))
end

-- The whole of what "compiler" does, kept in one place because the three
-- settings are one decision: a provisioned compiler is unreachable without a
-- generator that honours it, and that generator is unusable without a build
-- program the host does not have. On macOS the SDK is part of the same
-- decision: CMake 4 no longer picks one, and xpack's clang defaults to the
-- Command Line Tools SDK, which need not be the one the host's ld can read
-- (D-138). "macosx" makes CMake ask xcrun, as Apple's own clang shim does.
local function append_toolchain(argv, context, spec)
  if spec.compiler == nil then
    if spec.generator ~= nil then
      argv[#argv + 1] = "-G"
      argv[#argv + 1] = spec.generator
    end
    return argv
  end
  argv[#argv + 1] = "-G"
  argv[#argv + 1] = "Ninja"
  argv[#argv + 1] = "-DCMAKE_MAKE_PROGRAM=" .. provision_ninja(context)
  argv[#argv + 1] = "-DCMAKE_C_COMPILER=" .. provision_compiler(context, spec)
  if context.host.os == "macos" then
    argv[#argv + 1] = "-DCMAKE_OSX_SYSROOT=macosx"
  end
  return argv
end

--[[ The ambiguity lives here rather than in generation, because a project with
     two executables and no favourite is a buildable project: refusing it when
     the file is written would take cmake:build down with cmake:run.
     @implNote both remedies are named because both exist: "default" picks
     which executable cmake:run means, and cmake:run-<name> reaches any of
     them without choosing. The second arrived with the per-target tasks in
     1.4.0, and until then this message named only the first. ]]
local function refuse_an_unrunnable_project(spec)
  if spec.default ~= nil then return end

  local runnable = {}
  for index = 1, #spec.targets do
    local target = spec.targets[index]
    if target.kind == "executable" then runnable[#runnable + 1] = target.name end
  end
  if #runnable == 0 then
    error("this project declares no executable target, so there is nothing for cmake:run to run",
          0)
  end
  local tasks = {}
  for index = 1, #runnable do
    tasks[index] = "cmake:run-" .. manifest.task_name_of(runnable[index])
  end
  error('this project declares ' .. #runnable .. ' executable targets, so "cmake:run" does not'
        .. ' name one: set "default" to the one it should mean, out of '
        .. table.concat(runnable, ", ") .. ', or run one directly with '
        .. table.concat(tasks, ", "), 0)
end

local BUILD_DIR = "_b"

local function configure_arguments(context, spec, source, build)
  local argv = { "-S", source, "-B", build, "-DCMAKE_BUILD_TYPE=" .. spec.buildType }
  return append_toolchain(argv, context, spec)
end

local function configure(context, spec, extra)
  local argv = configure_arguments(context, spec, ".", BUILD_DIR)
  daukle.exec(provision_cmake(context, spec), append(append(argv, extra), spec.configureArgs))
end

local TRACE = BUILD_DIR .. "/" .. trace.FILE

--- @implNote traced only when the manifest declares a run target, whose command the file API does not name,
--- or a fetched project, whose written files only the trace names; every other plan reads nothing from a trace.
local function needs_a_trace(spec)
  return #spec.runTargets > 0 or #spec.fetched > 0
end

--- @implNote `cmake:configure` writes the trace `cmake:plan` reads, not the plan's own configure, because a fetched
--- project may write a file only when it is missing or differs, as abseil's `options-pinned.h` is: a configure
--- that runs again skips the call, and the trace would no longer name the file. Where the build directory is
--- reused, as a second `daukle migrate` reuses it, the file goes unnamed on the new side only, so the proof fails
--- and never passes on it.
daukle.task{
  name = "cmake:configure",
  run = function(context)
    local spec = manifest.read(context)
    if not needs_a_trace(spec) then return configure(context, spec) end
    daukle.write{ path = TRACE, text = "" }
    configure(context, spec, { "--trace-expand", "--trace-format=json-v1", "--trace-redirect=" .. TRACE })
  end,
}

daukle.task(names.assert_contract(names.BUILD, {
  name = names.qualify("cmake", names.BUILD),
  dependsOn = { "cmake:configure" },
  run = function(context)
    local spec = manifest.read(context)
    local cmake = provision_cmake(context, spec)
    -- Exactly one of the configure-time cache variable and --config takes
    -- effect, and which one depends on the generator, so both are always sent.
    daukle.exec(cmake, append({ "--build", "_b", "--config", spec.buildType }, spec.buildArgs))
  end,
}))

--[[ Runs an executable the build already produced, with runArgs as its argv
     and nothing between them and the program, so no argument is ever written
     into a generated file or reparsed by a shell or by CMake.
     @implNote the working directory is CMake's binary directory, as AUTHORING
     documents: moving it would relocate every file a program writes by
     relative path. ]]
local PROGRAM_CWD = "build/daukle/cmake/_b"

local function file_name_of(spec, target_name)
  for _, target in ipairs(spec.targets) do
    if target.name == target_name then return target.outputName or target_name end
  end
  return target_name
end

local function run_program(context, spec, target_name)
  local program = "_b/" .. generate.RUNTIME_DIRECTORY .. "/" .. file_name_of(spec, target_name)
                  .. executable_suffix(context)
  local result = daukle.exec(daukle.built(program), spec.runArgs or {},
                             { cwd = PROGRAM_CWD, check = false })
  if result.code ~= 0 then
    error(string.format('the program "%s" exited with code %d', target_name, result.code), 0)
  end
end

daukle.task(names.assert_contract(names.RUN, {
  name = names.qualify("cmake", names.RUN),
  dependsOn = { names.qualify("cmake", names.BUILD) },
  run = function(context)
    local spec = manifest.read(context)
    refuse_an_unrunnable_project(spec)
    run_program(context, spec, spec.default.name)
  end,
}))

--[[ One task per target, which is what makes N targets REACHABLE rather than
     merely buildable: cmake:build builds them all and cmake:run needs a
     favourite, so without these a project's second executable has no name.
     The spec's 2.4 specified them, dropped them because a chunk had to spell
     "daukle.toml", and said the registration would be a pure addition once
     that was fixed. daukle.manifest fixed it, and this is that addition. ]]
local function build_target(target_name)
  return function(context)
    local spec = manifest.read(context)
    local cmake = provision_cmake(context, spec)
    daukle.exec(cmake, append({ "--build", "_b", "--target", target_name,
                                "--config", spec.buildType }, spec.buildArgs))
  end
end

--[[ @implNote daukle.parse refuses an executable format and the sandbox has no
     pcall, so parsing daukle.manifest unguarded is FATAL on a project whose
     only manifest is daukle.lua: core accepts one by falling back to the
     overlay when no primary exists. Such a project keeps every lifecycle verb
     and gets no per-target task, because nothing a chunk can reach sees a
     Lua-declared config. ]]
local function declarative_manifest()
  if string.match(daukle.manifest, "%.toml$") == nil then return nil end
  return daukle.parse(daukle.read(daukle.manifest), daukle.manifest)
end

local document = declarative_manifest()
local target_tasks = document ~= nil and manifest.task_targets(document) or {}
local a_target_owns_the_test_task = false
local taken_by_a_target = {}
for _, target in ipairs(target_tasks) do
  if target.task == manifest.TEST_TASK then a_target_owns_the_test_task = true end
  taken_by_a_target[target.task] = true
end

--[[ @implNote a run target named like an executable's run task, as `run-x` for `x` is, takes that task: it is
     the project's own word for running `x`, and both would otherwise claim one name. One named like a
     target or a lifecycle verb is refused by the run's read, so it is left out here. ]]
local run_target_tasks = {}
for _, run_target in ipairs(document ~= nil and run_targets.task_run_targets(document) or {}) do
  if not taken_by_a_target[run_target.task] and not run_targets.RESERVED_TASKS[run_target.task]
     and not run_target_tasks[run_target.task] then
    run_target_tasks[run_target.task] = true
    daukle.task{
      name = "cmake:" .. run_target.task,
      dependsOn = { "cmake:configure" },
      run = build_target(run_target.name),
    }
  end
end

for _, target in ipairs(target_tasks) do
  -- The CMake target keeps the user's case; only the task name is lowercased,
  -- so "--target" takes the original and the two are not interchangeable.
  daukle.task{
    name = "cmake:" .. target.task,
    dependsOn = { "cmake:configure" },
    run = build_target(target.name),
  }
  if target.kind == "executable" and not run_target_tasks["run-" .. target.task] then
    daukle.task{
      name = "cmake:run-" .. target.task,
      dependsOn = { "cmake:" .. target.task },
      run = function(context)
        run_program(context, manifest.read(context), target.name)
      end,
    }
  end
end

--[[ Runs every declared test through the ctest of the pinned CMake, against the build directory
     cmake:build filled, with testArgs after its own flags so -R, -L or -j narrow or widen it.
     @implNote not registered when a target is called "test", which already owns this task name:
     a project with such a target predates the tests key, and taking the name would break it. ]]
if not a_target_owns_the_test_task then
  daukle.task(names.assert_contract(names.TEST, {
    name = names.qualify("cmake", names.TEST),
    dependsOn = { names.qualify("cmake", names.BUILD) },
    run = function(context)
      local spec = manifest.read(context)
      if #spec.tests == 0 then
        error('this project declares no "tests", so there is nothing for cmake:test to run', 0)
      end
      local ctest = provision_cmake_program(context, spec, "ctest")
      daukle.exec(ctest, append({ "--test-dir", "_b", "-C", spec.buildType, "--output-on-failure" },
                                spec.testArgs))
    end,
  }))
end

local function scanned_trace(reply, root, derived)
  return trace.scan(daukle.read(derived .. "/" .. TRACE),
                    { project = root, build = reply.build_root, read_dir = derived .. "/" .. BUILD_DIR,
                      read_source = function(relative) return daukle.read(relative) end })
end

--- The plan's run target lines, read from the configure's trace as the migration's read reads the old build's.
local function run_target_lines(spec, scanned, reply, root)
  if #spec.runTargets == 0 then return {} end
  return migrate_run_targets.plan_lines(migrate_run_targets.of(scanned.custom_targets, reply, root).carried)
end

--- The plan's line for each file a fetched project wrote, as the migration's read writes the old build's.
local function fetched_lines(spec, scanned, reply, root, derived)
  if #spec.fetched == 0 then return {} end
  local names = {}
  for _, entry in ipairs(spec.fetched) do names[string.lower(entry.name)] = true end
  local function read_built(path) return plan.read_if_present(derived .. "/" .. BUILD_DIR .. "/" .. path) end
  return trace.fetched_written_lines(scanned.fetch, names, read_built, reply.build_root, root)
end

local function derived_of(context)
  return "build/daukle/" .. (context.instance or context.toolchain.name)
end

--- Describes the build as CMake evaluated it, in the canonical text a migration's proof compares with the text the old
--- build's read wrote.
--- @implNote the configure runs again with a file API query, so the reply describes the build as it is now.
--- @param listed_tests function(reply) -> what ctest lists for the generated build
local function write_plan(context, spec, listed_tests)
  file_api.write_query(BUILD_DIR)
  configure(context, spec)
  local derived = derived_of(context)
  local reply = file_api.read_reply(derived .. "/" .. BUILD_DIR, spec.buildType)
  local root = reply.source_root .. "/" .. context.root
  local listed = listed_tests(reply)
  local tests = migrate_tests.of(listed, reply, root)
  local written = {}
  for _, file in ipairs(spec.writtenFiles) do
    local text = daukle.read(derived .. "/" .. BUILD_DIR .. "/" .. file.path)
    written[#written + 1] = trace.plan_line(file.path, trace.parts_of(text, reply.build_root, root))
  end
  local scanned = needs_a_trace(spec) and scanned_trace(reply, root, derived) or nil
  for _, line in ipairs(scanned ~= nil and fetched_lines(spec, scanned, reply, root, derived) or {}) do
    written[#written + 1] = line
  end
  local function read_built(path) return plan.read_if_present(derived .. "/" .. BUILD_DIR .. "/" .. path) end
  daukle.write{ path = plan.FILE, text = plan.text(reply, root, migrate_read.plan_lines(tests), written,
                                                   scanned ~= nil and run_target_lines(spec, scanned, reply, root)
                                                   or {}, read_built) }
end

daukle.task{
  name = "cmake:plan",
  dependsOn = { names.qualify("cmake", names.BUILD) },
  run = function(context)
    local spec = manifest.read(context)
    write_plan(context, spec, function()
      return migrate_read.tests_of(provision_cmake(context, spec), provision_cmake_program(context, spec, "ctest"),
                                   BUILD_DIR, spec.buildType)
    end)
  end,
}

--- Each test of the manifest as `{ name, text }`, its text being all it is run with but the files of targets.
local function tests_to_prove(spec)
  local out = {}
  for index, test in ipairs(spec.tests) do
    local words = {}
    for _, argument in ipairs(test.args) do
      if type(argument) ~= "table" or argument.target == nil then
        words[#words + 1] = migrate_tests.plan_words({ argument })[1]
      end
    end
    for _, variable in ipairs(test.environment) do words[#words + 1] = variable.value end
    out[index] = { name = test.name, text = table.concat(words, "\n") }
  end
  return out
end

--- Every source the manifest names, relative to the directory the task runs in.
--- @param instance_root the instance's own directory, and `root` the one the task runs in, both absolute
local function sources_to_prove(spec, instance_root, root)
  local out = {}
  for _, target in ipairs(spec.targets) do
    for _, source in ipairs(target.sources) do
      out[#out + 1] = plan.project_relative(source, plan.normalised(instance_root), root) or source
    end
  end
  return out
end

--- The proof of a migration: the plan core compares, and the migrated project built and tested in a clean copy.
--- @implNote the plan's tests are listed in the copy, because ctest leaves out the command of a program not built yet:
--- listing them in the project would build the project a second time.
daukle.task{
  name = "cmake:plan.clean-copy",
  dependsOn = { "cmake:configure" },
  run = function(context)
    local spec = manifest.read(context)
    local cmake, ctest = provision_cmake(context, spec), provision_cmake_program(context, spec, "ctest")
    write_plan(context, spec, function(reply)
      local root = plan.normalised(reply.source_root .. "/../../..")
      return clean_copy.check({
        cmake = cmake, ctest = ctest, configuration = spec.buildType, old_configuration = migrate_read.BUILD_TYPE,
        derived = derived_of(context), read_dir = derived_of(context) .. "/" .. migrate_read.READ_DIR,
        read_dir_name = migrate_read.READ_DIR, root = root,
        configure = function(source, build)
          return daukle.exec(cmake, configure_arguments(context, spec, source, build), { check = false })
        end,
        list = function(build, copy)
          return migrate_tests.listed(ctest, build, spec.buildType, { from = copy, to = root })
        end }, tests_to_prove(spec),
        sources_to_prove(spec, reply.source_root .. "/" .. context.root, root))
    end)
  end,
}
