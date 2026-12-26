## Decodes the coding passes of one code-block into signs and magnitudes (T.800 Annex D).

import ./[budget, coding, mq, rawbits, segments, source, tables, types]

const PassesUnsupportedFeatures* = {j2fHighThroughput}
  ## The features this module refuses.

# The passes visit stripes of four rows, and in them column by column (T.800 D.1). One word
# holds what they need to know of such a column. Its lines are the four rows and the row on
# either side:
#
#   bits 0-17   significance, three bits a line: left neighbour, own column, right neighbour
#   bits 18-23  signs of the own column, a bit a line, set for negative
#   bits 24-27  for each row: this plane's significance propagation pass decoded it
#   bits 28-31  for each row: it had its first refinement
#
# So the three lines around a row, its window, are nine neighbouring bits, and the window of
# the next row begins three bits further.
const
  RowsPerStripe = 4
  LineBits = 3
  SignBits = 18
  VisitedBits = 24
  RefinedBits = 28
  AnySignificant = (1'u32 shl SignBits) - 1
  AnyVisited = 0xF'u32 shl VisitedBits
  AnyRefined = 0xF'u32 shl RefinedBits
  LeftOfLine = 0b001'u32
  OwnInLine = 0b010'u32
  RightOfLine = 0b100'u32
  WindowMask = 0x1FF'u32
  Self = OwnInLine shl LineBits ## The coefficient itself in its window.
  AllRowsSignificant = 0b010_010_010_010'u32 shl LineBits
  Around = WindowMask and not Self ## Its eight neighbours.
  MaxFlagWords = (MaxBlockSamples + 2) * 3
    ## A border of one word on every side saves each neighbour an edge check. It costs most for
    ## a single stripe, and that is longest with one row.
  FlagBytes* = MaxFlagWords * sizeof(uint32)
    ## The memory `decodeBlock` charges for one `BlockScratch`, for a caller that adds up what
    ## a decode holds before it starts.
  SoundSymbol = 0b1010
    ## The segmentation symbol. Any other says that bits of its plane went wrong (T.800 D.5).
  DroppedBit = 62
    # Takes the ones of planes that no magnitude keeps. It lies above every kept bit, and a
    # magnitude that has it is still positive.

type
  BlockScratch* = object
    ## What decoding a block needs beside its coefficients. Keep one and use it for every block.
    flags: seq[uint32]

  Coder = Mq | RawBits ## What a pass takes its bits from.

  Area = object
    width, height: int
    stride: int ## Words from a column to the one in the next stripe.

  Column = object ## Four rows of one column, fewer in the last stripe.
    word: int ## Index of its flags.
    first: int ## Index of its top coefficient.
    rows: int

func windowContexts(): array[SubBand, array[int(WindowMask) + 1, uint8]] =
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

const WindowContexts = windowContexts()

func initArea(spec: BlockSpec): Area =
  Area(width: spec.width, height: spec.height, stride: int(spec.width) + 2)

func stripes(area: Area): int =
  (area.height + RowsPerStripe - 1) div RowsPerStripe

iterator columns(area: Area): Column =
  ## Yields the columns in the order of the scan (T.800 D.1).
  for stripe in 0 ..< area.stripes:
    let top = stripe * RowsPerStripe
    for x in 0 ..< area.width:
      yield Column(
        word: (stripe + 1) * area.stride + 1 + x,
        first: top * area.width + x,
        rows: min(RowsPerStripe, area.height - top),
      )

func window(flags: uint32, row: int): uint32 {.inline.} =
  (flags shr (row * LineBits)) and WindowMask

func visited(row: int): uint32 {.inline.} =
  1'u32 shl (VisitedBits + row)

func refined(row: int): uint32 {.inline.} =
  1'u32 shl (RefinedBits + row)

func side(significant, negative: uint32): SignContribution {.inline.} =
  ## The state of one neighbour from the lowest bits. Only a significant one is negative.
  SignContribution(int(significant and 1) - 2 * int(negative and 1))

proc noteSignificant(
    flags: var openArray[uint32], word, line: int, negative: bool
) {.inline.} =
  ## Tells a column and the two beside it that its coefficient in `line` is significant.
  let shift = line * LineBits
  flags[word - 1] = flags[word - 1] or (RightOfLine shl shift)
  flags[word] =
    flags[word] or (OwnInLine shl shift) or (uint32(negative) shl (SignBits + line))
  flags[word + 1] = flags[word + 1] or (LeftOfLine shl shift)

proc decision(raw: var RawBits, context: MqContext): bool {.inline.} =
  ## Takes the place of the arithmetic coder's, without a context (T.800 D.6).
  raw.bit()

proc decodeSign(
    raw: var RawBits, flags: openArray[uint32], word, row: int
): bool {.inline.} =
  ## True for negative: the bit itself, which no neighbour predicts (T.800 D-2).
  raw.bit()

proc decodeSign(mq: var Mq, flags: openArray[uint32], word, row: int): bool {.inline.} =
  ## True for negative (T.800 D.3.2).
  let
    around = flags[word].window(row)
    signs = flags[word] shr (SignBits + row)
      # The row above, the row itself, the row below.
    beside = SignBits + row + 1
    horizontal = signContribution(
      side(around shr 3, flags[word - 1] shr beside),
      side(around shr 5, flags[word + 1] shr beside),
    )
    vertical =
      signContribution(side(around shr 1, signs), side(around shr 7, signs shr 2))
    context = signContext(horizontal, vertical)
  result = mq.decision(context.label) xor context.flip

proc becomeSignificant[C: Coder](
    coder: var C,
    flags: var openArray[uint32],
    negative: var openArray[bool],
    magnitude: var openArray[int64],
    area: Area,
    column: Column,
    row, plane: int,
) {.inline.} =
  ## Decodes the sign that follows a coefficient's first one bit, and records both.
  let
    sign = coder.decodeSign(flags, column.word, row)
    i = column.first + row * area.width
  negative[i] = sign
  magnitude[i] = 1'i64 shl plane
  flags.noteSignificant(column.word, row + 1, sign)
  # The outer rows are also a line of the stripe above or below.
  if row == 0:
    flags.noteSignificant(column.word - area.stride, RowsPerStripe + 1, sign)
  elif row == RowsPerStripe - 1:
    flags.noteSignificant(column.word + area.stride, 0, sign)

proc propagateSignificance[C: Coder](
    coder: var C,
    flags: var openArray[uint32],
    negative: var openArray[bool],
    magnitude: var openArray[int64],
    area: Area,
    band: SubBand,
    plane: int,
) =
  ## Decodes the insignificant coefficients that have a significant neighbour (T.800 D.3.1).
  var bits = coder # A copy of its own costs a pass fewer loads and stores.
  for column in area.columns:
    let word = flags[column.word]
    # A fully significant column saves four row tests. Missing rows in the last stripe
    # have no own significance bits, so a partial column keeps the normal scan.
    if (word and AnySignificant) != 0 and
        (word and AllRowsSignificant) != AllRowsSignificant:
      for row in 0 ..< column.rows:
        # Read again for each row: the one above may just have become significant.
        let window = flags[column.word].window(row)
        if (window and Self) == 0 and (window and Around) != 0:
          if bits.decision(int(WindowContexts[band][int(window)])):
            bits.becomeSignificant(flags, negative, magnitude, area, column, row, plane)
          flags[column.word] = flags[column.word] or visited(row)
  coder = bits

proc refineMagnitude[C: Coder](
    coder: var C,
    flags: var openArray[uint32],
    magnitude: var openArray[int64],
    area: Area,
    plane: int,
    region: static bool,
) =
  ## Decodes one more bit of each coefficient that was significant before this plane
  ## (T.800 D.3.3). With a `region` it leaves out those that `settle` marked.
  const LaterContext = refinementContext(false, false)
  var bits = coder
  for column in area.columns:
    var word = flags[column.word]
    if (word and AnyRefined) == AnyRefined:
      # A refined bit is set only on a significant row, and significance is never lost. Propagation
      # visits only rows that were insignificant when it came to them, and cleanup clears the visits
      # before the next plane. So four refined bits mean four significant rows, none visited. They
      # share one context, saving four context selections and flag updates.
      for row in 0 ..< RowsPerStripe:
        let
          bit = bits.decision(LaterContext)
          i = column.first + row * area.width
        if not region or magnitude[i] >= 0:
          magnitude[i] = magnitude[i] or (int64(bit) shl plane)
    elif (word and AnySignificant) != 0:
      for row in 0 ..< column.rows:
        let window = word.window(row)
        if (window and Self) != 0 and (word and visited(row)) == 0:
          let
            context =
              refinementContext((word and refined(row)) == 0, (window and Around) != 0)
            bit = bits.decision(context)
            i = column.first + row * area.width
          if not region or magnitude[i] >= 0:
            magnitude[i] = magnitude[i] or (int64(bit) shl plane)
          word = word or refined(row)
      flags[column.word] = word
  coder = bits

proc cleanUp(
    coder: var Mq,
    flags: var openArray[uint32],
    negative: var openArray[bool],
    magnitude: var openArray[int64],
    area: Area,
    band: SubBand,
    plane: int,
) =
  ## Decodes the coefficients the other two passes left, and ends the plane (T.800 D.3.4).
  var mq = coder
  for column in area.columns:
    let initial = flags[column.word]
    # A fully significant column saves four row tests. It can still have visited bits to clear.
    if (initial and AllRowsSignificant) != AllRowsSignificant:
      var row = 0
      if column.rows == RowsPerStripe and (initial and AnySignificant) == 0:
        # All four have context 0, and so none was visited: one decision can settle them.
        row = RowsPerStripe
        if mq.decision(RunLengthContext):
          let high = int(mq.decision(UniformContext))
          row = 2 * high + int(mq.decision(UniformContext))
          mq.becomeSignificant(flags, negative, magnitude, area, column, row, plane)
          inc row
      while row < column.rows:
        let
          word = flags[column.word]
          window = word.window(row)
        if (window and Self) == 0 and (word and visited(row)) == 0:
          if mq.decision(int(WindowContexts[band][int(window)])):
            mq.becomeSignificant(flags, negative, magnitude, area, column, row, plane)
        inc row
    flags[column.word] = flags[column.word] and not AnyVisited
  coder = mq

proc forgetBelow(flags: var openArray[uint32], area: Area) =
  ## Empties the line below each stripe, for vertically causal contexts (T.800 D.7). A pass
  ## writes that line only after it has left the stripe, so once before the next one is enough.
  const
    Line = RowsPerStripe + 1
    Below = (LeftOfLine or OwnInLine or RightOfLine) shl (Line * LineBits)
    BelowNegative = 1'u32 shl (SignBits + Line)
  for word in 0 ..< (area.stripes + 2) * area.stride:
    flags[word] = flags[word] and not (Below or BelowNegative)

proc countKnown(
    flags: openArray[uint32],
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
    let refinedToo = lastPass == 0
    for column in area.columns:
      let word = flags[column.word]
      for row in 0 ..< column.rows:
        let
          wasVisited = (word and visited(row)) != 0
          isSignificant = (word.window(row) and Self) != 0
          reached = wasVisited or (refinedToo and isSignificant)
        known[column.first + row * area.width] = whole + uint16(reached)
  # With zero sound passes, start already set known to zeroPlanes.

proc start(scratch: var BlockScratch, area: Area, budget: var Budget): J2kStatus =
  ## Clears the flags of a block. The first call charges and allocates for the largest block.
  result = j2Ok
  if scratch.flags.len == 0:
    result = budget.charge(costMemory, FlagBytes)
    if result == j2Ok:
      scratch.flags = newSeq[uint32](MaxFlagWords)
  if result == j2Ok:
    let last = (area.stripes + 2) * area.stride - 1
    scratch.flags.toOpenArray(0, last).setAll(0)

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
  result = budget.releaseMemory(int64(scratch.flags.len) * sizeof(uint32))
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
    band: SubBand,
    kind, plane: int,
    region: static bool,
) {.inline.} =
  ## Decodes one pass. `kind` is the pass's number in the block modulo three: the first plane has
  ## a cleanup pass only, each other one all three (T.800 D.3), so it begins with significance
  ## propagation. `plane` is the bit of the magnitudes that takes what the pass finds.
  case kind
  of 0:
    when C is Mq: # No cleanup pass is raw (T.800 D.6).
      coder.cleanUp(scratch.flags, coeff.negative, coeff.magnitude, area, band, plane)
  of 1:
    coder.propagateSignificance(
      scratch.flags, coeff.negative, coeff.magnitude, area, band, plane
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
    mq: Mq
    raw: RawBits
    segment, pass = 0
    plane = top
  mq.resetContexts()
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
          raw.decodePass(scratch, coeff, area, spec.band, kind, bit, region)
        else:
          mq.decodePass(scratch, coeff, area, spec.band, kind, bit, region)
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
  ## those beyond the planes are ignored, and the budget refuses a count below zero.
  spec.width in 1 .. MaxBlockSide and spec.height in 1 .. MaxBlockSide and
    int(spec.width) * int(spec.height) <= MaxBlockSamples and
    spec.planes in 0 .. MaxPlanes and spec.zeroPlanes >= 0 and spec.codedPlanes >= 0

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
