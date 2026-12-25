## Checks the coding passes (T.800 Annex D) against the worked example J.10 and against an
## encoder that runs the annex forwards, coefficient by coefficient and without packed flags.
## Seen to fail before the module was there, and with each condition of a pass, each refused
## style, each charge and the clearing of the flags taken out alone. With a line of words left
## out of `FlagBytes`, `memory_of_a_block` fails.
## For passes that are terminated one by one: seen to fail with no new start for a pass, with
## the contexts reset at each start and with the data read for a block that was joined in the
## storage (`small_blocks_come_back`), and with each condition on the list of segments taken
## out alone (`segments_that_do_not_fit`). `a_segment_wiped_out` fails when a pass with an empty
## segment goes on with the decoder of the pass before it.

import std/[assertions, bitops, random, sequtils]
import nimJPEG2000io/[budget, coding, passes, segments, tables, types]
import ./mqencoder

const
  Ample = high(int64)
  Bands = [LL, HL, LH, HH]
  EachPass = Style(coding: CodingParams(blockFlags: {flagTerminateAll}))

type
  Source = object ## A block to encode: signed coefficients, row by row.
    width, height: int
    band: SubBand
    values: seq[int64]

  Encoded = object
    segments: seq[seq[byte]] ## One for the block, or one a pass if each is terminated.
    known: seq[seq[uint16]]
      ## For each pass count from zero, how many of the coded planes each coefficient has.

  BlockEncoder = object
    ## One flag a coefficient. A decoder's packed flags must agree with it.
    source: Source
    mq: Encoder
    significant, visited, refined: seq[bool]
    known: seq[uint16]

  Bench = object
    ## What a decoder keeps from block to block, so that every test uses it again.
    budget: Budget
    scratch: BlockScratch
    coeff: Coeff

# The encoder.

func side(enc: BlockEncoder, x, y: int): int =
  ## 1 or -1 for a significant coefficient by its sign, 0 for another or outside the block.
  if x in 0 ..< enc.source.width and y in 0 ..< enc.source.height:
    let i = y * enc.source.width + x
    if enc.significant[i]:
      result = if enc.source.values[i] < 0: -1 else: 1

func neighbours(enc: BlockEncoder, x, y: int): Neighbours =
  Neighbours(
    horizontal: abs(enc.side(x - 1, y)) + abs(enc.side(x + 1, y)),
    vertical: abs(enc.side(x, y - 1)) + abs(enc.side(x, y + 1)),
    diagonal:
      abs(enc.side(x - 1, y - 1)) + abs(enc.side(x + 1, y - 1)) +
      abs(enc.side(x - 1, y + 1)) + abs(enc.side(x + 1, y + 1)),
  )

func label(enc: BlockEncoder, x, y: int): int =
  enc.neighbours(x, y).context(enc.source.band)

func bitAt(enc: BlockEncoder, i, plane: int): bool =
  ((abs(enc.source.values[i]) shr plane) and 1) == 1

proc codeSign(enc: var BlockEncoder, x, y: int) =
  let
    i = y * enc.source.width + x
    c = signContext(
      signContribution(enc.side(x - 1, y), enc.side(x + 1, y)),
      signContribution(enc.side(x, y - 1), enc.side(x, y + 1)),
    )
  enc.mq.encode(c.label, (enc.source.values[i] < 0) xor c.flip)
  enc.significant[i] = true

proc codeSignificance(enc: var BlockEncoder, x, y, plane: int) =
  let
    i = y * enc.source.width + x
    bit = enc.bitAt(i, plane)
  enc.mq.encode(enc.label(x, y), bit)
  if bit:
    enc.codeSign(x, y)
  inc enc.known[i]

iterator scan(source: Source): tuple[x, y: int] =
  for top in countup(0, source.height - 1, 4):
    for x in 0 ..< source.width:
      for y in top ..< min(top + 4, source.height):
        yield (x, y)

proc propagate(enc: var BlockEncoder, plane: int) =
  for (x, y) in enc.source.scan:
    let i = y * enc.source.width + x
    if not enc.significant[i] and enc.label(x, y) != 0:
      enc.codeSignificance(x, y, plane)
      enc.visited[i] = true

proc refine(enc: var BlockEncoder, plane: int) =
  for (x, y) in enc.source.scan:
    let i = y * enc.source.width + x
    if enc.significant[i] and not enc.visited[i]:
      let context =
        refinementContext(not enc.refined[i], enc.neighbours(x, y) != Neighbours())
      enc.mq.encode(context, enc.bitAt(i, plane))
      enc.refined[i] = true
      inc enc.known[i]

