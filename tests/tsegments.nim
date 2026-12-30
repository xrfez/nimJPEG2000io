## Checks the records of a code-block, its cuts into segments and its bytes in one piece
## (T.800 B.10.5-B.10.7, D.4 and the worked example J.10).
## Seen to fail with each condition and each charge of segments.nim taken out alone, with old
## coefficients left in the arrays, with a layer without bytes given a span, and with a list
## that charges only the difference when it grows or grows to just what is needed. Without the
## check of a block's link against the list, `block_kept_across_release` writes outside it. With
## `spans` reading its link after the `yield`, `list_released_while_read` reads outside the list;
## with one array left out of `CoeffBytes`, `coefficients_charge` fails.
## `coefficients_start_clean` fails with any one of the three coefficient fills removed.
## `segments_keep_their_ends` fails when `add` does not note the pass, when a pass without bytes
## keeps the segment of an earlier block, and when `join` lists segments for every style or
## keeps an old count. Without its bounds, on the count and on the pass of a span,
## `more_passes_than_a_block_can_have` writes past the list. `full_list` fails without the
## refusal of more spans than a link can name, and with one more or one less.
## `bypass_ends_what_the_table_ends` fails with raw passes from another pass than the eleventh,
## and with any end of Table D.9 moved. `segments_of_raw_passes` fails when a segment keeps only
## its last piece, begins at it, or takes the bytes of passes the block no longer counts.
## `split_far_from_the_start` ends in an overflow without the bound on `first`.
## `planes_of_a_region` and `segments_of_a_region` fail when the shift is left out of the planes
## or the passes of a block, and `block_bounds` without either bound of the shift.
## `cuts_bound_their_own_numbers` fails without either bound of `cuts`: on a negative `first`
## and on the count of passes that still have a number.
## `more_passes_than_a_packet_can_bring` ends in a RangeDefect without the bound on the passes of
## one call, and in an overflow without the bound on their sum or with planes counted in int16.
## `block_bounds` fails without the maximum side. `invalid_coefficient_sizes` fails without
## either dimension check, the area check, or the length check for the coefficient arrays.

import std/[assertions, importutils, sequtils]
import nimJPEG2000io/[budget, coding, segments, tables, types]

const
  Ample = 1_000_000'i64
  EachPass = Style(coding: CodingParams(blockFlags: {flagTerminateAll}))
  # T.800 J.10, octal offsets 0122 to 0141: header, 6 bytes, header, 3 bytes.
  Packets = [
    0xC7'u8, 0xD4, 0x0C, 0x01, 0x8F, 0x0D, 0xC8, 0x75, 0x5D, 0xC0, 0x7C, 0x21, 0x80,
    0x0F, 0xB1, 0x76,
  ]

proc makeBudget(memory = Ample): Budget =
  doAssert initBudget(memory, 0, 0, result) == j2Ok

proc makeBlock(width, height: int64, planes: int, band = LL, shift = 0): BlockSpec =
  var feature: J2kFeature
  doAssert initBlock(width, height, band, planes, result, feature, shift) == j2Ok

proc spansOf(list: BlockSpans, spec: BlockSpec): seq[Span] =
  for span in list.spans(spec):
    result.add span

proc plain(data: openArray[byte], spans: openArray[Span]): seq[byte] =
  for span in spans:
    for i in span.offset ..< span.offset + span.len:
      result.add data[i]

proc joined(joint: BlockBytes, data: openArray[byte]): seq[byte] =
  if joint.copied:
    plain(joint.storage, [joint.span])
  else:
    plain(data, [joint.span])

proc segmentsOf(joint: BlockBytes, data: openArray[byte]): seq[seq[byte]] =
  for i in 0 ..< joint.segmentCount:
    let part = [joint.segments[i]]
    result.add (if joint.copied: plain(joint.storage, part)
    else: plain(data, part))

proc numbered(count: int): seq[byte] =
  for i in 0 ..< count:
    result.add byte(i mod 251)

