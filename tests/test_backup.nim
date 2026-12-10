import std/[os, strutils]

import test_support

compileBinary()

let envPrefix = freshEnv("backup")
let desk = desk(envPrefix)
let dataRoot = "/tmp/desk-backup-data" / "desk"
let backupPath = "/tmp/desk-backup-copy"
removeDir(backupPath)

discard checked(desk & "project add persisted --path /tmp/persisted")
doAssert readFile(dataRoot / "projects.toml").contains("schema_version = 1")

let created = checked(desk & "data backup create --path " & quoteShell(backupPath))
doAssert created.contains("Backup created:")
doAssert fileExists(backupPath / "manifest.toml")
doAssert fileExists(backupPath / "projects.toml")
doAssert fileExists(backupPath / "machines.toml")
doAssert fileExists(backupPath / "templates.toml")

removeDir(dataRoot)
discard checked(desk & "data backup restore " & quoteShell(backupPath))
let restoredInfo = checked(desk & "project info persisted")
doAssert restoredInfo.contains("Project: persisted")

let refused = run(desk & "data backup restore " & quoteShell(backupPath))
doAssert refused.code != 0
doAssert refused.output.contains("Refusing to overwrite")

discard checked(desk & "data backup restore " & quoteShell(backupPath) & " --force")

writeFile(dataRoot / "projects.toml",
    "[[projects]]\nname = \"legacy\"\npath = \"/tmp/legacy\"\n")
let legacyInfo = checked(desk & "project info legacy")
doAssert legacyInfo.contains("Project: legacy")
discard checked(desk & "project add migrated --path /tmp/migrated")
doAssert readFile(dataRoot / "projects.toml").contains("schema_version = 1")

writeFile(dataRoot / "projects.toml", "schema_version = 999\n\nprojects = []\n")
let future = run(desk & "project list")
doAssert future.code != 0
doAssert future.output.contains("Unsupported schema version 999")
