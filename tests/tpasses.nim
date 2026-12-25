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
## For raw passes: `raw_passes_come_back` fails without the bit dropped after FF and with a sign
## taken as the arithmetic coder's, `raw_segment_cut_short` with zeros after the last byte,
## `segments_of_raw_passes_that_do_not_fit` without the count of the segments, and
## `styles_not_built` when another block coder is no longer refused.
## For the styles of the contexts and of the symbols: `pictures_of_each_style` and
## `every_style_comes_back` fail without the reset, without the line below a stripe emptied (its
## significance or its signs) and without the symbols read, `causal_contexts_end_at_the_stripe`
## without that line emptied, and `wrong_segmentation_symbols` with the plane kept, one plane
## more or less dropped, a sign left on a coefficient that became zero, or `j2Ok` returned.
## `pictures_through_the_packets` fails as `pictures_of_each_style` does, and when `readPackets`
## leaves a byte out of a block.

import std/[assertions, bitops, random, sequtils]
import nimJPEG2000io/[budget, coding, passes, segments, tables, types]
import ./[blockencoder, stylepictures]

const
  Ample = high(int64)
  Bands = [LL, HL, LH, HH]
  EachPass = Style(coding: CodingParams(blockFlags: {flagTerminateAll}))
  Bypass = Style(coding: CodingParams(blockFlags: {flagBypass}))
  BypassEach = Style(coding: CodingParams(blockFlags: {flagBypass, flagTerminateAll}))
  RawStyles = [
    Bypass,
    BypassEach,
    Style(coding: CodingParams(blockFlags: {flagBypass, flagPredictable})),
    Style(
      coding: CodingParams(blockFlags: {flagBypass, flagPredictable, flagTerminateAll})
    ),
  ]

type Bench = object
  ## What a decoder keeps from block to block, so that every test uses it again.
  budget: Budget
  scratch: BlockScratch
  coeff: Coeff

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

