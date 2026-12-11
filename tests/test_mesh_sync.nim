import std/[net, os, posix, strutils, tables, unittest]

import ../src/desk/cmd/tunnel
import ../src/desk/config
import ../src/desk/mesh/cidr
import ../src/desk/mesh/ed25519
import ../src/desk/mesh/engine
import ../src/desk/mesh/lock
import ../src/desk/mesh/rbsr
import ../src/desk/mesh/roster
import ../src/desk/mesh/sha256
import ../src/desk/mesh/store
import ../src/desk/mesh/types as meshTypes
import ../src/desk/mesh/wire
import ../src/desk/store/machines
import ../src/desk/store/projects
import ../src/desk/store/syncs
import ../src/desk/types

type
  TestNode = ref object
    node: DeskNodeStore
    lk: SyncLock
    autoTrust: bool

proc makeTempDir(prefix: string): string =
  result = getTempDir() / (prefix & "-" & $getCurrentProcessId())
  if dirExists(result):
    removeDir(result)
  createDir(result)

proc unhexBytes(hexStr: string): seq[byte] =
  result = newSeq[byte](hexStr.len div 2)
  for i in 0 ..< result.len:
    result[i] = byte(parseHexInt(hexStr[i * 2 .. i * 2 + 1]))

proc makeTestNode(root, dirName, hostName: string;
    autoTrust = false): TestNode =
  let dataDir = root / "data" / dirName
  let stateDir = root / "state" / dirName
  createDir(dataDir / "vault")
  let prevName = getEnv("DESK_NODE_NAME")
  putEnv("DESK_NODE_NAME", hostName)
  let lk = loadSyncLock(stateDir)
  putEnv("DESK_NODE_NAME", prevName)
  lk.save()
  TestNode(
    node: DeskNodeStore(
      identity: hostName,
      role: lk.selfId.role,
      dataDir: dataDir,
      vaultDir: dataDir / "vault",
    ),
    lk: lk,
    autoTrust: autoTrust,
  )

proc reloadNodeLock(n: TestNode) =
  let prevName = getEnv("DESK_NODE_NAME")
  putEnv("DESK_NODE_NAME", n.node.identity)
  n.lk = loadSyncLock(n.lk.stateDir)
  putEnv("DESK_NODE_NAME", prevName)
  n.node.role = n.lk.selfId.role

proc pairNodes(a, b: TestNode; hostB: string; roleB: DeskPeerRole) =
  var fds: array[2, cint]
  doAssert socketpair(AF_UNIX, SOCK_STREAM, 0, fds) == 0
  let pid = fork()
  if pid == 0:
    discard close(fds[0])
    let ch = fdChannel(fds[1], fds[1])
    try:
      runResponder(ch, b.node, b.lk, DefaultDeskScopes, b.autoTrust, true)
      discard close(fds[1])
      quit(0)
    except CatchableError:
      discard close(fds[1])
      quit(1)
  else:
    discard close(fds[1])
    let ch = fdChannel(fds[0], fds[0])
    let spec = DeskPeerSpec(name: b.node.identity, host: hostB, role: roleB)
    discard runPairInitiator(ch, a.lk, spec, a.autoTrust)
    discard close(fds[0])
    var status: cint = 0
    discard waitpid(pid, status, 0)
    doAssert status == 0
    reloadNodeLock(b)

