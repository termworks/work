import std/[os, strutils]

import test_support

compileBinary()

let envPrefix = freshEnv("tui-command")
let desk = desk(envPrefix)

let emptySnapshot = checked(desk & "tui --snapshot")
doAssert emptySnapshot.contains("desk tui")
doAssert emptySnapshot.contains("Projects:")

discard checked(desk & "tui --command " &
    quoteShell("project add tui_demo --path /tmp/tui_demo --language go"))

let populatedSnapshot = checked(desk & "tui --snapshot")
doAssert populatedSnapshot.contains("Projects: 1")

let blockedNested = run(desk & "tui --command " & quoteShell("tui --snapshot"))
doAssert blockedNested.code != 0
doAssert blockedNested.output.contains("Nested TUI commands")

let blockedSsh = run(desk & "tui --command " & quoteShell(
    "machine connect lab"))
doAssert blockedSsh.code != 0
doAssert blockedSsh.output.contains("Interactive ssh is disabled")

import ../src/desk/types
import ../src/desk/tui/commands

# --- the commands the machine views drive -------------------------------------
# Rows are read by position here too: a Projects row is [machine, name, ...], so the command has to
# qualify the name or it acts on a project that happens to share one.
let projectsView = DashboardSection(title: "Projects",
    headers: @["Machine", "Name", "Path", "Language"])
let projectRow = @["lab", "api", "/srv/api", "go"]
doAssert infoCommand(projectsView, projectRow) == "project info lab:api",
    infoCommand(projectsView, projectRow)
doAssert deleteCommand(projectsView, projectRow) == "project remove lab:api",
    deleteCommand(projectsView, projectRow)

let machinesView = DashboardSection(title: "Machines",
    headers: @["Name", "User", "Addresses", "Projects", "OS"])
doAssert infoCommand(machinesView, @["lab", "tester", "", "8", ""]) == "machine info lab"

# A row with only a machine and no project name cannot be acted on, and must not build half a
# command.
doAssert infoCommand(projectsView, @["lab"]) == ""
doAssert deleteCommand(projectsView, @[]) == ""
