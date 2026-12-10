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


desk.on.check(function(ctx)
  if desk.sys.has("nix") then
    return
  end
  desk.warn("nix is not installed, so the flake dev shell and .env.lua will not work here")

  local missing = {}
  for _, tool in ipairs({ "odin" }) do
    if not desk.sys.has(tool) then
      missing[#missing + 1] = tool
    end
  end
  if #missing > 0 then
    desk.warn("  and these are not on $PATH either: " .. table.concat(missing, ", "))
    desk.warn("  `make build` will not work until one of those is fixed")
  end

  -- odinfmt is part of ols, which the dev shell does not carry: it does not build against the
  -- Odin this flake pins. `make fmt` says so and carries on rather than failing.
  if desk.sys.has("odin") and not desk.sys.has("odinfmt") then
    desk.warn("  odinfmt is not on $PATH either; `make fmt` will skip rather than format")
  end
end)
