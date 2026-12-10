## `desk init` — initialize local data, a git-backed desk vault, and templates.

import ../builtins/install
import ../builtins/paths
import ../builtins/registry
import ../cliargs
import ../storage
import ../store/machines
import ../store/projects
import ../store/templates
import ../ui
import ../util
import ../vault

proc showInitHelp() =
  echo heading("desk init", "set up local data or a git-backed desk vault") &
      """


Usage: desk init [--vault] [--git URL] [--force]

Options:
  --vault       create a local git-backed vault for tasks, plans, docs, skills, agents, and rules
  --git URL     clone or initialize the vault against a git remote URL
  --force       overwrite an existing vault or re-register built-in templates
"""

proc handleInit*(argsIn: seq[string]) =
  var args = argsIn
  if popFlag(args, ["-h", "--help"]):
    showInitHelp()
    return
  let force = popFlag(args, ["--force"])
  let makeVault = popFlag(args, ["--vault"])
  let gitUrl = popValue(args, ["--git"])
  rejectUnknownOptions(args)
  if args.len > 0:
    die("Usage: desk init [--vault] [--git URL] [--force]", 2)

  discard ensureProjectsFile()
  discard ensureMachinesFile()
  let templatesPath = ensureTemplatesFile()
  echo "Initialized desk data: " & dataRoot()

  if makeVault or gitUrl.len > 0:
    try:
      let dir = initVault(gitUrl, force)
      let remoteNote = if gitUrl.len > 0: " (" & gitUrl & ")" else: ""
      success("Initialized desk vault: " & accent(dir) & mute(remoteNote))
    except VaultError as err:
      die(err.msg)

  let roots = templateRoots()
  if roots.len == 0:
    echo "No templates found. Put a tree at " & userTemplatesRoot() &
        ", or point DESK_TEMPLATE_DIR at one."
    return

  var templates = parseTemplates(templatesPath)
  installBuiltinTemplates(templatesPath, templates, force)
  for root in roots:
    echo "Templates: " & root
  echo "Declared: " & $builtinSpecs().len
