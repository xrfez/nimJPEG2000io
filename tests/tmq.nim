## Regression checks for Annex C. Removing start's span checks, BYTEIN's bounds
## or marker checks, either FF00 addition, or a DECODE or RENORMD condition
## breaks these checks. With the refill loop disabled, the J.22 example fails at decision 14.
## The state sweep fails with a changed packed Qe, a missing MPS switch on an LPS,
## the lower interval skipped, or the upper interval renormalized on every decision.
## `newDecoderIsReady` fails when the contexts of `Mq()` start in state 0.

import std/[assertions, random]
import ./mqencoder

# Set the decoder registers directly to exercise states and MPS values that no segment reaches.
include ../src/nimJPEG2000io/mq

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

type DecisionTrace = object
  bit, mps: bool
  state: int
  interval, code: uint32
  bits: int32

func referenceDecision(before: DecisionTrace): DecisionTrace =
  # T.800 Figures C.15–C.20 and Table C.2, with BYTEIN at the end of a segment.
  result = before
  let row = MqStates[before.state]
  let qe = uint32(row.qe)
  result.interval -= qe
  var lps = false
  if result.code shr 16 < qe:
    lps = result.interval >= qe
    result.interval = qe
  else:
    result.code -= qe shl 16
    lps = result.interval < qe
  if result.interval < 0x8000:
    if lps:
      result.bit = not before.mps
      result.state = int(row.nextLps)
      if row.switchMps:
        result.mps = result.bit
    else:
      result.state = int(row.nextMps)
    while result.interval < 0x8000:
      if result.bits == 0:
        result.code += 0xFF00
        result.bits = 8
      result.interval = result.interval shl 1
      result.code = result.code shl 1
      dec result.bits

block decisionsInEveryState:
  const Context = MqContext(7)
  var mq: Mq
  mq.openSegment([])
  for state, row in MqStates:
    for mps in [false, true]:
      # The smaller initial A can exchange the symbols, the larger can avoid RENORMD.
      for interval in [0x8000'u32, 0xFFFF'u32]:
        for highCode in [uint32(row.qe) - 1, uint32(row.qe)]:
          let code = (highCode shl 16) or 0x8000
          let expected = referenceDecision(
            DecisionTrace(
              bit: mps, mps: mps, state: state, interval: interval, code: code, bits: 1
            )
          )
          let label =
            "state " & $state & ", MPS " & $ord(mps) & ", A " & $interval & ", Chigh " &
            $highCode
          mq.states[Context] = Estimates[2 * state + ord(mps)]
          mq.interval = interval
          mq.code = code
          mq.bits = 1
          doAssert mq.decision(Context) == expected.bit, "symbol for " & label
          let next = mq.states[Context]
          let nextRow = MqStates[expected.state]
          doAssert (next.nextMps and 1) == uint8(expected.mps), "next MPS for " & label
          doAssert next.qe == nextRow.qe and next.nextMps shr 1 == nextRow.nextMps and
            next.nextLps shr 1 == nextRow.nextLps, "next probability state for " & label
          doAssert mq.interval == expected.interval and mq.code == expected.code and
            mq.bits == expected.bits, "registers for " & label

block workedExample:
  var mq: Mq
  mq.resetContexts()
  mq.openSegment(WorkedBytes)
  for i, pair in WorkedDecisions:
    let (context, bit) = pair
    doAssert ord(mq.decision(MqContext(context))) == bit, "J.22 decision " & $(i + 1)

block newDecoderIsReady:
  var mq = Mq()
  mq.openSegment(WorkedBytes)
  for i, (context, bit) in WorkedDecisions:
    doAssert ord(mq.decision(MqContext(context))) == bit, "decision " & $(i + 1)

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
