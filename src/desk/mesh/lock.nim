## Machine-local `sync.lock` trust store and synced signed roster reconciliation for `desk`.

import std/[algorithm, json, os, posix, strutils, tables, times]

import ./roster
import ./types

const
  LockVersion* = 2

type
  SelfIdentity* = object
    nodeId*: string
    name*: string
    pubkey*: string
    role*: DeskPeerRole

  LockedPeer* = object
    nodeId*: string
    name*: string
    host*: string
    port*: int
    user*: string
    key*: string
    bin*: string
    pubkey*: string
    role*: DeskPeerRole
    state*: DeskPeerState
    trustedAt*: int64
    lastSync*: int64
    vouchedBy*: seq[string]
    revokedBy*: seq[string]

  SyncLock* = ref object
    selfId*: SelfIdentity
    peers*: Table[string, LockedPeer]
    roster*: seq[RosterEntry]
    stateDir*: string
    key*: NodeKey

proc toPeerSpec*(p: LockedPeer): DeskPeerSpec =
  DeskPeerSpec(
    nodeId: p.nodeId,
    name: p.name,
    host: p.host,
    user: p.user,
    port: p.port,
    key: p.key,
    role: p.role,
    bin: p.bin,
    pubkey: p.pubkey,
  )

proc defaultStateDir*(): string =
  let ov = getEnv("DESK_STATE_DIR").strip()
  if ov.len > 0:
    return ov
  let xdg = getEnv("XDG_STATE_HOME").strip()
  if xdg.len > 0:
    return xdg / "desk"
  getHomeDir() / ".local" / "state" / "desk"

proc localHostname*(): string =
  let ov = getEnv("DESK_NODE_NAME").strip()
  if ov.len > 0:
    return ov.toLowerAscii()
  var buf: array[256, char]
  if gethostname(cast[cstring](addr buf[0]), 255) == 0:
    let raw = ($cast[cstring](addr buf[0])).strip()
    if raw.len > 0:
      return raw.split('.')[0].toLowerAscii()
  let envHost = getEnv("HOSTNAME").strip()
  if envHost.len > 0:
    return envHost.split('.')[0].toLowerAscii()
  if fileExists("/etc/hostname"):
    let text = readFile("/etc/hostname").strip()
    if text.len > 0:
      return text.split('.')[0].toLowerAscii()
  "local"

proc lockPath*(l: SyncLock): string =
  l.stateDir / "sync.lock"

proc unixNow(): int64 =
  int64(getTime().toUnix())

proc peerToJson(p: LockedPeer): JsonNode =
  var vb = newJArray()
  for s in p.vouchedBy: vb.add(%s)
  var rb = newJArray()
  for s in p.revokedBy: rb.add(%s)
  %*{
    "node_id": p.nodeId,
    "name": p.name,
    "host": p.host,
    "port": p.port,
    "user": p.user,
    "key": p.key,
    "bin": p.bin,
    "pubkey": p.pubkey,
    "role": roleStr(p.role),
    "state": stateStr(p.state),
    "trusted_at": BiggestInt(p.trustedAt),
    "last_sync": BiggestInt(p.lastSync),
    "vouched_by": vb,
    "revoked_by": rb,
  }

proc peerFromJson(j: JsonNode): LockedPeer =
  result = LockedPeer(
    nodeId: j{"node_id"}.getStr(),
    name: j{"name"}.getStr(),
    host: j{"host"}.getStr(),
    port: j{"port"}.getInt(),
    user: j{"user"}.getStr(),
    key: j{"key"}.getStr(),
    bin: j{"bin"}.getStr(),
    pubkey: j{"pubkey"}.getStr(),
    role: parseRole(j{"role"}.getStr("peer")),
    state: parsePeerState(j{"state"}.getStr("revoked")),
    trustedAt: int64(j{"trusted_at"}.getBiggestInt()),
    lastSync: int64(j{"last_sync"}.getBiggestInt()),
  )
  if j{"vouched_by"}.kind == JArray:
    for item in j["vouched_by"]:
      result.vouchedBy.add(item.getStr())
  if j{"revoked_by"}.kind == JArray:
    for item in j["revoked_by"]:
      result.revokedBy.add(item.getStr())