proc joinPackets(
    spec: BlockSpec,
    segments: openArray[seq[byte]],
    style: Style,
    cuts: openArray[int],
    data: var seq[byte],
): BlockBytes =
  ## Lays the segments of the block's passes into `data`, with bytes of something else around
  ## each piece, and joins them as a decoder of packets would. A packet ends before each pass
  ## of `cuts`, in ascending order, and after the last. One that ends inside a segment takes
  ## half of the bytes left of it.
  var
    budget: Budget
    list: BlockSpans
    fed = spec
    runs: Runs
    feature: J2kFeature
    segment, at = 0 # The segment at hand, and how many of its bytes are used.
  doAssert initBudget(Ample, 0, 0, budget) == j2Ok
  fed.passes = 0
  for stop in @cuts & int(spec.passes):
    if stop > fed.passes:
      doAssert split(style, fed.passes, stop - fed.passes, runs, feature) == j2Ok
      for run in runs.list[0 ..< runs.count]:
        let left = segments[segment].len - at
        var len = left
        # The last piece of all takes the rest, also when its segment does not end there.
        if not run.ends and fed.passes + run.passes < spec.passes:
          len = left div 2
        data.add [0x5A'u8, 0xA5]
        doAssert list.add(fed, run.passes, Span(offset: data.len, len: len), budget) ==
          j2Ok
        data.add segments[segment].toOpenArray(at, at + len - 1)
        at += len
        if run.ends:
          inc segment
          at = 0
  doAssert list.join(fed, style, data, result, budget) == j2Ok

proc decodeSegments(
    bench: var Bench,
    spec: BlockSpec,
    segments: openArray[seq[byte]],
    style = EachPass,
    cuts: openArray[int] = [],
): J2kStatus =
  ## Decodes a block of several segments, brought by one packet or cut into more.
  var
    data: seq[byte]
    feature: J2kFeature
  let joined = spec.joinPackets(segments, style, cuts, data)
  decodeBlock(
    spec, style, data, joined, bench.scratch, bench.coeff, bench.budget, feature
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
    doAssert bench.decodeSegments(spec, terminated.segments) == j2Ok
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
        doAssert bench.decodeSegments(spec, terminated.segments) == j2Ok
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
          doAssert bench.decodeSegments(spec, segments) == j2Ok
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
        doAssert bench.decodeSegments(spec, segments) == j2Ok
        segments[lost] = @[0xFF'u8, 0xFF]
        doAssert filled.decodeSegments(spec, segments) == j2Ok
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
        doAssert bench.decodeSegments(spec, segments) == j2Ok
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
  let good = spec.joinPackets(encoded.segments, EachPass, [], data)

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

proc styleRoundTrip(
    bench: var Bench, source: Source, planes: int, styles: openArray[Style]
) =
  let spec = source.makeSpec(37, 37 - planes, maxPasses(planes))
  for style in styles:
    let
      encoded = source.encode(planes, style)
      name =
        $source.width & "x" & $source.height & " " & $source.band & ", planes " & $planes &
        " " & $style.coding.blockFlags
    doAssert bench.decodeSegments(spec, encoded.segments, style) == j2Ok
    bench.check(source, spec, encoded, name)
    doAssert bench.coeff.values == source.values, name

block raw_passes_come_back:
  # T.800 D.6, with and without a segment for each pass, and both ways of padding.
  var
    rng = initRand(11)
    bench = initBench()
  for (width, height) in [(1, 1), (9, 1), (5, 2), (7, 3), (3, 5), (5, 11), (17, 9)]:
    for band in Bands:
      for planes in [1, 4, 5, 6, 9, 37]:
        for (percent, even) in [(50, true), (3, true), (100, false), (0, true)]:
          let source = rng.makeSource(width, height, planes, band, percent, even)
          bench.styleRoundTrip(source, planes, RawStyles)
  for (width, height, planes) in [(64, 64, 7), (4096, 1, 7), (64, 64, 37)]:
    let source = rng.makeSource(width, height, planes, HL, 50, true)
    bench.styleRoundTrip(source, planes, [Bypass, BypassEach])

block raw_passes_begin_after_ten:
  # Every number of passes, and so ten, eleven, twelve and thirteen. The first ten decode with
  # the arithmetic coder as in the default style, whose bytes for them are the same.
  var
    rng = initRand(12)
    bench = initBench()
  for (width, height) in [(6, 1), (6, 2), (6, 3), (13, 10)]:
    let
      source = rng.makeSource(width, height, 7, LH, 60, true)
      shifted = Source(
        width: width, height: height, band: LH, values: source.values.mapIt(it div 8)
      )
    for style in RawStyles:
      let encoded = source.encode(7, style)
      doAssert encoded.segments.len ==
        (if flagTerminateAll in style.coding.blockFlags: 19 else: 7)
      if flagTerminateAll notin style.coding.blockFlags:
        doAssert encoded.segments[0] == shifted.encode(4).bytes
      for passes in 0 .. 19:
        let spec = source.makeSpec(37, 30, passes)
        doAssert bench.decodeSegments(spec, encoded.segments, style) == j2Ok
        bench.check(source, spec, encoded, "after ten, " & $style.coding.blockFlags)

block raw_segments_in_several_packets:
  # Cut at every pass, over one, two and three packets.
  var
    rng = initRand(13)
    bench = initBench()
  let source = rng.makeSource(11, 7, 7, HL, 60, true)
  for style in RawStyles:
    let encoded = source.encode(7, style)
    for passes in [10, 11, 12, 13, 16, 19]:
      let spec = source.makeSpec(7, 0, passes)
      for first in 0 .. passes:
        for second in first .. passes:
          let name = "cut at " & $first & " and " & $second
          doAssert bench.decodeSegments(spec, encoded.segments, style, [first, second]) ==
            j2Ok
          bench.check(source, spec, encoded, name)

func isRawSegment(segment: int, style: Style): bool =
  ## T.800 Table D.9, for a block of more than ten passes.
  if flagTerminateAll in style.coding.blockFlags:
    segment >= 10 and segment mod 3 != 0
  else:
    segment mod 2 == 1

block raw_bytes_after_ff:
  # The bit after FF is dropped, whatever it is: an encoder writes zero (T.800 D.6).
  var
    rng = initRand(14)
    bench = initBench()
    stuffed = 0
  for style in RawStyles:
    let
      source = rng.makeSource(64, 64, 9, HH, 80, false)
      spec = source.makeSpec(9, 0, maxPasses(9))
    var segments = source.encode(9, style).segments
    for i, segment in segments.mpairs:
      if i.isRawSegment(style):
        doAssert segment.len == 0 or segment[^1] != 0xFF
        for at in 1 ..< segment.len:
          # A byte 7F would itself become FF, and the bit after it be dropped.
          if segment[at - 1] == 0xFF and segment[at] != 0x7F:
            doAssert segment[at] < 0x7F
            segment[at] = segment[at] or 0x80
            inc stuffed
    doAssert bench.decodeSegments(spec, segments, style) == j2Ok
    doAssert bench.coeff.values == source.values, $style.coding.blockFlags
  doAssert stuffed > 20, "the blocks hold FF"

block raw_segment_cut_short:
  # Ones follow the last byte, as if bytes FF stood there (T.800 D.6 note 2 and D.4.1). Other
  # bytes do follow it in the data, and none of them is taken.
  var
    rng = initRand(15)
    bench = initBench()
    filled = initBench()
    damaged, endsInFF = 0
  var source = rng.makeSource(12, 7, 7, LL, 90, false)
  # Ones in the raw planes of the first rows, so that their refinement holds FF.
  for value in source.values.toOpenArray(0, 47).mitems:
    value = (if value < 0: -(abs(value) or 7) else: value or 7)
  for style in [Bypass, BypassEach]:
    let
      encoded = source.encode(7, style)
      spec = source.makeSpec(7, 0, maxPasses(7))
      each = flagTerminateAll in style.coding.blockFlags
    for lost, whole in encoded.segments:
      for left in 0 ..< whole.len:
        var segments = encoded.segments
        segments[lost] = whole[0 ..< left]
        doAssert bench.decodeSegments(spec, segments, style) == j2Ok
        segments[lost].add repeat(0xFF'u8, 40) # More than the passes have bits for.
        doAssert filled.decodeSegments(spec, segments, style) == j2Ok
        doAssert bench.coeff == filled.coeff, "segment " & $lost & " cut at " & $left
        # The pass that begins the segment. Under the bypass alone segments 1, 2, 3 and 4 begin
        # with passes 10, 12, 13 and 15 (T.800 Table D.9).
        let first =
          if each or lost == 0:
            lost
          else:
            10 + 3 * ((lost - 1) div 2) + 2 * ((lost - 1) mod 2)
        bench.coeff.checkBefore(source, encoded, 7, first)
        damaged += int(bench.coeff.values != source.values)
        endsInFF +=
          int(lost.isRawSegment(style) and left > 0 and whole[left - 1] == 0xFF)
  doAssert damaged > 0, "a cut segment does lose something"
  doAssert endsInFF > 0, "FF as the last byte is among the cuts"

block segments_of_raw_passes_that_do_not_fit:
  let
    source = Source(width: 2, height: 2, values: @[45'i64, -33, 0, 62])
    encoded = source.encode(6, Bypass)
    spec = source.makeSpec(6, 0, 14)
  var data: seq[byte]
  let good = spec.joinPackets(encoded.segments, Bypass, [], data)

  proc status(joined: BlockBytes, style = Bypass): J2kStatus =
    var
      bench = initBench()
      feature: J2kFeature
    result = decodeBlock(
      spec, style, data, joined, bench.scratch, bench.coeff, bench.budget, feature
    )
    doAssert result == j2Ok or bench.coeff == Coeff()

  # Passes 0 to 9, 10 and 11, 12, and 13 without its second.
  doAssert good.segmentCount == 4
  doAssert status(good) == j2Ok
  doAssert status(good, Style()) == j2InvalidRequest
  doAssert status(good, BypassEach) == j2InvalidRequest, "fourteen are needed"
  for count in [low(int), -1, 0, 3]:
    var joined = good
    joined.segmentCount = count
    doAssert status(joined) == j2InvalidRequest, "count " & $count
  for i in 0 .. 3:
    var joined = good
    joined.segments[i] = Span(offset: good.span.len, len: 1)
    doAssert status(joined) == j2InvalidRequest, "segment " & $i

block pictures_of_each_style:
  # OpenJPEG's encoder made them, and its decoder the samples they are held against.
  var tally: Tally
  for name in [
    "grey53bypass", "grey53bypass64", "grey53bypasslayers", "grey53bypasstermall",
    "grey53termall", "grey53termalllayers", "grey53reset", "grey53resettermall",
    "grey53causal", "grey53causal64", "grey53termallcausal", "grey53pterm",
    "grey53termallpterm", "grey53segsym", "grey53allstyles", "grey53allstyles64",
  ]:
    checkPicture(name & ".j2k", tally)
  doAssert tally.blocks > 0 and tally.rawPasses > 0
  doAssert tally.segmentsOfTwoPackets > 0, "a raw pair that two packets bring"
  doAssert {1'u8, 2, 3} <= tally.heights, "blocks of one to three rows"

block pictures_of_other_depths:
  # Of 8 and of 16 bits, where the others have 12. Seen to fail with their level shift.
  var tally: Tally
  for name in ["grey53.jp2", "grey16bit53.jp2"]:
    checkPicture(name, tally)
  doAssert tally.blocks > 0

block pictures_through_the_packets:
  # The styles of one segment a block, on the path of a decode: `readPackets`, then `join`.
  var tally: Tally
  for name in [
    "grey53reset", "grey53causal", "grey53causal64", "grey53segsym", "grey53pterm"
  ]:
    checkPicture(name & ".j2k", tally, byLibrary = true)
  doAssert tally.blocks > 0

func allStyles(): seq[Style] =
  ## Every value of the style byte that T.800 Table A.19 allows.
  for bits in 0 ..< 1 shl (ord(high(BlockFlag)) + 1):
    var style = Style()
    for flag in BlockFlag:
      if ((bits shr ord(flag)) and 1) == 1:
        style.coding.blockFlags.incl flag
    result.add style

block every_style_comes_back:
  # Of one to nine rows, so that stripes end with, before and after the block.
  let styles = allStyles()
  doAssert styles.len == 64
  var
    rng = initRand(16)
    bench = initBench()
  for height in 1 .. 9:
    for band in Bands:
      for (percent, even) in [(60, true), (100, false)]:
        let source = rng.makeSource(5, height, 7, band, percent, even)
        bench.styleRoundTrip(source, 7, styles)
  bench.styleRoundTrip(rng.makeSource(64, 64, 6, HL, 30, true), 6, styles)

block causal_contexts_end_at_the_stripe:
  # One coefficient, just below a stripe, is significant from the first plane on. The three
  # above it have no other neighbour: a propagation pass skips them when nothing below their
  # stripe counts (T.800 D.7), and takes the two beside it in any case.
  var
    bench = initBench()
    source = Source(width: 3, height: 5, values: newSeq[int64](15))
  for (planes, flags) in [(2, {}), (5, {flagBypass})]: # The second is a raw pass.
    source.values[13] = 1'i64 shl (planes - 1)
    for causal in [false, true]:
      let
        style = Style(
          coding: CodingParams(blockFlags: flags + (if causal: {flagCausal}
            else: {}))
        )
        spec = source.makeSpec(planes, 0, 3 * planes - 4)
        segments = source.encode(planes, style).segments
      doAssert bench.decodeSegments(spec, segments, style) == j2Ok
      let known = bench.coeff.known.mapIt(int(it) - planes + 1)
      doAssert known[9 ..< 12] == repeat(int(not causal), 3), "row 3, " & $style
      doAssert known[12 ..< 15] == @[1, 0, 1], "row 4, " & $style

block wrong_segmentation_symbols:
  # Bits went wrong in the plane the symbol ends (T.800 D.5): it is dropped with all below it,
  # and the planes above it stay.
  var
    rng = initRand(17)
    bench = initBench()
  let source = rng.makeSource(6, 9, 6, LH, 60, true)
  for style in allStyles():
    if flagSegmentation in style.coding.blockFlags:
      for plane in 1 .. 6:
        for symbol in 0 .. 15:
          let
            encoded = source.encode(6, style, WrongSymbol(plane: plane, symbol: symbol))
            name = $style.coding.blockFlags & " plane " & $plane & " symbol " & $symbol
            before = 3 * (plane - 1) # The passes that come before the symbol's.
          for passes in [before, before + 1, maxPasses(6)]:
            let
              spec = source.makeSpec(8, 2, passes)
              damaged = symbol != SoundSymbol and passes > before
              status = bench.decodeSegments(spec, encoded.segments, style)
              kept =
                if damaged:
                  source.makeSpec(8, 2, maxPasses(plane - 1))
                else:
                  spec
            doAssert status == (if damaged: j2DamagedData else: j2Ok), name
            bench.check(source, kept, encoded, name)

block styles_not_built:
  for coder in [blockHt, blockHtMixed]:
    var
      bench = initBench(0, 0)
      feature: J2kFeature
    doAssert decodeBlock(
      Source(width: 2, height: 2).makeSpec(3, 0, 7),
      Style(coding: CodingParams(blockCoder: coder)),
      [],
      BlockBytes(),
      bench.scratch,
      bench.coeff,
      bench.budget,
      feature,
    ) == j2UnsupportedFeature
    doAssert feature == j2fHighThroughput
  doAssert PassesUnsupportedFeatures == {j2fHighThroughput}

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
