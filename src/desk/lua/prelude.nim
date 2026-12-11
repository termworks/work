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
desk.__user_templates = {}
desk.__loading_manifests = false
desk.__root = ""
desk.__owner = ""

function desk.template(name, spec)
  if type(name) ~= "string" or name == "" then
    error("desk.template requires a template name", 2)
  end
  if type(spec) ~= "table" then
    error("desk.template('" .. tostring(name) .. "') requires a table", 2)
  end
  if desk.__loading_manifests and desk.__user_templates[name] then
    return
  end
  spec.name = name
  spec.__root = desk.__root or ""
  desk.templates[name] = spec
  if not desk.__loading_manifests then
    desk.__user_templates[name] = true
  end
end

-- Core settings tables. Unassigned keys remain nil so env vars and CLI flags win.
desk.server = {}
desk.skills = {}
desk.agents = {}
desk.ssh = {}
desk.ui = {
  colors = {},
}
desk.tui = {
  colors = {},
  icons = {},
  decor = {},
  keys = {
    projects = {},
    tasks = {},
    docs = {},
    agents = {},
    skills = {},
    rules = {},
    templates = {},
    machines = {},
    rsync = {},
  },
}
desk.decor = desk.tui.decor

-- Declarative registries for machines, projects, and rsync targets (keyed by name).
desk.machines = {}
desk.projects = {}
desk.syncs = {}

function desk.machine(name, spec)
  if type(name) ~= "string" or name == "" then
    error("desk.machine requires a machine name", 2)
  end
  if type(spec) ~= "table" then
    error("desk.machine('" .. tostring(name) .. "') requires a table", 2)
  end
  spec.name = name
  desk.machines[name] = spec
end

function desk.project(name, spec)
  if type(name) ~= "string" or name == "" then
    error("desk.project requires a project name", 2)
  end
  if type(spec) ~= "table" then
    error("desk.project('" .. tostring(name) .. "') requires a table", 2)
  end
  spec.name = name
  desk.projects[name] = spec
end

function desk.rsync(name, spec)
  if type(name) ~= "string" or name == "" then
    error("desk.rsync requires a target name", 2)
  end
  if type(spec) ~= "table" then
    error("desk.rsync('" .. tostring(name) .. "') requires a table", 2)
  end
  spec.name = name
  desk.syncs[name] = spec
end

desk.sync = {
  timeout = 30,
  trusted = {},
  only = {},
  auto_trust = false,
}

setmetatable(desk.sync, {
  __call = function(_, name, spec)
    return desk.rsync(name, spec)
  end,
})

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

desk.on._sync = {}
function desk.on.sync(handler)
  if type(handler) ~= "function" then
    error("desk.on.sync requires a function", 2)
  end
  desk.on._sync[#desk.on._sync + 1] = handler
end

desk.on._project_add = {}
function desk.on.project_add(handler)
  if type(handler) ~= "function" then
    error("desk.on.project_add requires a function", 2)
  end
  desk.on._project_add[#desk.on._project_add + 1] = handler
end

desk.on._task = {}
function desk.on.task(handler)
  if type(handler) ~= "function" then
    error("desk.on.task requires a function", 2)
  end
  desk.on._task[#desk.on._task + 1] = handler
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

-- Both `require("desk")` and the global `desk` point to the same module table.
_G.desk = desk
package.loaded["desk"] = desk
return desk
"""
