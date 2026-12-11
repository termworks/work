## Desk node storage adapters and stamp ledger for full-mesh sync.

import std/[algorithm, base64, json, os, strutils, tables]

import ../cmd/tunnel
import ../storage
import ../store/machines
import ../store/projects
import ../store/syncs
import ../types
import ./rbsr
import ./sha256
import ./types
export types

const
  DefaultDeskScopes* = @[
    "projects", "tasks", "plans", "docs", "rules",
    "agents", "skills", "templates", "machines", "syncs", "tunnels"
  ]

  BundleScopes* = ["docs", "rules", "agents", "skills", "templates"]

type
  DeskNodeStore* = object
    identity*: string
    role*: DeskPeerRole
    dataDir*: string
    vaultDir*: string

  LedgerEntry = object
    stamp: Stamp
    contentHash: string

  RecordMap* = Table[string, tuple[stamp: Stamp, payload: string]]

proc validDeskScope*(s: string): bool =
  s in DefaultDeskScopes

proc ledgerPath(node: DeskNodeStore): string =
  node.dataDir / "mesh" / "ledger.json"

proc loadLedger(node: DeskNodeStore): Table[string, LedgerEntry] =
  result = initTable[string, LedgerEntry]()
  let path = ledgerPath(node)
  if not fileExists(path):
    return
  try:
    let doc = parseFile(path)
    if doc.kind != JObject:
      return
    for key, val in doc.pairs:
      var tie: array[16, byte]
      if not unhex16(val{"tie"}.getStr(), tie):
        continue
      result[key] = LedgerEntry(
        stamp: Stamp(
          rev: uint64(val{"rev"}.getBiggestInt()),
          del: val{"del"}.getBool(),
          tie: tie,
        ),
        contentHash: val{"hash"}.getStr(),
      )
  except CatchableError:
    discard

proc saveLedger(node: DeskNodeStore; ledger: Table[string, LedgerEntry]) =
  var doc = newJObject()
  var keys: seq[string]
  for k in ledger.keys:
    keys.add(k)
  keys.sort()
  for k in keys:
    let e = ledger[k]
    doc[k] = %*{
      "rev": BiggestInt(e.stamp.rev),
      "del": e.stamp.del,
      "tie": hex16(e.stamp.tie),
      "hash": e.contentHash,
    }
  let path = ledgerPath(node)
  createDir(parentDir(path))
  atomicWriteFile(path, $doc & "\n")

proc ledgerKey(scope, id: string): string =
  scope & "\0" & id

proc canonicalPayload(node: JsonNode): string =
  $node

proc machineToJson(m: Machine): JsonNode =
  var hosts = newJArray()
  for h in m.hosts:
    hosts.add(%*{"ip": h.ip, "port": h.port, "iface": h.iface})
  var tags = newJArray()
  for t in m.tags:
    tags.add(%t)
  %*{
    "name": m.name,
    "username": m.username,
    "key": m.key,
    "proxy_jump": m.proxyJump,
    "forward_agent": m.forwardAgent,
    "tags": tags,
    "hosts": hosts,
  }

proc jsonToMachine(j: JsonNode): Machine =
  result = Machine(
    name: j{"name"}.getStr(),
    username: j{"username"}.getStr(),
    key: j{"key"}.getStr(),
    proxyJump: j{"proxy_jump"}.getStr(),
    forwardAgent: j{"forward_agent"}.getBool(),
  )
  if j{"tags"}.kind == JArray:
    for t in j["tags"]:
      result.tags.add(t.getStr())
  if j{"hosts"}.kind == JArray:
    for h in j["hosts"]:
      result.hosts.add(Host(
        ip: h{"ip"}.getStr(),
        port: h{"port"}.getStr("22"),
        iface: h{"iface"}.getStr("local"),
      ))

proc syncTargetToJson(s: SyncTarget): JsonNode =
  var excl = newJArray()
  for e in s.exclude:
    excl.add(%e)
  %*{
    "name": s.name,
    "project": s.project,
    "machine": s.machine,
    "iface": s.iface,
    "remote_path": s.remotePath,
    "direction": s.direction,
    "delete": s.delete,
    "exclude": excl,
    "created_at": s.createdAt,
    "updated_at": s.updatedAt,
  }

