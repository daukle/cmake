local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")

local DEPENDENCIES_ROW = "CMAKE-SURFACE.md: 6. Dependencies"
local CACHE_TYPES = { BOOL = true, STRING = true, PATH = true, FILEPATH = true }
local DIRECTORY = "fetched"

--- The `FetchContent_Declare` keywords a carried fetch may hold, each with whether it takes several values.
--- @implNote an allowlist, so `SOURCE_DIR`, `FIND_PACKAGE_ARGS`, `OVERRIDE_FIND_PACKAGE`, a `PATCH_COMMAND`
--- or `UPDATE_COMMAND`, `SVN`, `HG`, `CVS`, `DOWNLOAD_COMMAND`, `SOURCE_SUBDIR`, `SYSTEM`, `EXCLUDE_FROM_ALL` and
--- anything else block by name: each changes what is fetched or how it is built, which the entry does not carry.
local KEYWORDS = {
  URL = { many = true }, URL_HASH = {}, GIT_REPOSITORY = {}, GIT_TAG = {}, GIT_SHALLOW = {}, GIT_PROGRESS = {},
  DOWNLOAD_EXTRACT_TIMESTAMP = {}, DOWNLOAD_NO_PROGRESS = {},
}

local function is_keyword_shaped(word)
  return string.match(word, "^[A-Z][A-Z0-9_]+$") ~= nil
end

