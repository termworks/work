## Argument dispatch for the desk CLI.

import std/[os, strutils]

import ./help
import ./meta
import ./util

import ./cmd/shell
import ./cmd/status
import ./cmd/doctor
import ./cmd/completions
import ./cmd/config_cmd
import ./cmd/data
import ./cmd/env
import ./cmd/init
import ./cmd/machine
import ./cmd/new
import ./cmd/project
import ./cmd/server
import ./cmd/agent
import ./cmd/doc
import ./cmd/rules
import ./cmd/search
import ./cmd/skill
import ./cmd/sync
import ./cmd/vault_sync
import "./cmd/template"
import ./cmd/todo

proc dispatchCommand(command: string; argsIn: seq[string]) =
  var args = argsIn
  case command
  of "new", "create":
    handleNew(args)
  of "todo", "td", "todos", "task", "tasks":
    handleTodo(args)
  of "plan", "pl", "plans":
    handlePlan(args)
  of "doc", "docs":
    handleDoc(args)
  of "rules", "rule":
    handleRules(args)
  of "search", "find", "/":
    handleSearch(args)
  of "agent", "ag", "agents":
    handleAgent(args)
  of "skill", "sk", "skills":
    handleSkill(args)
  of "server", "login":
    if command == "login":
      args.insert("login", 0)
    handleServer(args)
  of "project", "p", "projects", "proj":
    handleProject(args)
  of "machine", "m", "machines", "host", "hosts":
    handleMachine(args)
  of "template", "t", "templates", "temp":
    handleTemplate(args)
  of "env", "e":
    handleEnv(args)
  of "rsync":
    handleRsync(args)
  of "sync", "s":
    handleUnifiedSync(args)
  of "pull":
    args.insert("--pull", 0)
    handleUnifiedSync(args)
  of "init", "initialize":
    handleInit(args)
  of "doctor", "check", "diagnose":
    handleDoctor(args)
  of "ssh", "connect", "go":
    handleSsh(args)
  of "status", "st":
    handleStatus(args)
  of "where", "path":
    handleWhere(args)
  of "config", "cfg":
    handleConfig(args)
  of "data", "d":
    handleData(args)
  of "completions", "completion":
    handleCompletions(args)
  of "help":
    handleHelpCommand(args)
  else:
    die("Unknown command: " & command, 2)

proc main*(argsIn: seq[string] = @[]) =
  var args = if argsIn.len > 0: argsIn else: commandLineParams()
  if args.len == 0:
    showHelp()
    return
  if args[0] in ["-h", "--help"]:
    showHelp()
    return
  if args[0] in ["-V", "--version"]:
    echo Version
    return
  if args[0] == "--about":
    echo About
    return
  if args[0] == "help":
    args.delete(0)
    if args.len == 0 or args[0].startsWith("-"):
      handleHelpCommand(args)
      return
    let target = args[0]
    args.delete(0)
    args.add("--help")
    dispatchCommand(target, args)
    return

  let command = args[0]
  args.delete(0)
  dispatchCommand(command, args)