proc jsonToSyncTarget(j: JsonNode): SyncTarget =
  result = SyncTarget(
    name: j{"name"}.getStr(),
    project: j{"project"}.getStr(),
    machine: j{"machine"}.getStr(),
    iface: j{"iface"}.getStr(),
    remotePath: j{"remote_path"}.getStr(),
    direction: j{"direction"}.getStr("push"),
    delete: j{"delete"}.getBool(),
    createdAt: j{"created_at"}.getStr(),
    updatedAt: j{"updated_at"}.getStr(),
  )
  if j{"exclude"}.kind == JArray:
    for e in j["exclude"]:
      result.exclude.add(e.getStr())

proc tunnelToJson(t: Tunnel): JsonNode =
  %*{"name": t.name, "machine": t.machine, "kind": t.kind, "spec": t.spec}

proc jsonToTunnel(j: JsonNode): Tunnel =
  Tunnel(
    name: j{"name"}.getStr(),
    machine: j{"machine"}.getStr(),
    kind: j{"kind"}.getStr("local"),
    spec: j{"spec"}.getStr(),
  )

proc projectMetaJson(p: Project): JsonNode =
  var tags = newJArray()
  for t in p.tags:
    tags.add(%t)
  %*{
    "name": p.name,
    "namespace": p.namespace,
    "template": p.templateName,
    "description": p.description,
    "language": p.language,
    "framework": p.framework,
    "tags": tags,
    "created_at": p.createdAt,
    "updated_at": p.updatedAt,
  }

proc safeRelPath(rel: string): string =
  var parts: seq[string]
  for seg in rel.replace('\\', '/').split('/'):
    if seg.len == 0 or seg == ".":
      continue
    if seg == "..":
      raise newException(ValueError, "invalid relative path: " & rel)
    parts.add(seg)
  parts.join("/")

proc readBundlePayload(dir: string): string =
  var rels: seq[string]
  if dirExists(dir):
    for full in walkDirRec(dir, relative = false, skipSpecial = true):
      if fileExists(full):
        rels.add(relativePath(full, dir).replace('\\', '/'))
  rels.sort()
  var files = newJArray()
  for rel in rels:
    let raw = readFile(dir / rel)
    files.add(%*{"path": rel, "data": encode(raw)})
  $(%*{"files": files})

proc writeBundlePayload(dir, payload: string) =
  let doc = parseJson(payload)
  if doc{"files"}.kind != JArray:
    return
  var expected = initTable[string, bool]()
  createDir(dir)
  for entry in doc["files"]:
    let rel = safeRelPath(entry{"path"}.getStr())
    if rel.len == 0:
      continue
    expected[rel] = true
    let dst = dir / rel
    createDir(parentDir(dst))
    atomicWriteFile(dst, decode(entry{"data"}.getStr()))
  # Remove stale files inside the bundle that were deleted on peer.
  var existing: seq[string]
  for full in walkDirRec(dir, relative = false, skipSpecial = true):
    if fileExists(full):
      existing.add(relativePath(full, dir).replace('\\', '/'))
  for rel in existing:
    if rel notin expected:
      removeFile(dir / rel)