func startsRun(enc: BlockEncoder, x, y: int): bool =
  result = y mod 4 == 0 and y + 4 <= enc.source.height
  if result:
    for row in y ..< y + 4:
      let i = row * enc.source.width + x
      if enc.significant[i] or enc.visited[i] or enc.label(x, row) != 0:
        return false

proc cleanUp(enc: var BlockEncoder, plane: int) =
  var done = 0 # Rows of the column that a run has settled.
  for (x, y) in enc.source.scan:
    let i = y * enc.source.width + x
    if y mod 4 == 0:
      done = 0
    if enc.startsRun(x, y):
      while done < 4 and not enc.bitAt(i + done * enc.source.width, plane):
        inc done
      enc.mq.encode(RunLengthContext, done < 4)
      for row in 0 ..< min(done + 1, 4):
        inc enc.known[i + row * enc.source.width]
      if done < 4:
        enc.mq.encode(UniformContext, (done and 2) != 0)
        enc.mq.encode(UniformContext, (done and 1) != 0)
        enc.codeSign(x, y + done)
        inc done
    if y mod 4 >= done:
      if not enc.significant[i] and not enc.visited[i]:
        enc.codeSignificance(x, y, plane)
    enc.visited[i] = false

proc endPass(enc: var BlockEncoder, style: Style, encoded: var Encoded) =
  encoded.known.add enc.known
  if flagTerminateAll in style.coding.blockFlags:
    encoded.segments.add enc.mq.finish()
    enc.mq.start() # The contexts stay as they are.

func bytes(encoded: Encoded): seq[byte] =
  encoded.segments.concat

proc encode(source: Source, planes: int, style = Style()): Encoded =
  ## Codes the lowest `planes` planes, all passes of them.
  let area = source.width * source.height
  var enc = BlockEncoder(
    source: source,
    significant: newSeq[bool](area),
    visited: newSeq[bool](area),
    refined: newSeq[bool](area),
    known: newSeq[uint16](area),
  )
  enc.mq.resetContexts()
  enc.mq.start()
  result.known.add enc.known
  for plane in countdown(planes - 1, 0):
    if plane < planes - 1:
      enc.propagate(plane)
      enc.endPass(style, result)
      enc.refine(plane)
      enc.endPass(style, result)
    enc.cleanUp(plane)
    enc.endPass(style, result)
  if result.segments.len == 0:
    result.segments.add enc.mq.finish()

# The blocks.

proc makeSource(
    rng: var Rand, width, height, planes: int, band: SubBand, percent: int, even: bool
): Source =
  ## `percent` of the coefficients are not zero. `even` spreads their sizes over the planes,
  ## without it most are large.
  result = Source(width: width, height: height, band: band)
  for _ in 0 ..< width * height:
    var value = 0'i64
    if rng.rand(99) < percent:
      let bits =
        if even:
          rng.rand(1 .. planes)
        else:
          planes
      value = rng.rand(1'i64 .. (1'i64 shl bits) - 1)
      if rng.rand(1) == 1:
        value = -value
    result.values.add value

proc makeSpec(source: Source, planes, zeroPlanes, passes: int): BlockSpec =
  var feature: J2kFeature
  doAssert initBlock(source.width, source.height, source.band, planes, result, feature) ==
    j2Ok
  doAssert result.setZeroPlanes(zeroPlanes) == j2Ok
  result.passes = int16(passes)

proc initBench(memory = Ample, work = Ample): Bench =
  doAssert initBudget(memory, work, 0, result.budget) == j2Ok

proc decode(
    bench: var Bench, spec: BlockSpec, data: openArray[byte], style = Style()
): J2kStatus =
  var feature: J2kFeature
  let joined = BlockBytes(span: Span(len: data.len))
  decodeBlock(
    spec, style, data, joined, bench.scratch, bench.coeff, bench.budget, feature
  )

