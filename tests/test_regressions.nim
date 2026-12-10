import std/[os, strutils]

import test_support

compileBinary()

block allCommandsHelp:
  let env = freshEnv("reg-help")
  let w = desk(env)
  let commands = [
    ("template", "Usage: desk template"),
    ("project", "Usage: desk project"),
    ("todo", "Usage: desk todo"),
    ("plan", "Usage: desk plan"),
    ("doc", "Usage: desk doc"),
    ("rules", "Usage: desk rules"),
    ("agent", "Usage: desk agent"),
    ("skill", "Usage: desk skill"),
    ("machine", "Usage: desk machine"),
    ("ssh", "Usage: desk ssh"),
    ("rsync", "Usage: desk rsync"),
    ("sync", "Usage: desk sync"),
    ("server", "Usage: desk server"),
    ("env", "Usage: desk env"),
    ("doctor", "Usage: desk doctor"),
    ("init", "Usage: desk init"),
    ("data", "Usage: desk data"),
    ("completions", "Usage: desk completions"),
    ("tui", "Usage: desk tui")
  ]
  for (cmd, needle) in commands:
    let outLong = checked(w & cmd & " --help")
    doAssert needle in outLong, cmd & " --help gave:\n" & outLong
    let outShort = checked(w & cmd & " -h")
    doAssert needle in outShort, cmd & " -h gave:\n" & outShort

  let tunnelHelp = checked(w & "machine tunnel --help")
  doAssert "Usage: desk machine tunnel" in tunnelHelp, tunnelHelp
  let backupHelp = checked(w & "data backup --help")
  doAssert "Usage: desk data backup" in backupHelp, backupHelp

  doAssert "Projects:" in checked(w & "help --help")
  doAssert "Projects:" in checked(w & "help -h")
  doAssert "Projects:" in checked(w & "help help")
  doAssert "Usage: desk tui" in checked(w & "help tui --extra")

  let bogusTui = run(w & "tui --bogus")
  doAssert bogusTui.code != 0, bogusTui.output

  discard checked(w & "machine add lab 127.0.0.1:22:local --username tester --key /tmp/key")
  let sshPassThrough = checked(w & "ssh lab --dry-run -- uname --help")
  doAssert "uname --help" in sshPassThrough, sshPassThrough

  let badWrite = run(w & "machine ssh-config lab --write")
  doAssert badWrite.code != 0, badWrite.output

block staleWorkTemplatesSelfHeal:
  let base = "/tmp/desk-reg-stale-work"
  resetDir(base)
  let cfg = base / "config"
  let data = base / "data"
  createDir(data / "desk")
  writeFile(data / "desk" / "templates.toml",
      """schema_version = 1

[[templates]]
name = "rust"
description = "stale work rust"
path = """ & "\"" & (data / "work" / "builtin-templates" / "rust") & "\"\n" & """
language = "rust"
framework = "library"
tags = ["builtin", "rust", "library"]
created_at = "2026-08-23T10:31:42Z"
updated_at = "2026-08-23T10:31:42Z"
""")
  let env = "HOME=" & quoteShell(base) & " XDG_CONFIG_HOME=" & quoteShell(cfg) &
      " XDG_DATA_HOME=" & quoteShell(data) & " "
  let w = desk(env)

  let info = checked(w & "template info rust")
  doAssert "/work/" notin info, info

  let target = base / "term"
  discard checked(w & "template apply rust " & quoteShell(target) & " --no-git")
  doAssert fileExists(target / "Cargo.toml"), "rust template apply failed to create Cargo.toml"

block workDirMigrationRewritesTemplates:
  let base = "/tmp/desk-reg-work-migrate"
  resetDir(base)
  let cfg = base / "config"
  let data = base / "data"
  createDir(data / "work" / "builtin-templates" / "custom")
  writeFile(data / "work" / "builtin-templates" / "custom" / "hello.txt", "{{name}}")
  writeFile(data / "work" / "templates.toml",
      """schema_version = 1

[[templates]]
name = "custom"
description = "custom migrated"
path = """ & "\"" & (data / "work" / "builtin-templates" / "custom") & "\"\n" & """
language = "txt"
tags = ["custom"]
created_at = "2026-08-23T10:31:42Z"
updated_at = "2026-08-23T10:31:42Z"
""")
  let env = "HOME=" & quoteShell(base) & " XDG_CONFIG_HOME=" & quoteShell(cfg) &
      " XDG_DATA_HOME=" & quoteShell(data) & " "
  let w = desk(env)
  let outDir = base / "out"
  discard checked(w & "template apply custom " & quoteShell(outDir) & " --no-git")
  doAssert readFile(outDir / "hello.txt") == "out"
  doAssert "/work/" notin readFile(data / "desk" / "templates.toml")

block pulledOverridesSeededBuiltins:
  let base = "/tmp/desk-reg-pulled-override"
  resetDir(base)
  let cfg = base / "config"
  let data = base / "data"
  let env = "HOME=" & quoteShell(base) & " XDG_CONFIG_HOME=" & quoteShell(cfg) &
      " XDG_DATA_HOME=" & quoteShell(data) & " "
  let w = desk(env)
  discard checked(w & "template builtins install")

  let pulled = data / "desk" / "server" / "templates" / "rust"
  createDir(pulled)
  writeFile(pulled / "template.lua",
      "require(\"desk\").template(\"rust\", { description = \"pulled-override\", language = \"rust\" })")
  writeFile(pulled / "MARKER.txt", "from-server-{{name}}")

  let info = checked(w & "template info rust")
  doAssert "pulled-override" in info, info
  let outDir = base / "proj"
  discard checked(w & "template apply rust " & quoteShell(outDir) & " --no-git")
  doAssert readFile(outDir / "MARKER.txt") == "from-server-proj"

block vaultPlansTodosDocsAndDoctor:
  let base = "/tmp/desk-reg-vault"
  resetDir(base)
  let cfg = base / "config"
  let data = base / "data"
  let vault = base / "vault"
  let env = "HOME=" & quoteShell(base) & " XDG_CONFIG_HOME=" & quoteShell(cfg) &
      " XDG_DATA_HOME=" & quoteShell(data) & " DESK_VAULT=" & quoteShell(
          vault) &
      " DESK_ENV_ACTIVE=1 "
  let w = desk(env)

  discard checked(w & "init --git " & quoteShell(vault))

  discard checked(w & "plan --project demo add v1")
  let shown = checked(w & "plan --project demo show 1")
  doAssert "v1" in shown, shown
  discard checked(w & "plan --project demo edit 1 --title v1-renamed")
  discard checked(w & "plan --project demo close 1")
  discard checked(w & "plan --project demo open 1")

  discard checked(w & "todo --project demo add fix-it")
  discard checked(w & "todo --project demo edit 1 --plan 1 --issue 42")
  let taskShow = checked(w & "todo --project demo show 1")
  doAssert "v1-renamed" in taskShow, taskShow
  let taskList = checked(w & "todo --project demo list")
  doAssert "issue #42" in taskList, taskList

  let docFile = base / "note.md"
  writeFile(docFile, "hello doc\n")
  discard checked(w & "doc --project demo add " & quoteShell(docFile))
  doAssert "hello doc" in checked(w & "doc --project demo show note.md")
  let docOpen = run(w & "doc --project demo open")
  doAssert docOpen.code != 0 and "server" in docOpen.output, docOpen.output

  let docOut = checked(w & "doctor")
  doAssert "env hook" in docOut and "loaded in this shell" in docOut, docOut
  doAssert vault in docOut, docOut

echo "regressions ok"
