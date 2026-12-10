## `desk skill` — the skills coding agents load, kept on the desk server and linked into every
## agent's skills folder here.

import std/[base64, json, os, sequtils, sets, strutils, terminal]

import ../cliargs
import ../server
import ../skill_install
import ../tui/skill_picker
import ../ui
import ../util
import ./bundles

const SkillKind = BundleKind(plural: "skills", noun: "skill",
             manifest: "SKILL.md", starter: "---\nname: $name\ndescription: $description\n---\n\n# $name\n\n" &
             "What this skill is for, and the steps an agent follows when it is used.\n")

proc showSkillHelp() =
  echo heading("desk skill", "what coding agents load, from the desk server") &
      """


Usage: desk skill <COMMAND>

Here:
  pull [--force] [--quiet]    mirror the server's skills and link them into every agent
  list                        the skills here, and which agents see them
  link                        link them again, without asking the server

On the desk server (where skills are edited):
  install SOURCE [options]    install skills from a git repo or folder (checks skills/ first)
                              --all / -y       install every discovered skill without the picker
                              --ref REF        branch, tag, or commit to fetch
                              --path SUBPATH   subdirectory inside the repo to inspect
                              --name NAME      override the skill name (single skill only)
                              --no-pull        skip pulling and linking locally after pushing
  update [NAME] [--no-pull]   refresh git-installed skill(s) from their recorded source
  remote                      every skill there
  show NAME                   a skill's files
  new NAME [DESCRIPTION...]   make one, starting with a SKILL.md
  edit NAME [FILE]            one of its files in $EDITOR (default SKILL.md), saved back
  delete NAME [--yes]         remove it there, for every machine
  push NAME DIR               upload a skill folder (SKILL.md and what it points at)
  push --all DIR              upload every skill folder under DIR

Pulled skills live in """ & serverSkillsRoot() & "\nand are linked into " &
      skillTargets().mapIt(it.replace(getHomeDir(), "~/")).join(", ") &
      "\n(DESK_SKILL_TARGETS, colon-separated, replaces that list).\n"

proc report(linked: tuple[linked, removed: int; skipped: seq[string]]) =
  if linked.linked > 0 or linked.removed > 0:
    notice("Links: " & $linked.linked & " made, " & $linked.removed & " removed")
  for entry in linked.skipped:
    caution("Left " & entry.replace(getHomeDir(), "~/") & " alone: a real folder, not a link")

