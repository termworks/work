## `work template` — registry, bundled template install, and apply.

import std/[json, os, sequtils, strutils]

import ../apply
import ../builtins/paths
import ../builtins/registry
import ../server
import ./bundles
import ./plugin
import ../builtins/flavours
import ../builtins/install
import ../repo
import ../cliargs
import ../jsonfmt
import ../store/templates
import ../types
import ../ui
import ../util

const TemplateKind = BundleKind(plural: "templates", noun: "template",
             manifest: "template.lua", starter: "local work = require(\"work\")\n\nwork.template(\"$name\", {\n  description = \"$description\",\n" &
             "  language = \"\",\n  tags = { },\n})\n")

proc showTemplateHelp() =
  echo heading("work template", "what projects are made from") & """


Usage: work template <COMMAND>

On the work server (where templates are edited):
  remote                      every template there
  files NAME                  a template's files
  new NAME [DESCRIPTION...]   make one, starting with a template.lua
  edit NAME [FILE]            one of its files in $EDITOR (default template.lua), saved back
  delete NAME [--yes]         remove it there, for every machine
  pull [--force]              mirror them here (also done every 10 minutes)
  push NAME [DIR]             upload a template folder
  push --all [ROOT]           upload every template folder under ROOT (default: config/templates)

Using them:
  list [--raw]                every template work can apply here
  info NAME
  apply TEMPLATE TARGET_PATH [--name PROJECT_NAME] [--flavour FLAVOUR] [--dry-run] [--force|--skip-existing] [--allow-symlinks]

The local registry:
  add NAME --description DESC --path PATH [options]
  set NAME [options]
  rename OLD NEW
  tag add NAME TAG
  tag remove NAME TAG
  builtins [list|install] [--force]
  install SOURCE [--yes]      a path, or github:user/repo@rev
  installed                   what was installed, and whether its code changed
  allow NAME                  agree to an installed template's current contents
  uninstall NAME
  remove NAME

Flavours:
  python: nix (default), uv, pixi, micromamba
  c/cpp:  xmake (default), cmake

Project naming:
  A missing TARGET_PATH is created and its final component becomes the project name.
  An existing TARGET_PATH, including '.', requires --name PROJECT_NAME.
"""

