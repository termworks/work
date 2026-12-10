import std/[json, os, strutils]

import test_support

compileBinary()

let envPrefix = freshEnv("exports")
let desk = desk(envPrefix)
let templateRoot = "/tmp/desk-exports-template"
let exportPath = "/tmp/desk-exports-copy"
resetDir(templateRoot)
removeDir(exportPath)

discard checked(desk & "project add demo --path /tmp/demo --language Nim")
discard checked(desk & "machine add lab 127.0.0.1:22:local --username tester")
discard checked(desk & "template add base --description desc --path " &
    quoteShell(templateRoot))

let projectsJson = parseJson(checked(desk & "project list --json"))
doAssert projectsJson[0]["name"].getStr() == "demo"
doAssert projectsJson[0]["language"].getStr() == "Nim"

let machinesJson = parseJson(checked(desk & "machine list --json"))
doAssert machinesJson[0]["hosts"][0]["ip"].getStr() == "127.0.0.1"

let templatesJson = parseJson(checked(desk & "template list --json"))
doAssert templatesJson[0]["name"].getStr() == "base"

let allJson = parseJson(checked(desk & "data export --format json"))
doAssert allJson["projects"][0]["name"].getStr() == "demo"

discard checked(desk & "data export --format toml --path " & quoteShell(exportPath))
doAssert fileExists(exportPath / "manifest.toml")

let refused = run(desk & "data import " & quoteShell(exportPath))
doAssert refused.code != 0
doAssert refused.output.contains("Refusing to overwrite")

let importEnv = freshEnv("exports-import")
let deskImport = desk(importEnv)
discard checked(deskImport & "data import " & quoteShell(exportPath))
let importedProject = checked(deskImport & "project info demo")
doAssert importedProject.contains("Project: demo")

discard checked(deskImport & "data import " & quoteShell(exportPath) & " --merge")

let completions = checked(desk & "completions bash")
doAssert completions.contains("project")
doAssert completions.contains("machine")
doAssert completions.contains("rsync")
doAssert not completions.contains("workspace")
doAssert completions.contains("data")

let markdown = checked(desk & "help --markdown")
doAssert markdown.contains("desk command reference")
