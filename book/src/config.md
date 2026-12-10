# Configuration

desk embeds a Lua 5.4 interpreter and reads two kinds of Lua: a `template.lua` beside each
template, and one `init.lua` of your own.

Both are lists of statements. You assign settings, you register behaviour by calling, and the file
returns nothing — desk reads the tables back once every chunk has run.

## Where the files are

| path | what it is |
|---|---|
| `<templates>/<name>/template.lua` | a template describing itself |
| `$XDG_CONFIG_HOME/desk/templates/` | your own template tree |
| `$XDG_CONFIG_HOME/desk/init.lua` | your config: settings, overrides, placeholders, hooks |

Templates are **not** carried inside the binary — a fresh install has none until a tree is
reachable. A desk checkout keeps everything that belongs in the config directory under `config/`,
and `make configs` installs it — `config/*` becomes `~/.config/desk/*`:

```sh
make configs                   # config/ -> $XDG_CONFIG_HOME/desk
make configs --dest=/opt/desk
```

It mirrors each bundled template individually, so a template of your own sitting in that directory
is left alone rather than deleted.

## Template roots

Every one of these is searched, **least specific first**, and a later root overrides an earlier one
by name:

```
<binary>/../share/desk/templates
<binary>/templates
./templates
<data dir>/templates
$XDG_CONFIG_HOME/desk/templates      ← yours, wins
```

`$DESK_TEMPLATE_DIR` is the exception: set it and *only* that tree is used, which is what a
reproducible build and a test both want.

So your own tree looks like the bundled one:

```
~/.config/desk/templates/
  common/flake.nix       layered over the bundled common/
  go/template.lua        replaces the bundled "go" outright
  mine/
    template.lua
    base/  flavours/uv/  flavours work here too
```

### common/ layers

A template is assembled by stacking `common/` → the template's own files → its flavour, each layer
overwriting the last. Roots add one more dimension to that same stack: **every** root's `common/`
applies, in search order.

That means overriding one shared file is dropping one file. Put a `flake.nix` in
`~/.config/desk/templates/common/` and it beats the bundled one, while `.gitignore`, `LICENSE`
and `README.md` still come from the bundled tree.

A `common/` is shared extras, not a requirement — a template that only has its own files works.

## Declaring a template

```lua
local desk = require("desk")

desk.template("go", {
  description = "Go CLI app with .make.lua, flake.nix, tests, and release hooks",
  language = "go",
  framework = "cli",
  tags = { "builtin", "go", "cli" },
  nix_packages = [[
            pkgs.go
            pkgs.gopls]],
})
```

Adding a template is dropping a directory in. Nothing is recompiled.

### Flavours

A flavour is a named variant: its own packages, and its own note about the environment it sets up.

```lua
desk.template("python", {
  default_flavour = "nix",
  flavours = {
    { name = "nix", nix_packages = [[…]], environment = "…from Nix directly." },
    { name = "uv",  nix_packages = [[…]], environment = "…run `make setup`." },
  },
})
```

An array rather than a map, because the order is the order a listing shows and a manifest puts its
default first.

## Your own config

`init.lua` is loaded **after** every manifest, which is what makes overriding work: registering a
name that already exists replaces it rather than adding a second.

```lua
local desk = require("desk")

-- replace a bundled template outright
desk.template("go", { description = "my go template", language = "go" })

-- add one whose files live outside every root: an absolute dir is taken as written
desk.template("paper", { description = "a LaTeX paper", dir = "/home/me/templates/paper" })
```

Overriding a name from `init.lua` without naming a `dir` keeps the files it did not mention: the
directory is looked up across the roots, most specific first. So this replaces the description and
still builds the bundled go template:

```lua
desk.template("go", { description = "my wording", language = "go" })
```

### Placeholders

Keyed by the token they replace. A value is a string, or a function of the apply context.

```lua
desk.placeholders["{{author}}"] = "bresilla"
desk.placeholders["{{year}}"]   = function(ctx) return os.date("%Y") end
```

Your tokens are applied before the built-in ones, so `{{name}}` can be redefined.

The context carries `template`, `flavour`, `name` and `path`.

### Apply handlers

Registered rather than assigned into one hook field, so a config is as many small named functions
as it wants.

```lua
desk.on.apply(function(ctx) print("made " .. ctx.name) end)
desk.on.apply(function(ctx) os.execute("git -C " .. ctx.path .. " init -q") end)
```

They run in registration order. **One that raises is reported and the rest still run** — a mistake
in the third handler is not a reason to skip the fourth, which has nothing to do with it.

## When something is wrong

A config that cannot be read is fatal, and reported the way Lua wrote it:

```
desk config: /home/me/.config/desk/init.lua:6: syntax error near 'is'
```

A template silently missing from the listing would read as "desk lost my template" rather than
"line 6 has a typo", so desk stops instead.

## `desk doctor`

```sh
desk doctor              # the local setup
desk doctor --machines   # and whether every registered machine answers
```

One command for "why is this not working". It checks the tools desk shells out to (nix, oslo, git,
rsync, ssh, git-flow, git-rel), the git identity a new project needs to make its first commit, that
each store file parses rather than merely exists, that a template root is reachable and its
templates have their files, and whether the env hook is loaded in this shell.

Every failure prints the command that fixes it. A diagnosis you have to go and interpret is a second
problem, not a solution to the first:

```
 ! git identity      no user.name or user.email
     → git config --global user.email you@example.com
 ! env hook          not loaded in this shell
     → add to your rc: eval "$(desk env hook bash)"
```

It exits non-zero only on a real failure; warnings are things to look at, not things that stopped
working.
