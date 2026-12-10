import std/os

import desk/app
import desk/config
import desk/tui/app as tui

when isMainModule:
  var args: seq[string]
  var noConfig = false
  var noPlugins = false
  var stopGlobal = false
  for arg in commandLineParams():
    if not stopGlobal and arg == "--":
      stopGlobal = true
      args.add(arg)
    elif not stopGlobal and arg == "--no-config":
      noConfig = true
    elif not stopGlobal and arg in ["--no-plugins", "--noplugin"]:
      noPlugins = true
    else:
      args.add(arg)
  setConfigOptions(noConfig, noPlugins)

  if args.len == 0 or args[0] in ["tui", "ui", "dashboard"]:
    if args.len > 0:
      args.delete(0)
    tui.runTui(args)
  elif args.len >= 2 and args[0] == "help" and args[1] in ["tui", "ui", "dashboard"]:
    tui.tuiHelp()
  else:
    app.main(args)
