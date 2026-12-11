## Pure-Nim SHA-512 and RFC 8032 Ed25519 signing and verification (zero C deps).

const
  Sha512K: array[80, uint64] = [
    0x428a2f98d728ae22'u64, 0x7137449123ef65cd'u64, 0xb5c0fbcfec4d3b2f'u64,
    0xe9b5dba58189dbbc'u64,
    0x3956c25bf348b538'u64, 0x59f111f1b605d019'u64, 0x923f82a4af194f9b'u64,
    0xab1c5ed5da6d8118'u64,
    0xd807aa98a3030242'u64, 0x12835b0145706fbe'u64, 0x243185be4ee4b28c'u64,
    0x550c7dc3d5ffb4e2'u64,
    0x72be5d74f27b896f'u64, 0x80deb1fe3b1696b1'u64, 0x9bdc06a725c71235'u64,
    0xc19bf174cf692694'u64,
    0xe49b69c19ef14ad2'u64, 0xefbe4786384f25e3'u64, 0x0fc19dc68b8cd5b5'u64,
    0x240ca1cc77ac9c65'u64,
    0x2de92c6f592b0275'u64, 0x4a7484aa6ea6e483'u64, 0x5cb0a9dcbd41fbd4'u64,
    0x76f988da831153b5'u64,
    0x983e5152ee66dfab'u64, 0xa831c66d2db43210'u64, 0xb00327c898fb213f'u64,
    0xbf597fc7beef0ee4'u64,
    0xc6e00bf33da88fc2'u64, 0xd5a79147930aa725'u64, 0x06ca6351e003826f'u64,
    0x142929670a0e6e70'u64,
    0x27b70a8546d22ffc'u64, 0x2e1b21385c26c926'u64, 0x4d2c6dfc5ac42aed'u64,
    0x53380d139d95b3df'u64,
    0x650a73548baf63de'u64, 0x766a0abb3c77b2a8'u64, 0x81c2c92e47edaee6'u64,
    0x92722c851482353b'u64,
    0xa2bfe8a14cf10364'u64, 0xa81a664bbc423001'u64, 0xc24b8b70d0f89791'u64,
    0xc76c51a30654be30'u64,
    0xd192e819d6ef5218'u64, 0xd69906245565a910'u64, 0xf40e35855771202a'u64,
    0x106aa07032bbd1b8'u64,
    0x19a4c116b8d2d0c8'u64, 0x1e376c085141ab53'u64, 0x2748774cdf8eeb99'u64,
    0x34b0bcb5e19b48a8'u64,
    0x391c0cb3c5c95a63'u64, 0x4ed8aa4ae3418acb'u64, 0x5b9cca4f7763e373'u64,
    0x682e6ff3d6b2b8a3'u64,
    0x748f82ee5defb2fc'u64, 0x78a5636f43172f60'u64, 0x84c87814a1f0ab72'u64,
    0x8cc702081a6439ec'u64,
    0x90befffa23631e28'u64, 0xa4506cebde82bde9'u64, 0xbef9a3f7b2c67915'u64,
    0xc67178f2e372532b'u64,
    0xca273eceea26619c'u64, 0xd186b8c721c0c207'u64, 0xeada7dd6cde0eb1e'u64,
    0xf57d4f7fee6ed178'u64,
    0x06f067aa72176fba'u64, 0x0a637dc5a2c898a6'u64, 0x113f9804bef90dae'u64,
    0x1b710b35131c471b'u64,
    0x28db77f523047d84'u64, 0x32caab7b40c72493'u64, 0x3c9ebe0a15c9bebc'u64,
    0x431d67c49c100d4c'u64,
    0x4cc5d4becb3e42b6'u64, 0x597f299cfc657e2a'u64, 0x5fcb6fab3ad6faec'u64,
    0x6c44198c4a475817'u64,
  ]

