# desk: where things stand (2026-12-01)

Handoff for the next agent. Not committed; delete when done.

## What desk is

- CLI `desk` (Nim), repo termworks/desk. Checkouts: `~/code/desk` on core, `~/data/code/tools/desk` on tron.
- Branches: development happens on `develop`; `main` gets develop by a plain merge ("Merge branch 'develop'").
  Only `v*` tags build binaries (cache pins `desk-<system>` on cache.bresilla.com).
- Release with the oslo macro `git rel minor|patch`. The permission check often blocks it: ask the user.
- Server: desk.bresilla.com on hive (container `desk`, 10.231.11.x, `services/desk` in the nixos repo,
  nest share `desk`, hourly verified DB backup). NetBird only, pages behind Kanidm (group desk_users),
  `/api` only with tokens from the server's Settings page.
- Machines get the CLI via termworks.desk. A user timer `desk-sync` (every 30 min) pulls skills,
  agents and rules into the coding tools (claude, opencode, gemini/antigravity, codex, muse).

## Rules from the user (keep them)

- Tasks and plans always belong to one project.
- The UI must match git.bresilla.com. Agent pages stay generic (no tool names). No MCP.
- Never a `.desk.toml`. The only file desk writes into a repo is `AGENTS.md`.
- New hive services are named after their subdomain everywhere (folder, container, veth, share).
- Commits: conventional, title only, max 50 chars, no signature or Co-Authored-By lines.
- After changing `services/desk` in the nixos repo: push, then run `sudo -n nixos-update` on hive at once.

## Done recently

- v0.11.0: wing renamed to work (`feat!:wing is now work`). The server moved from wing.bresilla.com
  to work.bresilla.com on 2026-11-29. The one-time `work-from-wing` migration ran successfully that day.
- v0.10.x: muse and antigravity as agent targets; docs, rules, search, issues and repos from the CLI.
- 2026-12-01: README rewritten (95 lines): a table of every area, the server, tasks and plans,
  skills/agents/rules, projects/machines, install at v0.11.0. On develop (39ef83a) and main (0708183).
  The full guide is `book/src/` (server.md is current).

## Open

1. **Per-command help is broken.** `desk skill -h`, `desk help skill`, `desk agent -h` and the rest
   print the general help instead of that command's own. Fix in the CLI.
2. **wing leftovers**, harmless, waiting for the user's OK to remove:
   - `/var/lib/nixos-containers/wing/` on hive (still holds the original wing.db): back it up first.
   - The `work-from-wing` unit in `services/desk/host.nix` (lines ~53-67) in the nixos repo.
   - The wing fallback in `shared/programs/agents.nix` (~line 51) in the nixos repo.
   - A `skill` container folder on hive that nothing uses any more.
3. README examples that weren't run: `desk machine add lab 127.0.0.1:22:local`, `desk ssh <project>`
   and `desk todo import` come from the old README and the book. Run them once to confirm.
