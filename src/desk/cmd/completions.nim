## `desk completions` — bash, zsh, and fish completion scripts.

import std/strutils

import ../cliargs
import ../util

proc handleCompletions*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    echo "Usage: desk completions bash|zsh|fish"
    return
  rejectUnknownOptions(args)
  requireArgs(args, 1, "desk completions bash|zsh|fish")
  let commands = "new project template todo plan doc search status where agent skill rules machine ssh rsync env sync pull server login tui doctor config init data completions help"
  case args[0]
  of "bash":
    echo "complete -W '" & commands & "' desk"
  of "zsh":
    echo "#compdef desk"
    echo "_arguments '1:command:(" & commands & ")'"
  of "fish":
    for command in commands.splitWhitespace():
      echo "complete -c desk -f -a " & command
  else:
    die("Unknown completion shell: " & args[0], 2)
