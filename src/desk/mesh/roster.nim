## Machine-local Ed25519 node keys, `tw-auth/2` challenges, and `tw-roster/1` attestations.

import std/[base64, json, os, posix, strutils]

import ./ed25519
import ./sha256
import ./types

const
  RosterDomain* = "tw-roster/1"
  AuthDomain* = "tw-auth/2"

type
  NodeKey* = object
    seed*: array[32, byte]
    public*: array[32, byte]
    pubB64*: string
    nodeId*: string

  RosterEntry* = object
    issuerId*: string
    issuerPub*: string
    subjectId*: string
    subjectName*: string
    subjectHost*: string
    subjectPort*: int
    subjectUser*: string
    subjectPub*: string
    subjectRole*: DeskPeerRole
    action*: string
    seq*: int64
    sig*: string

proc bytesToStr(b: openArray[byte]): string =
  result = newString(b.len)
  for i in 0 ..< b.len:
    result[i] = char(b[i])

proc strToBytes(s: string): seq[byte] =
  result = newSeq[byte](s.len)
  for i in 0 ..< s.len:
    result[i] = byte(s[i])

proc nodeIdFromPub*(pub: array[32, byte]): string =
  let digest = sha256Bytes(pub)
  const hexChars = "0123456789abcdef"
  result = newString(16)
  for i in 0 ..< 8:
    let b = digest[i]
    result[i * 2] = hexChars[int(b shr 4)]
    result[i * 2 + 1] = hexChars[int(b and 0x0f)]

proc decodePubKey*(b64: string; outPub: var array[32, byte]): bool =
  try:
    let raw = decode(b64.strip())
    if raw.len != 32:
      return false
    for i in 0 ..< 32:
      outPub[i] = byte(raw[i])
    true
  except ValueError:
    false

proc loadOrCreateNodeKey*(stateDir: string): NodeKey =
  createDir(stateDir)
  discard chmod(stateDir.cstring, 0o700.Mode)
  let keyPath = stateDir / "node.key"
  var seed: array[32, byte]
  if fileExists(keyPath):
    let raw = decode(readFile(keyPath).strip())
    if raw.len != 32:
      raise newException(ValueError, "corrupt node key at " & keyPath)
    for i in 0 ..< 32:
      seed[i] = byte(raw[i])
  else:
    let rnd = randomBytes(32)
    for i in 0 ..< 32:
      seed[i] = rnd[i]
    let tmp = keyPath & ".tmp." & $getCurrentProcessId()
    writeFile(tmp, encode(bytesToStr(seed)) & "\n")
    discard chmod(tmp.cstring, 0o600.Mode)
    moveFile(tmp, keyPath)
  let pub = ed25519PublicFromSeed(seed)
  NodeKey(
    seed: seed,
    public: pub,
    pubB64: encode(bytesToStr(pub)),
    nodeId: nodeIdFromPub(pub),
  )

proc randomNonce*(): string =
  encode(bytesToStr(randomBytes(32)))

proc authPreimage(peerNonce, localNonce, peerId, localId: string): seq[byte] =
  strToBytes([AuthDomain, peerNonce, localNonce, peerId, localId].join("\n"))

proc signAuthChallenge*(k: NodeKey; peerNonce, localNonce,
    peerId: string): string =
  let sig = ed25519Sign(k.seed, authPreimage(peerNonce, localNonce, peerId,
      k.nodeId))
  encode(bytesToStr(sig))

proc verifyAuthChallenge*(remotePubB64, localNonce, remoteNonce, localId,
    remoteId, sigB64: string): string =
  var pub: array[32, byte]
  if not decodePubKey(remotePubB64, pub):
    return "invalid remote ed25519 public key"
  if nodeIdFromPub(pub) != remoteId:
    return "remote node_id does not match public key"
  var sig: array[64, byte]
  try:
    let raw = decode(sigB64.strip())
    if raw.len != 64:
      return "invalid auth signature length"
    for i in 0 ..< 64:
      sig[i] = byte(raw[i])
  except ValueError:
    return "invalid auth signature encoding"
  if not ed25519Verify(pub, authPreimage(localNonce, remoteNonce, localId,
      remoteId), sig):
    return "auth challenge signature verification failed"
  ""

