## `tw-sync/2` full-mesh RBSR initiator, responder, mutual Ed25519 auth, and pairing for `desk`.

import std/[algorithm, base64, json, os, osproc, posix, strutils, tables, times]

import ./cidr
import ./lock
import ./rbsr
import ./roster
import ./store
import ./types
import ./wire

const
  SchemaVersion* = 2

type
  SyncDirection* = enum
    sdBoth
    sdPull
    sdPush

  ScopeOutcome* = object
    scope*: string
    pulledAdded*: int
    pulledUpdated*: int
    pulledDeleted*: int
    pushedAdded*: int
    pushedUpdated*: int
    pushedDeleted*: int

  SessionOutcome* = object
    remoteId*: string
    remotePeer*: string
    remoteRole*: DeskPeerRole
    scopes*: seq[ScopeOutcome]

proc pulledTotal*(s: ScopeOutcome): int =
  s.pulledAdded + s.pulledUpdated + s.pulledDeleted

proc pushedTotal*(s: ScopeOutcome): int =
  s.pushedAdded + s.pushedUpdated + s.pushedDeleted

proc pulledTotal*(s: SessionOutcome): int =
  for sc in s.scopes:
    result += sc.pulledTotal()

proc pushedTotal*(s: SessionOutcome): int =
  for sc in s.scopes:
    result += sc.pushedTotal()

proc sortedStampItems(m: RecordMap): seq[StampItem] =
  for id, pair in m.pairs:
    result.add(StampItem(id: id, stamp: pair.stamp))
  result.sort(proc(a, b: StampItem): int = cmp(a.id, b.id))

proc encodeRange(r: RangeFp): JsonNode =
  %*{"lo": r.lo, "hi": r.hi, "count": BiggestInt(r.count), "fp": hex16(r.fp)}

proc decodeRange(j: JsonNode): RangeFp =
  result.lo = j{"lo"}.getStr()
  result.hi = j{"hi"}.getStr()
  result.count = uint64(j{"count"}.getBiggestInt())
  if not unhex16(j{"fp"}.getStr(), result.fp):
    raise newException(WireError, "invalid range fingerprint hex")

proc encodeStampItem(it: StampItem): JsonNode =
  %*{
    "id": it.id,
    "rev": BiggestInt(it.stamp.rev),
    "del": it.stamp.del,
    "tie": hex16(it.stamp.tie),
  }

proc decodeStampItem(j: JsonNode): StampItem =
  result.id = j{"id"}.getStr()
  result.stamp.rev = uint64(j{"rev"}.getBiggestInt())
  result.stamp.del = j{"del"}.getBool()
  if not unhex16(j{"tie"}.getStr(), result.stamp.tie):
    raise newException(WireError, "invalid stamp tie hex")

proc encodeRecord(id: string; st: Stamp; payload: string): JsonNode =
  %*{
    "id": id,
    "rev": BiggestInt(st.rev),
    "del": st.del,
    "tie": hex16(st.tie),
    "data": encode(payload),
  }

proc decodeRecord(j: JsonNode): tuple[id: string; stamp: Stamp;
    payload: string] =
  let it = decodeStampItem(j)
  (it.id, it.stamp, decode(j{"data"}.getStr()))

