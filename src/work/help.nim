## Top-level help screen and the markdown command reference.

import std/strutils

import ./cliargs
import ./ui

proc command(name, alias, description: string): string =
  let label = if alias.len > 0: name & " " & mute(alias) else: name
  "  " & padRight(accent(label), 18) & description

proc showHelp*() =
  echo heading("work", "projects, coding agents, and the machines they live on")
  echo ""
  let usage = "  $1  work $2$3" % [mute("usage"), info("<command>"), mute(" [options]")]
  echo usage & mute("     ·  work alone opens the dashboard")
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
  echo command("server", "", "log in to a work server, check status, import from git")
  echo command("tui", "ui", "open the full-screen terminal dashboard")
  echo command("doctor", "", "check tools, vault, coding agents, and machines")
  echo command("init", "", "initialize local data or a git-backed work vault")
  echo command("data", "d", "backup, restore, export, and import local stores")
  echo command("completions", "", "generate bash, zsh, or fish shell completions")
  echo ""
  echo mute("  work <cmd> -h  or  work help <cmd>  ·  -V, --version  ·  --about")

proc commandReferenceMarkdown*(): string =
  """
# work command reference

## Projects

- `work new TEMPLATE PATH` — create a project from a template and register it.
- `work project ...` — manage projects, discovery, clone, adopt, info.
- `work template ...` — manage and safely apply project templates.
- `work todo ...` — per-project tasks (`add`, `start`, `done`, `show`, `note`, `edit`, `rm`).
- `work plan ...` — per-project plans and milestones.
- `work doc ...` — per-project notes and design documents.
- `work search QUERY` — search across projects, tasks, plans, docs, agents, skills, and templates.
- `work status` — uncommitted, unpushed, or stashed work across machines.
- `work where PROJECT` — local path or ssh command for a project.

## Agents

- `work agent ...` — coding-agent profiles rendered for Claude Code, OpenCode, Gemini/Antigravity, Codex, and Muse.
- `work skill ...` — reusable agent skills: `install` from git, `update`, `pull`, `link`, `edit`.
- `work rules ...` — global rules per coding tool and per-project `AGENTS.md`.

## Machines

- `work machine ...` — manage SSH hosts, ssh config, health checks, and facts.
- `work ssh NAME` — open a shell on a machine or inside a project wherever it lives.
- `work rsync ...` — copy a registered project to another machine over SSH.
- `work env ...` — direnv-compatible `.envrc` loader with shell hooks.

## System

- `work sync` — sync the git vault or work server and apply skills, agents, and rules locally.
- `work server ...` — log in to a work server (`login`, `status`, `sync`, `logout`).
- `work tui` — open the terminal dashboard (`work` with no arguments also opens it).
- `work doctor` — diagnose tools, vault/server connectivity, agent links, and machines.
- `work init [--git URL]` — initialize local data or clone/create a git-backed work vault.
- `work data ...` — backup, restore, export, and import local stores.
- `work completions SHELL` — generate bash, zsh, or fish completions.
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
