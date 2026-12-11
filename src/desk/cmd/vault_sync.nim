## `desk sync` — full-mesh two-way sync over `tw-sync/2` with per-tool `sync.lock` & signed roster.

import std/[json, strutils, tables]

import ../cliargs
import ../config
import ../mesh/cidr
import ../mesh/engine
import ../mesh/lock
import ../mesh/store
import ../mesh/types
import ../mesh/wire
import ../server
import ../storage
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
  echo heading("desk sync", "two-way full-mesh sync across machines (and optional --git mirror)") &
      """


Usage: desk sync [options]
       desk sync trust <host|pending-name> [--relay] [--name ALIAS] [--user U] [--port P] [--key K]
       desk sync trust --all
       desk sync untrust <name|node_id>
       desk sync status
       desk pull [--force] [--quiet]

Mesh options:
  -p, --peer <NAME|NODE_ID>    sync with specific trusted peer(s) (repeatable)
  --only <SCOPES>              scopes: projects,tasks,plans,docs,rules,agents,skills,templates,machines,syncs,tunnels
  --pull                       pull remote changes only
  --push                       push local changes only
  -n, --dry-run                reconcile and show diff without writing
  --status                     show mesh identity and lockfile peers
  --stdio [--pair] [--relay]   run tw-sync/2 responder on stdin/stdout

Mirror / legacy options:
  --git                        run git vault pull/rebase/push mirror
  --force                      force re-mirroring local templates and skills
  -q, --quiet                  only print when something changed

To copy project files over SSH, use `desk rsync`.
"""

proc resolveMeshScopes(cliOnly: seq[string]; cfg: DeskMeshConfig): seq[string] =
  var raw = if cliOnly.len > 0: cliOnly else: cfg.only
  if raw.len == 0:
    return DefaultDeskScopes
  for item in raw:
    for part in item.split(','):
      let s = part.strip().toLowerAscii()
      if s.len == 0:
        continue
      if not validDeskScope(s):
        die("Unknown sync scope: " & s, 2)
      if s notin result:
        result.add(s)
  if result.len == 0:
    return DefaultDeskScopes

proc resolveLockedPeers(cliPeers: seq[string]; lk: SyncLock): seq[DeskPeerSpec] =
  if cliPeers.len > 0:
    for wanted in cliPeers:
      let id = lk.findPeerId(wanted)
      if id.len == 0:
        die("Unknown peer '" & wanted & "' — run `desk sync trust " & wanted &
            "` first", 1)
      let p = lk.peers[id]
      if p.state != psTrusted:
        die("Peer " & p.name & " (" & p.nodeId & ") is " & stateStr(p.state) &
            " — approve with `desk sync trust " & p.name & "`", 1)
      if p.host.len == 0:
        die("Peer " & p.name & " (" & p.nodeId &
            ") has no SSH host — pair with `desk sync trust <host>`", 1)
      result.add(toPeerSpec(p))
    return
  for p in lk.trustedPeers():
    if p.host.len > 0:
      result.add(toPeerSpec(p))

proc printMeshStatus(cfg: DeskMeshConfig; lk: SyncLock; scopes: seq[string]) =
  echo "identity:    " & lk.selfId.name & " (" & lk.selfId.nodeId & ")"
  echo "role:        " & roleStr(lk.selfId.role)
  echo "lockfile:    " & lk.lockPath()
  echo "scopes:      " & scopes.join(", ")
  echo "auto_trust:  " & $cfg.autoTrust
  if cfg.trusted.len > 0:
    echo "trusted_net: " & cfg.trusted.join(", ")
  let peers = lk.sortedPeers()
  echo "peers:       " & $peers.len
  for p in peers:
    var extra = ""
    if p.state == psPending and p.vouchedBy.len > 0:
      extra &= " vouched_by=" & p.vouchedBy.join(",")
    if p.revokedBy.len > 0:
      extra &= " WARNING:revoked_by=" & p.revokedBy.join(",")
    let hostDisp = if p.host.len > 0: p.host else: "-"
    echo "  " & alignLeft(p.name, 12) & " " & alignLeft(p.nodeId, 16) & " " &
        alignLeft(stateStr(p.state), 8) & " " & alignLeft(roleStr(p.role), 6) &
        " " & hostDisp & extra