proc runPairInitiator*(ch: WireChannel; lk: SyncLock; target: DeskPeerSpec;
    autoTrust: bool): LockedPeer =
  lk.ensureSelfAttestation()
  let nonceA = randomNonce()
  writeFrame(ch, %*{
    "t": "hello",
    "proto": ProtoVersion,
    "tool": "desk",
    "schema": SchemaVersion,
    "mode": "pair",
    "node_id": lk.selfId.nodeId,
    "name": lk.selfId.name,
    "pubkey": lk.selfId.pubkey,
    "role": roleStr(lk.selfId.role),
    "want_remote_role": roleStr(target.role),
    "nonce": nonceA,
  })

  let ack = readFrame(ch)
  if ack{"t"}.getStr() == "error":
    raise newException(WireError, ack{"msg"}.getStr("remote error"))
  let okAck =
    ack{"t"}.getStr() == "hello_ack" and
    ack{"proto"}.getStr() == ProtoVersion and
    ack{"tool"}.getStr() == "desk"
  if not okAck:
    raise newException(WireError, "remote peer does not speak tw-sync/2 for desk")

  let remoteId = ack{"node_id"}.getStr()
  let remoteName = ack{"name"}.getStr()
  let remotePub = ack{"pubkey"}.getStr()
  let remoteNonce = ack{"nonce"}.getStr()
  let remoteSig = ack{"sig"}.getStr()
  let remoteRole =
    if target.role == prRelay or ack{"role"}.getStr() == "relay": prRelay
    else: prPeer

  let authErr = verifyAuthChallenge(remotePub, nonceA, remoteNonce,
      lk.selfId.nodeId, remoteId, remoteSig)
  if authErr.len > 0:
    raise newException(WireError, "verifying remote peer identity: " & authErr)

  let peerName =
    if target.name.len > 0 and target.name != target.host: target.name
    elif remoteName.len > 0: remoteName
    else: target.host

  result = lk.pinTrustedPeer(
    remoteId, peerName, target.host, target.port, target.user, target.key,
    target.bin, remotePub, remoteRole,
  )

  let sigA = signAuthChallenge(lk.key, remoteNonce, nonceA, remoteId)
  writeFrame(ch, %*{
    "t": "auth_finish",
    "sig": sigA,
    "roster": encodeRosterList(lk.roster),
  })

  let done = readFrame(ch)
  if done{"t"}.getStr() == "error":
    raise newException(WireError, done{"msg"}.getStr("pair error"))
  discard lk.mergeRoster(decodeRosterList(done{"roster"}), autoTrust)
  lk.save()