proc loadSyncLock*(stateDirIn = ""): SyncLock =
  let dir = if stateDirIn.strip().len > 0: stateDirIn else: defaultStateDir()
  let key = loadOrCreateNodeKey(dir)
  let hostName = localHostname()
  result = SyncLock(
    selfId: SelfIdentity(nodeId: key.nodeId, name: hostName, pubkey: key.pubB64,
        role: prPeer),
    peers: initTable[string, LockedPeer](),
    stateDir: dir,
    key: key,
  )
  let path = result.lockPath()
  if fileExists(path):
    let doc = parseJson(readFile(path))
    if doc{"self"}.kind == JObject:
      result.selfId.role = parseRole(doc["self"]{"role"}.getStr("peer"))
    if doc{"peers"}.kind == JObject:
      for k, v in doc["peers"].pairs:
        let p = peerFromJson(v)
        if p.nodeId.len > 0:
          result.peers[k] = p
    result.roster = decodeRosterList(doc{"roster"})

proc save*(l: SyncLock) =
  createDir(l.stateDir)
  var peersObj = newJObject()
  for k, p in l.peers.pairs:
    peersObj[k] = peerToJson(p)
  let doc = %*{
    "version": LockVersion,
    "self": {
      "node_id": l.selfId.nodeId,
      "name": l.selfId.name,
      "pubkey": l.selfId.pubkey,
      "role": roleStr(l.selfId.role),
    },
    "peers": peersObj,
    "roster": encodeRosterList(l.roster),
  }
  let path = l.lockPath()
  let tmp = path & ".tmp." & $getCurrentProcessId()
  writeFile(tmp, pretty(doc) & "\n")
  discard chmod(tmp.cstring, 0o600.Mode)
  moveFile(tmp, path)

proc nextSeq(l: SyncLock; issuerId, subjectId: string): int64 =
  let now = unixNow()
  var maxSeq = 0'i64
  for e in l.roster:
    if e.issuerId == issuerId and e.subjectId == subjectId and e.seq > maxSeq:
      maxSeq = e.seq
  if now <= maxSeq: maxSeq + 1 else: now

proc upsertRoster(l: SyncLock; entry: RosterEntry): bool =
  for i in 0 ..< l.roster.len:
    if l.roster[i].issuerId == entry.issuerId and l.roster[i].subjectId ==
        entry.subjectId:
      if entry.seq > l.roster[i].seq:
        l.roster[i] = entry
        return true
      return false
  l.roster.add(entry)
  true

proc ensureSelfAttestation*(l: SyncLock) =
  for e in l.roster:
    let same =
      e.issuerId == l.selfId.nodeId and
      e.subjectId == l.selfId.nodeId and
      e.subjectName == l.selfId.name and
      e.subjectRole == l.selfId.role and
      e.action == "trust"
    if same:
      return
  let sq = l.nextSeq(l.selfId.nodeId, l.selfId.nodeId)
  let att = signRosterEntry(
    l.key, l.selfId.nodeId, l.selfId.name, "", 0, "", l.selfId.pubkey,
    l.selfId.role, "trust", sq,
  )
  discard l.upsertRoster(att)

proc findPeerId*(l: SyncLock; query: string): string =
  let q = query.strip()
  if q.len == 0:
    return ""
  if q in l.peers:
    return q
  let low = q.toLowerAscii()
  for id, p in l.peers.pairs:
    if p.name.toLowerAscii() == low:
      return id
  for id, p in l.peers.pairs:
    if p.host.len > 0 and p.host.toLowerAscii() == low:
      return id
  ""