proc readCurrentRawScope(node: DeskNodeStore; scope: string): Table[string, string] =
  result = initTable[string, string]()
  case scope
  of "machines":
    let path = node.dataDir / "machines.toml"
    if fileExists(path):
      for m in parseMachines(path):
        if m.name.len > 0:
          result[m.name] = canonicalPayload(machineToJson(m))
  of "syncs":
    let path = node.dataDir / "syncs.toml"
    if fileExists(path):
      for s in parseSyncs(path):
        if s.name.len > 0:
          result[s.name] = canonicalPayload(syncTargetToJson(s))
  of "tunnels":
    let path = node.dataDir / "tunnels.toml"
    if fileExists(path):
      for t in parseTunnels(path):
        if t.name.len > 0:
          result[t.name] = canonicalPayload(tunnelToJson(t))
  of "projects":
    let projFile = node.dataDir / "projects.toml"
    if fileExists(projFile):
      for p in parseProjects(projFile):
        if p.name.len > 0:
          result["meta/" & p.name] = canonicalPayload(projectMetaJson(p))
          let mach = if p.machine.len > 0: p.machine else: node.identity
          if p.path.len > 0 and mach.len > 0:
            result["checkout/" & p.name & "/" & mach] = $(%*{
              "project": p.name,
              "machine": mach,
              "path": p.path,
              "updated_at": p.updatedAt,
            })
    let vProj = node.vaultDir / "projects"
    if dirExists(vProj):
      for kind, pdir in walkDir(vProj):
        if kind != pcDir:
          continue
        let pname = extractFilename(pdir)
        let metaPath = pdir / "project.json"
        if fileExists(metaPath) and ("meta/" & pname) notin result:
          result["meta/" & pname] = readFile(metaPath).strip()
        let chkDir = pdir / "checkouts"
        if dirExists(chkDir):
          for ckind, cpath in walkDir(chkDir):
            if ckind == pcFile and cpath.endsWith(".json"):
              let mname = splitFile(cpath).name
              result["checkout/" & pname & "/" & mname] = readFile(cpath).strip()
  of "tasks", "plans":
    let vProj = node.vaultDir / "projects"
    if dirExists(vProj):
      for kind, pdir in walkDir(vProj):
        if kind != pcDir:
          continue
        let pname = extractFilename(pdir)
        let sub = pdir / scope
        if dirExists(sub):
          for fkind, fpath in walkDir(sub):
            if fkind == pcFile and fpath.endsWith(".md"):
              let fname = extractFilename(fpath)
              result[pname & "/" & fname] = readFile(fpath)
  of "docs", "rules", "agents", "skills", "templates":
    let root = node.vaultDir / scope
    if dirExists(root):
      for kind, bdir in walkDir(root):
        if kind == pcDir:
          let bname = extractFilename(bdir)
          result[bname] = readBundlePayload(bdir)
  else:
    discard

proc relayScopeDir(node: DeskNodeStore; scope: string): string =
  node.dataDir / "mesh" / "relay" / scope

proc loadRelayScope(node: DeskNodeStore; scope: string): RecordMap =
  result = initTable[string, tuple[stamp: Stamp, payload: string]]()
  let dir = relayScopeDir(node, scope)
  if not dirExists(dir):
    return
  for kind, path in walkDir(dir):
    if kind != pcFile or not path.endsWith(".json"):
      continue
    try:
      let doc = parseFile(path)
      var tie: array[16, byte]
      if not unhex16(doc{"tie"}.getStr(), tie):
        continue
      let id = doc{"id"}.getStr()
      let st = Stamp(
        rev: uint64(doc{"rev"}.getBiggestInt()),
        del: doc{"del"}.getBool(),
        tie: tie,
      )
      result[id] = (st, decode(doc{"data"}.getStr()))
    except CatchableError:
      discard

proc applyRelayScope(node: DeskNodeStore; scope: string;
    incoming: seq[tuple[id: string, stamp: Stamp, payload: string]];
    dryRun: bool): tuple[added, updated, deleted: int] =
  if incoming.len == 0:
    return
  let dir = relayScopeDir(node, scope)
  if not dryRun:
    createDir(dir)
  var existing = loadRelayScope(node, scope)
  for rec in incoming:
    if rec.stamp.rev == 0:
      continue
    let hasOurs = rec.id in existing
    let ours = if hasOurs: existing[rec.id].stamp else: Stamp()
    if settle(hasOurs, ours, true, rec.stamp) == vTheirs:
      if not hasOurs and not rec.stamp.del:
        inc result.added
      elif hasOurs and not ours.del and rec.stamp.del:
        inc result.deleted
      else:
        inc result.updated
      existing[rec.id] = (rec.stamp, rec.payload)
      if not dryRun:
        let file = dir / (sha256Hex(rec.id) & ".json")
        let doc = %*{
          "id": rec.id,
          "rev": BiggestInt(rec.stamp.rev),
          "del": rec.stamp.del,
          "tie": hex16(rec.stamp.tie),
          "data": encode(rec.payload),
        }
        atomicWriteFile(file, $doc & "\n")

