local plan = daukle.require("lib/plan")
local values = daukle.require("lib/values")
local taint = daukle.require("lib/taint")

--- The characters CMake accepts in a variable name it replaces in a configured file.
local NAME = "[%w_/%.%+%-]+"

local DEFINE = "#([ \t]*)cmakedefine[ \t]+([%w_]*)"
local DEFINE_01 = "#([ \t]*)cmakedefine01[ \t]+([%w_]*)"

local REFERENCE_KINDS = { [""] = true, ENV = true, CACHE = true }

--- @implNote CMake configures a file a line at a time and ends every line it writes with a newline, the last one
--- included, in the host's style unless `NEWLINE_STYLE` says otherwise, so lines are compared without their ends.
local function lines_of(text)
  local lines = {}
  for line in string.gmatch(text, "([^\n]*)\n") do lines[#lines + 1] = (string.gsub(line, "\r$", "")) end
  local last = string.match(text, "([^\n]+)$")
  if last ~= nil then lines[#lines + 1] = (string.gsub(last, "\r$", "")) end
  return lines
end

local function replaced(text, old, new)
  local out, from = {}, 1
  while true do
    local at, stop = string.find(text, old, from, true)
    if at == nil then break end
    out[#out + 1] = string.sub(text, from, at - 1) .. new
    from = stop + 1
  end
  out[#out + 1] = string.sub(text, from)
  return table.concat(out)
end

--- A line as `{ text }` literals and `{ name, kind }` references, else nil and why it cannot be read.
local function tokens_of(line, at_only)
  local tokens, literal, position = {}, {}, 1
  local function flush()
    if #literal > 0 then tokens[#tokens + 1] = { text = table.concat(literal) } end
    literal = {}
  end
  while position <= #line do
    local at_name = string.match(line, "^@(" .. NAME .. ")@", position)
    local kind, braced = nil, nil
    if not at_only then kind, braced = string.match(line, "^%$(%u*)(%b{})", position) end
    if at_name ~= nil then
      flush()
      tokens[#tokens + 1] = { name = at_name, kind = "" }
      position = position + #at_name + 2
    elseif braced ~= nil and REFERENCE_KINDS[kind] then
      local name = string.sub(braced, 2, -2)
      if string.match(name, "^" .. NAME .. "$") == nil then
        return nil, string.format('reads "$%s%s", a reference the migration cannot read', kind, braced)
      end
      flush()
      tokens[#tokens + 1] = { name = name, kind = kind }
      position = position + 1 + #kind + #braced
    else
      literal[#literal + 1] = string.sub(line, position, position)
      position = position + 1
    end
  end
  flush()
  return tokens
end

--- A template line as the expansion reads it once `#cmakedefine` ran, the output line it must produce, and what
--- the line asks of its name's truth, else nil for a line `#cmakedefine` wrote whole.
local function prepared(line, output)
  local indent, name = string.match(line, DEFINE)
  if name ~= nil then
    if output == "/* #undef " .. name .. " */" then return nil, nil, { name = name, truthy = false } end
    return replaced(line, "#" .. indent .. "cmakedefine", "#" .. indent .. "define"), output,
           { name = name, truthy = true }
  end
  indent, name = string.match(line, DEFINE_01)
  if name ~= nil then
    local stem, bit = string.match(output, "^(.*) ([01])$")
    if stem == nil then return line, output, nil end
    return replaced(line, "#" .. indent .. "cmakedefine01", "#" .. indent .. "define"), stem,
           { name = name, truthy = bit == "1" }
  end
  return line, output, nil
end

local function copy_of(bindings)
  local copy = {}
  for name, value in pairs(bindings) do copy[name] = value end
  return copy
end

--- Calls `found` with each binding of the line's references that turns its tokens into the output, and stops
--- once `found` returns false.
local function each_binding(tokens, output, bindings, found)
  local function step(index, position, current)
    if index > #tokens then
      if position == #output + 1 then return found(current) end
      return true
    end
    local token = tokens[index]
    local fixed = token.text or current[token.name]
    if fixed ~= nil then
      if string.sub(output, position, position + #fixed - 1) ~= fixed then return true end
      return step(index + 1, position + #fixed, current)
    end
    for stop = position - 1, #output do
      local next_bindings = copy_of(current)
      next_bindings[token.name] = string.sub(output, position, stop)
      if not step(index + 1, stop + 1, next_bindings) then return false end
    end
    return true
  end
  return step(1, 1, bindings)
end

--- The values a binding and the lines' truths give each name, else nil when a truth contradicts its value.
local function values_of(bindings, truths)
  local solved = copy_of(bindings)
  for name, truthy in pairs(truths) do
    local value = solved[name]
    if value == nil then
      solved[name] = truthy and "1" or ""
    elseif values.is_cmake_false(value) == truthy then
      return nil
    end
  end
  return solved
end

local function add_truth(truths, truth)
  if truth == nil or truth.name == "" then return truths end
  if truths[truth.name] ~= nil and truths[truth.name] ~= truth.truthy then return nil end
  local copy = copy_of(truths)
  copy[truth.name] = truth.truthy
  return copy
end

--- Every value the configure must have given to write `output` from `template`, else nil and why not.
--- @return `{ name = value }`, the names `#cmakedefine` reads included
local function solve(template, output, at_only)
  local template_lines, output_lines = lines_of(template), lines_of(output)
  if #template_lines ~= #output_lines then
    return nil, string.format("the file has %d lines and the template %d", #output_lines, #template_lines)
  end
  local solutions, unmatched, ambiguous = {}, nil, nil
  local function line_step(index, bindings, truths)
    if index > #template_lines then
      local solved = values_of(bindings, truths)
      if solved ~= nil then solutions[#solutions + 1] = solved end
      return #solutions < 2
    end
    local line, wanted, truth = prepared(template_lines[index], output_lines[index])
    local next_truths = add_truth(truths, truth)
    if next_truths == nil then return true end
    if line == nil then return line_step(index + 1, bindings, next_truths) end
    local matches = 0
    local going = each_binding(tokens_of(line, at_only), wanted, bindings, function(bound)
      matches = matches + 1
      if matches > 1 and ambiguous == nil then ambiguous = index end
      return line_step(index + 1, bound, next_truths)
    end)
    if matches == 0 and unmatched == nil then unmatched = index end
    return going
  end
  line_step(1, {}, {})
  if #solutions > 1 then
    return nil, string.format("line %d reads as more than one set of values", ambiguous or 1)
  end
  if #solutions == 0 then
    return nil, string.format("line %d does not come from the template", unmatched or 1)
  end
  return solutions[1]
end

--- Each reference the template makes, its `#cmakedefine` names included, else nil and why one cannot be read.
local function references_of(template, at_only)
  local references = {}
  for index, line in ipairs(lines_of(template)) do
    local tokens, why = tokens_of(line, at_only)
    if tokens == nil then return nil, string.format("line %d %s", index, why) end
    for _, token in ipairs(tokens) do
      if token.name ~= nil then references[#references + 1] = token end
    end
    local _, defined = string.match(line, DEFINE)
    local _, defined_01 = string.match(line, DEFINE_01)
    for _, name in ipairs({ defined or "", defined_01 or "" }) do
      if name ~= "" then references[#references + 1] = { name = name, kind = "" } end
    end
  end
  return references
end

local function spelled(reference)
  if reference.kind == "" then return reference.name end
  return string.format("$%s{%s}", reference.kind, reference.name)
end

--- Why a reference's value cannot be frozen into the manifest, else nil.
local function tainted_why(writes, reference, configured)
  if reference.kind == "CACHE" then
    return string.format("whose value %s the migration does not carry", spelled(reference))
  end
  local source = taint.carried_by(writes.taint, { reference }, configured.where, configured.order)
  if source == nil then return nil end
  local at = source.where ~= nil and (", at " .. source.where) or ""
  return string.format("whose value %s %s%s", spelled(reference), source.why, at)
end

--- Whether a value names a path of the host that ran the read, which a frozen value would carry to every host.
local function holds_a_host_path(value, roots)
  local folded = string.lower((string.gsub(value, "\\", "/")))
  for _, root in ipairs(roots) do
    if string.find(folded, string.lower(plan.normalised(root)), 1, true) ~= nil then return true end
  end
  return false
end

local function placed_why(configured)
  if configured.evaluated then
    return "is written by configure_file in code that cmake_language(EVAL) runs, which the migration does not read"
  end
  local template = configured.template
  if template.place == "outside" then
    return string.format('is written by configure_file from "%s", outside the project', template.path)
  end
  if values.escapes_cmake(template.path) then
    return string.format('is written by configure_file from "%s", a path daukle/cmake refuses in a generated file',
                         template.path)
  end
  if template.place == "build" then
    return string.format('is written by configure_file from "%s", a file the configure wrote', template.path)
  end
  if configured.mode ~= nil then
    return string.format('is written by configure_file with %s, which the migration does not carry', configured.mode)
  end
  return nil
end

--- The values one configured file was written with, else nil and why it blocks.
--- @param readers `{ source, built }`: readers of a file relative to the project and to the read's build, each
--- giving nil for one that is absent
--- @param roots the project's and the build's absolute paths
local function solved_values(writes, path, configured, readers, roots)
  local placed = placed_why(configured)
  if placed ~= nil then return nil, placed end
  local from = string.format('is written by configure_file from "%s", ', configured.template.path)
  local template, output = readers.source(configured.template.path), readers.built(path)
  if template == nil or output == nil then return nil, from .. "and the configure left no such file" end
  local references, unreadable = references_of(template, configured.at_only)
  if references == nil then return nil, from .. "which the migration cannot read: " .. unreadable end
  for _, reference in ipairs(references) do
    local why = tainted_why(writes, reference, configured)
    if why ~= nil then return nil, from .. why end
  end
  local solved, unsolved = solve(template, output, configured.at_only)
  if solved == nil then
    return nil, from .. "whose values the migration cannot solve from the file it wrote: " .. unsolved
  end
  for name, value in pairs(solved) do
    if holds_a_host_path(value, roots) then
      return nil, from .. string.format("whose value %s holds a path of this host, which a frozen value would"
                                        .. " carry to every other", name)
    end
  end
  return solved
end

--- Gives each configured file of the read either its `values` or the reason it blocks, as `refused`.
local function solve_all(writes, readers, roots)
  for path, configured in pairs(writes.configured) do
    local solved, why = solved_values(writes, path, configured, readers, roots)
    configured.values, configured.refused = solved, why
  end
end

return { solve = solve, solve_all = solve_all }