proc handleSyncTrust(argsIn: seq[string]) =
  var args = argsIn
  if popFlag(args, ["-h", "--help"]):
    showUnifiedSyncHelp()
    return
  let relay = popFlag(args, ["--relay"])
  let allPending = popFlag(args, ["--all"])
  let alias = popValue(args, ["--name"])
  let user = popValue(args, ["--user"])
  let portStr = popValue(args, ["--port"])
  let keyPath = popValue(args, ["--key"])
  let binPath = popValue(args, ["--bin"])
  rejectUnknownOptions(args)

  let cfg = appConfig().meshSync
  let lk = loadSyncLock()

  if allPending:
    let promoted = lk.promoteAllPending()
    lk.save()
    if promoted.len == 0:
      echo "no pending peers to approve"
    else:
      for p in promoted:
        echo "trusted " & p.name & " (" & p.nodeId & ") [" & roleStr(p.role) & "]"
    return

  if args.len != 1:
    die("Usage: desk sync trust <host|pending-name> [--relay] | desk sync trust --all", 2)
  let target = args[0].strip()

  let existingId = lk.findPeerId(target)
  let localPromote =
    existingId.len > 0 and
    lk.peers[existingId].state == psPending and
    not relay and
    user.len == 0 and
    portStr.len == 0 and
    keyPath.len == 0 and
    binPath.len == 0 and
    not target.contains('@')
  if localPromote:
    let p = lk.promotePending(target)
    lk.save()
    echo "trusted " & p.name & " (" & p.nodeId & ") [" & roleStr(p.role) & "]"
    return

  var spec = parsePeerTarget(target)
  if alias.len > 0: spec.name = alias
  if user.len > 0: spec.user = user
  if portStr.len > 0:
    spec.port = try: parseInt(portStr) except ValueError: 0
  if keyPath.len > 0: spec.key = keyPath
  if binPath.len > 0: spec.bin = binPath
  if relay: spec.role = prRelay

  try:
    let pinned = pairWithPeerOverSsh(lk, spec, cfg)
    echo "trusted " & pinned.name & " (" & pinned.nodeId & ") host=" &
        pinned.host & " role=" & roleStr(pinned.role)
  except CatchableError as err:
    die("desk sync trust: " & err.msg)

proc handleSyncUntrust(argsIn: seq[string]) =
  if argsIn.len != 1:
    die("Usage: desk sync untrust <name|node_id>", 2)
  let lk = loadSyncLock()
  try:
    let p = lk.untrustPeer(argsIn[0])
    lk.save()
    echo "revoked " & p.name & " (" & p.nodeId & ")"
  except CatchableError as err:
    die("desk sync untrust: " & err.msg)

proc mirrorLocalAssets(force, quiet: bool): tuple[t, s, linked, a, r: int] =
  if not vaultConfigured():
    return
  let tmpl = pullTemplates(force)
  let sk = pullBundles("skills", force)
  let lnk = linkSkills()
  let ag = pullAgents()
  let rl = pullRules()
  for entry in lnk.skipped:
    caution("Left " & entry & " alone: a real folder, not a link")
  for entry in rl.left:
    caution("Left " & entry & " alone: desk did not write it")
  (tmpl.changed, sk.changed, lnk.linked, ag.written, rl.wrote.len)

proc handleLegacySync(pullOnly, pushOnly, force, quiet: bool) =
  if not backendConfigured():
    die("Not configured: run `desk sync trust <host>` or `desk init --git URL`", 2)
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
      let m = mirrorLocalAssets(force, quiet)
      tChanged = m.t
      sChanged = m.s
      linkedCount = m.linked
      aWritten = m.a
      rWrote = m.r
      let changed = m.t + m.s + m.linked + m.a + m.r
      if not quiet or changed > 0:
        let summary = "  templates: " & $m.t &
            " · skills: " & $m.s & " (" & $m.linked & " linked)" &
            " · agents: " & $m.a & " · rules: " & $m.r
        success("Synced with " & accent(backendHost()) & mute(summary))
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