proc rotr64(x: uint64; n: uint64): uint64 {.inline.} =
  (x shr n) or (x shl (64'u64 - n))

proc sha512Bytes*(data: openArray[byte]): array[64, byte] =
  var h: array[8, uint64] = [
    0x6a09e667f3bcc908'u64, 0xbb67ae8584caa73b'u64,
    0x3c6ef372fe94f82b'u64, 0xa54ff53a5f1d36f1'u64,
    0x510e527fade682d1'u64, 0x9b05688c2b3e6c1f'u64,
    0x1f83d9abfb41bd6b'u64, 0x5be0cd19137e2179'u64,
  ]
  let bitLen = uint64(data.len) * 8'u64
  var msg = newSeq[byte](data.len + 1)
  for i in 0 ..< data.len:
    msg[i] = data[i]
  msg[data.len] = 0x80'u8
  while (msg.len mod 128) != 112:
    msg.add(0'u8)
  for _ in 0 ..< 8:
    msg.add(0'u8)
  for i in countdown(7, 0):
    msg.add(byte((bitLen shr uint64(i * 8)) and 0xff'u64))

  var w: array[80, uint64]
  var off = 0
  while off < msg.len:
    for i in 0 ..< 16:
      let j = off + i * 8
      w[i] = (uint64(msg[j]) shl 56) or (uint64(msg[j + 1]) shl 48) or
             (uint64(msg[j + 2]) shl 40) or (uint64(msg[j + 3]) shl 32) or
             (uint64(msg[j + 4]) shl 24) or (uint64(msg[j + 5]) shl 16) or
             (uint64(msg[j + 6]) shl 8) or uint64(msg[j + 7])
    for i in 16 ..< 80:
      let s0 = rotr64(w[i - 15], 1) xor rotr64(w[i - 15], 8) xor (w[i - 15] shr 7)
      let s1 = rotr64(w[i - 2], 19) xor rotr64(w[i - 2], 61) xor (w[i - 2] shr 6)
      w[i] = w[i - 16] + s0 + w[i - 7] + s1

    var a = h[0]
    var b = h[1]
    var c = h[2]
    var d = h[3]
    var e = h[4]
    var f = h[5]
    var g = h[6]
    var hh = h[7]
    for i in 0 ..< 80:
      let S1 = rotr64(e, 14) xor rotr64(e, 18) xor rotr64(e, 41)
      let ch = (e and f) xor ((not e) and g)
      let t1 = hh + S1 + ch + Sha512K[i] + w[i]
      let S0 = rotr64(a, 28) xor rotr64(a, 34) xor rotr64(a, 39)
      let maj = (a and b) xor (a and c) xor (b and c)
      let t2 = S0 + maj
      hh = g
      g = f
      f = e
      e = d + t1
      d = c
      c = b
      b = a
      a = t1 + t2

    h[0] += a
    h[1] += b
    h[2] += c
    h[3] += d
    h[4] += e
    h[5] += f
    h[6] += g
    h[7] += hh
    off += 128

  for i in 0 ..< 8:
    for j in 0 ..< 8:
      result[i * 8 + j] = byte((h[i] shr uint64((7 - j) * 8)) and 0xff'u64)

type
  Gf = array[16, int64]
  Point = array[4, Gf]

const
  Gf0: Gf = [0'i64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  Gf1: Gf = [1'i64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
  Dconst: Gf = [
    0x78a3'i64, 0x1359, 0x4dca, 0x75eb, 0xd8ab, 0x4141, 0x0a4d, 0x0070,
    0xe898, 0x7779, 0x4079, 0x8cc7, 0xfe73, 0x2b6f, 0x6cee, 0x5203,
  ]
  D2const: Gf = [
    0xf159'i64, 0x26b2, 0x9b94, 0xebd6, 0xb156, 0x8283, 0x149a, 0x00e0,
    0xd130, 0xeef3, 0x80f2, 0x198e, 0xfce7, 0x56df, 0xd9dc, 0x2406,
  ]
  Xconst: Gf = [
    0xd51a'i64, 0x8f25, 0x2d60, 0xc956, 0xa7b2, 0x9525, 0xc760, 0x692c,
    0xdc5c, 0xfdd6, 0xe231, 0xc0a4, 0x53fe, 0xcd6e, 0x36d3, 0x2169,
  ]
  Yconst: Gf = [
    0x6658'i64, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666,
    0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666,
  ]
  Iconst: Gf = [
    0xa0b0'i64, 0x4a0e, 0x1b27, 0xc4ee, 0xe478, 0xad2f, 0x1806, 0x2f43,
    0xd7a7, 0x3dfb, 0x0099, 0x2b4d, 0xdf0b, 0x4fc1, 0x2480, 0x2b83,
  ]
  Lorder: array[32, byte] = [
    0xed'u8, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58, 0xd6, 0x9c, 0xf7, 0xa2,
    0xde, 0xf9, 0xde, 0x14,
    0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x10,
  ]

proc car25519(o: var Gf) =
  for i in 0 ..< 16:
    o[i] += 1'i64 shl 16
    let c = ashr(o[i], 16)
    if i < 15:
      o[i + 1] += c - 1
    else:
      o[0] += (c - 1) * 38
    o[i] -= c shl 16

proc sel25519(p, q: var Gf; b: int64) =
  let c = not (b - 1)
  for i in 0 ..< 16:
    let t = c and (p[i] xor q[i])
    p[i] = p[i] xor t
    q[i] = q[i] xor t

proc pack25519(n: Gf): array[32, byte] =
  var t = n
  car25519(t)
  car25519(t)
  car25519(t)
  var m = Gf0
  for _ in 0 ..< 2:
    m[0] = t[0] - 0xffed
    for i in 1 ..< 15:
      m[i] = t[i] - 0xffff - (ashr(m[i - 1], 16) and 1)
      m[i - 1] = m[i - 1] and 0xffff
    m[15] = t[15] - 0x7fff - (ashr(m[14], 16) and 1)
    let b = ashr(m[15], 16) and 1
    m[14] = m[14] and 0xffff
    sel25519(t, m, 1 - b)
  for i in 0 ..< 16:
    result[2 * i] = byte(t[i] and 0xff)
    result[2 * i + 1] = byte((t[i] shr 8) and 0xff)

proc unpack25519(n: array[32, byte]): Gf =
  for i in 0 ..< 16:
    result[i] = int64(n[2 * i]) + (int64(n[2 * i + 1]) shl 8)
  result[15] = result[15] and 0x7fff

proc gfAdd(x, y: Gf): Gf =
  for i in 0 ..< 16:
    result[i] = x[i] + y[i]

proc gfSub(x, y: Gf): Gf =
  for i in 0 ..< 16:
    result[i] = x[i] - y[i]

proc gfMul(x, y: Gf): Gf =
  var t: array[31, int64]
  for i in 0 ..< 16:
    for j in 0 ..< 16:
      t[i + j] += x[i] * y[j]
  for i in 0 ..< 15:
    t[i] += 38 * t[i + 16]
  for i in 0 ..< 16:
    result[i] = t[i]
  car25519(result)
  car25519(result)

proc gfSq(x: Gf): Gf {.inline.} = gfMul(x, x)

proc inv25519(i: Gf): Gf =
  var c = i
  for b in countdown(253, 0):
    c = gfSq(c)
    if b != 2 and b != 4:
      c = gfMul(c, i)
  c

proc pow2523(i: Gf): Gf =
  var c = i
  for b in countdown(250, 0):
    c = gfSq(c)
    if b != 1:
      c = gfMul(c, i)
  c

proc neq25519(x, y: Gf): bool = pack25519(x) != pack25519(y)
proc par25519(x: Gf): byte = pack25519(x)[0] and 1'u8

proc ptAdd(p: var Point; q: Point) =
  let a0 = gfSub(p[1], p[0])
  let t0 = gfSub(q[1], q[0])
  let a1 = gfMul(a0, t0)
  let b0 = gfAdd(p[0], p[1])
  let t1 = gfAdd(q[0], q[1])
  let b1 = gfMul(b0, t1)
  let c0 = gfMul(p[3], q[3])
  let c1 = gfMul(c0, D2const)
  let d0 = gfMul(p[2], q[2])
  let d1 = gfAdd(d0, d0)
  let e = gfSub(b1, a1)
  let f = gfSub(d1, c1)
  let g = gfAdd(d1, c1)
  let h = gfAdd(b1, a1)
  p[0] = gfMul(e, f)
  p[1] = gfMul(h, g)
  p[2] = gfMul(g, f)
  p[3] = gfMul(e, h)

proc cswap(p, q: var Point; b: int64) =
  for i in 0 ..< 4:
    sel25519(p[i], q[i], b)

proc packPoint(p: Point): array[32, byte] =
  let zi = inv25519(p[2])
  let tx = gfMul(p[0], zi)
  let ty = gfMul(p[1], zi)
  result = pack25519(ty)
  result[31] = result[31] xor (par25519(tx) shl 7)

proc scalarmult(qIn: Point; s: array[32, byte]): Point =
  var p: Point = [Gf0, Gf1, Gf1, Gf0]
  var q = qIn
  for i in countdown(255, 0):
    let b = int64((s[i shr 3] shr (i and 7)) and 1'u8)
    cswap(p, q, b)
    ptAdd(q, p)
    let pc = p
    ptAdd(p, pc)
    cswap(p, q, b)
  p

proc scalarbase(s: array[32, byte]): Point =
  let q: Point = [Xconst, Yconst, Gf1, gfMul(Xconst, Yconst)]
  scalarmult(q, s)

proc unpackneg(p: array[32, byte]; outPt: var Point): bool =
  let y = unpack25519(p)
  var num = gfSq(y)
  var den = gfMul(num, Dconst)
  num = gfSub(num, Gf1)
  den = gfAdd(den, Gf1)
  let den2 = gfSq(den)
  let den4 = gfSq(den2)
  let den6 = gfMul(den2, den4)
  var t = gfMul(den6, num)
  t = gfMul(t, den)
  t = pow2523(t)
  t = gfMul(t, num)
  t = gfMul(t, den)
  t = gfMul(t, den)
  var x = gfMul(t, den)
  var chk = gfMul(gfSq(x), den)
  if neq25519(chk, num):
    x = gfMul(x, Iconst)
  chk = gfMul(gfSq(x), den)
  if neq25519(chk, num):
    return false
  if par25519(x) == (p[31] shr 7):
    x = gfSub(Gf0, x)
  outPt = [x, y, Gf1, gfMul(x, y)]
  true

proc modL(x: var array[64, int64]): array[32, byte] =
  for i in countdown(63, 32):
    var carry = 0'i64
    for j in (i - 32) ..< (i - 12):
      x[j] += carry - 16 * x[i] * int64(Lorder[j - (i - 32)])
      carry = ashr(x[j] + 128, 8)
      x[j] -= carry shl 8
    x[i - 12] += carry
    x[i] = 0
  var carry = 0'i64
  for j in 0 ..< 32:
    x[j] += carry - ashr(x[31], 4) * int64(Lorder[j])
    carry = ashr(x[j], 8)
    x[j] = x[j] and 255
  for j in 0 ..< 32:
    x[j] -= carry * int64(Lorder[j])
  for i in 0 ..< 32:
    if i < 31:
      x[i + 1] += ashr(x[i], 8)
    result[i] = byte(x[i] and 255)

proc reduceScalar(h: array[64, byte]): array[32, byte] =
  var x: array[64, int64]
  for i in 0 ..< 64:
    x[i] = int64(h[i])
  modL(x)

proc scalarLtL(s: array[32, byte]): bool =
  for i in countdown(31, 0):
    if s[i] < Lorder[i]:
      return true
    if s[i] > Lorder[i]:
      return false
  false

proc clampScalar(h: var array[32, byte]) =
  h[0] = h[0] and 248'u8
  h[31] = (h[31] and 127'u8) or 64'u8

proc ed25519PublicFromSeed*(seed: array[32, byte]): array[32, byte] =
  let d = sha512Bytes(seed)
  var aScalar: array[32, byte]
  for i in 0 ..< 32:
    aScalar[i] = d[i]
  clampScalar(aScalar)
  packPoint(scalarbase(aScalar))

proc ed25519Sign*(seed: array[32, byte]; msg: openArray[byte]): array[64, byte] =
  let d = sha512Bytes(seed)
  var aScalar: array[32, byte]
  for i in 0 ..< 32:
    aScalar[i] = d[i]
  clampScalar(aScalar)
  let pk = packPoint(scalarbase(aScalar))

  var rIn = newSeq[byte](32 + msg.len)
  for i in 0 ..< 32:
    rIn[i] = d[32 + i]
  for i in 0 ..< msg.len:
    rIn[32 + i] = msg[i]
  let r = reduceScalar(sha512Bytes(rIn))
  let rEnc = packPoint(scalarbase(r))

  var kIn = newSeq[byte](64 + msg.len)
  for i in 0 ..< 32:
    kIn[i] = rEnc[i]
    kIn[32 + i] = pk[i]
  for i in 0 ..< msg.len:
    kIn[64 + i] = msg[i]
  let k = reduceScalar(sha512Bytes(kIn))

  var x: array[64, int64]
  for i in 0 ..< 32:
    x[i] = int64(r[i])
  for i in 0 ..< 32:
    for j in 0 ..< 32:
      x[i + j] += int64(k[i]) * int64(aScalar[j])
  let sEnc = modL(x)

  for i in 0 ..< 32:
    result[i] = rEnc[i]
    result[32 + i] = sEnc[i]

proc ed25519Verify*(pk: array[32, byte]; msg: openArray[byte];
    sig: array[64, byte]): bool =
  var rBytes, sBytes: array[32, byte]
  for i in 0 ..< 32:
    rBytes[i] = sig[i]
    sBytes[i] = sig[32 + i]
  if not scalarLtL(sBytes):
    return false
  var negA: Point
  if not unpackneg(pk, negA):
    return false
  var kIn = newSeq[byte](64 + msg.len)
  for i in 0 ..< 32:
    kIn[i] = rBytes[i]
    kIn[32 + i] = pk[i]
  for i in 0 ..< msg.len:
    kIn[64 + i] = msg[i]
  let k = reduceScalar(sha512Bytes(kIn))
  var rCheck = scalarmult(negA, k)
  ptAdd(rCheck, scalarbase(sBytes))
  packPoint(rCheck) == rBytes

proc randomBytes*(n: int): seq[byte] =
  result = newSeq[byte](n)
  let f = open("/dev/urandom", fmRead)
  defer: f.close()
  let got = f.readBytes(result, 0, n)
  if got != n:
    raise newException(IOError, "short read from /dev/urandom")
