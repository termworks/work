## 4-byte big-endian length-prefixed JSON framing for `tw-sync/1`.

import std/[json, posix]

const
  ProtoVersion* = "tw-sync/2"
  MaxFrameBytes* = 32 * 1024 * 1024

type
  WireError* = object of CatchableError

  WireChannel* = object
    readFn*: proc(buf: pointer; n: int): int
    writeFn*: proc(buf: pointer; n: int): int

proc fdChannel*(readFd, writeFd: cint): WireChannel =
  let rfd = readFd
  let wfd = writeFd
  WireChannel(
    readFn: proc(buf: pointer; n: int): int =
    while true:
      let got = posix.read(rfd, buf, n)
      if got < 0 and errno == EINTR:
        continue
      return int(got)
  ,
    writeFn: proc(buf: pointer; n: int): int =
    while true:
      let wrote = posix.write(wfd, buf, n)
      if wrote < 0 and errno == EINTR:
        continue
      return int(wrote)
  )

proc readExact(ch: WireChannel; buf: var string; n: int) =
  buf.setLen(n)
  var off = 0
  while off < n:
    let got = ch.readFn(addr buf[off], n - off)
    if got <= 0:
      raise newException(WireError, "unexpected EOF on tw-sync/1 stream")
    off += got

proc writeAll(ch: WireChannel; data: string) =
  var off = 0
  while off < data.len:
    let wrote = ch.writeFn(unsafeAddr data[off], data.len - off)
    if wrote <= 0:
      raise newException(WireError, "write failed on tw-sync/1 stream")
    off += wrote

proc writeFrame*(ch: WireChannel; msg: JsonNode) =
  let payload = $msg
  if payload.len == 0 or payload.len > MaxFrameBytes:
    raise newException(WireError, "invalid outgoing frame size: " & $payload.len)
  var header = newString(4)
  let n = uint32(payload.len)
  header[0] = char((n shr 24) and 0xff'u32)
  header[1] = char((n shr 16) and 0xff'u32)
  header[2] = char((n shr 8) and 0xff'u32)
  header[3] = char(n and 0xff'u32)
  writeAll(ch, header)
  writeAll(ch, payload)

proc readFrame*(ch: WireChannel): JsonNode =
  var header: string
  readExact(ch, header, 4)
  let length = (uint32(byte(header[0])) shl 24) or
               (uint32(byte(header[1])) shl 16) or
               (uint32(byte(header[2])) shl 8) or
               uint32(byte(header[3]))
  if length == 0 or int(length) > MaxFrameBytes:
    raise newException(WireError, "invalid incoming frame length: " & $length)
  var payload: string
  readExact(ch, payload, int(length))
  try:
    result = parseJson(payload)
  except JsonParsingError as err:
    raise newException(WireError, "invalid JSON frame: " & err.msg)