block worked_example:
  var
    budget = makeBudget()
    list: BlockSpans
    joint: BlockBytes
    low = makeBlock(1, 5, 9)
    high = makeBlock(1, 4, 10, LH)
  doAssert low.setZeroPlanes(3) == j2Ok
  doAssert high.setZeroPlanes(7) == j2Ok
  doAssert list.add(low, 16, Span(offset: 3, len: 6), budget) == j2Ok
  doAssert list.add(high, 7, Span(offset: 13, len: 3), budget) == j2Ok
  doAssert low.passes == 16 and high.passes == 7
  doAssert low.band == LL and high.band == LH
  doAssert (high.width, high.height, high.planes, high.zeroPlanes) ==
    (1'i16, 4'i16, 10'i16, 7'i16)
  doAssert list.join(low, Style(), Packets, joint, budget) == j2Ok
  doAssert not joint.copied
  doAssert joint.joined(Packets) == @[0x01'u8, 0x8F, 0x0D, 0xC8, 0x75, 0x5D]
  doAssert list.join(high, Style(), Packets, joint, budget) == j2Ok
  doAssert joint.joined(Packets) == @[0x0F'u8, 0xB1, 0x76]
  doAssert joint.storage.len == 0, "one span is never copied"
  # Both blocks hold all the passes their planes allow.
  doAssert list.add(low, 1, Span(), budget) == j2BadPacket
  doAssert list.add(high, 1, Span(), budget) == j2BadPacket

block three_layers_one_without_bytes:
  let data = numbered(100)
  var
    budget = makeBudget()
    list: BlockSpans
    joint: BlockBytes
    spec = makeBlock(64, 64, 8)
  doAssert list.join(spec, Style(), data, joint, budget) == j2Ok
  doAssert joint.joined(data).len == 0, "a block nothing was sent for has no bytes"
  let parts = [Span(offset: 40, len: 7), Span(offset: 95, len: 5)]
  doAssert list.add(spec, 1, parts[0], budget) == j2Ok
  doAssert list.add(spec, 3, Span(offset: 60), budget) == j2Ok
  doAssert list.spansOf(spec) == @[parts[0]], "a layer without bytes adds no span"
  doAssert list.add(spec, 2, parts[1], budget) == j2Ok
  doAssert spec.passes == 6
  doAssert list.spansOf(spec) == @parts
  doAssert list.join(spec, Style(), data, joint, budget) == j2Ok
  doAssert joint.copied
  doAssert joint.joined(data) == plain(data, parts)

block default_style_is_one_piece:
  var
    runs: Runs
    feature: J2kFeature
  # Options that change the contexts or the symbols, but not where a segment ends.
  for flags in [{}, {flagReset, flagCausal, flagPredictable, flagSegmentation}]:
    let style = Style(coding: CodingParams(blockFlags: flags))
    for first in [0, 1, 9, 10, 163]:
      for count in [1, 2, 10, 163, 164]:
        doAssert split(style, first, count, runs, feature) == j2Ok
        doAssert runs.count == 1
        doAssert runs.list[0] == Run(passes: count, raw: false, ends: false)

block termination_ends_every_pass:
  # T.800 Table D.8, its right half, and B.10.7.2: a length for each pass of the packet.
  var
    runs: Runs
    feature: J2kFeature
  for flags in [{flagTerminateAll}, {flagTerminateAll, flagPredictable, flagReset}]:
    let style = Style(coding: CodingParams(blockFlags: flags))
    for first in [0, 1, 9, 10, 108]:
      for count in [1, 2, 10, 164]:
        doAssert split(style, first, count, runs, feature) == j2Ok
        doAssert runs.count == count
        for i in 0 ..< count:
          doAssert runs.list[i] == Run(passes: 1, raw: false, ends: true)

func bypassTable(each: bool): seq[tuple[raw, ends: bool]] =
  ## T.800 Table D.9 written out for more passes than any call can name: the bit-planes from 1,
  ## with one pass in the first. Under `each` every pass ends its segment (T.800 D.6).
  for plane in 1 .. 120:
    if plane > 1:
      result.add (raw: plane >= 5, ends: each) # Significance propagation.
      result.add (raw: plane >= 5, ends: each or plane >= 5) # Magnitude refinement.
    result.add (raw: false, ends: each or plane >= 4) # Clean-up.

block bypass_ends_what_the_table_ends:
  var
    runs: Runs
    feature: J2kFeature
  for each in [false, true]:
    let table = bypassTable(each)
    var flags = {flagBypass, flagPredictable}
    if each:
      flags.incl flagTerminateAll
    let style = Style(coding: CodingParams(blockFlags: flags))
    for first in 0 .. 120:
      for count in 1 .. 164:
        doAssert split(style, first, count, runs, feature) == j2Ok
        var at = first
        for run in runs.list[0 ..< runs.count]:
          let name = $first & "+" & $count & " at " & $at
          doAssert run.passes > 0, name
          # Whole up to its last pass, of one kind, and it ends where the table does.
          for pass in at ..< at + run.passes:
            doAssert table[pass].raw == run.raw, name
            if pass < at + run.passes - 1:
              doAssert not table[pass].ends, name
          at += run.passes
          doAssert run.ends == table[at - 1].ends, name
          doAssert run.ends or at == first + count, name
        doAssert at == first + count

block split_far_from_the_start:
  # `first` is any number: nothing may overflow.
  var
    runs: Runs
    feature: J2kFeature
  for flags in [{}, {flagBypass}, {flagTerminateAll}, {flagBypass, flagTerminateAll}]:
    let style = Style(coding: CodingParams(blockFlags: flags))
    doAssert split(style, high(int) - 164, 164, runs, feature) == j2Ok
    doAssert split(style, high(int) - 163, 164, runs, feature) == j2InvalidRequest
    doAssert split(style, high(int), 1, runs, feature) == j2InvalidRequest

block cuts_bound_their_own_numbers:
  # A caller other than `split` can name any pass and any count.
  for flags in [{}, {flagBypass}, {flagTerminateAll}, {flagBypass, flagTerminateAll}]:
    proc passesOf(first, count: int): int =
      for run in cuts(flags, first, count):
        doAssert run.passes > 0
        result += run.passes

    for first in [low(int), -1]:
      doAssert toSeq(cuts(flags, first, 20)) == toSeq(cuts(flags, 0, 20)), $first
    for count in [low(int), -1, 0]:
      doAssert passesOf(5, count) == 0, $count
    doAssert passesOf(high(int), 2) == 0
    doAssert passesOf(high(int) - 5, high(int)) == 5
    doAssert passesOf(high(int) - 5, 3) == 3

block split_outside_the_syntax:
  var
    runs = Runs(count: 5)
    feature: J2kFeature
  for (first, count) in [(-1, 1), (0, 0), (0, -1), (0, 165), (0, high(int))]:
    doAssert split(Style(), first, count, runs, feature) == j2InvalidRequest
  doAssert runs.count == 5, "a refusal leaves the runs alone"

block styles_not_built:
  proc refused(coding: CodingParams): J2kFeature =
    var runs = Runs(count: 5)
    doAssert split(Style(coding: coding), 0, 1, runs, result) == j2UnsupportedFeature
    doAssert runs.count == 5
    doAssert result in SegmentsUnsupportedFeatures

  doAssert j2fBypass notin SegmentsUnsupportedFeatures
  doAssert refused(CodingParams(blockCoder: blockHt)) == j2fHighThroughput
  doAssert refused(CodingParams(blockCoder: blockHtMixed)) == j2fHighThroughput

block mixed_order_keeps_each_chain:
  # Enough spans for the shared array to grow several times.
  const
    Blocks = 37
    Layers = 23
  let data = numbered(Blocks * Layers * 3)
  var
    budget = makeBudget()
    list: BlockSpans
    joint: BlockBytes
    specs: seq[BlockSpec]
    expected: array[Blocks, seq[Span]]
    offset = 0'i64
  for i in 0 ..< Blocks:
    specs.add makeBlock(4, 4, 37)
  for layer in 0 ..< Layers:
    for step in 0 ..< Blocks:
      let
        i = (step * 5 + layer * 11) mod Blocks
        span = Span(offset: offset, len: int64((step + layer) mod 4))
      doAssert list.add(specs[i], 1, span, budget) == j2Ok
      offset += span.len
      if span.len > 0:
        expected[i].add span
  for i in 0 ..< Blocks:
    doAssert specs[i].passes == Layers
    doAssert list.spansOf(specs[i]) == expected[i]
    doAssert list.join(specs[i], Style(), data, joint, budget) == j2Ok
    doAssert joint.joined(data) == plain(data, expected[i])
  doAssert list.release(budget) == j2Ok
  doAssert joint.release(budget) == j2Ok
  doAssert budget.charge(costMemory, Ample) == j2Ok, "every charge was given back"

block most_passes:
  doAssert maxPasses(-1) == 0
  doAssert maxPasses(0) == 0
  doAssert maxPasses(1) == 1
  doAssert maxPasses(37) == 109
  var
    budget = makeBudget()
    list: BlockSpans
  for planes in 0 .. 37:
    for zeroPlanes in 0 .. planes:
      let most = maxPasses(planes - zeroPlanes)
      var spec = makeBlock(4, 4, planes)
      doAssert spec.setZeroPlanes(zeroPlanes) == j2Ok
      doAssert list.add(spec, most + 1, Span(len: 1), budget) == j2BadPacket
      doAssert spec.passes == 0 and list.spansOf(spec).len == 0
      if most > 0:
        doAssert list.add(spec, most, Span(len: 1), budget) == j2Ok
      doAssert list.add(spec, 1, Span(len: 1), budget) == j2BadPacket
      doAssert list.add(spec, high(int), Span(len: 1), budget) == j2InvalidRequest
      doAssert spec.passes == most

block block_bounds:
  var
    spec = makeBlock(4, 4, 5)
    feature: J2kFeature
  let before = spec
  for (width, height) in [
    (0'i64, 4'i64),
    (4'i64, 0'i64),
    (-4'i64, -4'i64),
    (64'i64, 65'i64),
    (4097'i64, 1'i64),
    (1025'i64, 1'i64),
    (1'i64, 1025'i64),
    (high(int64), high(int64)),
  ]:
    doAssert initBlock(width, height, HH, 5, spec, feature) == j2InvalidRequest,
      $width & "x" & $height
  doAssert initBlock(4, 4, HH, 38, spec, feature) == j2InvalidRequest
  for shift in [low(int), -1, 256, high(int)]:
    doAssert initBlock(4, 4, HH, 5, spec, feature, shift) == j2InvalidRequest, $shift
  doAssert SegmentsUnsupportedFeatures == {j2fHighThroughput}
  doAssert spec == before, "a refusal leaves the block alone"
  doAssert spec.setZeroPlanes(6) == j2BadPacket
  doAssert spec.setZeroPlanes(-1) == j2InvalidRequest
  doAssert spec == before
  doAssert makeBlock(1024, 4, 37).width == 1024
  doAssert makeBlock(4, 1024, 37).height == 1024
  # G = 0 with a zero or negative exponent: the band has no planes (T.800 E-2).
  doAssert makeBlock(4, 4, -1).planes == 0

block spans_that_are_not_requests:
  var
    budget = makeBudget()
    list: BlockSpans
    joint: BlockBytes
    spec = makeBlock(4, 4, 5)
  doAssert list.add(spec, 0, Span(len: 1), budget) == j2InvalidRequest
  doAssert list.add(spec, 1, Span(offset: -1, len: 1), budget) == j2InvalidRequest
  doAssert list.add(spec, 1, Span(len: -1), budget) == j2InvalidRequest
  doAssert spec.passes == 0 and list.spansOf(spec).len == 0

  let data = numbered(10)
  doAssert list.add(spec, 1, Span(offset: 2, len: 8), budget) == j2Ok
  doAssert list.join(spec, Style(), data, joint, budget) == j2Ok
  let before = joint
  doAssert list.join(spec, Style(), data.toOpenArray(0, 8), joint, budget) == j2CutData
  doAssert list.add(spec, 1, Span(offset: 0, len: 3), budget) == j2Ok
  doAssert list.join(spec, Style(), data, joint, budget) == j2InvalidRequest,
    "spans that overlap would join to more than there is"
  doAssert joint == before, "a refusal leaves the bytes alone"

block refused_memory:
  let data = numbered(200)
  var
    budget = makeBudget(0)
    list: BlockSpans
    joint: BlockBytes
    coeff: Coeff
    spec = makeBlock(4, 4, 37)
  doAssert list.add(spec, 1, Span(len: 1), budget) == j2LimitReached
  doAssert spec.passes == 0 and list.spansOf(spec).len == 0
  doAssert coeff.start(spec, budget) == j2LimitReached
  doAssert coeff.magnitude.len == 0
  # Fill until the array would grow past the budget: what it held stays.
  budget = makeBudget(4096)
  var
    held = 0
    status = j2Ok
  while status == j2Ok:
    var other = makeBlock(4, 4, 1)
    status = list.add(other, 1, Span(offset: held, len: 1), budget)
    held += int(status == j2Ok)
  # 64 spans of 24 bytes fit. Growing to 128 needs 3072 bytes beside the 1536 still held.
  doAssert status == j2LimitReached
  doAssert held == 64, "held " & $held
  doAssert list.release(budget) == j2Ok
  # A span is charged with its link and the number of its first pass.
  for (memory, expected) in [(64 * 24, j2Ok), (64 * 24 - 1, j2LimitReached)]:
    var exact = makeBudget(memory)
    var other = makeBlock(4, 4, 1)
    doAssert list.add(other, 1, Span(len: 1), exact) == expected
    doAssert list.release(exact) == j2Ok

  budget = makeBudget()
  doAssert list.add(spec, 1, Span(len: 90), budget) == j2Ok
  doAssert list.add(spec, 1, Span(offset: 90, len: 90), budget) == j2Ok
  var none = makeBudget(0)
  doAssert list.join(spec, Style(), data, joint, none) == j2LimitReached
  doAssert joint == BlockBytes()

block full_list:
  # A list of 2^32 - 1 spans takes 103 GB, so its count is written here. The passes are more
  # than the block has: what is let through ends as j2BadPacket, before anything is stored.
  privateAccess(BlockSpans)
  var
    budget = makeBudget()
    list: BlockSpans
    spec = makeBlock(4, 4, 1)
  for (used, expected) in [
    (int(high(uint32)) - 1, j2BadPacket),
    (int(high(uint32)), j2LimitReached),
    (high(int), j2LimitReached),
  ]:
    list.used = used
    doAssert list.add(spec, 2, Span(len: 1), budget) == expected, $used
    doAssert list.add(spec, 2, Span(), budget) == j2BadPacket, "no bytes, no span"
  doAssert spec == makeBlock(4, 4, 1)
  doAssert list.add(spec, 1, Span(), budget) == j2Ok, "a full list still takes passes"

block cleared_list:
  var
    budget = makeBudget()
    list: BlockSpans
    old = makeBlock(4, 4, 5)
    fresh = makeBlock(4, 4, 5)
  doAssert list.add(old, 1, Span(len: 1), budget) == j2Ok
  list.clear()
  doAssert list.spansOf(old).len == 0
  doAssert list.add(old, 1, Span(len: 1), budget) == j2InvalidRequest
  doAssert old.passes == 1
  doAssert list.add(fresh, 1, Span(offset: 7, len: 2), budget) == j2Ok
  doAssert list.spansOf(fresh) == @[Span(offset: 7, len: 2)]
  doAssert list.release(budget) == j2Ok
  doAssert list.spansOf(fresh).len == 0
  doAssert list.add(fresh, 1, Span(len: 1), budget) == j2InvalidRequest

block block_kept_across_release:
  # Its link lies far past the storage that the next `add` allocates.
  var
    budget = makeBudget()
    list: BlockSpans
    blocks: array[200, BlockSpec]
  for spec in blocks.mitems:
    spec = makeBlock(4, 4, 5)
    doAssert list.add(spec, 1, Span(len: 1), budget) == j2Ok
  doAssert list.release(budget) == j2Ok
  doAssert list.add(blocks[199], 1, Span(len: 1), budget) == j2InvalidRequest
  doAssert blocks[199].passes == 1

block list_released_while_read:
  var
    budget = makeBudget()
    list: BlockSpans
    spec = makeBlock(4, 4, 5)
    seen: seq[Span]
  doAssert list.add(spec, 1, Span(len: 1), budget) == j2Ok
  doAssert list.add(spec, 1, Span(offset: 1, len: 2), budget) == j2Ok
  for span in list.spans(spec):
    doAssert list.release(budget) == j2Ok
    seen.add span
  doAssert seen == @[Span(len: 1)]

block coefficients_charge:
  # A flag, a magnitude of eight bytes and a count of two for each of 4096 coefficients.
  doAssert CoeffBytes == 4096 * (1 + 8 + 2)
  var
    coeff: Coeff
    exact = makeBudget(CoeffBytes)
    short = makeBudget(CoeffBytes - 1)
  let spec = makeBlock(4, 4, 5)
  doAssert coeff.start(spec, short) == j2LimitReached
  doAssert coeff == Coeff()
  doAssert coeff.start(spec, exact) == j2Ok
  doAssert exact.charge(costMemory, 1) == j2LimitReached

block invalid_coefficient_sizes:
  var budget = makeBudget(CoeffBytes)
  var coeff: Coeff
  # The sides go up to 1024 also where the area is small enough. Seen to fail with `start`
  # looking only for a side below 0 and at the area.
  for (width, height) in [
    (-1'i16, 4'i16),
    (4'i16, -1'i16),
    (65'i16, 64'i16),
    (0'i16, 3'i16),
    (3'i16, 0'i16),
    (1025'i16, 1'i16),
    (1'i16, 1025'i16),
    (4096'i16, 1'i16),
    (1'i16, 4096'i16),
  ]:
    let spec = BlockSpec(width: width, height: height)
    doAssert coeff.start(spec, budget) == j2InvalidRequest, $width & "x" & $height
    doAssert coeff == Coeff()
  let spec = makeBlock(4, 4, 5)
  doAssert coeff.start(spec, budget) == j2Ok, "a refusal leaves the allocation budget"
  for length in [MaxBlockSamples - 1, 0]:
    for arrayIndex in 0 .. 2:
      var short = coeff
      case arrayIndex
      of 0:
        short.magnitude.setLen(length)
      of 1:
        short.negative.setLen(length)
      else:
        short.known.setLen(length)
      let before = short
      doAssert short.start(spec, budget) == j2InvalidRequest,
        "array " & $arrayIndex & " has length " & $length
      doAssert short == before
  for partial in [Coeff(negative: @[false]), Coeff(known: @[0'u16])]:
    var short = partial
    doAssert short.start(spec, budget) == j2InvalidRequest, "partly allocated arrays"
    doAssert short == partial

block coefficients_start_clean:
  var
    budget = makeBudget()
    coeff: Coeff
    large = makeBlock(64, 64, 37)
    small = makeBlock(3, 5, 9)
  doAssert coeff.release(budget) == j2Ok, "arrays never allocated cost nothing to drop"
  doAssert small.setZeroPlanes(4) == j2Ok
  doAssert coeff.start(large, budget) == j2Ok
  doAssert coeff.magnitude.len == 4096
  doAssert coeff.negative.len == 4096 and coeff.known.len == 4096
  let storage = addr coeff.magnitude[0]
  for spec in [small, large, small]:
    for i in 0 ..< 4096:
      coeff.magnitude[i] = (1'i64 shl 37) - 1
      coeff.negative[i] = true
      coeff.known[i] = 37
    doAssert coeff.start(spec, budget) == j2Ok
    doAssert coeff.width == spec.width and coeff.height == spec.height
    for i in 0 ..< int(spec.width) * int(spec.height):
      doAssert coeff.magnitude[i] == 0 and not coeff.negative[i]
      doAssert coeff.known[i] == uint16(spec.zeroPlanes)
  doAssert addr(coeff.magnitude[0]) == storage, "the arrays are allocated once"
  doAssert coeff.release(budget) == j2Ok
  doAssert budget.charge(costMemory, Ample) == j2Ok, "charged once, given back once"

block joined_after_a_larger_block:
  let data = numbered(600)
  var
    budget = makeBudget()
    list: BlockSpans
    joint: BlockBytes
    large = makeBlock(64, 64, 9)
    small = makeBlock(4, 4, 9)
  let
    largeParts = [Span(offset: 300, len: 200), Span(offset: 10, len: 150)]
    smallParts = [Span(offset: 5, len: 1), Span(offset: 580, len: 2)]
  for part in largeParts:
    doAssert list.add(large, 1, part, budget) == j2Ok
  for part in smallParts:
    doAssert list.add(small, 1, part, budget) == j2Ok
  doAssert list.join(large, Style(), data, joint, budget) == j2Ok
  doAssert joint.joined(data) == plain(data, largeParts)
  doAssert list.join(small, Style(), data, joint, budget) == j2Ok
  doAssert joint.joined(data) == plain(data, smallParts)

proc feed(
    list: var BlockSpans,
    specs: var openArray[BlockSpec],
    lengths: openArray[int],
    layers: int,
    budget: var Budget,
): seq[seq[Span]] =
  ## Brings each block the same passes, a run at a time as `split` cuts them, in `layers`
  ## packets that visit all blocks. Returns the plain list of what each pass was given.
  var
    runs: Runs
    feature: J2kFeature
    offset = 0'i64
  result = newSeq[seq[Span]](specs.len)
  for layer in 0 ..< layers:
    let
      first = layer * lengths.len div layers
      count = (layer + 1) * lengths.len div layers - first
    for i in 0 ..< specs.len:
      doAssert split(EachPass, specs[i].passes, count, runs, feature) == j2Ok
      for run in 0 ..< runs.count:
        let span =
          Span(offset: offset, len: int64(lengths[(first + run + i) mod lengths.len]))
        doAssert list.add(specs[i], runs.list[run].passes, span, budget) == j2Ok
        result[i].add span
        offset += span.len
      offset += 5 # Bytes between two blocks that belong to neither.

block segments_keep_their_ends:
  let
    data = numbered(4000)
    most = numbered(109)
  var
    budget = makeBudget()
    joint: BlockBytes
  for lengths in [
    @[1, 2, 0, 1, 0, 0, 2],
    @[0, 0, 2, 1],
    @[2, 0, 0],
    @[0, 0, 0],
    @[0, 1, 0],
    @[1, 1, 1, 2, 2, 2, 0, 1, 2, 0],
    most.mapIt(int(it) mod 3), # All the passes a block can have.
  ]:
    for layers in [1, 3]:
      var
        list: BlockSpans
        specs = [makeBlock(4, 4, 37), makeBlock(4, 4, 37), makeBlock(4, 4, 37)]
      let given = list.feed(specs, lengths, layers, budget)
      for i, spec in specs:
        let name = $lengths & ", layers " & $layers & ", block " & $i
        doAssert spec.passes == lengths.len
        doAssert list.join(spec, EachPass, data, joint, budget) == j2Ok
        doAssert joint.joined(data) == plain(data, given[i]), name
        doAssert joint.segmentsOf(data) == given[i].mapIt(plain(data, [it])), name
      # The default style ignores where the passes begin, also after a block that has a list.
      doAssert list.join(specs[0], Style(), data, joint, budget) == j2Ok
      doAssert joint.segmentCount == 0
      doAssert joint.joined(data) == plain(data, given[0])
      doAssert list.release(budget) == j2Ok
  doAssert joint.release(budget) == j2Ok
  doAssert budget.charge(costMemory, Ample) == j2Ok, "every charge was given back"

block segments_of_a_single_span:
  # Not copied: the segments lie in the data, as the block's bytes do.
  let data = numbered(50)
  var
    budget = makeBudget()
    list: BlockSpans
    joint: BlockBytes
    spec = makeBlock(4, 4, 5)
  doAssert list.join(spec, EachPass, data, joint, budget) == j2Ok
  doAssert joint.segmentCount == 0, "no pass yet"
  doAssert list.add(spec, 1, Span(), budget) == j2Ok
  doAssert list.add(spec, 1, Span(offset: 30, len: 4), budget) == j2Ok
  doAssert list.add(spec, 1, Span(), budget) == j2Ok
  doAssert list.join(spec, EachPass, data, joint, budget) == j2Ok
  doAssert not joint.copied
  doAssert joint.segmentsOf(data) == @[@[], @[30'u8, 31, 32, 33], @[]]

  let before = joint
  doAssert list.join(spec, EachPass, data.toOpenArray(0, 32), joint, budget) == j2CutData
  doAssert joint == before, "a refusal leaves the segments alone"

block segments_of_raw_passes:
  # Bypass alone: passes 0 to 9 in one segment, 10 and 11, 12, 13 and 14, 15. Each packet
  # brings a pass or more, some without a byte, and segments come in up to three pieces.
  const Bypass = Style(coding: CodingParams(blockFlags: {flagBypass}))
  let data = numbered(200)
  var
    budget = makeBudget()
    list: BlockSpans
    joint: BlockBytes
    spec = makeBlock(4, 4, 37)
    expected: seq[seq[byte]]
  for (passes, offset, len, segment) in [
    (4, 10, 3, 0),
    (1, 20, 0, 0),
    (5, 30, 2, 0),
    (1, 40, 0, 1),
    (1, 50, 4, 1),
    (1, 60, 0, 2),
    (1, 70, 1, 3),
    (1, 80, 5, 3),
    (1, 90, 2, 4),
    (1, 100, 6, 5),
  ]:
    doAssert list.add(spec, passes, Span(offset: offset, len: len), budget) == j2Ok
    if segment == expected.len:
      expected.add @[]
    expected[segment].add data[offset ..< offset + len]
    doAssert list.join(spec, Bypass, data, joint, budget) == j2Ok
    doAssert joint.segmentsOf(data) == expected, "after pass " & $spec.passes
    doAssert joint.joined(data) == expected.concat
  # The count of passes is the caller's to write: later ones have no segment then.
  var fewer = spec
  fewer.passes = 11
  doAssert list.join(fewer, Bypass, data, joint, budget) == j2Ok
  doAssert joint.segmentsOf(data) == @[expected[0], @[]]
  # One segment a pass, though the bytes are the same.
  let both = Style(coding: CodingParams(blockFlags: {flagBypass, flagTerminateAll}))
  doAssert list.join(spec, both, data, joint, budget) == j2Ok
  doAssert joint.segmentCount == spec.passes

block planes_of_a_region:
  # A shift brings its planes on top of the band's (T.800 H-3).
  var
    budget = makeBudget()
    list: BlockSpans
  for (planes, shift) in [(1, 1), (11, 11), (37, 255), (0, 5)]:
    var spec = makeBlock(4, 4, planes, shift = shift)
    doAssert (int(spec.planes), int(spec.shift)) == (planes, shift)
    doAssert spec.setZeroPlanes(planes + shift + 1) == j2BadPacket
    doAssert spec.setZeroPlanes(planes + shift) == j2Ok
    doAssert list.add(spec, 1, Span(), budget) == j2BadPacket, "nothing is left to code"
    doAssert spec.setZeroPlanes(1) == j2Ok
    doAssert spec.codedPlanes == planes + shift - 1
    let most = maxPasses(planes + shift - 1)
    for _ in 0 ..< most:
      doAssert list.add(spec, 1, Span(), budget) == j2Ok
    doAssert list.add(spec, 1, Span(), budget) == j2BadPacket
    doAssert spec.passes == most

block segments_of_a_region:
  # The most passes there are, each with a segment, and a span of 24 bytes for each.
  var
    budget = makeBudget()
    list: BlockSpans
    joint: BlockBytes
    spec = makeBlock(4, 4, 37, shift = 255)
  let data = numbered(MaxPasses)
  doAssert MaxPasses == 874 and MaxPasses == maxPasses(37 + 255)
  for i in 0 ..< MaxPasses:
    doAssert list.add(spec, 1, Span(offset: i, len: 1), budget) == j2Ok
  doAssert list.charged == 1024 * 24
  doAssert list.join(spec, EachPass, data, joint, budget) == j2Ok
  doAssert joint.segmentsOf(data) == data.mapIt(@[it])

block more_passes_than_a_packet_can_bring:
  # A hand-made block with room for 98,299 passes: neither one call nor many overflow its count.
  var
    budget = makeBudget()
    list: BlockSpans
    spec = makeBlock(4, 4, 37)
  spec.planes = high(int16)
  for passes in [165, 40_000, high(int)]:
    doAssert list.add(spec, passes, Span(len: 1), budget) == j2InvalidRequest, $passes
  doAssert spec.passes == 0 and list.spansOf(spec).len == 0
  for _ in 0 ..< high(int16) div 164:
    doAssert list.add(spec, 164, Span(), budget) == j2Ok
  doAssert list.add(spec, 164, Span(), budget) == j2BadPacket
  doAssert list.add(spec, high(int16) mod 164, Span(), budget) == j2Ok
  doAssert spec.passes == high(int16)
  doAssert list.add(spec, 1, Span(), budget) == j2BadPacket
  # Nor does the count of its planes.
  spec = makeBlock(4, 4, 37)
  spec.planes = high(int16)
  spec.zeroPlanes = low(int16)
  doAssert list.add(spec, 1, Span(), budget) == j2Ok

block more_passes_than_a_block_can_have:
  # `passes` is the caller's to write: the list ends at the most any block has.
  var
    budget = makeBudget()
    list: BlockSpans
    joint: BlockBytes
    spec = makeBlock(4, 4, 37)
  spec.passes = MaxPasses + 1
  doAssert list.join(spec, EachPass, [], joint, budget) == j2Ok
  doAssert joint.segmentCount == MaxPasses and joint.segments.len == MaxPasses

  # So is `planes`: then `add` lets in more passes than there are segments.
  let data = numbered(MaxPasses + 50)
  spec = makeBlock(4, 4, 37)
  spec.planes = 400
  for i in 0 ..< MaxPasses + 40:
    doAssert list.add(spec, 1, Span(offset: i, len: 1), budget) == j2Ok
  doAssert list.join(spec, EachPass, data, joint, budget) == j2Ok
  doAssert joint.segmentsOf(data) == data[0 ..< MaxPasses].mapIt(@[it])

  # And a count below zero: the first five spans belong to no pass.
  spec = makeBlock(4, 4, 37)
  spec.passes = -5
  for i in 0 ..< 8:
    doAssert list.add(spec, 1, Span(offset: i, len: 1), budget) == j2Ok
  doAssert list.join(spec, EachPass, data, joint, budget) == j2Ok
  doAssert joint.segmentsOf(data) == @[@[5'u8], @[6'u8], @[7'u8]]

block charged_is_what_the_budget_lost:
  var
    budget = makeBudget()
    list: BlockSpans
    spec = makeBlock(64, 64, 37)
  doAssert list.charged == 0
  for i in 0'i64 ..< 100:
    # The list grows on the way.
    doAssert list.add(spec, 1, Span(offset: i, len: 1), budget) == j2Ok
    doAssert budget.charge(costMemory, Ample - list.charged) == j2Ok
    doAssert budget.charge(costMemory, 1) == j2LimitReached
    doAssert budget.releaseMemory(Ample - list.charged) == j2Ok
  let held = list.charged
  list.clear()
  doAssert list.charged == held, "`clear` keeps the storage"
  doAssert list.release(budget) == j2Ok and list.charged == 0
  doAssert budget.charge(costMemory, Ample) == j2Ok
