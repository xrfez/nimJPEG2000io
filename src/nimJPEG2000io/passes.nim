## Decodes the coding passes of one code-block into signs and magnitudes (T.800 Annex D).

import std/bitops
import ./[budget, coding, mq, rawbits, segments, source, tables, types]

const PassesUnsupportedFeatures* = {j2fHighThroughput}
  ## The features this module refuses.

# The passes visit stripes of four rows, and in them column by column (T.800 D.1). One word
# holds what they need to know of such a column. It has six lines, the four rows and the row
# on either side, and three columns, its own and the two beside it:
#
#   bits  0-17   significance, three bits a line from the row above to the row below: left
#                neighbour, own column, right neighbour
#   bits 18-35   the signs in the same order, set for negative, which count only beside a set
#                bit of significance
#   bits 36-47   three bits for each of the four rows: this plane's significance propagation
#                pass decoded it, it had its first refinement, and one bit without use
#
# So every kind of bit moves by three from one row to the next, and one shift leads to all that
# a row needs. The three lines around a row, its window, are the nine bits from that shift on:
#
#   0 1 2   the line above
#   3 4 5   its own line, with the coefficient itself in bit 4
#   6 7 8   the line below
#
# A set of rows is a word with one bit for each, at 0, 3, 6 and 9: the place of such a bit is
# the shift of its row. What a pass asks of the four rows it asks of all at once, as a set, and
# then it visits only the rows in it.
const
  RowsPerStripe = 4
  LineBits = 3
  SignShift = 18
  VisitedShift = 36
  RefinedShift = 37
  OwnShift = LineBits + 1 ## From a row's shift to the bit of the coefficient itself.
  LastRow = (RowsPerStripe - 1) * LineBits ## The shift of the last row.
  BelowLine = (RowsPerStripe + 1) * LineBits
    ## The first bit of the line below the stripe.
  AllRows = 0b001_001_001_001'u64
  AnySignificant = (1'u64 shl SignShift) - 1
  AnyVisited = AllRows shl VisitedShift
  WindowMask = 0x1FF'u64
  SoundSymbol = 0b1010
    ## The segmentation symbol. Any other says that bits of its plane went wrong (T.800 D.5).
  DroppedBit = 62
    # Takes the ones of planes that no magnitude keeps. It lies above every kept bit, and a
    # magnitude that has it is still positive.

type
  BlockScratch* = object
    ## What decoding a block needs beside its coefficients. Keep one and use it for every block.
    flags: seq[uint64]

  Coder = Mq | RawBits ## What a pass takes its bits from.

  Area = object
    width, height: int
    stride: int ## Words from a column to the one in the next stripe.

  Stripe = object
    word: int ## Index of the flags of its first column.
    first: int ## Index of its first coefficient.
    rows: uint64 ## The set of rows it has, fewer in the last one.

  WindowTable = array[int(WindowMask) + 1, uint8]
    ## The significance context of each window in one sub-band.

func windowContexts(): array[SubBand, WindowTable] =
  ## T.800 Table D.1 for each window.
  for band in SubBand:
    for window in 0 .. int(WindowMask):
      func at(bit: int): int =
        (window shr bit) and 1

      let around = Neighbours(
        horizontal: at(3) + at(5),
        vertical: at(1) + at(7),
        diagonal: at(0) + at(2) + at(6) + at(8),
      )
      result[band][window] = uint8(around.context(band))

func crossContexts(): array[256, uint8] =
  ## T.800 Tables D.2 and D.3 for each `cross`: twice the context, plus one for a flip.
  for cross in 0 .. 255:
    func side(bit: int): SignContribution =
      # Of an insignificant neighbour the sign does not count.
      if ((cross shr bit) and 1) == 0:
        0
      elif ((cross shr (bit - 1)) and 1) == 0:
        1
      else:
        -1

    let context = signContext(
      signContribution(side(3), side(5)), signContribution(side(1), side(7))
    )
    result[cross] = uint8(2 * context.label + int(context.flip))

const
  WindowContexts = windowContexts()
  CrossContexts = crossContexts()

func initArea(width, height: int): Area =
  Area(width: width, height: height, stride: width + 2)

func initArea(spec: BlockSpec): Area =
  initArea(spec.width, spec.height)

func stripeCount(area: Area): int =
  (area.height + RowsPerStripe - 1) div RowsPerStripe

func flagWords(area: Area): int =
  ## A word for each column of a stripe. The border of one word on every side saves each
  ## neighbour an edge check.
  (area.stripeCount + 2) * area.stride

func mostFlagWords(): int =
  ## The most words a block can need. A lower block of the same width needs no more, so the
  ## highest of each width stands for all.
  result = 0
  for width in 1 .. MaxBlockSide:
    let height = min(MaxBlockSide, MaxBlockSamples div width)
    result = max(result, initArea(width, height).flagWords)

const
  MaxFlagWords = mostFlagWords()
  FlagBytes* = MaxFlagWords * sizeof(uint64)
    ## The memory `decodeBlock` charges for one `BlockScratch`, for a caller that adds up what
    ## a decode holds before it starts.

iterator stripes(area: Area): Stripe =
  ## Yields the stripes in the order of the scan (T.800 D.1).
  for i in 0 ..< area.stripeCount:
    let
      top = RowsPerStripe * i
      missing = max(top + RowsPerStripe - area.height, 0)
    yield Stripe(
      word: (i + 1) * area.stride + 1,
      first: top * area.width,
      rows: AllRows shr (missing * LineBits),
    )

# From here to `cleanUp` nothing is checked by the compiler. Only `decodeBlock` leads to the
# passes, and what it refuses before the first one proves every index and every shift in them:
#
#   shift               0, 3, 6 or 9, as each set of rows is a part of `AllRows`.
#   flags[at +- stride +- 1]
#                       `at` is the word of one of the block's columns, so a neighbour lies in
#                       the border at the farthest, and `flagWords` counts that. `MaxFlagWords`
#                       is the most over all sizes `isBlock` lets pass, and `flags`, which is
#                       private, has that length since `start`.
#   negative[i], magnitude[i]
#                       `i` lies below width * height: only rows in `Stripe.rows` can become
#                       significant, and only significant ones are refined. `isBlock` keeps the
#                       area to `MaxBlockSamples`, and `Coeff.start` refuses shorter arrays.
#   1 shl plane         0 to 36, or `DroppedBit`. `isBlock` bounds the band's planes, and with
#                       at most `maxPasses` passes none goes below plane 0. `keptBit` brings
#                       the planes of a region of interest into the same range.
#   contexts, CrossContexts
#                       `window` keeps nine bits and `cross` eight, for tables of 512 and 256
#                       entries, which hold labels of `MqContext` only.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

func significant(word: uint64): uint64 {.inline.} =
  ## The rows whose own coefficient is significant.
  (word shr OwnShift) and AllRows

func besideSignificant(word: uint64): uint64 {.inline.} =
  ## The rows with a significant coefficient among their eight neighbours.
  # Gathers each line in its lowest bit, once without the own column and once with it.
  let
    sides = word or (word shr 2)
    lines = sides or (word shr 1)
  (lines or (sides shr LineBits) or (lines shr (2 * LineBits))) and AllRows

iterator shifts(rows: uint64): int =
  ## Yields the shift of each row in the set, the topmost first.
  var left = rows
  while left != 0:
    yield countTrailingZeroBits(left)
    left = left and (left - 1)

func rowOf(shift: int): int {.inline.} =
  ## The number of the row that has this shift.
  (shift * 11) shr 5 # A third of 0, 3, 6 and 9, without a division.

func window(word: uint64, shift: int): int {.inline.} =
  ## The significance of a row's coefficient and its eight neighbours.
  int((word shr shift) and WindowMask)

func cross(word: uint64, shift: int): int {.inline.} =
  ## The four neighbours that share an edge with a row's coefficient. Bits 1, 3, 5 and 7 are
  ## the significance of the one above, on the left, on the right and below. The bit under each
  ## is its sign.
  let lines = word shr shift
  int((lines and 0b10101010) or ((lines shr (SignShift + 1)) and 0b01010101))

proc decision(raw: var RawBits, context: MqContext): bool {.inline.} =
  ## Takes the place of the arithmetic coder's, without a context (T.800 D.6).
  raw.bit()

proc decodeSign(raw: var RawBits, word: uint64, shift: int): bool {.inline.} =
  ## True for negative: the bit itself, which no neighbour predicts (T.800 D-2).
  raw.bit()

proc decodeSign(mq: var Mq, word: uint64, shift: int): bool {.inline.} =
  ## True for negative (T.800 D.3.2).
  let context = int(CrossContexts[word.cross(shift)])
  mq.decision(context shr 1) xor ((context and 1) != 0)

proc tellSides(flags: var openArray[uint64], at, line: int, mark: uint64) {.inline.} =
  ## Tells the columns on either side of the one at `at` of its new coefficient, in the line
  ## that begins at bit `line`: it is the right neighbour of one and the left of the other.
  flags[at - 1] = flags[at - 1] or (mark shl (line + 2))
  flags[at + 1] = flags[at + 1] or (mark shl line)

proc becomeSignificant[C: Coder](
    coder: var C,
    flags: var openArray[uint64],
    word: var uint64,
    negative: var openArray[bool],
    magnitude: var openArray[int64],
    at, stride, shift, i: int,
    one: int64,
) {.inline.} =
  ## Decodes the sign that follows a coefficient's first one bit, `one`, and records both at
  ## `i`. `word` is the caller's copy of the flags at `at`: it is told here and stored there.
  let
    sign = coder.decodeSign(word, shift)
    mark = 1'u64 or (uint64(sign) shl SignShift)
  negative[i] = sign
  magnitude[i] = one
  word = word or (mark shl (shift + OwnShift))
  flags.tellSides(at, shift + LineBits, mark)
  # The outer rows are also a line of the stripe above or below.
  if shift == 0:
    let above = at - stride
    flags[above] = flags[above] or (mark shl (BelowLine + 1))
    flags.tellSides(above, BelowLine, mark)
  elif shift == LastRow:
    let below = at + stride
    flags[below] = flags[below] or (mark shl 1)
    flags.tellSides(below, 0, mark)

proc propagateSignificance[C: Coder](
    coder: var C,
    flags: var openArray[uint64],
    negative: var openArray[bool],
    magnitude: var openArray[int64],
    area: Area,
    contexts: WindowTable,
    plane: int,
) =
  ## Decodes the insignificant coefficients that have a significant neighbour (T.800 D.3.1).
  let one = 1'i64 shl plane
  var bits = coder # A copy of its own costs a pass fewer loads and stores.
  for stripe in area.stripes:
    for x in 0 ..< area.width:
      let at = stripe.word + x
      var word = flags[at]
      if (word and AnySignificant) != 0:
        let insignificant = stripe.rows and not word.significant
        var left = insignificant and word.besideSignificant
        if left != 0:
          while left != 0:
            let
              shift = countTrailingZeroBits(left)
              row = 1'u64 shl shift
            left = left xor row
            if bits.decision(int(contexts[word.window(shift)])):
              let i = stripe.first + rowOf(shift) * area.width + x
              bits.becomeSignificant(
                flags, word, negative, magnitude, at, area.stride, shift, i, one
              )
              # The row below has a significant neighbour now.
              left = left or ((row shl LineBits) and insignificant)
            word = word or (row shl VisitedShift)
          flags[at] = word
  coder = bits

proc refineMagnitude[C: Coder](
    coder: var C,
    flags: var openArray[uint64],
    magnitude: var openArray[int64],
    area: Area,
    plane: int,
    region: static bool,
) =
  ## Decodes one more bit of each coefficient that was significant before this plane
  ## (T.800 D.3.3). With a `region` it leaves out those that `settle` marked.
  var bits = coder
  for stripe in area.stripes:
    for x in 0 ..< area.width:
      let
        at = stripe.word + x
        word = flags[at]
        rows = word.significant and not (word shr VisitedShift)
      if rows != 0:
        let
          refined = word shr RefinedShift
          beside = word.besideSignificant
        for shift in rows.shifts:
          let
            isFirst = ((refined shr shift) and 1) == 0
            hasNeighbour = ((beside shr shift) and 1) != 0
            bit = bits.decision(refinementContext(isFirst, hasNeighbour))
            i = stripe.first + rowOf(shift) * area.width + x
          if not region or magnitude[i] >= 0:
            magnitude[i] = magnitude[i] or (int64(bit) shl plane)
        flags[at] = word or (rows shl RefinedShift)
  coder = bits

proc cleanUp(
    coder: var Mq,
    flags: var openArray[uint64],
    negative: var openArray[bool],
    magnitude: var openArray[int64],
    area: Area,
    contexts: WindowTable,
    plane: int,
) =
  ## Decodes the coefficients the other two passes left, and ends the plane (T.800 D.3.4).
  let one = 1'i64 shl plane
  var mq = coder
  for stripe in area.stripes:
    for x in 0 ..< area.width:
      let at = stripe.word + x
      var
        word = flags[at]
        rows = stripe.rows and not (word.significant or (word shr VisitedShift))
        found = false # Whether the first of `rows` is known to be a one.
      if rows == AllRows and (word and AnySignificant) == 0:
        # All four have context 0: one decision can settle them.
        rows = 0
        if mq.decision(RunLengthContext):
          let high = int(mq.decision(UniformContext))
          let row = 2 * high + int(mq.decision(UniformContext))
          rows = AllRows and (AllRows shl (row * LineBits))
          found = true
      for shift in rows.shifts:
        if found or mq.decision(int(contexts[word.window(shift)])):
          let i = stripe.first + rowOf(shift) * area.width + x
          mq.becomeSignificant(
            flags, word, negative, magnitude, at, area.stride, shift, i, one
          )
        found = false
      flags[at] = word and not AnyVisited
  coder = mq

{.pop.}

proc forgetBelow(flags: var openArray[uint64], area: Area) =
  ## Empties the line below each stripe, for vertically causal contexts (T.800 D.7). A pass
  ## writes that line only after it has left the stripe, so once before the next one is enough.
  # Its signs can stay: `crossContexts` passes over those of insignificant neighbours.
  const Below = 0b111'u64 shl BelowLine
  for word in flags.toOpenArray(0, area.flagWords - 1).mitems:
    word = word and not Below

proc countKnown(
    flags: openArray[uint64],
    known: var openArray[uint16],
    area: Area,
    zeroPlanes, passes: int,
) =
  ## Finds how many planes each coefficient has (T.800 D.2.1). The passes that began the last
  ## plane without its cleanup pass reached only some coefficients.
  # Of each plane, pass 1 is cleanup, 2 is significance propagation, and 0 is refinement.
  let
    whole = uint16(zeroPlanes + planesOf(passes))
    lastPass = passes mod 3
  if lastPass == 1:
    known.toOpenArray(0, area.width * area.height - 1).setAll(whole)
  elif passes > 0:
    for stripe in area.stripes:
      for x in 0 ..< area.width:
        let word = flags[stripe.word + x]
        var reached = word shr VisitedShift
        if lastPass == 0:
          reached = reached or word.significant
        for shift in stripe.rows.shifts:
          known[stripe.first + rowOf(shift) * area.width + x] =
            whole + uint16((reached shr shift) and 1)
  # With zero sound passes, start already set known to zeroPlanes.

proc start(scratch: var BlockScratch, area: Area, budget: var Budget): J2kStatus =
  ## Clears the flags of a block. The first call charges and allocates for the largest block.
  result = j2Ok
  if scratch.flags.len == 0:
    result = budget.charge(costMemory, FlagBytes)
    if result == j2Ok:
      scratch.flags = newSeq[uint64](MaxFlagWords)
  if result == j2Ok:
    scratch.flags.toOpenArray(0, area.flagWords - 1).setAll(0)

func refusal*(coding: CodingParams, feature: var J2kFeature): J2kStatus {.raises: [].} =
  ## Tells what `decodeBlock` refuses by name, before it looks at anything else: it returns
  ## `j2UnsupportedFeature` with the name in `feature` for another block coder than that of
  ## T.800, and `j2Ok` for any flags of that one, leaving `feature` as it is.
  # flagPredictable binds how an encoder ends a segment (T.800 D.4.2). The passes decode the
  # same with it.
  if coding.blockCoder != blockMq:
    feature = j2fHighThroughput
    result = j2UnsupportedFeature
  else:
    result = j2Ok

proc release*(scratch: var BlockScratch, budget: var Budget): J2kStatus {.raises: [].} =
  ## Drops the storage and returns its charge to the budget that `decodeBlock` was given.
  result = budget.releaseMemory(int64(scratch.flags.len) * sizeof(uint64))
  if result == j2Ok:
    scratch = BlockScratch()

func segmentsOf(flags: set[BlockFlag], passes: int): int =
  ## How many segments `cuts` makes of a block's first passes.
  if flagTerminateAll in flags:
    result = passes
  else:
    result = 0
    for _ in cuts(flags, 0, passes):
      inc result

func covers(joined: BlockBytes, flags: set[BlockFlag], passes: int): bool =
  ## Whether each segment of the passes lies inside `joined.span`, which itself lies in its
  ## bytes.
  let needed = segmentsOf(flags, passes)
  result = needed <= min(joined.segmentCount, joined.segments.len)
  if result:
    let stop = joined.span.offset + joined.span.len
    for i in 0 ..< needed:
      let segment = joined.segments[i]
      if segment.offset < joined.span.offset or segment.len < 0 or
          segment.len > stop - segment.offset:
        return false

func checkSpan(data: openArray[byte], joined: BlockBytes): J2kStatus =
  ## Whether the block's bytes lie where `joined` says, in the storage or in the data.
  var cursor: Cursor
  if joined.copied:
    initCursor(joined.storage, joined.span.offset, joined.span.len, cursor)
  else:
    initCursor(data, joined.span.offset, joined.span.len, cursor)

func checkBytes(
    data: openArray[byte], joined: BlockBytes, flags: set[BlockFlag], passes: int
): J2kStatus =
  ## Whether the block's bytes are there, with a segment for each pass that needs one.
  result = checkSpan(data, joined)
  if result == j2Ok:
    let fits =
      if severalSegments(flags):
        joined.covers(flags, passes)
      else:
        joined.segmentCount == 0
    if not fits:
      result = j2InvalidRequest

proc start[C: Coder](
    coder: var C, data: openArray[byte], joined: BlockBytes, segment: Span
) =
  ## Starts a segment that was checked to lie in the block's bytes, so this cannot fail.
  if joined.copied:
    discard coder.start(joined.storage, segment)
  else:
    discard coder.start(data, segment)

proc decodePass[C: Coder](
    coder: var C,
    scratch: var BlockScratch,
    coeff: var Coeff,
    area: Area,
    contexts: WindowTable,
    kind, plane: int,
    region: static bool,
) {.inline.} =
  ## Decodes one pass. `kind` is the pass's number in the block modulo three: the first plane has
  ## a cleanup pass only, each other one all three (T.800 D.3), so it begins with significance
  ## propagation. `plane` is the bit of the magnitudes that takes what the pass finds.
  case kind
  of 0:
    when C is Mq: # No cleanup pass is raw (T.800 D.6).
      coder.cleanUp(
        scratch.flags, coeff.negative, coeff.magnitude, area, contexts, plane
      )
  of 1:
    coder.propagateSignificance(
      scratch.flags, coeff.negative, coeff.magnitude, area, contexts, plane
    )
  else:
    coder.refineMagnitude(scratch.flags, coeff.magnitude, area, plane, region)

proc readSymbol(mq: var Mq): int =
  ## Decodes the four bits that follow a cleanup pass in a style with segmentation symbols
  ## (T.800 D.5).
  result = 0
  for _ in 0 ..< 4:
    result = 2 * result + int(mq.decision(UniformContext))

proc endPass(
    mq: var Mq, flags: set[BlockFlag], scratch: var BlockScratch, area: Area, kind: int
): bool =
  ## Does what the style asks for after a pass. False when the segmentation symbol of the plane
  ## that the pass ends is wrong.
  result = true
  if flagSegmentation in flags and kind == 0:
    result = mq.readSymbol() == SoundSymbol
  if flagReset in flags:
    mq.resetContexts()
  if flagCausal in flags:
    scratch.flags.forgetBelow(area)

# A block with a region of interest has the planes of the band twice (T.800 H.1). The first Mb
# hold the coefficients of the region. Those behind the first s, which is where the planes begin
# that the band has without a region, hold the background. A coefficient with a one among the
# first Mb keeps those, any other the Mb behind the first s, so one magnitude is room enough.
# With the planes counted from the lowest:
#
#   planes from s up     written s bits lower. After them, `settle` marks what is not zero.
#   planes below s       written as they are to the magnitudes that are not marked. Planes from
#                        Mb up, of which there are some when s is larger, go to `DroppedBit`.

func keptBit(spec: BlockSpec, plane: int, region: static bool): int {.inline.} =
  ## The bit of the magnitudes for the ones of `plane`, counted from the block's lowest.
  if not region:
    plane
  elif plane >= int(spec.shift):
    plane - int(spec.shift)
  elif plane < spec.planes:
    plane
  else:
    DroppedBit

proc settle(coeff: var Coeff) =
  ## Marks the magnitudes that have a one among the first Mb planes, by turning them negative.
  ## The passes of later planes then leave them alone.
  for i in 0 ..< coeff.width * coeff.height:
    coeff.magnitude[i] = -coeff.magnitude[i]

proc realign(coeff: var Coeff, spec: BlockSpec) =
  ## Turns settled coefficients, known in planes of the block, into those the band has without a
  ## region of interest (T.800 H.1).
  let
    planes = uint16(spec.planes)
    shift = uint16(spec.shift)
    own = (1'i64 shl spec.planes) - 1
  for i in 0 ..< coeff.width * coeff.height:
    let known = coeff.known[i]
    if coeff.magnitude[i] < 0: # Step 3, or step 2 when fewer planes are known.
      coeff.magnitude[i] = -coeff.magnitude[i]
      coeff.known[i] = min(known, planes)
    elif known >= planes: # Step 4.
      coeff.magnitude[i] = coeff.magnitude[i] and own
      coeff.known[i] = known - min(known, shift)
    # Its first one can lie in a plane that is not kept.
    coeff.negative[i] = coeff.negative[i] and coeff.magnitude[i] != 0

proc decodePasses(
    data: openArray[byte],
    joined: BlockBytes,
    flags: set[BlockFlag],
    scratch: var BlockScratch,
    coeff: var Coeff,
    spec: BlockSpec,
    passes: int,
    region: static bool,
): int =
  ## Decodes the passes segment by segment, each from its own bytes. The contexts of the
  ## arithmetic coder go on from one pass to the next, unless the style resets them. Returns how
  ## many passes are sound: all, or those of the planes above the first wrong segmentation
  ## symbol, where it stops. With a `region` the magnitudes are left settled, for `realign`.
  let
    area = initArea(spec)
    top = spec.codedPlanes - 1
    betweenPasses = flags * {flagReset, flagCausal, flagSegmentation}
  var
    mq = Mq()
    raw: RawBits
    segment, pass = 0
    plane = top
  result = passes
  block decoding:
    for run in cuts(flags, 0, passes):
      let bytes =
        if severalSegments(flags):
          joined.segments[segment]
        else:
          joined.span
      if run.raw:
        raw.start(data, joined, bytes)
      else:
        mq.start(data, joined, bytes)
      for _ in 0 ..< run.passes:
        let kind = pass mod 3
        if kind == 1:
          dec plane
          when region:
            if plane == int(spec.shift) - 1:
              coeff.settle()
        let bit = spec.keptBit(plane, region)
        if run.raw:
          raw.decodePass(
            scratch, coeff, area, WindowContexts[spec.band], kind, bit, region
          )
        else:
          mq.decodePass(
            scratch, coeff, area, WindowContexts[spec.band], kind, bit, region
          )
        if betweenPasses != {}:
          if not mq.endPass(betweenPasses, scratch, area, kind):
            result = maxPasses(top - plane) # Those of the planes above this one.
            break decoding
        inc pass
      inc segment
  when region:
    if plane >= int(spec.shift):
      coeff.settle()

proc dropUnknown(coeff: var Coeff, planes: int) =
  ## Clears the bits of the band's `planes` that do not count as known.
  for i in 0 ..< coeff.width * coeff.height:
    let missing = planes - int(coeff.known[i])
    coeff.magnitude[i] = (coeff.magnitude[i] shr missing) shl missing
    coeff.negative[i] = coeff.negative[i] and coeff.magnitude[i] != 0

proc decodeCoefficients(
    data: openArray[byte],
    joined: BlockBytes,
    flags: set[BlockFlag],
    scratch: var BlockScratch,
    coeff: var Coeff,
    spec: BlockSpec,
    passes: int,
): J2kStatus =
  ## Decodes the passes of a block that was checked, and finds what is known of each coefficient.
  ## Returns `j2DamagedData` when a segmentation symbol was wrong.
  # Chosen once: a block without a region of interest does no work for one.
  let
    region = spec.shift > 0
    sound =
      if region:
        decodePasses(data, joined, flags, scratch, coeff, spec, passes, true)
      else:
        decodePasses(data, joined, flags, scratch, coeff, spec, passes, false)
  scratch.flags.countKnown(coeff.known, initArea(spec), spec.zeroPlanes, sound)
  if region:
    coeff.realign(spec)
  if sound < passes:
    coeff.dropUnknown(spec.planes)
    result = j2DamagedData
  else:
    result = j2Ok

func isBlock(spec: BlockSpec): bool =
  ## Whether `initBlock` and `setZeroPlanes` can have made it. Of its passes nothing is said:
  ## those beyond the planes are ignored, and the budget refuses a count below zero. The passes
  ## index and shift without checks because of this.
  isBlockSize(spec.width, spec.height) and spec.planes in 0 .. MaxPlanes and
    spec.zeroPlanes >= 0 and spec.codedPlanes >= 0

proc decodeBlock*(
    spec: BlockSpec,
    style: Style,
    data: openArray[byte],
    joined: BlockBytes,
    scratch: var BlockScratch,
    coeff: var Coeff,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Decodes a block from `initBlock` into `coeff`. `style` and `data` are what `join` was
  ## given, `joined` is what it returned.
  ##
  ## A block with a region of interest comes out as if there had been none, with at most the
  ## band's own planes: each coefficient, of the region or behind it, has the bits and the known
  ## planes that T.800 H.1 leaves it.
  ##
  ## Passes beyond those the block's planes have are ignored. Bytes that end before the passes
  ## do are no error: the arithmetic decoder and the raw bits go on as if bytes FF followed
  ## (T.800 D.4.1 and D.6), also for a block with passes and no bytes. When the style ends more
  ## segments than one, this holds for each by itself: one with too few bytes takes none from
  ## the next.
  ##
  ## Damage is found only by a style with segmentation symbols (T.800 D.5), and any bytes give
  ## some coefficients. A wrong symbol says that bits of the plane it ends went wrong, and what
  ## follows was decoded from them. So the block then keeps the planes above that one, as if
  ## it had no more passes, and the status is `j2DamagedData`: `coeff` is as good to use as after
  ## `j2Ok`. When the first plane is the wrong one, every coefficient is zero.
  ##
  ## Charges the block's area times its passes as work before it decodes, and the memory of
  ## `scratch` and `coeff` on first use. Later calls use both without a memory charge, whatever
  ## budget they are given: `release` both before you use another budget.
  ##
  ## Returns `j2LimitReached` when a charge is refused, and `j2CutData` or `j2InvalidRequest`
  ## for a span that does not lie in its bytes. Returns `j2InvalidRequest` for a `spec` that no
  ## `initBlock` and `setZeroPlanes` make, and for a `coeff` whose arrays are too short for
  ## `Coeff.start`. Returns `j2InvalidRequest` when the segment of a pass to decode does not lie inside `joined.span`, and when `joined` was made for another
  ## style: it lacks a segment for a pass that needs one, or has segments though the style ends
  ## none before the block's last pass.
  ## For a style that is not built, returns `j2UnsupportedFeature` with its name in `feature`.
  ## After these failures `coeff` still holds what it held before.
  result = refusal(style.coding, feature)
  if result == j2Ok and not spec.isBlock:
    result = j2InvalidRequest
  if result == j2Ok:
    let
      flags = style.coding.blockFlags
      passes = min(int(spec.passes), maxPasses(spec.codedPlanes))
    result = budget.charge(costWork, int64(spec.width) * spec.height * passes)
    if result == j2Ok:
      result = checkBytes(data, joined, flags, passes)
    if result == j2Ok:
      result = scratch.start(initArea(spec), budget)
    if result == j2Ok:
      result = coeff.start(spec, budget)
    if result == j2Ok:
      result = decodeCoefficients(data, joined, flags, scratch, coeff, spec, passes)
