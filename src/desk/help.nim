## Top-level help screen and the markdown command reference.

import std/strutils

import ./cliargs
import ./ui

proc command(name, alias, description: string): string =
  let label = if alias.len > 0: name & " " & mute(alias) else: name
  "  " & padRight(accent(label), 18) & description

proc showHelp*() =
  echo heading("desk", "projects, coding agents, and the machines they live on")
  echo ""
  let usage = "  $1  desk $2$3" % [mute("usage"), info("<command>"), mute(" [options]")]
  echo usage & mute("     ·  desk alone opens the dashboard")
  echo ""
  echo strong("Projects:")
  echo command("new", "", "create a project from a template and register it")
  echo command("project", "p", "register, clone, adopt, discover, and inspect projects")
  echo command("template", "t", "project templates, edited in the vault or server")
  echo command("todo", "td", "per-project tasks: add, start, done, show, note")
  echo command("plan", "pl", "per-project plans and their progress")
  echo command("doc", "", "per-project notes and designs: list, show, edit, add, rm")
  echo command("search", "find", "search projects, tasks, plans, docs, agents, and skills")
  echo command("status", "st", "what is uncommitted, unpushed, or stashed everywhere")
  echo command("where", "", "a project's local path, or the ssh command to reach it")
  echo ""
  echo strong("Agents:")
  echo command("agent", "ag", "agent profiles: role, skills, model, and tool rules")
  echo command("skill", "sk", "reusable skills: install from git, edit, pull, and link")
  echo command("rules", "", "standing instructions: global and per-project AGENTS.md")
  echo ""
  echo strong("Machines:")
  echo command("machine", "m", "SSH hosts, addresses, facts, and ssh config")
  echo command("ssh", "go", "open a shell on a machine or inside any project")
  echo command("rsync", "", "copy a project to or from another machine over SSH")
  echo command("env", "e", "direnv-style .envrc loading and shell hooks")
  echo ""
  echo strong("System:")
  echo command("sync", "pull", "sync vault or server and apply skills, agents, and rules")
  echo command("server", "", "log in to a desk server, check status, import from git")
  echo command("tui", "ui", "open the full-screen terminal dashboard")
  echo command("doctor", "", "check tools, vault, coding agents, and machines")
  echo command("config", "", "inspect, check, or scaffold ~/.config/desk/init.lua")
  echo command("init", "", "initialize local data or a git-backed desk vault")
  echo command("data", "d", "backup, restore, export, and import local stores")
  echo command("completions", "", "generate bash, zsh, or fish shell completions")
  echo ""
  echo mute("  desk <cmd> -h  or  desk help <cmd>  ·  --no-config  ·  --no-plugins  ·  -V, --version")

proc commandReferenceMarkdown*(): string =
  """
# desk command reference

## Projects

- `desk new TEMPLATE PATH` — create a project from a template and register it.
- `desk project ...` — manage projects, discovery, clone, adopt, info.
- `desk template ...` — manage and safely apply project templates.
- `desk todo ...` — per-project tasks (`add`, `start`, `done`, `show`, `note`, `edit`, `rm`).
- `desk plan ...` — per-project plans and milestones.
- `desk doc ...` — per-project notes and design documents.
- `desk search QUERY` — search across projects, tasks, plans, docs, agents, skills, and templates.
- `desk status` — uncommitted, unpushed, or stashed work across machines.
- `desk where PROJECT` — local path or ssh command for a project.

## Agents

- `desk agent ...` — coding-agent profiles rendered for Claude Code, OpenCode, Gemini/Antigravity, Codex, and Muse.
- `desk skill ...` — reusable agent skills: `install` from git, `update`, `pull`, `link`, `edit`.
- `desk rules ...` — global rules per coding tool and per-project `AGENTS.md`.

## Machines

- `desk machine ...` — manage SSH hosts, ssh config, health checks, and facts.
- `desk ssh NAME` — open a shell on a machine or inside a project wherever it lives.
- `desk rsync ...` — copy a registered project to another machine over SSH.
- `desk env ...` — direnv-compatible `.envrc` loader with shell hooks.

## System

- `desk sync` — sync the git vault or desk server and apply skills, agents, and rules locally.
- `desk server ...` — log in to a desk server (`login`, `status`, `sync`, `logout`).
- `desk tui` — open the terminal dashboard (`desk` with no arguments also opens it).
- `desk doctor` — diagnose tools, vault/server connectivity, agent links, and machines.
- `desk config [check|path|roots|init]` — inspect, validate, or scaffold `~/.config/desk/init.lua`.
- `desk init [--git URL]` — initialize local data or clone/create a git-backed desk vault.
- `desk data ...` — backup, restore, export, and import local stores.
- `desk completions SHELL` — generate bash, zsh, or fish completions.
"""

proc handleHelpCommand*(argsIn: seq[string]) =
  var args = argsIn
  discard popFlag(args, ["-h", "--help"])
  let man = popFlag(args, ["--man"])
  let markdown = popFlag(args, ["--markdown"])
  rejectUnknownOptions(args)
  if man or markdown:
    echo commandReferenceMarkdown()
  else:
    showHelp()