proc sortedPeers*(l: SyncLock): seq[LockedPeer] =
  for p in l.peers.values:
    result.add(p)
  result.sort(proc(a, b: LockedPeer): int =
    let ra = stateRank(a.state)
    let rb = stateRank(b.state)
    if ra != rb:
      return cmp(ra, rb)
    if a.name != b.name:
      return cmp(a.name, b.name)
    cmp(a.nodeId, b.nodeId)
  )

proc trustedPeers*(l: SyncLock): seq[LockedPeer] =
  for p in l.sortedPeers():
    if p.state == psTrusted:
      result.add(p)

proc reconcileFromRoster*(l: SyncLock; autoTrust: bool) =
  var directTrusted = initTable[string, bool]()
  directTrusted[l.selfId.nodeId] = true
  for id, p in l.peers.pairs:
    if p.state == psTrusted:
      directTrusted[id] = true

  type SubAgg = object
    hasLatest: bool
    latest: RosterEntry
    vouchers: Table[string, bool]
    revokers: Table[string, bool]

  var bySub = initTable[string, SubAgg]()
  for e in l.roster:
    if e.subjectId == l.selfId.nodeId:
      continue
    if e.subjectId notin bySub:
      bySub[e.subjectId] = SubAgg(
        vouchers: initTable[string, bool](),
        revokers: initTable[string, bool](),
      )
    var agg = bySub[e.subjectId]
    if e.issuerId in directTrusted:
      if e.action == "trust":
        agg.vouchers[e.issuerId] = true
      elif e.action == "revoke":
        agg.revokers[e.issuerId] = true
      if not agg.hasLatest or e.seq >= agg.latest.seq:
        agg.latest = e
        agg.hasLatest = true
    elif e.issuerId == e.subjectId and (not agg.hasLatest or (
        agg.latest.subjectHost.len == 0 and e.subjectHost.len > 0)):
      agg.latest = e
      agg.hasLatest = true
    bySub[e.subjectId] = agg

  proc sortedKeys(t: Table[string, bool]): seq[string] =
    for k in t.keys: result.add(k)
    result.sort()

  var toRemove: seq[string]
  var toAttest: seq[LockedPeer]
  let now = unixNow()
  var existingIds: seq[string]
  for id in l.peers.keys:
    existingIds.add(id)

  for id in existingIds:
    var p = l.peers[id]
    if id in bySub:
      p.vouchedBy = sortedKeys(bySub[id].vouchers)
      p.revokedBy = sortedKeys(bySub[id].revokers)
    else:
      p.vouchedBy = @[]
      p.revokedBy = @[]
    if p.state == psPending:
      if p.vouchedBy.len == 0:
        toRemove.add(id)
        continue
      if id in bySub and bySub[id].hasLatest and
          bySub[id].latest.subjectPub == p.pubkey:
        let lat = bySub[id].latest
        if p.host.len == 0 and lat.subjectHost.len > 0:
          p.host = lat.subjectHost
        if p.port == 0 and lat.subjectPort > 0:
          p.port = lat.subjectPort
        if p.user.len == 0 and lat.subjectUser.len > 0:
          p.user = lat.subjectUser
      if autoTrust and p.revokedBy.len == 0:
        p.state = psTrusted
        p.trustedAt = now
        toAttest.add(p)
    l.peers[id] = p

  for id in toRemove:
    l.peers.del(id)

  for subId, agg in bySub.pairs:
    if subId in l.peers or agg.vouchers.len == 0 or agg.revokers.len > 0 or
        not agg.hasLatest:
      continue
    let lat = agg.latest
    let st = if autoTrust: psTrusted else: psPending
    let np = LockedPeer(
      nodeId: subId,
      name: lat.subjectName,
      host: lat.subjectHost,
      port: lat.subjectPort,
      user: lat.subjectUser,
      pubkey: lat.subjectPub,
      role: lat.subjectRole,
      state: st,
      trustedAt: if autoTrust: now else: 0'i64,
      vouchedBy: sortedKeys(agg.vouchers),
    )
    l.peers[subId] = np
    if autoTrust:
      toAttest.add(np)

  for p in toAttest:
    let sq = l.nextSeq(l.selfId.nodeId, p.nodeId)
    let att = signRosterEntry(
      l.key, p.nodeId, p.name, p.host, p.port, p.user, p.pubkey, p.role,
      "trust", sq,
    )
    discard l.upsertRoster(att)

