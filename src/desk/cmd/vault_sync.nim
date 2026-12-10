## `desk sync` — sync the desk vault or desk server and apply skills, agents, and rules locally.

import ../cliargs
import ../config
import ../server
import ../store/projects
import ../ui
import ../util
import ../vault
import ./agent
import ./rules
import ./sync as rsyncCmd

const RsyncSubcommands = [
  "project", "between", "p", "add", "a", "new", "create",
  "list", "ls", "l", "info", "i", "show", "run",
  "set", "update", "edit", "rename", "mv", "remove", "rm", "delete", "del"
]

proc showUnifiedSyncHelp() =
  echo heading("desk sync", "sync vault or server and apply skills, agents, and rules") &
      """


Usage: desk sync [options]
       desk pull [--force] [--quiet]

Options:
  --pull         pull only (skip pushing local checkouts/commits)
  --push         push only (skip pulling and applying local files)
  --force        force re-mirroring templates and skills
  -q, --quiet    only print when something changed

To copy project files over SSH, use `desk rsync`.
"""

proc handleUnifiedSync*(argsIn: seq[string]) =
  var args = argsIn
  if args.len > 0 and args[0] in RsyncSubcommands:
    rsyncCmd.handleRsync(args)
    return
  if popFlag(args, ["-h", "--help"]):
    showUnifiedSyncHelp()
    return
  let pullOnly = popFlag(args, ["--pull"])
  let pushOnly = popFlag(args, ["--push"])
  let force = popFlag(args, ["--force"])
  let quiet = popFlag(args, ["-q", "--quiet"])
  rejectUnknownOptions(args)
  if args.len > 0:
    die("Unknown sync argument: " & args[0] &
        " (for SSH file copy use `desk rsync`)", 2)

  if not backendConfigured():
    die("Not configured: run `desk init --git URL` for a git vault, or `desk server login URL` for a server", 2)

  try:
    let useVault = not loadServer().configured and vaultConfigured()
    if not pullOnly:
      let projects = mergeProjects(parseProjects(ensureProjectsFile()))
      if projects.len > 0:
        registerProjects(projects, quiet = quiet)
    if useVault:
      let res = vaultSync(pullOnly, pushOnly)
      if not quiet and res.detail.len > 0:
        notice("Vault: " & res.detail)
    var tChanged, sChanged, linkedCount, aWritten, rWrote = 0
    if not pushOnly:
      let t = pullTemplates(force)
      let s = pullBundles("skills", force)
      let linked = linkSkills()
      let a = pullAgents()
      let r = pullRules()
      tChanged = t.changed
      sChanged = s.changed
      linkedCount = linked.linked
      aWritten = a.written
      rWrote = r.wrote.len
      let changed = t.changed + t.removed + s.changed + s.removed +
          linked.linked + linked.removed + a.written + a.removed + r.wrote.len
      if not quiet or changed > 0:
        let summary = "  templates: " & $t.changed &
            " · skills: " & $s.changed & " (" & $linked.linked & " linked)" &
            " · agents: " & $a.written & " · rules: " & $r.wrote.len
        success("Synced with " & accent(backendHost()) & mute(summary))
      for entry in linked.skipped:
        caution("Left " & entry & " alone: a real folder, not a link")
      for entry in r.left:
        caution("Left " & entry & " alone: desk did not write it")
    runSyncHooks([
      ("host", backendHost()),
      ("templates", $tChanged),
      ("skills", $sChanged),
      ("linked", $linkedCount),
      ("agents", $aWritten),
      ("rules", $rWrote),
    ])
  except ServerError as error:
    die(error.msg)
  except VaultError as error:
    die(error.msg)