proc runInitiator*(ch: WireChannel; node: DeskNodeStore; lk: SyncLock;
    expected: DeskPeerSpec; hasExpected: bool; wantedScopes: seq[string];
    direction: SyncDirection; dryRun, autoTrust: bool): SessionOutcome =
  lk.ensureSelfAttestation()
  let nonceA = randomNonce()
  var scopeArr = newJArray()
  for s in wantedScopes:
    scopeArr.add(%s)
  writeFrame(ch, %*{
    "t": "hello",
    "proto": ProtoVersion,
    "tool": "desk",
    "schema": SchemaVersion,
    "mode": "sync",
    "node_id": lk.selfId.nodeId,
    "name": lk.selfId.name,
    "pubkey": lk.selfId.pubkey,
    "role": roleStr(lk.selfId.role),
    "nonce": nonceA,
    "scopes": scopeArr,
  })

  let ack = readFrame(ch)
  if ack{"t"}.getStr() == "error":
    raise newException(WireError, ack{"msg"}.getStr("remote error"))
  let okAck =
    ack{"t"}.getStr() == "hello_ack" and
    ack{"proto"}.getStr() == ProtoVersion and
    ack{"tool"}.getStr() == "desk"
  if not okAck:
    raise newException(WireError, "remote peer does not speak tw-sync/2 for desk")

  let remoteId = ack{"node_id"}.getStr()
  let remoteName = ack{"name"}.getStr("remote")
  let remotePub = ack{"pubkey"}.getStr()
  let remoteNonce = ack{"nonce"}.getStr()
  let remoteSig = ack{"sig"}.getStr()

  let authErr = verifyAuthChallenge(remotePub, nonceA, remoteNonce,
      lk.selfId.nodeId, remoteId, remoteSig)
  if authErr.len > 0:
    raise newException(WireError, "remote peer authentication failed: " & authErr)

  if hasExpected and expected.nodeId.len > 0 and expected.nodeId != remoteId:
    raise newException(WireError, "pubkey mismatch for " & expected.name &
        " (expected node " & expected.nodeId & ", got " & remoteId &
        ") — run `desk sync untrust " & expected.name &
        " && desk sync trust " &
        expected.host & "` to re-pin")
  if hasExpected and expected.pubkey.len > 0 and expected.pubkey != remotePub:
    raise newException(WireError, "pubkey mismatch for " & expected.name &
        " — run `desk sync untrust " & expected.name &
        " && desk sync trust " &
        expected.host & "` to re-pin")
  if remoteId notin lk.peers or lk.peers[remoteId].state != psTrusted:
    raise newException(WireError, "remote peer " & remoteName & " (" &
        remoteId &
        ") is not trusted — run `desk sync trust` first")
  if lk.peers[remoteId].pubkey != remotePub:
    let pn = lk.peers[remoteId].name
    raise newException(WireError, "pubkey mismatch for " & pn)

  let sigA = signAuthChallenge(lk.key, remoteNonce, nonceA, remoteId)
  writeFrame(ch, %*{"t": "auth_finish", "sig": sigA})

  writeFrame(ch, %*{
    "t": "roster_sync",
    "dry_run": dryRun,
    "entries": encodeRosterList(lk.roster),
  })
  let rosterAck = readFrame(ch)
  if rosterAck{"t"}.getStr() == "error":
    raise newException(WireError, rosterAck{"msg"}.getStr("roster_sync error"))
  if not dryRun:
    discard lk.mergeRoster(decodeRosterList(rosterAck{"entries"}), autoTrust)
    if remoteId in lk.peers:
      var lp = lk.peers[remoteId]
      lp.lastSync = int64(getTime().toUnix())
      lk.peers[remoteId] = lp
    lk.save()

  result.remoteId = remoteId
  result.remotePeer = remoteName
  result.remoteRole = parseRole(ack{"role"}.getStr("peer"))

  var remoteScopes = initTable[string, bool]()
  if ack{"scopes"}.kind == JArray:
    for s in ack["scopes"]:
      remoteScopes[s.getStr()] = true

  for scope in wantedScopes:
    if scope notin remoteScopes:
      continue
    let localMap = loadScope(node, scope)
    let localItems = sortedStampItems(localMap)
    var pending = @[rangeFp(localItems, "", "")]
    var pushIds: seq[string]
    var wantIds: seq[string]

    while pending.len > 0:
      var rangesJson = newJArray()
      for r in pending:
        rangesJson.add(encodeRange(r))
      writeFrame(ch, %*{"t": "rbsr", "scope": scope, "ranges": rangesJson})
      let resp = readFrame(ch)
      if resp{"t"}.getStr() == "error":
        raise newException(WireError, resp{"msg"}.getStr("rbsr error"))
      var next: seq[RangeFp]
      if resp{"replies"}.kind == JArray:
        for rep in resp["replies"]:
          case rep{"kind"}.getStr()
          of "match": discard
          of "split":
            if rep{"ranges"}.kind == JArray:
              for sub in rep["ranges"]:
                let rf = decodeRange(sub)
                next.add(rangeFp(localItems, rf.lo, rf.hi))
          of "items":
            let lo = rep{"lo"}.getStr()
            let hi = rep{"hi"}.getStr()
            var remoteItems: seq[StampItem]
            if rep{"items"}.kind == JArray:
              for rawIt in rep["items"]:
                remoteItems.add(decodeStampItem(rawIt))
            let (p, w) = settleLeaf(localItems, lo, hi, remoteItems)
            pushIds.add(p)
            wantIds.add(w)
          else:
            raise newException(WireError, "unexpected rbsr reply kind")
      pending = next

    pushIds.sort()
    wantIds.sort()
    if direction == sdPull: pushIds = @[]
    if direction == sdPush: wantIds = @[]

    var scOut = ScopeOutcome(scope: scope)
    if dryRun:
      scOut.pushedUpdated = pushIds.len
      scOut.pulledUpdated = wantIds.len
      result.scopes.add(scOut)
      continue
    if pushIds.len == 0 and wantIds.len == 0:
      result.scopes.add(scOut)
      continue

    var pushArr = newJArray()
    for id in pushIds:
      if id in localMap:
        let pair = localMap[id]
        pushArr.add(encodeRecord(id, pair.stamp, pair.payload))
    var wantArr = newJArray()
    for id in wantIds:
      wantArr.add(%id)

    writeFrame(ch, %*{
      "t": "sync_req",
      "scope": scope,
      "dry_run": false,
      "want": wantArr,
      "push": pushArr,
    })

    let res = readFrame(ch)
    if res{"t"}.getStr() == "error":
      raise newException(WireError, res{"msg"}.getStr("sync_req error"))
    scOut.pushedAdded = res{"applied"}{"added"}.getInt()
    scOut.pushedUpdated = res{"applied"}{"updated"}.getInt()
    scOut.pushedDeleted = res{"applied"}{"deleted"}.getInt()

    var incoming: seq[tuple[id: string; stamp: Stamp; payload: string]]
    if res{"records"}.kind == JArray:
      for rec in res["records"]:
        incoming.add(decodeRecord(rec))
    let applied = applyScope(node, scope, incoming, false)
    scOut.pulledAdded = applied.added
    scOut.pulledUpdated = applied.updated
    scOut.pulledDeleted = applied.deleted
    result.scopes.add(scOut)

  writeFrame(ch, %*{"t": "done"})
  try:
    discard readFrame(ch)
  except WireError:
    discard