proc signingPreimage*(e: RosterEntry): seq[byte] =
  strToBytes([
    RosterDomain,
    e.issuerId,
    e.subjectId,
    e.subjectName,
    e.subjectHost,
    $e.subjectPort,
    e.subjectUser,
    e.subjectPub,
    roleStr(e.subjectRole),
    e.action,
    $e.seq,
  ].join("\n"))

proc signRosterEntry*(k: NodeKey; subjectId, subjectName, subjectHost: string;
    subjectPort: int; subjectUser, subjectPub: string;
    subjectRole: DeskPeerRole; action: string; seq: int64): RosterEntry =
  result = RosterEntry(
    issuerId: k.nodeId,
    issuerPub: k.pubB64,
    subjectId: subjectId,
    subjectName: subjectName,
    subjectHost: subjectHost,
    subjectPort: subjectPort,
    subjectUser: subjectUser,
    subjectPub: subjectPub,
    subjectRole: subjectRole,
    action: action,
    seq: seq,
  )
  let sig = ed25519Sign(k.seed, signingPreimage(result))
  result.sig = encode(bytesToStr(sig))

proc verifyRosterEntry*(e: RosterEntry): bool =
  if e.action != "trust" and e.action != "revoke":
    return false
  var issuerPub, subjectPub: array[32, byte]
  if not decodePubKey(e.issuerPub, issuerPub):
    return false
  if nodeIdFromPub(issuerPub) != e.issuerId:
    return false
  if not decodePubKey(e.subjectPub, subjectPub):
    return false
  if nodeIdFromPub(subjectPub) != e.subjectId:
    return false
  var sig: array[64, byte]
  try:
    let raw = decode(e.sig.strip())
    if raw.len != 64:
      return false
    for i in 0 ..< 64:
      sig[i] = byte(raw[i])
  except ValueError:
    return false
  ed25519Verify(issuerPub, signingPreimage(e), sig)

proc toJson*(e: RosterEntry): JsonNode =
  %*{
    "issuer_id": e.issuerId,
    "issuer_pub": e.issuerPub,
    "subject_id": e.subjectId,
    "subject_name": e.subjectName,
    "subject_host": e.subjectHost,
    "subject_port": e.subjectPort,
    "subject_user": e.subjectUser,
    "subject_pub": e.subjectPub,
    "subject_role": roleStr(e.subjectRole),
    "action": e.action,
    "seq": BiggestInt(e.seq),
    "sig": e.sig,
  }

proc rosterEntryFromJson*(j: JsonNode): RosterEntry =
  RosterEntry(
    issuerId: j{"issuer_id"}.getStr(),
    issuerPub: j{"issuer_pub"}.getStr(),
    subjectId: j{"subject_id"}.getStr(),
    subjectName: j{"subject_name"}.getStr(),
    subjectHost: j{"subject_host"}.getStr(),
    subjectPort: j{"subject_port"}.getInt(),
    subjectUser: j{"subject_user"}.getStr(),
    subjectPub: j{"subject_pub"}.getStr(),
    subjectRole: parseRole(j{"subject_role"}.getStr("peer")),
    action: j{"action"}.getStr(),
    seq: int64(j{"seq"}.getBiggestInt()),
    sig: j{"sig"}.getStr(),
  )

proc encodeRosterList*(entries: seq[RosterEntry]): JsonNode =
  result = newJArray()
  for e in entries:
    result.add(toJson(e))

proc decodeRosterList*(j: JsonNode): seq[RosterEntry] =
  if j != nil and j.kind == JArray:
    for item in j:
      result.add(rosterEntryFromJson(item))
