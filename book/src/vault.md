# Git vault and sync

`desk` stores projects, tasks, plans, docs, skills, agents, rules, and templates in a plain
**Files + Git vault** — no database and no domain required.

## Initializing a vault

```sh
desk init --vault                                  # local git vault at ~/.local/share/desk/vault
desk init --git git@github.com:you/my-desk.git     # clone or attach a remote git repository
```

Override the vault path with `DESK_VAULT=/path/to/vault`.

## Vault layout

Every task, plan, machine, and per-machine checkout lives in its own file so concurrent edits
across machines merge cleanly with `git pull --rebase`:

```text
vault/
├── desk-vault.toml
├── machines/<machine>.json
├── rsync/<name>.json
├── rules/global/AGENTS.md
├── agents/<name>/AGENT.md
├── skills/<name>/SKILL.md ...
├── templates/<name>/template.lua ...
└── projects/<name>/
    ├── project.json
    ├── checkouts/<machine>.json
    ├── rules/AGENTS.md
    ├── docs/...
    ├── plans/<n>.md
    └── tasks/<n>.md
```

## Syncing

Every write command commits locally right away. Run `desk sync` (or `desk pull`) to sync with the
git remote (or configured desk server) and apply skills, agents, and rules locally:

```sh
desk sync            # pull + push vault, mirror templates/skills, render agents & rules
desk sync --pull     # pull and apply locally without pushing
desk sync --push     # commit and push local changes only
```
