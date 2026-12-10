## The `desk` module every config sees, written in Lua and compiled in.
##
## The whole namespace lives here rather than being grown one registrar at a time from Nim, so the
## shape of `desk.*` is readable in one place. Settings are assigned onto the table, behaviour is
## registered by calling it, and a config file returns nothing -- the host reads these tables back
## after every chunk has run.

const DeskPrelude* = """
local desk = {}

-- Templates are registered by name into a table the host reads once every config has run. Keyed
-- rather than appended, so registering a name twice replaces it: that is what lets a user config
-- override a bundled template instead of ending up with two of them.
desk.templates = {}
desk.__root = ""
desk.__owner = ""

function desk.template(name, spec)
  if type(name) ~= "string" or name == "" then
    error("desk.template requires a template name", 2)
  end
  if type(spec) ~= "table" then
    error("desk.template('" .. tostring(name) .. "') requires a table", 2)
  end
  spec.name = name
  -- Where this was declared, so the spec can find its own files later. Set by the host before each
  -- manifest; empty for a user config, whose templates name an absolute `dir` instead.
  spec.__root = desk.__root or ""
  desk.templates[name] = spec
end

-- Placeholder tokens, keyed by the token they replace. The value is a string, or a function of the
-- apply context returning one. Keyed for the same reason templates are: a config can replace what
-- a bundled manifest set up.
desk.placeholders = {}

-- Behaviour, registered rather than assigned into a single hook field, so a config is as many
-- small named functions as it wants and one that raises does not cost the rest.
desk.on = {}

desk.on._apply = {}
function desk.on.apply(handler)
  if type(handler) ~= "function" then
    error("desk.on.apply requires a function", 2)
  end
  desk.on._apply[#desk.on._apply + 1] = handler
end

-- Logic a template brings with it, registered from its own init.lua. `desk.__owner` is set by the
-- host to the template whose file is being read, so a hook lands on that template alone. Registered
-- from a user config there is no owner, and the hook applies to every template -- one rule, and it
-- reads the same in both places.
desk.checks = {}
desk.filters = {}

local function scope()
  return desk.__owner or ""
end

local function append(into, handler, what)
  if type(handler) ~= "function" then
    error("desk.on." .. what .. " requires a function", 3)
  end
  local key = scope()
  into[key] = into[key] or {}
  into[key][#into[key] + 1] = handler
end

-- Runs before a template writes anything. Return `{ refuse = "why" }` to stop the apply; return
-- nothing to let it continue. Warning and carrying on is the common case, which is why saying
-- nothing is what happens by default.
function desk.on.check(handler)
  append(desk.checks, handler, "check")
end

-- Runs for every file a template would write, with `{ rel = ..., template = ..., flavour = ... }`.
-- Return `{ skip = true }` to leave it out. Anything else writes the file as usual.
function desk.on.file(handler)
  append(desk.filters, handler, "file")
end

-- Reserved, and deliberately named now rather than later: the namespace is settled so that adding
-- machines or sync does not have to reshape what templates already occupy.
--   desk.machine(name, spec)
--   desk.sync(name, spec)
--   desk.tui.keys[key] = handler

_G.desk = desk
package.loaded["desk"] = desk
return desk
"""
