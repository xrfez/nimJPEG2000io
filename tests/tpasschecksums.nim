## Holds the coding passes' magnitudes, signs, known planes and statuses across block styles.
## Swapping the left and lower neighbour counts for the significance context changes the checksum.
## It also changes when every pass uses the cleanup fill, when zero sound passes walk the
## flags, or when a block reuses the previous block's flags.
## And when the row below a new coefficient is not visited in the same pass, or is though it is
## significant, when a neighbour's sign is lost, when the last stripe has rows the block has not,
## and when a vertically causal block looks at the line below its stripe.

import std/[assertions, random]
import nimJPEG2000io/[budget, coding, passes, segments, tables, types]
import ./blockencoder

const
  Planes = 5
  Ample = high(int64)
  Bands = [LL, HL, LH, HH]
  SeedHash = 14695981039346656037'u64

type Decoder = object
  scratch: BlockScratch
  coeff: Coeff
  budget: Budget
  work: int64

proc mix(hash: var uint64, value: uint64) =
  hash = (hash xor value) * 1099511628211'u64

proc makeSource(rng: var Rand, index, shift: int): Source =
  result =
    Source(width: 3 + index mod 4, height: 4 + index mod 6, band: Bands[index mod 4])
  for i in 0 ..< result.width * result.height:
    let
      magnitude =
        if i == 0:
          31
        else:
          rng.rand(31) shr rng.rand(4)
      offset = if i == 0 or rng.rand(3) == 0: shift else: 0
    var bits: PlaneSet
    for plane in 0 ..< Planes:
      if ((magnitude shr plane) and 1) != 0:
        bits.incl plane + offset
    result.planeSets.add bits
    result.values.add (if rng.rand(1) == 0: 1'i64 else: -1'i64)

proc join(
    spec: BlockSpec, style: Style, encoded: Encoded, data: var seq[byte]
): BlockBytes =
  var
    list: BlockSpans
    fed = spec
    budget: Budget
    i = 0
  doAssert initBudget(Ample, 0, 0, budget) == j2Ok
  for run in cuts(style.coding.blockFlags, 0, maxPasses(spec.codedPlanes)):
    let piece = encoded.segments[i]
    doAssert list.add(fed, run.passes, Span(offset: data.len, len: piece.len), budget) ==
      j2Ok
    data.add piece
    inc i
  doAssert list.join(fed, style, data, result, budget) == j2Ok

proc check(
    decoder: var Decoder,
    spec: BlockSpec,
    style: Style,
    data: openArray[byte],
    joined: BlockBytes,
    hash: var uint64,
) =
  var feature: J2kFeature
  let status = decodeBlock(
    spec, style, data, joined, decoder.scratch, decoder.coeff, decoder.budget, feature
  )
  let area = int(spec.width) * int(spec.height)
  decoder.work += int64(area) * spec.passes
  hash.mix uint64(ord(status))
  doAssert decoder.coeff.width == int(spec.width) and
    decoder.coeff.height == int(spec.height)
  for i in 0 ..< area:
    hash.mix uint64(decoder.coeff.magnitude[i])
    hash.mix uint64(decoder.coeff.negative[i])
    hash.mix uint64(decoder.coeff.known[i])

proc checksum(shift: int): uint64 =
  var
    rng = initRand(50437)
    decoder: Decoder
  doAssert initBudget(FlagBytes + CoeffBytes, Ample, 0, decoder.budget) == j2Ok
  result = SeedHash
  for index in 0 ..< 64:
    var style: Style
    for flag in BlockFlag:
      if ((index shr ord(flag)) and 1) != 0:
        style.coding.blockFlags.incl flag
    let
      source = rng.makeSource(index, shift)
      encoded = source.encode(Planes + shift, style)
      last = maxPasses(Planes + shift)
    var
      spec: BlockSpec
      feature: J2kFeature
      data, damaged: seq[byte]
    doAssert initBlock(
      source.width, source.height, source.band, Planes, spec, feature, shift
    ) == j2Ok
    let joined = spec.join(style, encoded, data)
    damaged = if joined.copied: joined.storage else: data
    for i in 0 ..< damaged.len:
      if (i + index) mod 5 == 0:
        damaged[i] = damaged[i] xor 0xFF
    var shortened = joined
    shortened.copied = false
    if joined.segmentCount == 0:
      shortened.span.len = joined.span.len div 2
    else:
      for i in 0 ..< joined.segmentCount:
        shortened.segments[i].len = joined.segments[i].len div 2
    # The endpoints in every style, and every intermediate pass count across the styles.
    for passes in 0 .. last:
      if passes == 0 or passes == last or passes mod 3 == index mod 3:
        spec.passes = int16(passes)
        decoder.check(spec, style, data, joined, result)
        if (passes + index) mod 2 == 0:
          decoder.check(spec, style, damaged, shortened, result)
  doAssert decoder.budget.charge(costWork, Ample - decoder.work) == j2Ok
  doAssert decoder.budget.charge(costWork, 1) == j2LimitReached
  doAssert decoder.budget.charge(costMemory, 1) == j2LimitReached

block coding_pass_checksums:
  for (shift, expected) in [
    (0, 9182160686651573491'u64),
    (5, 14389269611073965188'u64),
    (40, 13462429010432849951'u64),
  ]:
    let actual = checksum(shift)
    doAssert actual == expected,
      "coding pass checksum at shift " & $shift & ": " & $actual