proc handleTemplate*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    showTemplateHelp()
    return
  let command = args[0]
  args.delete(0)
  if command in ["remote", "server", "files", "new", "create", "edit", "delete"]:
    let yes = popFlag(args, ["-y", "--yes"])
    rejectUnknownOptions(args)
    discard bundleCommand(TemplateKind, if command ==
        "files": "show" else: command, args, yes)
    return
  if command notin ["pull", "push"]:
    pullIfStale()
  let path = ensureTemplatesFile()
  var templates = parseTemplates(path)

  case command
  of "pull", "fetch":
    let force = popFlag(args, ["--force"])
    rejectUnknownOptions(args)
    try:
      let pulled = pullTemplates(force)
      success("Templates from $1: $2 updated, $3 unchanged, $4 removed" % [
          accent(backendHost()), $pulled.changed, $pulled.kept,
              $pulled.removed])
    except ServerError as error:
      die(error.msg)
  of "push", "upload":
    let all = popFlag(args, ["--all"])
    rejectUnknownOptions(args)
    try:
      if all:
        let root = if args.len > 0: args[0] else: getCurrentDir() / "config" / "templates"
        if not dirExists(root):
          die("No template folder at " & root, 2)
        var pushed = 0
        for kind, dir in walkDir(root):
          if kind == pcDir and not extractFilename(dir).startsWith("."):
            discard pushTemplate(extractFilename(dir), dir)
            echo "  " & mute("↑ ") & extractFilename(dir)
            inc pushed
        success($pushed & " templates pushed to " & accent(backendHost()))
      else:
        requireArgs(args, 1, "work template push NAME [DIR]")
        let name = args[0]
        var dir = if args.len > 1: args[1] else: ""
        if dir.len == 0:
          # The folder work itself would use, outside the pulled copy: pushing that back is a no-op.
          for root in templateRoots():
            if root != serverTemplatesRoot() and dirExists(root / name):
              dir = root / name
        if dir.len == 0 or not dirExists(dir):
          die("No folder for template '" & name &
              "'; name it: work template push " & name & " DIR", 2)
        let answer = pushTemplate(name, dir)
        let hash = answer{"hash"}.getStr()
        let shortHash = if hash.len >= 8: hash[0 ..< 8] else: hash
        success("Pushed " & accent(name) & mute("  from " & dir & " · " &
            shortHash))
    except ServerError as error:
      die(error.msg)
  of "builtins", "builtin", "defaults":
    let force = popFlag(args, ["--force"])
    let raw = popFlag(args, ["-r", "--raw"])
    let asJson = popFlag(args, ["--json"])
    let action =
      if args.len == 0: "list"
      else:
        let value = args[0]
        args.delete(0)
        value
    rejectUnknownOptions(args)
    case action
    of "list", "ls":
      printBuiltinTemplates(raw, asJson)
    of "install", "add", "seed":
      if raw or asJson:
        die("--raw and --json are only valid with work template builtins list", 2)
      installBuiltinTemplates(path, templates, force)
    else:
      die("Unknown builtin template action: " & action, 2)
  of "add", "a":
    let description = popValue(args, ["-d", "--description", "--desc"])
    let templatePath = popValue(args, ["-p", "--path"])
    let language = popValue(args, ["-l", "--language"])
    let framework = popValue(args, ["-f", "--framework"])
    let tags = popValues(args, ["--tags"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "work template add NAME --description DESC --path PATH")
    if description.len == 0: die("Template description is required", 2)
    if templatePath.len == 0: die("Template path is required", 2)
    if not (fileExists(templatePath) or dirExists(templatePath)):
      die("Template path '" & templatePath & "' does not exist")
    let name = args[0]
    if templates.anyIt(it.name == name):
      die("Template '" & name & "' already exists")
    let stamp = nowStamp()
    templates.add(Template(
      name: name,
      description: description,
      path: templatePath,
      language: language,
      framework: framework,
      tags: tags,
      createdAt: stamp,
      updatedAt: stamp
    ))
    writeTemplates(path, templates)
    echo "Template '" & name & "' added successfully"
  of "list", "l", "ls":
    let raw = popFlag(args, ["-r", "--raw"])
    let asJson = popFlag(args, ["--json"])
    rejectUnknownOptions(args)
    # Everything usable, not only what the registry was last told about.
    let templates = allTemplates(templates)
    if asJson:
      printJsonArray(templates, templateJson)
    elif raw:
      for tmpl in templates:
        echo tmpl.name & "\t" & unknownIfEmpty(tmpl.language) & "\t" & tmpl.path
    else:
      echo table(
        @["Name", "Description", "Language", "Framework", "Tags", "Created"],
        templates.mapIt(@[
          it.name,
          it.description,
          noneIfEmpty(it.language),
          noneIfEmpty(it.framework),
          if it.tags.len == 0: "None" else: it.tags.join(", "),
          dateOnly(it.createdAt)
        ])
      )
  of "info", "i", "show":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "work template info NAME")
    let name = args[0]
    for tmpl in allTemplates(templates):
      if tmpl.name == name:
        echo "Template: " & tmpl.name
        echo "Description: " & tmpl.description
        echo "Path: " & tmpl.path
        echo "Language: " & noneIfEmpty(tmpl.language)
        echo "Framework: " & noneIfEmpty(tmpl.framework)
        echo "Tags: " & (if tmpl.tags.len == 0: "None" else: tmpl.tags.join(", "))
        let builtinIndex = templateBuiltinIndex(tmpl)
        if builtinIndex >= 0 and builtinTemplateFlavours(builtinSpecs()[
            builtinIndex]).len > 0:
          echo "Flavours: " & builtinFlavourSummary(builtinSpecs()[
              builtinIndex])
        echo "Created: " & displayStamp(tmpl.createdAt)
        echo "Updated: " & displayStamp(tmpl.updatedAt)
        return
    die("Template '" & name & "' not found")
  of "set":
    let description = popValue(args, ["-d", "--description", "--desc"])
    let templatePath = popValue(args, ["-p", "--path"])
    let language = popValue(args, ["-l", "--language"])
    let framework = popValue(args, ["-f", "--framework"])
    rejectUnknownOptions(args)
    requireArgs(args, 1, "work template set NAME [options]")
    if description.len == 0 and templatePath.len == 0 and language.len == 0 and
        framework.len == 0:
      die("No template fields were provided", 2)
    if templatePath.len > 0 and not (fileExists(templatePath) or dirExists(
        templatePath)):
      die("Template path '" & templatePath & "' does not exist")
    let name = args[0]
    for i in 0 .. templates.high:
      if templates[i].name == name:
        if description.len > 0:
          templates[i].description = description
        if templatePath.len > 0:
          templates[i].path = templatePath
        if language.len > 0:
          templates[i].language = language
        if framework.len > 0:
          templates[i].framework = framework
        templates[i].updatedAt = nowStamp()
        writeTemplates(path, templates)
        echo "Template '" & name & "' updated successfully"
        return
    die("Template '" & name & "' not found")
  of "rename", "mv":
    rejectUnknownOptions(args)
    requireArgs(args, 2, "work template rename OLD NEW")
    let oldName = args[0]
    let newName = args[1]
    if templates.anyIt(it.name == newName):
      die("Template '" & newName & "' already exists")
    for i in 0 .. templates.high:
      if templates[i].name == oldName:
        templates[i].name = newName
        templates[i].updatedAt = nowStamp()
        writeTemplates(path, templates)
        echo "Template '" & oldName & "' renamed to '" & newName & "'"
        return
    die("Template '" & oldName & "' not found")
  of "tag", "tags":
    rejectUnknownOptions(args)
    requireArgs(args, 3, "work template tag add|remove NAME TAG")
    let action = args[0]
    let name = args[1]
    let tag = args[2]
    for i in 0 .. templates.high:
      if templates[i].name == name:
        case action
        of "add":
          if not templates[i].tags.contains(tag):
            templates[i].tags.add(tag)
        of "remove", "rm":
          templates[i].tags = templates[i].tags.filterIt(it != tag)
        else:
          die("Unknown template tag action: " & action, 2)
        templates[i].updatedAt = nowStamp()
        writeTemplates(path, templates)
        echo "Template '" & name & "' tags updated"
        return
    die("Template '" & name & "' not found")
  of "apply", "use":
    let projectName = popValue(args, ["-n", "--name"])
    let flavourArgsLen = args.len
    let flavour = popValue(args, ["--flavour", "--flavor"])
    let hasFlavour = args.len != flavourArgsLen
    let dryRun = popFlag(args, ["--dry-run"])
    let force = popFlag(args, ["--force"])
    let skipExisting = popFlag(args, ["--skip-existing"])
    let allowSymlinks = popFlag(args, ["--allow-symlinks"])
    let noGit = popFlag(args, ["--no-git"])
    rejectUnknownOptions(args)
    requireArgs(args, 2,
        "work template apply TEMPLATE TARGET_PATH [--name PROJECT_NAME] " &
        "[--flavour FLAVOUR] [--no-git]")
    if force and skipExisting:
      die("--force and --skip-existing cannot be used together", 2)
    let templateName = args[0]
    let targetPath = args[1]
    let resolved = resolveTemplate(templates, templateName)
    if not resolved.found:
      die("Template '" & templateName & "' not found")
    let found = resolved.tmpl

    let source = templateSourceForFlavour(found, flavour, hasFlavour)
    let renderedName = effectiveProjectName(projectName, targetPath)

    # What a config sees, both for a computed placeholder and for an apply handler. Established
    # before the plan is built so a dry run reports the same tokens the real apply would write.
    let context = @[
      ("template", templateName),
      ("flavour", source.flavour),
      ("name", renderedName),
      ("path", targetPath)
    ]
    setExtraPlaceholders(configPlaceholders(context))

    # The template's own logic gets a say before anything is written: it can warn about the machine
    # it is running on, or refuse outright. This is where "nix is not installed" is answered by the
    # template rather than by work.
    let verdict = runTemplateChecks(templateName, context)
    if not verdict.ok:
      die("Template '" & templateName & "' declined to apply: " &
          verdict.reason)

    setFileFilter(proc (rel: string): bool =
      templateFileAllowed(templateName, context & @[("rel", rel)]))

    let plan = buildTemplatePlan(source.path, targetPath, renderedName,
        allowSymlinks)
    if dryRun:
      printTemplatePlan(templateName, targetPath, source.flavour, plan)
      if plan.rejectedSymlinks.len > 0:
        die("Template contains symlinks; use --allow-symlinks")
      if plan.conflicts.len > 0 and not (force or skipExisting):
        die("Template target has conflicts; use --force or --skip-existing")
      return
    if plan.rejectedSymlinks.len > 0:
      printTemplatePlan(templateName, targetPath, source.flavour, plan)
      die("Template contains symlinks; use --allow-symlinks")
    if plan.conflicts.len > 0 and not (force or skipExisting):
      printTemplatePlan(templateName, targetPath, source.flavour, plan)
      die("Template target has conflicts; use --force or --skip-existing")

    let skippedReplacements = applyTemplate(source.path, targetPath,
        renderedName, force, skipExisting, allowSymlinks)
    printList("Skipped placeholder replacements", skippedReplacements)

    if not noGit:
      let repo = setupRepository(targetPath)
      let said = describe(repo)
      if said.len > 0:
        echo said
    runConfigApplyHandlers(context)
    let flavourSuffix =
      if source.flavour.len > 0: " (flavour: " & source.flavour & ")"
      else: ""
    echo "Template '" & templateName & "'" & flavourSuffix &
        " successfully applied to '" & targetPath & "'"
  of "install":
    handleInstall(args)
  of "installed":
    handleInstalled(args)
  of "allow", "trust":
    handleAllow(args)
  of "uninstall":
    handleRemoveInstalled(args)
  of "remove", "rm", "del":
    rejectUnknownOptions(args)
    requireArgs(args, 1, "work template remove NAME")
    let name = args[0]
    let before = templates.len
    templates = templates.filterIt(it.name != name)
    if templates.len == before:
      die("Template '" & name & "' not found")
    writeTemplates(path, templates)
    echo "Template '" & name & "' removed successfully"
  else:
    die("Unknown template command: " & command, 2)