proc runResponder*(ch: WireChannel; node: DeskNodeStore; lk: SyncLock;
    allowedScopes: seq[string]; autoTrust, allowPair: bool) =
  lk.ensureSelfAttestation()
  let hello = readFrame(ch)
  let okHello =
    hello{"t"}.getStr() == "hello" and
    hello{"proto"}.getStr() == ProtoVersion and
    hello{"tool"}.getStr() == "desk"
  if not okHello:
    writeFrame(ch, %*{"t": "error", "msg": "expected tw-sync/2 hello for desk"})
    raise newException(WireError, "invalid hello")

  let mode = hello{"mode"}.getStr("sync")
  let callerId = hello{"node_id"}.getStr()
  let callerName = hello{"name"}.getStr("remote")
  let callerPub = hello{"pubkey"}.getStr()
  let callerNonce = hello{"nonce"}.getStr()
  let callerRole = parseRole(hello{"role"}.getStr("peer"))

  var pubBytes: array[32, byte]
  if not decodePubKey(callerPub, pubBytes) or nodeIdFromPub(pubBytes) != callerId:
    writeFrame(ch, %*{"t": "error", "msg": "invalid caller node_id or pubkey"})
    raise newException(WireError, "invalid caller identity")

  if mode == "pair":
    if not allowPair:
      writeFrame(ch, %*{"t": "error", "msg": "pairing not enabled on responder"})
      raise newException(WireError, "pairing not enabled")
    if hello{"want_remote_role"}.getStr() == "relay":
      lk.selfId.role = prRelay
      lk.ensureSelfAttestation()
    let nonceB = randomNonce()
    let sigB = signAuthChallenge(lk.key, callerNonce, nonceB, callerId)
    writeFrame(ch, %*{
      "t": "hello_ack",
      "proto": ProtoVersion,
      "tool": "desk",
      "schema": SchemaVersion,
      "node_id": lk.selfId.nodeId,
      "name": lk.selfId.name,
      "pubkey": lk.selfId.pubkey,
      "role": roleStr(lk.selfId.role),
      "nonce": nonceB,
      "sig": sigB,
    })
    let fin = readFrame(ch)
    if fin{"t"}.getStr() != "auth_finish":
      writeFrame(ch, %*{"t": "error", "msg": "expected auth_finish"})
      raise newException(WireError, "expected auth_finish")
    let authErr = verifyAuthChallenge(callerPub, nonceB, callerNonce,
        lk.selfId.nodeId, callerId, fin{"sig"}.getStr())
    if authErr.len > 0:
      writeFrame(ch, %*{"t": "error", "msg": authErr})
      raise newException(WireError, authErr)
    discard lk.pinTrustedPeer(callerId, callerName, "", 0, "", "", "",
        callerPub, callerRole)
    discard lk.mergeRoster(decodeRosterList(fin{"roster"}), autoTrust)
    lk.save()
    writeFrame(ch, %*{"t": "pair_done", "roster": encodeRosterList(lk.roster)})
    return

  if callerId notin lk.peers:
    let msg = "peer " & callerName & " (" & callerId &
        ") is not trusted — run `desk sync trust` first"
    writeFrame(ch, %*{"t": "error", "msg": msg})
    raise newException(WireError, msg)
  let pinned = lk.peers[callerId]
  if pinned.state == psRevoked:
    let msg = "peer " & pinned.name & " (" & callerId & ") is revoked"
    writeFrame(ch, %*{"t": "error", "msg": msg})
    raise newException(WireError, msg)
  if pinned.state != psTrusted:
    let msg = "peer " & pinned.name & " (" & callerId & ") is " &
        stateStr(pinned.state) & " — approve with `desk sync trust " &
            pinned.name & "`"
    writeFrame(ch, %*{"t": "error", "msg": msg})
    raise newException(WireError, msg)
  if pinned.pubkey != callerPub:
    let msg = "pubkey mismatch for peer " & pinned.name & " (" & callerId & ")"
    writeFrame(ch, %*{"t": "error", "msg": msg})
    raise newException(WireError, msg)

  var allowedSet = initTable[string, bool]()
  var scopesArr = newJArray()
  for s in allowedScopes:
    allowedSet[s] = true
    scopesArr.add(%s)

  let nonceB = randomNonce()
  let sigB = signAuthChallenge(lk.key, callerNonce, nonceB, callerId)
  writeFrame(ch, %*{
    "t": "hello_ack",
    "proto": ProtoVersion,
    "tool": "desk",
    "schema": SchemaVersion,
    "node_id": lk.selfId.nodeId,
    "name": lk.selfId.name,
    "pubkey": lk.selfId.pubkey,
    "role": roleStr(lk.selfId.role),
    "nonce": nonceB,
    "sig": sigB,
    "scopes": scopesArr,
  })

  let fin = readFrame(ch)
  if fin{"t"}.getStr() != "auth_finish":
    writeFrame(ch, %*{"t": "error", "msg": "expected auth_finish"})
    raise newException(WireError, "expected auth_finish")
  let authErr = verifyAuthChallenge(callerPub, nonceB, callerNonce,
      lk.selfId.nodeId, callerId, fin{"sig"}.getStr())
  if authErr.len > 0:
    writeFrame(ch, %*{"t": "error", "msg": authErr})
    raise newException(WireError, authErr)

  var cachedScope = ""
  var cachedMap: RecordMap
  var cachedItems: seq[StampItem]

  while true:
    let msg = readFrame(ch)
    case msg{"t"}.getStr()
    of "done":
      writeFrame(ch, %*{"t": "done"})
      return
    of "roster_sync":
      let dryRun = msg{"dry_run"}.getBool()
      if not dryRun:
        discard lk.mergeRoster(decodeRosterList(msg{"entries"}), autoTrust)
        if callerId in lk.peers:
          var lp = lk.peers[callerId]
          lp.lastSync = int64(getTime().toUnix())
          lk.peers[callerId] = lp
        lk.save()
      writeFrame(ch, %*{"t": "roster_sync", "entries": encodeRosterList(lk.roster)})
    of "rbsr":
      let scope = msg{"scope"}.getStr()
      if scope notin allowedSet:
        writeFrame(ch, %*{"t": "error", "msg": "scope not allowed: " & scope})
        raise newException(WireError, "scope not allowed: " & scope)
      if cachedScope != scope:
        cachedMap = loadScope(node, scope)
        cachedItems = sortedStampItems(cachedMap)
        cachedScope = scope
      var replies = newJArray()
      if msg{"ranges"}.kind == JArray:
        for r in msg["ranges"]:
          let rf = decodeRange(r)
          let ans = answerRange(cachedItems, rf)
          case ans.kind
          of rrMatch:
            replies.add(%*{"kind": "match"})
          of rrSplit:
            var subs = newJArray()
            for s in ans.ranges:
              subs.add(encodeRange(s))
            replies.add(%*{"kind": "split", "ranges": subs})
          of rrItems:
            var itemsArr = newJArray()
            for it in ans.items:
              itemsArr.add(encodeStampItem(it))
            replies.add(%*{
              "kind": "items",
              "lo": ans.lo,
              "hi": ans.hi,
              "items": itemsArr,
            })
      writeFrame(ch, %*{"t": "rbsr", "scope": scope, "replies": replies})
    of "sync_req":
      let scope = msg{"scope"}.getStr()
      let dryRun = msg{"dry_run"}.getBool()
      var incoming: seq[tuple[id: string; stamp: Stamp; payload: string]]
      if msg{"push"}.kind == JArray:
        for rec in msg["push"]:
          incoming.add(decodeRecord(rec))
      let applied = applyScope(node, scope, incoming, dryRun)
      if cachedScope != scope:
        cachedMap = loadScope(node, scope)
      var records = newJArray()
      if msg{"want"}.kind == JArray:
        for w in msg["want"]:
          let id = w.getStr()
          if id in cachedMap:
            let pair = cachedMap[id]
            records.add(encodeRecord(id, pair.stamp, pair.payload))
      cachedScope = ""
      writeFrame(ch, %*{
        "t": "sync_res",
        "scope": scope,
        "applied": {
          "added": applied.added,
          "updated": applied.updated,
          "deleted": applied.deleted,
        },
        "records": records,
      })
    else:
      writeFrame(ch, %*{"t": "error", "msg": "unexpected message"})
      raise newException(WireError, "unexpected message: " & msg{"t"}.getStr())

