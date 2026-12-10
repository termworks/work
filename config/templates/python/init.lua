local desk = require("desk")

-- This template is a logical unit, not just a pile of files. What it generates assumes the flake's
-- dev shell: `.env.lua` brings it up and `.make.lua` runs the toolchain it provides.
--
-- So the check is not "is nix here" on its own. If nix is here, the flake supplies everything and
-- there is nothing to say. If it is not, the generated project still works -- but only if the
-- toolchain happens to be on $PATH, and that is worth knowing now rather than at the first
-- `make build`.
--
-- Note what this deliberately does NOT do: leave flake.nix out. `.env.lua` calls nix_develop(), so
-- a project without the flake is a project with a broken directory environment. The files are a
-- set, and warning is the honest answer where dropping one would not be.

-- Each flavour reaches Python a different way, so the tool to look for is the flavour's own.
local flavour_tool = {
  nix = nil,
  uv = "uv",
  pixi = "pixi",
  micromamba = "micromamba",
}

desk.on.check(function(ctx)
  if desk.sys.has("nix") then
    return
  end
  desk.warn("nix is not installed, so the flake dev shell and .env.lua will not work here")

  local missing = {}
  if not desk.sys.has("python3") then
    missing[#missing + 1] = "python3"
  end
  local tool = flavour_tool[ctx.flavour]
  if tool and not desk.sys.has(tool) then
    missing[#missing + 1] = tool
  end
  if ctx.flavour == "nix" then
    desk.warn("  the `nix` flavour takes every package from the flake, so it cannot work without it")
    desk.warn("  consider --flavour uv, which manages its own environment")
  end
  if #missing > 0 then
    desk.warn("  and these are not on $PATH either: " .. table.concat(missing, ", "))
  end
end)