proc pinTrustedPeer*(l: SyncLock; nodeId, name, host: string; port: int;
    user, keyPath, bin, pubkey: string; role: DeskPeerRole): LockedPeer =
  if nodeId == l.selfId.nodeId:
    raise newException(ValueError, "cannot trust self")
  var pub: array[32, byte]
  if not decodePubKey(pubkey, pub) or nodeIdFromPub(pub) != nodeId:
    raise newException(ValueError, "peer node_id does not match pubkey")
  let displayName = if name.len > 0: name else: host
  for other in l.peers.values:
    let nameMatch = displayName.len > 0 and
        other.name.toLowerAscii() == displayName.toLowerAscii()
    if other.nodeId != nodeId and other.state == psTrusted and nameMatch:
      let msg = "peer '" & displayName & "' is already pinned to " &
          other.nodeId & "; run `desk sync untrust " & displayName & "` first"
      raise newException(ValueError, msg)

  let now = unixNow()
  var p =
    if nodeId in l.peers: l.peers[nodeId]
    else: LockedPeer(nodeId: nodeId)
  p.name = displayName
  if host.len > 0:
    p.host = host
  if port > 0:
    p.port = port
  if user.len > 0:
    p.user = user
  if keyPath.len > 0:
    p.key = keyPath
  if bin.len > 0:
    p.bin = bin
  p.pubkey = pubkey
  p.role = role
  p.state = psTrusted
  p.trustedAt = now
  l.peers[nodeId] = p

  let sq = l.nextSeq(l.selfId.nodeId, nodeId)
  let att = signRosterEntry(
    l.key, nodeId, p.name, p.host, p.port, p.user, p.pubkey, p.role, "trust", sq,
  )
  discard l.upsertRoster(att)
  l.reconcileFromRoster(false)
  l.peers[nodeId]

proc promotePending*(l: SyncLock; query: string): LockedPeer =
  let id = l.findPeerId(query)
  if id.len == 0:
    raise newException(ValueError, "no pending peer matching '" & query & "'")
  let p = l.peers[id]
  if p.state == psTrusted:
    return p
  if p.state != psPending:
    raise newException(ValueError, "peer '" & p.name & "' is " & stateStr(
        p.state) & ", not pending")
  l.pinTrustedPeer(p.nodeId, p.name, p.host, p.port, p.user, p.key, p.bin,
      p.pubkey, p.role)

proc promoteAllPending*(l: SyncLock): seq[LockedPeer] =
  var ids: seq[string]
  for p in l.sortedPeers():
    if p.state == psPending:
      ids.add(p.nodeId)
  for id in ids:
    result.add(l.promotePending(id))

proc untrustPeer*(l: SyncLock; query: string): LockedPeer =
  let id = l.findPeerId(query)
  if id.len == 0:
    raise newException(ValueError, "unknown peer '" & query & "'")
  var p = l.peers[id]
  p.state = psRevoked
  l.peers[id] = p
  let sq = l.nextSeq(l.selfId.nodeId, id)
  let att = signRosterEntry(
    l.key, id, p.name, p.host, p.port, p.user, p.pubkey, p.role, "revoke", sq,
  )
  discard l.upsertRoster(att)
  l.reconcileFromRoster(false)
  l.peers[id]

proc mergeRoster*(l: SyncLock; incoming: seq[RosterEntry];
    autoTrust: bool): tuple[accepted, rejected: int] =
  for e in incoming:
    if not verifyRosterEntry(e):
      inc result.rejected
      continue
    if l.upsertRoster(e):
      inc result.accepted
  l.reconcileFromRoster(autoTrust)
