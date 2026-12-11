## Join-semilattice Stamp and Range-Based Set Reconciliation (RBSR) for `tw-sync/1`.

import std/[algorithm, strutils, tables]

import ./sha256

const
  LeafLimit* = 32
  MaxRevision* = 1'u64 shl 53

type
  Stamp* = object
    rev*: uint64
    del*: bool
    tie*: array[16, byte]

  Verdict* = enum
    vAgreed
    vOurs
    vTheirs

  StampItem* = object
    id*: string
    stamp*: Stamp

  RangeFp* = object
    lo*: string
    hi*: string
    count*: uint64
    fp*: array[16, byte]

  RangeReplyKind* = enum
    rrMatch
    rrSplit
    rrItems

  RangeReply* = object
    kind*: RangeReplyKind
    ranges*: seq[RangeFp]
    lo*: string
    hi*: string
    items*: seq[StampItem]

proc hex16*(bytes: array[16, byte]): string =
  toHexLower(bytes)

proc unhex16*(s: string; dst: var array[16, byte]): bool =
  if s.len != 32:
    return false
  for i in 0 ..< 16:
    try:
      dst[i] = byte(parseHexInt(s[i * 2 .. i * 2 + 1]))
    except ValueError:
      return false
  true

proc tieFromContent*(content: string): array[16, byte] =
  let d = sha256String(content)
  for i in 0 ..< 16:
    result[i] = d[i]

proc winsOver*(a, b: Stamp): bool =
  if a.rev != b.rev:
    return a.rev > b.rev
  if a.del != b.del:
    return a.del and not b.del
  for i in 0 ..< 16:
    if a.tie[i] != b.tie[i]:
      return a.tie[i] > b.tie[i]
  false

proc settle*(hasOurs: bool; ours: Stamp; hasTheirs: bool;
    theirs: Stamp): Verdict =
  if not hasOurs and not hasTheirs:
    return vAgreed
  if hasOurs and not hasTheirs:
    return vOurs
  if not hasOurs and hasTheirs:
    return vTheirs
  if ours == theirs:
    return vAgreed
  if theirs.winsOver(ours):
    return vTheirs
  vOurs

proc itemFp*(id: string; stamp: Stamp): array[16, byte] =
  var buf = newSeqOfCap[byte](id.len + 1 + 8 + 1 + 16)
  for ch in id:
    buf.add(byte(ch))
  buf.add(0'u8)
  for shift in countdown(56, 0, 8):
    buf.add(byte((stamp.rev shr shift) and 0xff'u64))
  buf.add(if stamp.del: 1'u8 else: 0'u8)
  for b in stamp.tie:
    buf.add(b)
  let digest = sha256Bytes(buf)
  for i in 0 ..< 16:
    result[i] = digest[i]

proc lowerBound(items: seq[StampItem]; target: string): int =
  var lo = 0
  var hi = items.len
  while lo < hi:
    let mid = (lo + hi) shr 1
    if items[mid].id < target:
      lo = mid + 1
    else:
      hi = mid
  lo

proc sliceBounds*(items: seq[StampItem]; lo, hi: string): (int, int) =
  let startIdx = if lo.len == 0: 0 else: lowerBound(items, lo)
  let endIdx = if hi.len == 0: items.len else: lowerBound(items, hi)
  if startIdx >= endIdx:
    return (0, 0)
  (startIdx, endIdx)

proc rangeFp*(items: seq[StampItem]; lo, hi: string): RangeFp =
  let (s, e) = sliceBounds(items, lo, hi)
  result.lo = lo
  result.hi = hi
  result.count = uint64(e - s)
  for i in s ..< e:
    let f = itemFp(items[i].id, items[i].stamp)
    for k in 0 ..< 16:
      result.fp[k] = result.fp[k] xor f[k]

proc answerRange*(items: seq[StampItem]; remote: RangeFp): RangeReply =
  let local = rangeFp(items, remote.lo, remote.hi)
  if local.count == remote.count and local.fp == remote.fp:
    return RangeReply(kind: rrMatch)
  let (s, e) = sliceBounds(items, remote.lo, remote.hi)
  let count = e - s
  if count <= LeafLimit or remote.count <= uint64(LeafLimit):
    var outItems = newSeqOfCap[StampItem](count)
    for i in s ..< e:
      outItems.add(items[i])
    return RangeReply(kind: rrItems, lo: remote.lo, hi: remote.hi,
        items: outItems)
  let mid = s + (count div 2)
  let pivot = items[mid].id
  let left = rangeFp(items, remote.lo, pivot)
  let right = rangeFp(items, pivot, remote.hi)
  RangeReply(kind: rrSplit, ranges: @[left, right])

proc settleLeaf*(localItems: seq[StampItem]; lo, hi: string;
    remoteItems: seq[StampItem]): tuple[push, want: seq[string]] =
  var localMap = initTable[string, Stamp]()
  let (s, e) = sliceBounds(localItems, lo, hi)
  for i in s ..< e:
    localMap[localItems[i].id] = localItems[i].stamp
  var remoteMap = initTable[string, Stamp]()
  for it in remoteItems:
    remoteMap[it.id] = it.stamp

  var allIds: seq[string]
  for k in localMap.keys:
    allIds.add(k)
  for k in remoteMap.keys:
    if k notin localMap:
      allIds.add(k)
  allIds.sort()

  for id in allIds:
    let hasL = id in localMap
    let hasR = id in remoteMap
    let stL = if hasL: localMap[id] else: Stamp()
    let stR = if hasR: remoteMap[id] else: Stamp()
    case settle(hasL, stL, hasR, stR)
    of vAgreed: discard
    of vOurs: result.push.add(id)
    of vTheirs: result.want.add(id)