proc handleUnifiedSync*(argsIn: seq[string]) =
  var args = argsIn
  if args.len > 0:
    case args[0]
    of "trust":
      handleSyncTrust(args[1 .. ^1])
      return
    of "untrust":
      handleSyncUntrust(args[1 .. ^1])
      return
    of "status":
      let cfg = appConfig().meshSync
      let lk = loadSyncLock()
      printMeshStatus(cfg, lk, resolveMeshScopes(@[], cfg))
      return
    else:
      if args[0] in RsyncSubcommands:
        rsyncCmd.handleRsync(args)
        return

  if popFlag(args, ["-h", "--help"]):
    showUnifiedSyncHelp()
    return

  let cliPeers = popValues(args, ["-p", "--peer"])
  let cliOnly = popValues(args, ["--only"])

  let pullOnly = popFlag(args, ["--pull"])
  let pushOnly = popFlag(args, ["--push"])
  let dryRun = popFlag(args, ["-n", "--dry-run"])
  let showStatus = popFlag(args, ["--status"])
  let stdioMode = popFlag(args, ["--stdio"])
  let pairMode = popFlag(args, ["--pair"])
  let relayMode = popFlag(args, ["--relay"])
  let gitMode = popFlag(args, ["--git"])
  let force = popFlag(args, ["--force"])
  let quiet = popFlag(args, ["-q", "--quiet"])
  rejectUnknownOptions(args)
  if args.len > 0:
    die("Unknown sync argument: " & args[0] &
        " (for SSH file copy use `desk rsync`)", 2)

  let cfg = appConfig().meshSync
  let scopes = resolveMeshScopes(cliOnly, cfg)
  let lk = loadSyncLock()

  if stdioMode:
    try:
      verifySshClientTrusted(cfg.trusted)
      if relayMode:
        lk.selfId.role = prRelay
      let node = DeskNodeStore(
        identity: lk.selfId.name,
        role: lk.selfId.role,
        dataDir: dataRoot(),
        vaultDir: vaultRoot(),
      )
      let ch = fdChannel(0.cint, 1.cint)
      runResponder(ch, node, lk, scopes, cfg.autoTrust, pairMode)
    except CatchableError as err:
      try:
        let ch = fdChannel(0.cint, 1.cint)
        writeFrame(ch, %*{"t": "error", "msg": err.msg})
      except CatchableError:
        discard
      die("desk sync --stdio: " & err.msg)
    return

  if showStatus:
    printMeshStatus(cfg, lk, scopes)
    return

  if gitMode:
    handleLegacySync(pullOnly, pushOnly, force, quiet)
    return

  let targets = resolveLockedPeers(cliPeers, lk)
  if targets.len == 0:
    if backendConfigured():
      handleLegacySync(pullOnly, pushOnly, force, quiet)
      return
    die("No trusted peers in sync.lock — run `desk sync trust <host>` first", 2)

  let direction =
    if pullOnly: sdPull
    elif pushOnly: sdPush
    else: sdBoth

  let node = DeskNodeStore(
    identity: lk.selfId.name,
    role: lk.selfId.role,
    dataDir: dataRoot(),
    vaultDir: vaultRoot(),
  )

  var succeeded = 0
  var failed = 0
  var totalPulled = 0

  for peer in targets:
    try:
      let outcome = syncWithPeerOverSsh(node, lk, peer, cfg, scopes, direction, dryRun)
      inc succeeded
      let pulled = outcome.pulledTotal()
      let pushed = outcome.pushedTotal()
      totalPulled += pulled
      let roleTag = if outcome.remoteRole == prRelay: " [relay]" else: ""
      let dryTag = if dryRun: " (dry-run)" else: ""
      if not quiet or pulled > 0 or pushed > 0:
        success("Synced " & accent(peer.name) & " (" & outcome.remotePeer &
            roleTag & "): pulled " & $pulled & ", pushed " & $pushed & dryTag)
        for sc in outcome.scopes:
          if sc.pulledTotal() > 0 or sc.pushedTotal() > 0:
            echo "  " & alignLeft(sc.scope, 10) & " +" & $sc.pulledAdded &
                " ~" & $sc.pulledUpdated & " -" & $sc.pulledDeleted &
                " pulled | +" & $sc.pushedAdded & " ~" & $sc.pushedUpdated &
                " -" & $sc.pushedDeleted & " pushed"
      runSyncHooks([
        ("peer", peer.name),
        ("host", peer.host),
        ("ok", "true"),
        ("dry_run", if dryRun: "true" else: "false"),
        ("pulled", $pulled),
        ("pushed", $pushed),
        ("error", ""),
      ])
    except CatchableError as err:
      inc failed
      stderr.writeLine("desk sync: " & peer.name & " (" & peer.host & "): " & err.msg)
      runSyncHooks([
        ("peer", peer.name),
        ("host", peer.host),
        ("ok", "false"),
        ("dry_run", if dryRun: "true" else: "false"),
        ("pulled", "0"),
        ("pushed", "0"),
        ("error", err.msg),
      ])

  if not dryRun and not pushOnly and totalPulled > 0 and lk.selfId.role != prRelay:
    discard mirrorLocalAssets(force, quiet)

  if succeeded == 0 and failed > 0:
    quit(1)