proc handleSkillInstall(argsIn: seq[string]; yes: bool) =
  var args = argsIn
  let all = popFlag(args, ["--all"])
  let noPull = popFlag(args, ["--no-pull"])
  let gitRef = popValue(args, ["--ref", "-b", "--branch"])
  let subpath = popValue(args, ["--path", "--subpath"])
  let nameOverride = popValue(args, ["--name"])
  rejectUnknownOptions(args)
  requireArgs(args, 1,
      "desk skill install SOURCE [--all] [--ref REF] [--path SUBPATH] [--name NAME]")

  if not backendConfigured():
    raise newException(ServerError,
        "not configured; run `desk init --git URL` for a git vault or `desk server login URL --token TOKEN`")

  let source = parseSkillSource(args[0], gitRef, subpath)
  var existing = initHashSet[string]()
  for entry in listBundles("skills"):
    existing.incl(entry{"name"}.getStr())

  var tmpDir = ""
  var repoDir = ""
  try:
    if source.kind == sskGit:
      tmpDir = getTempDir() / ("desk-skill-install-" & $getCurrentProcessId())
      let refNote = if source.gitRef.len > 0: " @" & source.gitRef else: ""
      notice("Fetching " & source.url & refNote & "...")
      cloneSkillRepo(source, tmpDir)
      repoDir = tmpDir
    else:
      repoDir = source.path

    var discovered = discoverSkills(repoDir, source.repoName, source.subpath)
    for i in 0 ..< discovered.len:
      discovered[i].existsOnServer = discovered[i].name in existing

    let baseDir = if source.subpath.len > 0: repoDir /
        source.subpath else: repoDir
    let interactive = not all and not yes and isatty(stdin) and isatty(stdout)

    var selected: seq[SelectedSkill]
    if interactive:
      let repoFiles = collectFiles(baseDir)
      if repoFiles.len == 0:
        die("No files found in " & args[0], 2)
      let picked = runSkillPicker(args[0], baseDir, source.repoName,
          discovered, repoFiles)
      if not picked.confirmed:
        notice("Cancelled")
        return
      selected = picked.skills
    else:
      if discovered.len == 0:
        die("No skills found in " & args[0] &
            " (no SKILL.md under skills/ or repository)", 2)
      for sk in discovered:
        var rels: seq[string]
        for f in sk.files:
          rels.add(f.relPath)
        selected.add(SelectedSkill(name: sk.name, baseDir: sk.fullDir,
            relFiles: rels))

    if selected.len == 0:
      notice("No files selected; nothing installed")
      return

    if nameOverride.len > 0:
      if selected.len != 1:
        die("--name can only be used when installing a single skill (selected " &
            $selected.len & ")", 2)
      selected[0].name = sanitizeSkillName(nameOverride)

    for sk in selected:
      var payload = bundlePayloadFiles(sk.baseDir, sk.relFiles)
      if source.kind == sskGit:
        let relSub = relativePath(sk.baseDir, repoDir, '/')
        let origin = %*{
          "url": source.url,
          "ref": source.gitRef,
          "subpath": (if relSub == ".": "" else: relSub),
          "files": sk.relFiles,
        }
        payload["files"].add(%*{
          "path": ".desk-origin.json",
          "mode": 0o644,
          "data": base64.encode(origin.pretty() & "\n"),
        })
      let answer = api("/skills/" & enc(sk.name), "PUT", payload)
      let hash = answer{"hash"}.getStr()
      let shortHash = if hash.len >= 8: hash[0 ..< 8] else: hash
      let countText = $sk.relFiles.len
      let detail = "  " & countText & " files · " & shortHash
      echo "  " & mute("↑ ") & accent(sk.name) & mute(detail)

    success("Installed " & $selected.len &
        (if selected.len == 1: " skill" else: " skills") & " to " &
        accent(backendHost()))
    if not noPull:
      discard pullBundles("skills")
      report(linkSkills())
  finally:
    if tmpDir.len > 0:
      removeDir(tmpDir)

proc handleSkillUpdate(argsIn: seq[string]) =
  var args = argsIn
  let noPull = popFlag(args, ["--no-pull"])
  rejectUnknownOptions(args)
  if not backendConfigured():
    raise newException(ServerError,
        "not configured; run `desk init --git URL` or `desk server login URL`")

  var targets: seq[string]
  if args.len > 0:
    targets = args
  else:
    for entry in listBundles("skills"):
      targets.add(entry{"name"}.getStr())

  var updated = 0
  for name in targets:
    let bundle = getBundle("skills", name)
    var originNode: JsonNode = nil
    for f in bundle["files"]:
      if f["path"].getStr() == ".desk-origin.json":
        try:
          originNode = parseJson(base64.decode(f["data"].getStr()))
        except CatchableError:
          discard
        break
    if originNode == nil:
      if args.len > 0:
        caution(name & " was not installed from a git source; skipped")
      continue
    let url = originNode{"url"}.getStr()
    let gitRef = originNode{"ref"}.getStr()
    let subpath = originNode{"subpath"}.getStr()
    let src = parseSkillSource(url, gitRef, subpath)
    let tmpDir = getTempDir() / ("desk-skill-update-" & $getCurrentProcessId() &
        "-" & name)
    try:
      notice("Updating " & accent(name) & " from " & url & "...")
      cloneSkillRepo(src, tmpDir)
      let skillDir = if subpath.len > 0: tmpDir / subpath else: tmpDir
      if not dirExists(skillDir):
        caution(name & ": subpath " & subpath & " missing in upstream")
        continue
      var rels: seq[string]
      for f in collectFiles(skillDir):
        rels.add(f.relPath)
      var payload = bundlePayloadFiles(skillDir, rels)
      let origin = %*{"url": url, "ref": gitRef, "subpath": subpath, "files": rels}
      payload["files"].add(%*{
        "path": ".desk-origin.json",
        "mode": 0o644,
        "data": base64.encode(origin.pretty() & "\n"),
      })
      discard api("/skills/" & enc(name), "PUT", payload)
      inc updated
    finally:
      removeDir(tmpDir)

  if updated == 0:
    notice("No git-installed skills updated")
    return
  success("Updated " & $updated & (if updated == 1: " skill" else: " skills") &
      " on " & accent(backendHost()))
  if not noPull:
    discard pullBundles("skills")
    report(linkSkills())

