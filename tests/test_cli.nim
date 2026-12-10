import std/[os, strutils]

import test_support

compileBinary()

proc packageVersion(): string =
  for line in readFile("desk.nimble").splitLines:
    let value = line.strip()
    if value.startsWith("version"):
      let parts = value.split('"')
      if parts.len >= 3:
        return parts[1]
  raise newException(ValueError, "could not read package version")

let envPrefix = freshEnv("cli")
let desk = desk(envPrefix)

doAssert checked(desk & "--version").strip() == packageVersion()
let help = checked(desk & "--help")
doAssert help.contains("Projects:")
doAssert help.contains("Agents:")
doAssert help.contains("Machines:")
doAssert help.contains("System:")
doAssert help.contains("data")

# Per-command help works with both `<cmd> -h` and `help <cmd>`.
let skillHelp = checked(desk & "skill -h")
doAssert skillHelp.contains("desk skill") and skillHelp.contains(
    "install SOURCE"), skillHelp
let skillHelp2 = checked(desk & "help skill")
doAssert skillHelp2.contains("desk skill") and skillHelp2.contains(
    "update [NAME]"), skillHelp2
let agentHelp = checked(desk & "agent --help")
doAssert agentHelp.contains("desk agent"), agentHelp
let todoHelp = checked(desk & "todo -h")
doAssert todoHelp.contains("desk todo"), todoHelp
let rsyncHelp = checked(desk & "rsync -h")
doAssert rsyncHelp.contains("Usage: desk rsync"), rsyncHelp
let syncHelp = checked(desk & "sync -h")
doAssert syncHelp.contains("desk sync"), syncHelp
let tuiSnapshot = checked(desk & "tui --snapshot")
doAssert tuiSnapshot.contains("desk tui")
doAssert tuiSnapshot.contains("Projects:")
discard checked(desk & "tui --command " & quoteShell("project add tui_demo --path /tmp/tui_demo --language go"))
doAssert checked(desk & "project info tui_demo").contains("Project: tui_demo")
discard checked(desk & "project remove tui_demo")

discard checked(desk & "project add demo --path /tmp/demo --language go --tags cli")
let projects = checked(desk & "project list --raw")
doAssert "demo\tdefault\t/tmp/demo\tgo" in projects
doAssert checked(desk & "project info demo").contains("Project: demo")

discard checked(desk & "machine add lab 127.0.0.1:22:local --username tester --key /tmp/key")
let machines = checked(desk & "machine list --raw")
doAssert "lab\ttester\t127.0.0.1\t22\tlocal" in machines
doAssert checked(desk & "machine info lab").contains("Machine: lab")

let templateRoot = "/tmp/desk-nim-template"
let targetRoot = "/tmp/desk-nim-target"
removeDir(templateRoot)
removeDir(targetRoot)
createDir(templateRoot)
writeFile(templateRoot / "README.md", "hello {{PROJECT_NAME}}")
discard checked(desk & "template add base --description sample --path " &
    quoteShell(templateRoot) & " --language go")
discard checked(desk & "template apply base " & quoteShell(targetRoot) & " --name sample_app")
doAssert readFile(targetRoot / "README.md") == "hello sample_app"

let populatedSnapshot = checked(desk & "tui --snapshot")
doAssert populatedSnapshot.contains("Projects: 1")
doAssert populatedSnapshot.contains("Templates: 1")

discard checked(desk & "project remove demo")
discard checked(desk & "template remove base")
discard checked(desk & "machine remove lab")

let missing = run(desk & "project info missing")
doAssert missing.code != 0