proc syncPair(a, b: TestNode; scopes: seq[string]): SessionOutcome =
  var fds: array[2, cint]
  doAssert socketpair(AF_UNIX, SOCK_STREAM, 0, fds) == 0
  let pid = fork()
  if pid == 0:
    discard close(fds[0])
    let ch = fdChannel(fds[1], fds[1])
    try:
      runResponder(ch, b.node, b.lk, scopes, b.autoTrust, false)
      discard close(fds[1])
      quit(0)
    except CatchableError:
      discard close(fds[1])
      quit(1)
  else:
    discard close(fds[1])
    let ch = fdChannel(fds[0], fds[0])
    var expected: DeskPeerSpec
    var hasExp = false
    if b.lk.selfId.nodeId in a.lk.peers:
      expected = toPeerSpec(a.lk.peers[b.lk.selfId.nodeId])
      hasExp = true
    result = runInitiator(ch, a.node, a.lk, expected, hasExp, scopes, sdBoth,
        false, a.autoTrust)
    discard close(fds[0])
    var status: cint = 0
    discard waitpid(pid, status, 0)
    doAssert status == 0
    reloadNodeLock(b)

suite "desk mesh sync":
  test "ed25519 matches RFC 8032 section 7.1 vectors":
    let cases = [
      (
        "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
        "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
        "",
        "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
      ),
      (
        "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
        "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
        "72",
        "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00",
      ),
      (
        "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
        "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025",
        "af82",
        "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a",
      ),
    ]
    for (seedHex, pkHex, msgHex, sigHex) in cases:
      let seedSeq = unhexBytes(seedHex)
      let pkSeq = unhexBytes(pkHex)
      let msg = unhexBytes(msgHex)
      let sigSeq = unhexBytes(sigHex)
      var seed, wantPk: array[32, byte]
      var wantSig: array[64, byte]
      for i in 0 ..< 32:
        seed[i] = seedSeq[i]
        wantPk[i] = pkSeq[i]
      for i in 0 ..< 64:
        wantSig[i] = sigSeq[i]
      let pk = ed25519PublicFromSeed(seed)
      check pk == wantPk
      let sig = ed25519Sign(seed, msg)
      check sig == wantSig
      check ed25519Verify(pk, msg, sig)
      var bad = sig
      bad[0] = bad[0] xor 1'u8
      check not ed25519Verify(pk, msg, bad)

  test "sha256 matches NIST vectors":
    check sha256Hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    check sha256Hex("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

  test "cidr matches IPv4 and IPv6 allowlists":
    let trusted = @["100.68.0.0/16", "fd00::/8"]
    check isTrustedIp(parseIpAddress("100.68.10.12"), trusted)
    check not isTrustedIp(parseIpAddress("100.69.1.1"), trusted)
    check isTrustedIp(parseIpAddress("fd12::1"), trusted)
    check not isTrustedIp(parseIpAddress("fe80::1"), trusted)

  test "lua desk.sync reads shared policy and keeps legacy callable alias":
    let tmp = makeTempDir("desk-mesh-lua")
    defer: removeDir(tmp)
    let cfgDir = tmp / "config" / "desk"
    createDir(cfgDir)
    writeFile(cfgDir / "init.lua", """
local desk = require("desk")
desk.sync.timeout = 45
desk.sync.auto_trust = true
desk.sync.trusted = { "100.68.0.0/16" }
desk.sync.only = { "projects", "tasks", "machines" }
-- Legacy callable alias for rsync still works:
desk.sync("backup", { project = "desk", machine = "hive", remote = "/srv/desk" })
""")
    let prevXdg = getEnv("XDG_CONFIG_HOME")
    putEnv("XDG_CONFIG_HOME", tmp / "config")
    defer: putEnv("XDG_CONFIG_HOME", prevXdg)
    reloadAppConfig()
    let cfg = appConfig()
    check cfg.meshSync.timeoutSec == 45
    check cfg.meshSync.timeoutMs() == 45000
    check cfg.meshSync.autoTrust
    check cfg.meshSync.trusted == @["100.68.0.0/16"]
    check cfg.meshSync.only == @["projects", "tasks", "machines"]
    check cfg.syncs.len == 1
    check cfg.syncs[0].name == "backup"

  test "untrusted, MITM pubkey mismatch, and signed revocation are enforced":
    let tmp = makeTempDir("desk-mesh-sec")
    defer: removeDir(tmp)
    let alice = makeTestNode(tmp, "alice", "alice")
    let bob = makeTestNode(tmp, "bob", "bob")
    let rogue = makeTestNode(tmp, "rogue", "bob")

    # Untrusted peer is rejected before pairing.
    var fds: array[2, cint]
    doAssert socketpair(AF_UNIX, SOCK_STREAM, 0, fds) == 0
    var pid = fork()
    if pid == 0:
      discard close(fds[0])
      let ch = fdChannel(fds[1], fds[1])
      try:
        runResponder(ch, bob.node, bob.lk, DefaultDeskScopes, false, false)
      except CatchableError:
        discard
      discard close(fds[1])
      quit(0)
    else:
      discard close(fds[1])
      let ch = fdChannel(fds[0], fds[0])
      var gotErr = ""
      try:
        discard runInitiator(ch, alice.node, alice.lk, DeskPeerSpec(), false,
            DefaultDeskScopes, sdBoth, false, false)
      except CatchableError as e:
        gotErr = e.msg
      discard close(fds[0])
      var st: cint = 0
      discard waitpid(pid, st, 0)
      check "not trusted" in gotErr

    # Pair alice <-> bob, tamper check, then rogue impersonation must fail with pubkey mismatch!
    pairNodes(alice, bob, "bob.netbird", prPeer)
    var tampered = alice.lk.roster[0]
    tampered.subjectName = "evil"
    check not verifyRosterEntry(tampered)

    discard rogue.lk.pinTrustedPeer(alice.lk.selfId.nodeId, "alice", "", 0, "",
        "", "", alice.lk.selfId.pubkey, prPeer)
    rogue.lk.save()
    doAssert socketpair(AF_UNIX, SOCK_STREAM, 0, fds) == 0
    pid = fork()
    if pid == 0:
      discard close(fds[0])
      let ch = fdChannel(fds[1], fds[1])
      try:
        runResponder(ch, rogue.node, rogue.lk, DefaultDeskScopes, false, false)
      except CatchableError:
        discard
      discard close(fds[1])
      quit(0)
    else:
      discard close(fds[1])
      let ch = fdChannel(fds[0], fds[0])
      let pinnedBob = toPeerSpec(alice.lk.peers[bob.lk.selfId.nodeId])
      var gotErr = ""
      try:
        discard runInitiator(ch, alice.node, alice.lk, pinnedBob, true,
            DefaultDeskScopes, sdBoth, false, false)
      except CatchableError as e:
        gotErr = e.msg
      discard close(fds[0])
      var st: cint = 0
      discard waitpid(pid, st, 0)
      check "pubkey mismatch" in gotErr

    discard alice.lk.untrustPeer("bob")
    check alice.lk.peers[bob.lk.selfId.nodeId].state == psRevoked

  test "five-node mesh converges through blind relay with signed roster":
    let tmp = makeTempDir("desk-mesh-5node")
    defer: removeDir(tmp)

    let a = makeTestNode(tmp, "tron", "tron", autoTrust = false)
    let b = makeTestNode(tmp, "core", "core", autoTrust = false)
    let c = makeTestNode(tmp, "lama", "lama", autoTrust = true)
    let d = makeTestNode(tmp, "nova", "nova", autoTrust = true)
    let e = makeTestNode(tmp, "zeta", "zeta", autoTrust = false)
    let hive = makeTestNode(tmp, "hive", "hive", autoTrust = false)

    for n in [a, b, c, d, e]:
      pairNodes(n, hive, "hive.netbird", prRelay)
    check hive.lk.selfId.role == prRelay

    writeProjects(a.node.dataDir / "projects.toml", @[Project(
      name: "oslo",
      path: "/home/tron/code/oslo",
      namespace: "termworks",
      description: "shell",
      language: "rust",
    )])
    createDir(a.node.vaultDir / "projects" / "oslo" / "tasks")
    writeFile(a.node.vaultDir / "projects" / "oslo" / "tasks" / "1.md", "---\ntitle: mesh\n---\n")

    writeProjects(b.node.dataDir / "projects.toml", @[Project(
      name: "oslo",
      path: "/srv/core/oslo",
      namespace: "termworks",
      description: "shell",
      language: "rust",
    )])
    writeMachines(b.node.dataDir / "machines.toml", @[Machine(
      name: "gpu01",
      username: "bresilla",
      hosts: @[Host(ip: "100.68.1.99", port: "22", iface: "netbird")],
    )])

    createDir(c.node.vaultDir / "skills" / "deploy")
    writeFile(c.node.vaultDir / "skills" / "deploy" / "SKILL.md", "# Deploy skill\n")

    writeSyncs(d.node.dataDir / "syncs.toml", @[SyncTarget(
      name: "push-gpu",
      project: "oslo",
      machine: "gpu01",
      remotePath: "/data/oslo",
      direction: "push",
    )])
    writeTunnels(d.node.dataDir / "tunnels.toml", @[Tunnel(
      name: "pg",
      machine: "gpu01",
      kind: "local",
      spec: "5433:127.0.0.1:5432",
    )])

    createDir(e.node.vaultDir / "docs" / "arch")
    writeFile(e.node.vaultDir / "docs" / "arch" / "README.md", "# Architecture\n")

    let scopes = DefaultDeskScopes

    # Sync with hive propagates signed roster!
    for n in [a, b, c, d, e, a, c, b]:
      discard syncPair(n, hive, scopes)

    check b.lk.selfId.nodeId in a.lk.peers
    check a.lk.peers[b.lk.selfId.nodeId].state == psPending
    check d.lk.selfId.nodeId in c.lk.peers
    check c.lk.peers[d.lk.selfId.nodeId].state == psTrusted
    check c.lk.selfId.nodeId in d.lk.peers
    check d.lk.peers[c.lk.selfId.nodeId].state == psTrusted

    discard e.lk.promotePending("core")
    e.lk.save()
    discard b.lk.promotePending("zeta")
    b.lk.save()

    # Direct P2P edges (auto-trusted lama<->nova + promoted zeta<->core) + hive convergence!
    discard syncPair(c, d, scopes)
    discard syncPair(e, b, scopes)
    for n in [b, e, d, c, a]:
      discard syncPair(n, hive, scopes)

    for tn in [a, b, c, d, e]:
      check fileExists(tn.node.vaultDir / "projects" / "oslo" / "tasks" / "1.md")
      check fileExists(tn.node.vaultDir / "skills" / "deploy" / "SKILL.md")
      check fileExists(tn.node.vaultDir / "docs" / "arch" / "README.md")
      let machs = parseMachines(tn.node.dataDir / "machines.toml")
      check machs.len == 1 and machs[0].name == "gpu01"
      let syncList = parseSyncs(tn.node.dataDir / "syncs.toml")
      check syncList.len == 1 and syncList[0].name == "push-gpu"
      let tuns = parseTunnels(tn.node.dataDir / "tunnels.toml")
      check tuns.len == 1 and tuns[0].name == "pg"

    let coreProjs = parseProjects(b.node.dataDir / "projects.toml")
    check coreProjs[0].path == "/srv/core/oslo"
    check fileExists(b.node.vaultDir / "projects" / "oslo" / "checkouts" / "tron.json")
    check fileExists(a.node.vaultDir / "projects" / "oslo" / "checkouts" / "core.json")

    removeFile(a.node.vaultDir / "projects" / "oslo" / "tasks" / "1.md")
    discard syncPair(a, hive, scopes)
    discard syncPair(b, hive, scopes)
    check not fileExists(b.node.vaultDir / "projects" / "oslo" / "tasks" / "1.md")

    let again = syncPair(a, hive, scopes)
    check again.pulledTotal() == 0
    check again.pushedTotal() == 0
