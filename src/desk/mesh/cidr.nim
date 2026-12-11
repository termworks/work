## IPv4/IPv6 + CIDR allowlist checks for `desk.sync.trusted`.

import std/[nativesockets, net, os, strutils]

type
  Cidr* = object
    addrVal*: IpAddress
    prefix*: int

proc parseCidr*(text: string): Cidr =
  let trimmed = text.strip()
  let slash = trimmed.find('/')
  if slash >= 0:
    let ipPart = trimmed[0 ..< slash]
    let bitsPart = trimmed[slash + 1 .. ^1]
    result.addrVal = parseIpAddress(ipPart)
    let maxBits = if result.addrVal.family == IpAddressFamily.IPv4: 32 else: 128
    result.prefix = parseInt(bitsPart)
    if result.prefix < 0 or result.prefix > maxBits:
      raise newException(ValueError, "CIDR prefix out of range: " & text)
  else:
    result.addrVal = parseIpAddress(trimmed)
    result.prefix = if result.addrVal.family ==
        IpAddressFamily.IPv4: 32 else: 128

proc contains*(c: Cidr; ip: IpAddress): bool =
  if c.addrVal.family != ip.family:
    return false
  let fullBytes = c.prefix div 8
  let remBits = c.prefix mod 8
  if c.addrVal.family == IpAddressFamily.IPv4:
    for i in 0 ..< fullBytes:
      if c.addrVal.address_v4[i] != ip.address_v4[i]:
        return false
    if remBits > 0:
      let mask = uint8(0xff'u32 shl (8 - remBits))
      if (c.addrVal.address_v4[fullBytes] and mask) != (ip.address_v4[
          fullBytes] and mask):
        return false
    return true
  else:
    for i in 0 ..< fullBytes:
      if c.addrVal.address_v6[i] != ip.address_v6[i]:
        return false
    if remBits > 0:
      let mask = uint8(0xff'u32 shl (8 - remBits))
      if (c.addrVal.address_v6[fullBytes] and mask) != (ip.address_v6[
          fullBytes] and mask):
        return false
    return true

proc isTrustedIp*(ip: IpAddress; trusted: seq[string]): bool =
  if trusted.len == 0:
    return true
  for entry in trusted:
    let c = parseCidr(entry)
    if c.contains(ip):
      return true
  false

proc verifyHostTrusted*(host: string; trusted: seq[string]) =
  if trusted.len == 0:
    return
  try:
    let ip = parseIpAddress(host)
    if not isTrustedIp(ip, trusted):
      raise newException(ValueError, "peer " & host & " is not in desk.sync.trusted")
    return
  except ValueError as err:
    if "desk.sync.trusted" in err.msg:
      raise
  let info = getHostByName(host)
  if info.addrList.len == 0:
    raise newException(ValueError, "cannot resolve peer host: " & host)
  for ipStr in info.addrList:
    try:
      if isTrustedIp(parseIpAddress(ipStr), trusted):
        return
    except ValueError:
      discard
  raise newException(ValueError, "peer " & host & " resolved outside desk.sync.trusted")

proc verifySshClientTrusted*(trusted: seq[string]) =
  if trusted.len == 0:
    return
  var raw = getEnv("SSH_CONNECTION").strip()
  if raw.len == 0:
    raw = getEnv("SSH_CLIENT").strip()
  if raw.len == 0:
    return
  let parts = raw.splitWhitespace()
  if parts.len == 0:
    return
  let ip = parseIpAddress(parts[0])
  if not isTrustedIp(ip, trusted):
    raise newException(ValueError, "SSH client " & parts[0] & " is not in desk.sync.trusted")