proc buildSshArgs(peer: DeskPeerSpec; cfg: DeskMeshConfig;
    remoteArgs: seq[string]): tuple[bin: string; args: seq[string]] =
  let customSsh = getEnv("DESK_SSH").strip()
  let sshBin =
    if customSsh.len > 0: customSsh.splitWhitespace()[0]
    else: "ssh"
  var args: seq[string]
  if customSsh.len > 0:
    let parts = customSsh.splitWhitespace()
    if parts.len > 1:
      args.add(parts[1 .. ^1])
  else:
    let secs = max(1, (cfg.timeoutMs() + 999) div 1000)
    args.add(@["-o", "BatchMode=yes", "-o", "ConnectTimeout=" & $secs])
    if peer.port > 0:
      args.add(@["-p", $peer.port])
    if peer.key.len > 0:
      args.add(@["-i", expandTilde(peer.key)])

  let remoteBin =
    if peer.bin.len > 0: peer.bin
    elif getEnv("DESK_SSH_REMOTE_BIN").len > 0: getEnv("DESK_SSH_REMOTE_BIN")
    else: "desk"
  args.add(sshDestination(peer))
  args.add(remoteBin)
  args.add(remoteArgs)
  (sshBin, args)

proc pairWithPeerOverSsh*(lk: SyncLock; peer: DeskPeerSpec;
    cfg: DeskMeshConfig): LockedPeer =
  verifyHostTrusted(peer.host, cfg.trusted)
  var remoteArgs = @["sync", "--stdio", "--pair"]
  if peer.role == prRelay:
    remoteArgs.add("--relay")
  let (sshBin, args) = buildSshArgs(peer, cfg, remoteArgs)
  let procHandle = startProcess(sshBin, args = args,
      options = {poUsePath, poParentStreams} - {poParentStreams})
  defer:
    procHandle.close()
  let ch = fdChannel(cint(procHandle.outputHandle()),
      cint(procHandle.inputHandle()))
  try:
    result = runPairInitiator(ch, lk, peer, cfg.autoTrust)
  finally:
    discard posix.close(cint(procHandle.inputHandle()))
  let code = procHandle.waitForExit()
  if code != 0:
    raise newException(WireError, "remote `desk sync --stdio --pair` exited " & $code)

proc syncWithPeerOverSsh*(node: DeskNodeStore; lk: SyncLock; peer: DeskPeerSpec;
    cfg: DeskMeshConfig; scopes: seq[string]; direction: SyncDirection;
    dryRun: bool): SessionOutcome =
  verifyHostTrusted(peer.host, cfg.trusted)
  var remoteArgs = @["sync", "--stdio"]
  if peer.role == prRelay:
    remoteArgs.add("--relay")
  for s in scopes:
    remoteArgs.add("--only")
    remoteArgs.add(s)
  let (sshBin, args) = buildSshArgs(peer, cfg, remoteArgs)
  let procHandle = startProcess(sshBin, args = args,
      options = {poUsePath, poParentStreams} - {poParentStreams})
  defer:
    procHandle.close()
  let ch = fdChannel(cint(procHandle.outputHandle()),
      cint(procHandle.inputHandle()))
  try:
    result = runInitiator(ch, node, lk, peer, true, scopes, direction, dryRun,
        cfg.autoTrust)
  finally:
    discard posix.close(cint(procHandle.inputHandle()))
  let code = procHandle.waitForExit()
  if code != 0:
    raise newException(WireError, "remote `desk sync --stdio` exited " & $code)