proc joinSegments(
    spec: BlockSpec, segments: openArray[seq[byte]], data: var seq[byte]
): BlockBytes =
  ## Lays the segments of the block's passes into `data`, with bytes of something else around
  ## each, and joins them as a decoder of packets would.
  var
    budget: Budget
    list: BlockSpans
    fed = spec
  doAssert initBudget(Ample, 0, 0, budget) == j2Ok
  fed.passes = 0
  for segment in segments[0 ..< spec.passes]:
    data.add [0x5A'u8, 0xA5]
    doAssert list.add(fed, 1, Span(offset: data.len, len: segment.len), budget) == j2Ok
    data.add segment
  doAssert list.join(fed, EachPass, data, result, budget) == j2Ok

proc decodeEach(
    bench: var Bench, spec: BlockSpec, segments: openArray[seq[byte]]
): J2kStatus =
  ## Decodes a block whose passes are terminated one by one.
  var
    data: seq[byte]
    feature: J2kFeature
  let joined = spec.joinSegments(segments, data)
  decodeBlock(
    spec, EachPass, data, joined, bench.scratch, bench.coeff, bench.budget, feature
  )

proc values(coeff: Coeff): seq[int64] =
  for i in 0 ..< coeff.width * coeff.height:
    result.add (if coeff.negative[i]: -coeff.magnitude[i]
    else: coeff.magnitude[i])

proc check(
    bench: Bench, source: Source, spec: BlockSpec, encoded: Encoded, name: string
) =
  ## Each coefficient has the planes its passes gave it, and nothing below them.
  let passes = min(int(spec.passes), encoded.known.high)
  doAssert (bench.coeff.width, bench.coeff.height) == (source.width, source.height)
  for i, value in source.values:
    let
      known = int(encoded.known[passes][i]) + spec.zeroPlanes
      missing = spec.planes - known
      magnitude = (abs(value) shr missing) shl missing
      where = name & ", passes " & $passes & ", coefficient " & $i
    doAssert int(bench.coeff.known[i]) == known, where
    doAssert bench.coeff.magnitude[i] == magnitude, where
    doAssert bench.coeff.negative[i] == (value < 0 and magnitude != 0), where

block worked_example:
  # T.800 J.10.4, Tables J.22 and J.23.
  var bench = initBench()
  let
    low = Source(width: 1, height: 5, band: LL).makeSpec(9, 3, 16)
    high = Source(width: 1, height: 4, band: LH).makeSpec(10, 7, 7)
  doAssert bench.decode(low, [0x01'u8, 0x8F, 0x0D, 0xC8, 0x75, 0x5D]) == j2Ok
  doAssert bench.coeff.values == @[-26'i64, -22, -30, -32, -19]
  doAssert bench.decode(high, [0x0F'u8, 0xB1, 0x76]) == j2Ok
  doAssert bench.coeff.values == @[1'i64, 5, 1, 0]
  for i in 0 ..< 4:
    doAssert bench.coeff.known[i] == 10, "every plane is decoded, the empty ones too"

proc roundTrip(
    bench: var Bench, rng: var Rand, width, height, planes: int, band: SubBand
) =
  for (percent, even) in [(50, true), (3, true), (100, false), (0, true)]:
    let
      source = rng.makeSource(width, height, planes, band, percent, even)
      encoded = source.encode(planes)
      name =
        $width & "x" & $height & " " & $band & ", planes " & $planes & ", percent " &
        $percent
      spec = source.makeSpec(37, 37 - planes, encoded.known.high)
    doAssert encoded.known.high == maxPasses(planes)
    doAssert bench.decode(spec, encoded.bytes) == j2Ok
    bench.check(source, spec, encoded, name)
    for i in 0 ..< source.values.len:
      doAssert bench.coeff.known[i] == 37
    doAssert bench.coeff.values == source.values, name

    let terminated = source.encode(planes, EachPass)
    doAssert terminated.segments.len == maxPasses(planes)
    doAssert bench.decodeEach(spec, terminated.segments) == j2Ok
    bench.check(source, spec, terminated, "each pass, " & name)
    doAssert bench.coeff.values == source.values, "each pass, " & name

block small_blocks_come_back:
  var
    rng = initRand(20261225)
    bench = initBench()
  for (width, height) in [(1, 1), (1, 4), (4, 1), (3, 5), (4, 5), (5, 11), (17, 9)]:
    for band in Bands:
      for planes in [1, 2, 5, 9, 37]:
        bench.roundTrip(rng, width, height, planes, band)

block large_blocks_come_back:
  # 4096 columns of one row need the most flags.
  var
    rng = initRand(4)
    bench = initBench()
  for (width, height, planes) in [
    (64, 64, 9), (1024, 4, 7), (64, 64, 37), (1024, 4, 37), (4, 1024, 8), (4096, 1, 6)
  ]:
    if planes == 37:
      bench.roundTrip(rng, width, height, planes, HH)
    else:
      for band in Bands:
        bench.roundTrip(rng, width, height, planes, band)

block cut_after_each_pass:
  var
    rng = initRand(77)
    bench = initBench()
  for (width, height, planes) in [
    (1, 1, 6), (4, 5, 37), (3, 5, 9), (13, 10, 12), (64, 64, 5)
  ]:
    for band in Bands:
      let
        source = rng.makeSource(width, height, planes, band, 40, true)
        encoded = source.encode(planes)
        bytes = encoded.bytes
        terminated = source.encode(planes, EachPass)
        name = "cut " & $width & "x" & $height & " " & $band
      for passes in 0 .. encoded.known.high:
        let spec = source.makeSpec(37, 37 - planes, passes)
        doAssert bench.decode(spec, bytes) == j2Ok
        bench.check(source, spec, encoded, name)
        doAssert bench.decodeEach(spec, terminated.segments) == j2Ok
        bench.check(source, spec, terminated, "each pass, " & name)

block more_passes_than_planes:
  var
    rng = initRand(5)
    bench = initBench()
  let
    source = rng.makeSource(8, 8, 6, HL, 40, true)
    encoded = source.encode(6)
  for extra in [1, 2, 3, 100]:
    let spec = source.makeSpec(6, 0, maxPasses(6) + extra)
    doAssert bench.decode(spec, encoded.bytes) == j2Ok
    bench.check(source, spec, encoded, "extra " & $extra)
  # All planes are empty: no pass has anything to decode.
  doAssert bench.decode(source.makeSpec(6, 6, 4), encoded.bytes) == j2Ok
  for i in 0 ..< 64:
    doAssert bench.coeff.magnitude[i] == 0 and bench.coeff.known[i] == 6

block bytes_that_end_early:
  # T.800 D.4.1: ones follow the last byte, as if two bytes FF stood there.
  var
    rng = initRand(6)
    bench = initBench()
    filled = initBench()
  let
    source = rng.makeSource(16, 16, 8, LH, 50, true)
    bytes = source.encode(8).bytes
    spec = source.makeSpec(8, 0, maxPasses(8))
  for n in 0 .. bytes.len:
    doAssert bench.decode(spec, bytes.toOpenArray(0, n - 1)) == j2Ok
    doAssert filled.decode(spec, bytes[0 ..< n] & @[0xFF'u8, 0xFF]) == j2Ok
    doAssert bench.coeff == filled.coeff, "prefix " & $n
  doAssert bench.coeff.values == source.values

func topBit(magnitude: int64): int =
  ## The plane in which a coefficient became significant, -1 for none.
  if magnitude == 0:
    -1
  else:
    fastLog2(magnitude)

proc checkBefore(coeff: Coeff, source: Source, encoded: Encoded, planes, lost: int) =
  ## What the passes before `lost` decoded is right, whatever the later ones added.
  for i, value in source.values:
    let
      missing = planes - int(encoded.known[lost][i])
      expected = abs(value) shr missing
    doAssert (coeff.magnitude[i] shr missing) == expected, "lost " & $lost
    if expected != 0:
      doAssert coeff.negative[i] == (value < 0), "lost " & $lost

block a_segment_wiped_out:
  # A refinement pass changes no significance, no sign and none of their contexts. So when its
  # segment is lost, the later passes that decode those must still find in their own bytes what
  # the encoder had: the plane in which each coefficient became significant, and its sign.
  var
    rng = initRand(10)
    bench = initBench()
    filled = initBench()
    damaged = 0
  for (width, height, planes) in [(16, 16, 8), (5, 11, 6), (33, 7, 10)]:
    for band in Bands:
      let
        source = rng.makeSource(width, height, planes, band, 50, true)
        encoded = source.encode(planes, EachPass)
        spec = source.makeSpec(planes, 0, maxPasses(planes))
      for lost in 0 ..< encoded.segments.len:
        let whole = encoded.segments[lost]
        for left in [@[], whole[0 ..< whole.len div 2], newSeq[byte](whole.len)]:
          var segments = encoded.segments
          segments[lost] = left
          doAssert bench.decodeEach(spec, segments) == j2Ok
          bench.coeff.checkBefore(source, encoded, planes, lost)
          damaged += int(bench.coeff.values != source.values)
          if lost mod 3 == 2:
            for i, value in source.values:
              let where = "refinement " & $lost & ", coefficient " & $i
              doAssert topBit(bench.coeff.magnitude[i]) == topBit(abs(value)), where
              doAssert bench.coeff.negative[i] == (value < 0), where
        # T.800 D.4.1: a pass without bytes starts anew too, and finds ones.
        var segments = encoded.segments
        segments[lost] = @[]
        doAssert bench.decodeEach(spec, segments) == j2Ok
        segments[lost] = @[0xFF'u8, 0xFF]
        doAssert filled.decodeEach(spec, segments) == j2Ok
        doAssert bench.coeff == filled.coeff, "empty segment " & $lost
  doAssert damaged > 0, "a lost segment does lose something"

block any_bytes_end:
  var
    rng = initRand(8)
    bench = initBench()
  for round in 0 ..< 60:
    let
      (width, height) = [(64, 64), (7, 6), (1, 4), (30, 3)][round mod 4]
      planes = rng.rand(1 .. 37)
      zeroPlanes = rng.rand(0 ..< planes)
      source = Source(width: width, height: height, band: Bands[rng.rand(3)])
      spec = source.makeSpec(planes, zeroPlanes, maxPasses(planes - zeroPlanes))
    var bytes = newSeq[byte](rng.rand(0 .. 3000))
    for b in bytes.mitems:
      b =
        if rng.rand(9) == 0:
          0xFF'u8
        else:
          byte(rng.rand(255))
    for terminated in [false, true]:
      if terminated:
        # Passes of any length, many of them empty, take the bytes one after the other.
        var
          segments = newSeq[seq[byte]](spec.passes)
          at = 0
        for segment in segments.mitems:
          let stop = min(at + max(rng.rand(-20 .. 60), 0), bytes.len)
          segment = bytes[at ..< stop]
          at = stop
        doAssert bench.decodeEach(spec, segments) == j2Ok
      else:
        doAssert bench.decode(spec, bytes) == j2Ok
      for i in 0 ..< width * height:
        doAssert int(bench.coeff.known[i]) == planes
        doAssert bench.coeff.magnitude[i] < 1'i64 shl (planes - zeroPlanes)

block bytes_in_the_storage:
  # A block of several spans lies in the joined storage, not in the data.
  var
    rng = initRand(9)
    bench = initBench()
    feature: J2kFeature
  let
    source = rng.makeSource(10, 10, 7, HH, 50, true)
    encoded = source.encode(7)
    spec = source.makeSpec(7, 0, maxPasses(7))
    joined = BlockBytes(
      copied: true,
      span: Span(len: encoded.bytes.len),
      storage: encoded.bytes & newSeq[byte](50),
    )
  doAssert decodeBlock(
    spec, Style(), [], joined, bench.scratch, bench.coeff, bench.budget, feature
  ) == j2Ok
  doAssert bench.coeff.values == source.values

block span_outside_the_data:
  var
    bench = initBench()
    feature: J2kFeature
  let spec = Source(width: 2, height: 2).makeSpec(3, 0, 7)
  doAssert decodeBlock(
    spec,
    Style(),
    [1'u8, 2],
    BlockBytes(span: Span(offset: 1, len: 2)),
    bench.scratch,
    bench.coeff,
    bench.budget,
    feature,
  ) == j2CutData
  doAssert bench.coeff == Coeff()

block segments_that_do_not_fit:
  # Each must be refused before anything is decoded.
  let
    source = Source(width: 2, height: 2, values: @[5'i64, -3, 0, 6])
    encoded = source.encode(3, EachPass)
  var
    spec = source.makeSpec(3, 0, 7)
    data: seq[byte]
  let good = spec.joinSegments(encoded.segments, data)

  proc status(joined: BlockBytes, style = EachPass): J2kStatus =
    var
      bench = initBench()
      feature: J2kFeature
    result = decodeBlock(
      spec, style, data, joined, bench.scratch, bench.coeff, bench.budget, feature
    )
    doAssert result == j2Ok or bench.coeff == Coeff()

  doAssert status(good) == j2Ok
  doAssert status(good, Style()) == j2InvalidRequest, "joined a pass at a time"
  for count in [low(int), -1, 0, 6]:
    var joined = good
    joined.segmentCount = count
    doAssert status(joined) == j2InvalidRequest, "count " & $count
    # The default style takes only what was joined without segments.
    let expected = if count == 0: j2Ok else: j2InvalidRequest
    doAssert status(joined, Style()) == expected, "default style, count " & $count
  let last = good.span.len
  for segment in [
    Span(offset: -1, len: 1),
    Span(offset: 0, len: -1),
    Span(offset: 0, len: last + 1),
    Span(offset: last, len: 1),
    Span(offset: last + 1, len: 0),
    Span(offset: 1, len: high(int64)),
    Span(offset: high(int64), len: high(int64)),
  ]:
    var joined = good
    joined.segments[6] = segment
    doAssert status(joined) == j2InvalidRequest, $segment
    # No pass of this block needs the eighth.
    joined = good
    joined.segments[7] = segment
    doAssert status(joined) == j2Ok, $segment

  # Also for a block that claims more planes than any `initBlock` makes.
  spec.planes = 40
  spec.passes = 118
  var joined = good
  joined.segmentCount = 118
  doAssert status(joined) == j2InvalidRequest

block styles_not_built:
  proc refused(coding: CodingParams): J2kFeature =
    var bench = initBench(0, 0)
    let spec = Source(width: 2, height: 2).makeSpec(3, 0, 7)
    doAssert decodeBlock(
      spec,
      Style(coding: coding),
      [],
      BlockBytes(),
      bench.scratch,
      bench.coeff,
      bench.budget,
      result,
    ) == j2UnsupportedFeature
    doAssert result in PassesUnsupportedFeatures

  doAssert refused(CodingParams(blockFlags: {flagBypass})) == j2fBypass
  doAssert refused(CodingParams(blockFlags: {flagReset})) == j2fReset
  doAssert refused(CodingParams(blockFlags: {flagBypass, flagTerminateAll})) == j2fBypass
  doAssert refused(CodingParams(blockFlags: {flagReset, flagTerminateAll})) == j2fReset
  doAssert refused(CodingParams(blockFlags: {flagCausal})) == j2fVerticallyCausal
  doAssert refused(CodingParams(blockFlags: {flagSegmentation})) ==
    j2fSegmentationSymbols
  doAssert refused(CodingParams(blockCoder: blockHt)) == j2fHighThroughput
  doAssert refused(CodingParams(blockCoder: blockHtMixed)) == j2fHighThroughput

block predictable_termination:
  # It binds the encoder's last bytes only (T.800 D.4.2): the block decodes as any other.
  var bench = initBench()
  let
    spec = Source(width: 1, height: 4, band: LH).makeSpec(3, 0, 7)
    style = Style(coding: CodingParams(blockFlags: {flagPredictable}))
  doAssert bench.decode(spec, [0x0F'u8, 0xB1, 0x76], style) == j2Ok
  doAssert bench.coeff.values == @[1'i64, 5, 1, 0]

block memory_of_a_block:
  # A word of flags for each column of a stripe, with a border, for the longest block: one row.
  doAssert FlagBytes == (4096 + 2) * 3 * 4
  let spec = Source(width: 4, height: 5).makeSpec(6, 2, 100)
  var
    exact = initBench(memory = FlagBytes + CoeffBytes)
    short = initBench(memory = FlagBytes + CoeffBytes - 1)
  doAssert exact.decode(spec, [0x01'u8, 0x8F]) == j2Ok
  doAssert exact.budget.charge(costMemory, 1) == j2LimitReached
  doAssert short.decode(spec, [0x01'u8, 0x8F]) == j2LimitReached

block limits:
  let
    spec = Source(width: 4, height: 5).makeSpec(6, 2, 100)
    work = 4 * 5 * maxPasses(4)
  var
    bench = initBench(work = work)
    short = initBench(work = work - 1)
  doAssert bench.decode(spec, [0x01'u8, 0x8F]) == j2Ok
  doAssert bench.budget.charge(costWork, 1) == j2LimitReached, "area times passes, once"
  doAssert short.decode(spec, [0x01'u8, 0x8F]) == j2LimitReached
  doAssert short.coeff == Coeff()

  # The memory is charged once, however many blocks follow, and given back.
  var memory = 0
  while true:
    bench = initBench(memory = memory)
    if bench.decode(spec, [0x01'u8, 0x8F]) == j2Ok:
      break
    doAssert bench.coeff == Coeff()
    doAssert bench.scratch.release(bench.budget) == j2Ok, "nothing that was not charged"
    memory += 1024
  doAssert memory > 0
  for _ in 0 ..< 3:
    doAssert bench.decode(spec, [0x01'u8, 0x8F]) == j2Ok
  doAssert bench.budget.charge(costMemory, 1024) == j2LimitReached
  var other = initBench(memory = 0)
  doAssert bench.scratch.release(other.budget) == j2InvalidRequest
  doAssert bench.coeff.release(bench.budget) == j2Ok
  doAssert bench.scratch.release(bench.budget) == j2Ok
  doAssert bench.scratch.release(bench.budget) == j2Ok, "nothing is left to give back"
  doAssert bench.budget.charge(costMemory, memory) == j2Ok