proc loadScope*(node: DeskNodeStore; scope: string): RecordMap =
  if node.role == prRelay:
    return loadRelayScope(node, scope)
  result = initTable[string, tuple[stamp: Stamp, payload: string]]()
  var ledger = loadLedger(node)
  let raw = readCurrentRawScope(node, scope)
  var ledgerChanged = false

  for id, payload in raw.pairs:
    let h = sha256Hex(payload)
    let lk = ledgerKey(scope, id)
    if lk in ledger and not ledger[lk].stamp.del and ledger[lk].contentHash == h:
      result[id] = (ledger[lk].stamp, payload)
    else:
      let prevRev = if lk in ledger: ledger[lk].stamp.rev else: 0'u64
      let nextRev = min(MaxRevision, prevRev + 1'u64)
      let st = Stamp(rev: nextRev, del: false, tie: tieFromContent(payload))
      ledger[lk] = LedgerEntry(stamp: st, contentHash: h)
      ledgerChanged = true
      result[id] = (st, payload)

  # Turn missing previously-known entries into tombstones so deletions travel.
  let prefix = scope & "\0"
  var ledgerKeys: seq[string]
  for k in ledger.keys:
    if k.startsWith(prefix):
      ledgerKeys.add(k)
  for lk in ledgerKeys:
    let id = lk[prefix.len .. ^1]
    if id in raw:
      continue
    let prev = ledger[lk]
    if prev.stamp.del:
      result[id] = (prev.stamp, "")
    else:
      let st = Stamp(
        rev: min(MaxRevision, prev.stamp.rev + 1'u64),
        del: true,
        tie: prev.stamp.tie,
      )
      ledger[lk] = LedgerEntry(stamp: st, contentHash: "-")
      ledgerChanged = true
      result[id] = (st, "")

  if ledgerChanged:
    saveLedger(node, ledger)

proc applyScope*(node: DeskNodeStore; scope: string;
    incoming: seq[tuple[id: string, stamp: Stamp, payload: string]];
    dryRun: bool): tuple[added, updated, deleted: int] =
  if incoming.len == 0:
    return
  if node.role == prRelay:
    return applyRelayScope(node, scope, incoming, dryRun)

  var current = loadScope(node, scope)
  var ledger = loadLedger(node)
  var winners: seq[tuple[id: string, stamp: Stamp, payload: string]]

  for rec in incoming:
    if rec.stamp.rev == 0:
      continue
    let hasOurs = rec.id in current
    let ours = if hasOurs: current[rec.id].stamp else: Stamp()
    if settle(hasOurs, ours, true, rec.stamp) == vTheirs:
      if not hasOurs and not rec.stamp.del:
        inc result.added
      elif hasOurs and not ours.del and rec.stamp.del:
        inc result.deleted
      else:
        inc result.updated
      current[rec.id] = (rec.stamp, rec.payload)
      winners.add(rec)

  if dryRun or winners.len == 0:
    return

  case scope
  of "machines":
    let path = node.dataDir / "machines.toml"
    var byName = initTable[string, Machine]()
    if fileExists(path):
      for m in parseMachines(path):
        if m.name.len > 0:
          byName[m.name] = m
    for w in winners:
      if w.stamp.del:
        byName.del(w.id)
      else:
        byName[w.id] = jsonToMachine(parseJson(w.payload))
    var names: seq[string]
    for k in byName.keys: names.add(k)
    names.sort()
    var list: seq[Machine]
    for k in names: list.add(byName[k])
    createDir(node.dataDir)
    writeMachines(path, list)
  of "syncs":
    let path = node.dataDir / "syncs.toml"
    var byName = initTable[string, SyncTarget]()
    if fileExists(path):
      for s in parseSyncs(path):
        if s.name.len > 0:
          byName[s.name] = s
    for w in winners:
      if w.stamp.del:
        byName.del(w.id)
      else:
        byName[w.id] = jsonToSyncTarget(parseJson(w.payload))
    var names: seq[string]
    for k in byName.keys: names.add(k)
    names.sort()
    var list: seq[SyncTarget]
    for k in names: list.add(byName[k])
    createDir(node.dataDir)
    writeSyncs(path, list)
  of "tunnels":
    let path = node.dataDir / "tunnels.toml"
    var byName = initTable[string, Tunnel]()
    if fileExists(path):
      for t in parseTunnels(path):
        if t.name.len > 0:
          byName[t.name] = t
    for w in winners:
      if w.stamp.del:
        byName.del(w.id)
      else:
        byName[w.id] = jsonToTunnel(parseJson(w.payload))
    var names: seq[string]
    for k in byName.keys: names.add(k)
    names.sort()
    var list: seq[Tunnel]
    for k in names: list.add(byName[k])
    createDir(node.dataDir)
    writeTunnels(path, list)
  of "projects":
    let path = node.dataDir / "projects.toml"
    var byName = initTable[string, Project]()
    if fileExists(path):
      for p in parseProjects(path):
        if p.name.len > 0:
          byName[p.name] = p
    var touchedToml = false
    for w in winners:
      if w.id.startsWith("meta/"):
        let pname = w.id[5 .. ^1]
        let pdir = node.vaultDir / "projects" / pname
        if w.stamp.del:
          byName.del(pname)
          touchedToml = true
          if fileExists(pdir / "project.json"):
            removeFile(pdir / "project.json")
        else:
          let j = parseJson(w.payload)
          var existing = if pname in byName: byName[pname] else: Project(name: pname)
          # Preserve this machine's local checkout path; sync shared metadata only.
          existing.name = pname
          existing.namespace = j{"namespace"}.getStr("default")
          existing.templateName = j{"template"}.getStr()
          existing.description = j{"description"}.getStr()
          existing.language = j{"language"}.getStr()
          existing.framework = j{"framework"}.getStr()
          existing.tags = @[]
          if j{"tags"}.kind == JArray:
            for t in j["tags"]:
              existing.tags.add(t.getStr())
          if j{"created_at"}.getStr().len > 0:
            existing.createdAt = j["created_at"].getStr()
          if j{"updated_at"}.getStr().len > 0:
            existing.updatedAt = j["updated_at"].getStr()
          byName[pname] = existing
          touchedToml = true
          createDir(pdir)
          atomicWriteFile(pdir / "project.json", w.payload & "\n")
      elif w.id.startsWith("checkout/"):
        let rest = w.id[9 .. ^1]
        let slash = rest.find('/')
        if slash > 0:
          let pname = rest[0 ..< slash]
          let mach = rest[slash + 1 .. ^1]
          let cpath = node.vaultDir / "projects" / pname / "checkouts" / (mach & ".json")
          if w.stamp.del:
            if fileExists(cpath):
              removeFile(cpath)
          else:
            createDir(parentDir(cpath))
            atomicWriteFile(cpath, w.payload & "\n")
    if touchedToml:
      var names: seq[string]
      for k in byName.keys: names.add(k)
      names.sort()
      var list: seq[Project]
      for k in names: list.add(byName[k])
      createDir(node.dataDir)
      writeProjects(path, list)
  of "tasks", "plans":
    for w in winners:
      let slash = w.id.find('/')
      if slash <= 0:
        continue
      let pname = w.id[0 ..< slash]
      let fname = safeRelPath(w.id[slash + 1 .. ^1])
      let fpath = node.vaultDir / "projects" / pname / scope / fname
      if w.stamp.del:
        if fileExists(fpath):
          removeFile(fpath)
      else:
        createDir(parentDir(fpath))
        atomicWriteFile(fpath, w.payload)
  of "docs", "rules", "agents", "skills", "templates":
    for w in winners:
      let bdir = node.vaultDir / scope / safeRelPath(w.id)
      if w.stamp.del:
        if dirExists(bdir):
          removeDir(bdir)
      else:
        writeBundlePayload(bdir, w.payload)
  else:
    discard

  for w in winners:
    let lk = ledgerKey(scope, w.id)
    let h = if w.stamp.del: "-" else: sha256Hex(w.payload)
    ledger[lk] = LedgerEntry(stamp: w.stamp, contentHash: h)
  saveLedger(node, ledger)