proc handleSkill*(argsIn: seq[string]) =
  var args = argsIn
  if args.len == 0 or popFlag(args, ["-h", "--help"]):
    showSkillHelp()
    return
  let command = args[0]
  args.delete(0)
  let yes = popFlag(args, ["-y", "--yes"])
  if command in ["remote", "server", "show", "cat", "new", "create", "edit", "delete"]:
    rejectUnknownOptions(args)
    discard bundleCommand(SkillKind, command, args, yes)
    return
  try:
    case command
    of "pull", "sync", "fetch":
      let force = popFlag(args, ["--force"])
      let quiet = popFlag(args, ["-q", "--quiet"])
      rejectUnknownOptions(args)
      let pulled = pullBundles("skills", force)
      if not quiet or pulled.changed + pulled.removed > 0:
        success("Skills from $1: $2 updated, $3 unchanged, $4 removed" % [
            accent(backendHost()), $pulled.changed, $pulled.kept,
                $pulled.removed])
      report(linkSkills())
    of "link":
      rejectUnknownOptions(args)
      report(linkSkills())
    of "list", "ls", "l":
      rejectUnknownOptions(args)
      let root = serverSkillsRoot()
      var names: seq[string]
      if dirExists(root):
        for kind, path in walkDir(root):
          if kind == pcDir and not extractFilename(path).startsWith("."):
            names.add(extractFilename(path))
      if names.len == 0:
        notice("No skills here yet: desk skill pull")
        return
      let targets = skillTargets()
      echo heading("Skills here", $names.len & " · linked into " &
          $targets.len & " agents")
      var rows: seq[seq[string]]
      for name in names:
        var marks: seq[string]
        for target in targets:
          let linked = symlinkExists(target / name) and expandSymlink(target /
              name) == root / name
          marks.add(if linked: good("●") else: bad("○"))
        rows.add(@[name] & marks)
      var head = @["Skill"]
      for target in targets:
        head.add(extractFilename(parentDir(target)).strip(chars = {'.'}))
      echo table(head, rows)
    of "push", "upload":
      let all = popFlag(args, ["--all"])
      rejectUnknownOptions(args)
      if all:
        requireArgs(args, 1, "desk skill push --all DIR")
        var pushed = 0
        for kind, dir in walkDir(args[0]):
          if kind == pcDir and fileExists(dir / "SKILL.md"):
            discard pushBundle("skills", extractFilename(dir), dir)
            echo "  " & mute("↑ ") & extractFilename(dir)
            inc pushed
        success($pushed & " skills pushed to " & accent(backendHost()))
      else:
        requireArgs(args, 2, "desk skill push NAME DIR")
        if not fileExists(args[1] / "SKILL.md"):
          die("No SKILL.md in " & args[1], 2)
        let answer = pushBundle("skills", args[0], args[1])
        let hash = answer{"hash"}.getStr()
        let shortHash = if hash.len >= 8: hash[0 ..< 8] else: hash
        success("Pushed " & accent(args[0]) & mute("  " & shortHash))
    of "install", "add", "import":
      handleSkillInstall(args, yes)
    of "update", "refresh":
      handleSkillUpdate(args)
    else:
      die("Unknown skill command: " & command, 2)
  except ServerError as error:
    die(error.msg)
  except SkillInstallError as error:
    die(error.msg, 2)