--- The declaration's keywords and their values, or nil and the first keyword that is not carried.
local function keywords_of(args)
  local found, index = {}, 1
  while index <= #args do
    local keyword = args[index]
    local shape = KEYWORDS[keyword]
    if shape == nil then return nil, keyword end
    local taken = {}
    index = index + 1
    while index <= #args and (#taken == 0 or (shape.many and not is_keyword_shaped(args[index]))) do
      taken[#taken + 1] = args[index]
      index = index + 1
    end
    found[keyword] = taken
  end
  return found
end

local function is_commit(ref)
  return string.match(ref, "^%x+$") ~= nil and (#ref == 40 or #ref == 64)
end

--- The archive url GitHub serves for a repository at a tag or a commit, else nil.
--- @implNote a tag is asked for under `refs/tags/`, because `/archive/<ref>` would take a branch of the same
--- name, and a branch moves; measured 2026-11-29, abseil's `refs/tags/20250512.1` archive is byte-identical
--- to `/archive/20250512.1` and its contents to the git checkout.
local function github_archive(repository, ref)
  local trimmed = string.gsub(string.gsub(repository, "/$", ""), "%.git$", "")
  local owner, name = string.match(trimmed, "^https://github%.com/([%w_%.%-]+)/([%w_%.%-]+)$")
  if owner == nil or ref == nil or string.match(ref, "^[%w_%.%-/]+$") == nil then return nil end
  local base = "https://github.com/" .. owner .. "/" .. name .. "/archive/"
  if is_commit(ref) then return base .. ref .. ".tar.gz" end
  return base .. "refs/tags/" .. ref .. ".tar.gz"
end

--- @return `{ url, sha256 }` with `sha256` nil when the migration has to compute it, or `{ why }`
local function source_of(keywords)
  if keywords.GIT_REPOSITORY ~= nil and keywords.URL ~= nil then
    return { why = "names both a URL and a GIT_REPOSITORY" }
  end
  if keywords.GIT_REPOSITORY ~= nil then
    local repository, ref = keywords.GIT_REPOSITORY[1], (keywords.GIT_TAG or {})[1]
    if ref == nil then return { why = "names no GIT_TAG, so it fetches a branch that moves" } end
    local url = github_archive(repository, ref)
    if url == nil then
      return { why = string.format('fetches the git repository "%s", which the migration pins only on GitHub,'
                                   .. ' as the archive of a tag or a commit', repository) }
    end
    return { url = url }
  end
  local urls = keywords.URL or {}
  if #urls ~= 1 then return { why = "names no single URL or GIT_REPOSITORY" } end
  local algorithm, digest = string.match((keywords.URL_HASH or {})[1] or "", "^(%w+)=(%x+)$")
  if algorithm ~= nil and string.upper(algorithm) == "SHA256" and #digest == 64 then
    return { url = urls[1], sha256 = string.lower(digest) }
  end
  return { url = urls[1] }
end

local function download_url(url)
  if not plan.is_absolute(url) then return url end
  if string.sub(url, 1, 1) == "/" then return "file://" .. url end
  return "file:///" .. url
end

--- The script that downloads one archive and writes `ok <digest>` or `error <message>` beside itself.
local function digest_script(url, name)
  return table.concat({
    string.format('file(DOWNLOAD "%s" "${CMAKE_CURRENT_LIST_DIR}/%s.archive" STATUS status)', download_url(url), name),
    "list(GET status 0 code)",
    "if(code EQUAL 0)",
    string.format('  file(SHA256 "${CMAKE_CURRENT_LIST_DIR}/%s.archive" digest)', name),
    string.format('  file(WRITE "${CMAKE_CURRENT_LIST_DIR}/%s.result" "ok ${digest}")', name),
    "else()",
    "  list(GET status 1 message)",
    string.format('  file(WRITE "${CMAKE_CURRENT_LIST_DIR}/%s.result" "error ${message}")', name),
    "endif()",
  }, "\n") .. "\n"
end

--- The SHA-256 of the archive at `url`, downloaded once through the pinned CMake, or nil and why not.
--- @param place `{ cmake, derived }`: the provisioned cmake, and the instance's derived directory relative to
--- the directory `migrate` runs in
local function downloaded_digest(url, name, place)
  daukle.write{ path = DIRECTORY .. "/" .. name .. ".cmake", text = digest_script(url, name) }
  local directory = place.derived .. "/" .. DIRECTORY
  daukle.exec(place.cmake, { "-P", directory .. "/" .. name .. ".cmake" }, { cwd = ".", capture = true, check = false })
  local result = daukle.read(directory .. "/" .. name .. ".result") or ""
  local digest = string.match(result, "^ok (%x+)%s*$")
  if digest ~= nil and #digest == 64 then return string.lower(digest) end
  return nil, string.format('could not be downloaded from "%s" to pin its digest: %s', url,
                            string.match(result, "^error (.*)$") or "the download wrote no result")
end

--- The variable one `set()` call gives, as `{ name, value, cache_type }`, or nil for one that sets nothing here.
local function variable_of(args)
  local values_of, cache_type = {}, nil
  for index = 2, #args do
    if args[index] == "PARENT_SCOPE" then return nil end
    if args[index] == "CACHE" then
      cache_type = args[index + 1]
      break
    end
    values_of[#values_of + 1] = args[index]
  end
  if #values_of == 0 then return nil end
  return { name = args[1], value = table.concat(values_of, ";"), cache_type = cache_type }
end

--- The project's own variables the fetched project reads, each as its last `set()` before `order` left it.
--- @implNote a variable is carried when the fetched project's own calls spell its name, as `${NAME}` or a
--- bare word: what they read is what changes its build, and anything this misses the proof reports.
local function variables_before(fetch, order, reads)
  local by_name = {}
  for _, set in ipairs(fetch.sets) do
    if set.order < order and reads[set.args[1]] then
      local variable = variable_of(set.args)
      if variable ~= nil then
        variable.where = set.where
        by_name[variable.name] = variable
      end
    end
  end
  return by_name
end

--- The manifest's `variables` and `cacheVariables` of one fetch, or nil and why one cannot be carried.
local function manifest_variables(by_name)
  local normal, cache = {}, {}
  for name, variable in pairs(by_name) do
    if values.escapes_a_quoted_argument(variable.value) then
      return nil, string.format('is read with %s, which %s sets to "%s", holding a character daukle/cmake'
                                .. ' refuses in a generated file', name, variable.where, variable.value)
    end
    if variable.cache_type == nil then
      normal[name] = variable.value
    elseif CACHE_TYPES[variable.cache_type] then
      cache[name] = { value = variable.value, type = variable.cache_type }
    else
      return nil, string.format("is read with %s, which %s caches as %s, a type daukle/cmake does not write",
                                name, variable.where, tostring(variable.cache_type))
    end
  end
  return { variables = next(normal) ~= nil and normal or nil, cacheVariables = next(cache) ~= nil and cache or nil }
end

--- One fetch the project made available, as its manifest entry without `targets`, or `{ why, where }`.
local function carried_of(fetch, key, made_available, place)
  local declared = fetch.declared[key]
  if declared == nil then
    return { where = made_available.where, why = "is made available with no FetchContent_Declare the project's"
             .. " own files run" }
  end
  local keywords, refused_keyword = keywords_of(declared.args)
  if keywords == nil then
    return { where = declared.where, why = "declares " .. refused_keyword .. ", which daukle/cmake does not carry" }
  end
  local source = source_of(keywords)
  if source.why ~= nil then return { where = declared.where, why = source.why } end
  if values.escapes_cmake(source.url) then
    return { where = declared.where, why = string.format('fetches "%s", which holds a character daukle/cmake'
                                                         .. ' refuses in a generated file', source.url) }
  end
  local digest, failed = source.sha256, nil
  if digest == nil then digest, failed = downloaded_digest(source.url, key, place) end
  if digest == nil then return { where = declared.where, why = failed } end
  local variables, refused = manifest_variables(variables_before(fetch, made_available.order, fetch.reads[key] or {}))
  if variables == nil then return { where = declared.where, why = refused } end
  return { entry = { name = declared.name, url = source.url, sha256 = digest, variables = variables.variables,
                     cacheVariables = variables.cacheVariables } }
end

--- What the read's FetchContent calls amount to: each fetch the project's own files made available, carried or
--- refused, by lowercased name, and a blocker for each `FetchContent_Populate` they ran.
--- @param fetch the `fetch` field `trace.scan` returned
--- @param place `{ cmake, derived }`, for a digest the declaration does not give
--- @return `{ carried = { [name] = entry }, refused = { [name] = { where, why } }, blockers }`
local function of(fetch, place)
  local out = { carried = {}, refused = {}, blockers = {} }
  for _, made_available in ipairs(fetch.made_available) do
    for _, name in ipairs(made_available.names) do
      local key = string.lower(name)
      if out.carried[key] == nil and out.refused[key] == nil then
        local result = carried_of(fetch, key, made_available, place)
        if result.entry ~= nil then out.carried[key] = result.entry else out.refused[key] = result end
      end
    end
  end
  for _, populated in ipairs(fetch.populated) do
    out.blockers[#out.blockers + 1] = { construct = "FetchContent_Populate(" .. table.concat(populated.names, " ") .. ")",
                                        where = populated.where, why = "populates a project by hand, which"
                                        .. " daukle/cmake does not declare", surface = DEPENDENCIES_ROW }
  end
  return out
end

--- The `fetched` entries of the manifest, each listing the targets the translation links, sorted by name.
--- @param linked `{ [name] = { [target] = true } }`, from the translation
local function manifest_entries(carried, linked)
  local keys = {}
  for key in pairs(carried) do keys[#keys + 1] = key end
  table.sort(keys)
  local entries = {}
  for _, key in ipairs(keys) do
    local entry, targets = {}, {}
    for field, value in pairs(carried[key]) do entry[field] = value end
    for target in pairs(linked[key] or {}) do targets[#targets + 1] = target end
    table.sort(targets)
    if #targets > 0 then entry.targets = targets end
    entries[#entries + 1] = entry
  end
  return entries
end

--- The set of carried fetches by lowercased name, which `trace.directory_state` reads as `carried_fetches`.
local function carried_names(fetched)
  local names = {}
  for key in pairs(fetched.carried) do names[key] = true end
  return names
end

return { of = of, manifest_entries = manifest_entries, carried_names = carried_names, github_archive = github_archive }
