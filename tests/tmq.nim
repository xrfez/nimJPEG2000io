## Regression checks for Annex C. Removing start's span checks, BYTEIN's bounds
## or marker checks, either FF00 addition, or a DECODE or RENORMD condition
## breaks these checks.

import std/[assertions, random]
import nimJPEG2000io/[mq, tables, types]

const
  WorkedBytes = [0x01'u8, 0x8F, 0x0D, 0xC8, 0x75, 0x5D]
  # T.800 Table J.22, including the four decisions on its continuation page.
  WorkedDecisions = [
    (17, 1),
    (18, 1),
    (18, 1),
    (9, 1),
    (3, 0),
    (3, 1),
    (10, 0),
    (3, 1),
    (10, 0),
    (15, 0),
    (0, 1),
    (9, 1),
    (4, 1),
    (10, 0),
    (15, 1),
    (15, 0),
    (15, 1),
    (16, 0),
    (15, 0),
    (16, 0),
    (16, 1),
    (16, 1),
    (16, 0),
    (16, 0),
    (16, 1),
    (16, 1),
    (16, 1),
    (16, 0),
    (16, 1),
    (16, 0),
    (16, 0),
    (16, 0),
    (16, 0),
    (16, 1),
  ]

proc openSegment(mq: var Mq, data: openArray[byte]) =
  doAssert mq.start(data, Span(len: int64(data.len))) == j2Ok

block workedExample:
  var mq: Mq
  mq.resetContexts()
  mq.openSegment(WorkedBytes)
  for i, pair in WorkedDecisions:
    let (context, bit) = pair
    doAssert ord(mq.decision(MqContext(context))) == bit, "J.22 decision " & $(i + 1)

proc checkUniform(data: openArray[byte], expected, name: string) =
  var mq: Mq
  mq.resetContexts()
  mq.openSegment(data)
  for i, bit in expected:
    doAssert mq.decision(UniformContext) == (bit == '1'), name & " decision " & $(i + 1)

block byteIn:
  # C.3.4 and D.4.1 traces with Qe fixed at 0x5601.
  const ones = "11111010000000110000101111011111"
  checkUniform([], ones, "empty segment")
  checkUniform([0x00'u8], "01111111010000010111111100111101", "one byte")
  checkUniform([0xFF'u8], ones, "trailing FF")
  checkUniform([0xFF'u8, 0x8F, 0x13], "11111010011000011011000101110111", "FF 8F")
  checkUniform([0xFF'u8, 0x90, 0x13], ones, "FF 90")

block padding:
  var bounded, marked: Mq
  for n in 0 .. WorkedBytes.len:
    var explicitMarker = newSeq[byte](n + 2)
    for i in 0 ..< n:
      explicitMarker[i] = WorkedBytes[i]
    explicitMarker[n] = 0xFF
    explicitMarker[n + 1] = 0x90
    bounded.resetContexts()
    marked.resetContexts()
    doAssert bounded.start(WorkedBytes, Span(len: int64(n))) == j2Ok
    marked.openSegment(explicitMarker)
    # The full-length prefix also reaches the physical end under ASan.
    for i in 0 ..< 20_000:
      let context = MqContext(i mod InitialMqStates.len)
      doAssert bounded.decision(context) == marked.decision(context),
        "padding after prefix " & $n & ", decision " & $(i + 1)

block subSpan:
  var mq, reference: Mq
  let data = [0xFF'u8, 0x00, 0x00]
  let oneByte = [0x00'u8]
  mq.resetContexts()
  reference.resetContexts()
  doAssert mq.start(data, Span(offset: 1, len: 1)) == j2Ok
  reference.openSegment(oneByte)
  doAssert mq.start(data, Span(offset: -1, len: 1)) == j2InvalidRequest,
    "negative span offset"
  doAssert mq.start(data, Span(len: -1)) == j2InvalidRequest, "negative span length"
  doAssert mq.start(data, Span(offset: 2, len: 2)) == j2CutData, "span beyond buffer"
  doAssert mq.start(data, Span(offset: high(int64), len: 1)) == j2CutData,
    "span offset at int64 limit"
  for i in 0 ..< 128:
    doAssert mq.decision(UniformContext) == reference.decision(UniformContext),
      "bounded subspan or failed start changed decision " & $(i + 1)
  doAssert mq.start(data, Span(offset: int64(data.len))) == j2Ok
  reference.openSegment([])
  for i in 0 ..< 128:
    doAssert mq.decision(UniformContext) == reference.decision(UniformContext),
      "empty subspan at buffer end, decision " & $(i + 1)

type Encoder = object
  interval, code: uint32
  bits: int
  output: seq[byte]
  states: array[MqContext, uint8]
  mps: array[MqContext, bool]

proc resetContexts(enc: var Encoder) =
  enc.states = InitialMqStates
  enc.mps = default(typeof(enc.mps))

proc start(enc: var Encoder) =
  # C.2.8: the byte before the first output is a dummy carry destination.
  enc.interval = 0x8000
  enc.code = 0
  enc.bits = 12
  enc.output = @[0'u8]

proc byteOut(enc: var Encoder) =
  # C.2.7: propagate a carry before deciding how many bits fit in the next byte.
  if enc.output[^1] != 0xFF and enc.code >= 0x08000000:
    inc enc.output[^1]
    enc.code = enc.code and 0x07FFFFFF
  if enc.output[^1] == 0xFF:
    enc.output.add byte(enc.code shr 20)
    enc.code = enc.code and 0x000FFFFF
    enc.bits = 7
  else:
    enc.output.add byte(enc.code shr 19)
    enc.code = enc.code and 0x0007FFFF
    enc.bits = 8

proc encode(enc: var Encoder, context: MqContext, bit: bool) =
  # C.2.4–C.2.6: code in the smaller interval for an LPS and normalize.
  let state = MqStates[enc.states[context]]
  let qe = uint32(state.qe)
  enc.interval -= qe
  if bit == enc.mps[context]:
    if enc.interval >= 0x8000:
      enc.code += qe
    else:
      if enc.interval < qe:
        enc.interval = qe
      else:
        enc.code += qe
      enc.states[context] = state.nextMps
  else:
    if enc.interval < qe:
      enc.code += qe
    else:
      enc.interval = qe
    if state.switchMps:
      enc.mps[context] = bit
    enc.states[context] = state.nextLps
  while enc.interval < 0x8000:
    enc.interval = enc.interval shl 1
    enc.code = enc.code shl 1
    dec enc.bits
    if enc.bits == 0:
      enc.byteOut()

proc finish(enc: var Encoder): seq[byte] =
  # C.2.9: choose a point in the final interval with an all-ones suffix.
  let upper = enc.code + enc.interval
  enc.code = enc.code or 0xFFFF
  if enc.code >= upper:
    enc.code -= 0x8000
  for _ in 1 .. 2:
    enc.code = enc.code shl enc.bits
    enc.byteOut()
  if enc.output[^1] == 0xFF:
    enc.output.setLen(enc.output.len - 1)
  result = enc.output[1 ..^ 1]

block roundTrip:
  var rng = initRand(20261224)
  var enc: Encoder
  var mq: Mq
  enc.resetContexts()
  mq.resetContexts()
  # Start a second segment with the adapted contexts. Reset within each
  # segment as well, where the statistics change but the registers must survive.
  for segment in 0 ..< 2:
    var contexts: array[5_000, MqContext]
    var bits: array[5_000, bool]
    enc.start()
    for i in 0 ..< contexts.len:
      if i == 2_500:
        enc.resetContexts()
      contexts[i] = MqContext(rng.rand(18))
      let percent =
        if i < 1_000:
          3
        elif i < 2_500:
          97
        else:
          50
      bits[i] = rng.rand(99) < percent
      enc.encode(contexts[i], bits[i])
    let data = enc.finish()
    mq.openSegment(data)
    for i, context in contexts:
      if i == 2_500:
        mq.resetContexts()
      doAssert mq.decision(context) == bits[i],
        "round trip segment " & $(segment + 1) & ", decision " & $(i + 1)
