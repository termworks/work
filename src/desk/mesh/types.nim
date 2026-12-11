## Leaf mesh policy, peer, and lockfile types (no imports from desk/config or desk/cmd).

import std/strutils

type
  DeskPeerRole* = enum
    prPeer
    prRelay

  DeskPeerState* = enum
    psTrusted
    psPending
    psRevoked

  DeskPeerSpec* = object
    nodeId*: string
    name*: string
    host*: string
    user*: string
    port*: int
    key*: string
    role*: DeskPeerRole
    bin*: string
    pubkey*: string

  DeskMeshConfig* = object
    timeoutSec*: int
    trusted*: seq[string]
    only*: seq[string]
    autoTrust*: bool

proc timeoutMs*(cfg: DeskMeshConfig): int =
  let s = if cfg.timeoutSec > 0: cfg.timeoutSec else: 30
  s * 1000

proc parseRole*(s: string): DeskPeerRole =
  if s.strip().toLowerAscii() == "relay": prRelay else: prPeer

proc roleStr*(r: DeskPeerRole): string =
  if r == prRelay: "relay" else: "peer"

proc parsePeerState*(s: string): DeskPeerState =
  case s.strip().toLowerAscii()
  of "trusted": psTrusted
  of "pending": psPending
  else: psRevoked

proc stateStr*(s: DeskPeerState): string =
  case s
  of psTrusted: "trusted"
  of psPending: "pending"
  of psRevoked: "revoked"

proc stateRank*(s: DeskPeerState): int =
  case s
  of psTrusted: 0
  of psPending: 1
  of psRevoked: 2

proc parsePeerTarget*(target: string): DeskPeerSpec =
  var user = ""
  var rest = target.strip()
  let atPos = rest.find('@')
  if atPos >= 0:
    user = rest[0 ..< atPos]
    rest = rest[atPos + 1 .. ^1]
  var host = rest
  var port = 0
  if rest.startsWith("["):
    let closeBracket = rest.find("]:")
    if closeBracket >= 0:
      host = rest[1 ..< closeBracket]
      port = try: parseInt(rest[closeBracket + 2 .. ^1]) except ValueError: 0
    else:
      host = rest.strip(chars = {'[', ']'})
  else:
    let colon = rest.rfind(':')
    if colon >= 0 and rest.count(':') == 1:
      let p = try: parseInt(rest[colon + 1 .. ^1]) except ValueError: 0
      if p > 0 and p <= 65535:
        host = rest[0 ..< colon]
        port = p
  DeskPeerSpec(
    name: host,
    host: host,
    user: user,
    port: port,
    role: prPeer,
  )

proc sshDestination*(p: DeskPeerSpec): string =
  if p.user.len > 0: p.user & "@" & p.host else: p.host
