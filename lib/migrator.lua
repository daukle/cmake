local migrate_read = daukle.require("lib/migrate_read")
local migrate_translate = daukle.require("lib/migrate_translate")
local plan = daukle.require("lib/plan")
local migrate_blockers = daukle.require("lib/migrate_blockers")
local migrate_notes = daukle.require("lib/migrate_notes")
local migrate_owned = daukle.require("lib/migrate_owned")
local migrate_tests = daukle.require("lib/migrate_tests")
local clean_copy = daukle.require("lib/clean_copy")
local build_tree = daukle.require("lib/build_tree")
local migrate_run_targets = daukle.require("lib/migrate_run_targets")

local ROOT_FILE = "CMakeLists.txt"

local function within(dir, name)
  if dir == nil or dir == "." then return name end
  return dir .. "/" .. name
end

local function append(list, more)
  for _, item in ipairs(more) do list[#list + 1] = item end
  return list
end

local function proof_of(context)
  local derived = migrate_read.derived_of(context)
  return { task = context.instance .. ":plan.clean-copy",
           compare = { { old = derived .. "/" .. migrate_read.READ_DIR .. "/" .. plan.FILE,
                         new = derived .. "/" .. plan.FILE, as = "bytes" } } }
end

--- @implNote the proof is still named so core reports only the configure, and core runs no proof
--- of a blocked migration.
local function unconfigured(context, configure_error)
  return {
    blockers = { { construct = ROOT_FILE, where = within(context.dir, ROOT_FILE),
                   why = "does not configure on this host, so CMake cannot report its targets: " .. configure_error } },
    proof = proof_of(context),
  }
end

--- @implNote only the instance at the root names the project, as the Gradle migrator names it from
--- the build `migrate` runs in: several CMake projects below the root would each claim the one name.
local function is_at_root(context)
  return context.dir == nil or context.dir == "."
end

local function nested_project_note(context, translated)
  local version = translated.version ~= migrate_translate.UNVERSIONED and (" VERSION " .. translated.version) or ""
  return string.format("project(%s%s) in %s names a project below the root, so the manifest keeps its own"
                       .. " name and version", translated.project, version, within(context.dir, ROOT_FILE))
end

local function leave_for_the_proof(read, owned)
  local left = {}
  append(append(left, read.left), read.empty_directories)
  clean_copy.leave(migrate_read.READ_DIR, owned, left, (build_tree.built_files(read.reply)))
end

--- @param provision function(context, version, program) -> the provisioned `cmake` or `ctest`
local function run_with(provision)
  return function(context)
    local read = migrate_read.read(context, provision)
    if read.configure_error ~= nil then return unconfigured(context, read.configure_error) end
    local reply, root = read.reply, read.root
    local translated = migrate_translate.translate(reply, root, migrate_read.BUILD_TYPE,
                                                   daukle.read(within(context.dir, ROOT_FILE)),
                                                   migrate_read.CMAKE_VERSION, read.writes, read.fetched)
    migrate_read.write_plan(read, translated.config.writtenFiles)
    if #read.tests > 0 then translated.config.tests = migrate_tests.manifest_entries(read.tests) end
    if #read.run_targets.carried > 0 then
      translated.config.runTargets = migrate_run_targets.manifest_entries(read.run_targets.carried)
    end
    local manifest = { toolchains = { [context.instance] = translated.config } }
    local notes = append(migrate_notes.of(reply, root, translated), read.run_targets.notes)
    if is_at_root(context) then
      manifest.project, manifest.version = translated.project, translated.version
    else
      notes[#notes + 1] = nested_project_note(context, translated)
    end
    local owned, foreign_directories = migrate_owned.of(context, read.moved, read.run_root, read.found)
    leave_for_the_proof(read, owned)
    local blockers = migrate_blockers.foreign_directory_blockers(foreign_directories)
    append(blockers, migrate_blockers.of(reply, root, translated, read.writes, read.run_targets, read.fetched))
    append(blockers, read.fetched.blockers)
    append(blockers, read.test_blockers)
    append(blockers, migrate_blockers.scratch_path_blockers(translated.config, migrate_read.derived_of(context)))
    return {
      manifest = manifest,
      foreign = {},
      blockers = blockers,
      notes = notes,
      owned = owned,
      proof = proof_of(context),
    }
  end
end

return { run_with = run_with }
