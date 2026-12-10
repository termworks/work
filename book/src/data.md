# Data and backup

Data is stored under `$XDG_DATA_HOME/desk` or
`~/.local/share/desk`.

Files:

- `projects.toml`
- `machines.toml`
- `templates.toml`

Backup and restore:

```sh
desk data backup create --path ./desk-backup
desk data backup restore ./desk-backup --force
desk data export --format json
desk data import ./desk-backup --merge
```
