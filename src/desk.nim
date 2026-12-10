import std/os

import desk/app
import desk/tui/app as tui

when isMainModule:
  var args = commandLineParams()
  if args.len == 0 or args[0] in ["tui", "ui", "dashboard"]:
    if args.len > 0:
      args.delete(0)
    tui.runTui(args)
  elif args.len >= 2 and args[0] == "help" and args[1] in ["tui", "ui", "dashboard"]:
    tui.tuiHelp()
  else:
    app.main()
