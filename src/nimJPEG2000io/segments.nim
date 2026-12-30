## What a code-block consists of: its bytes in the file, where they are cut into codeword
## segments, and the coefficients they decode to.
## Unless a routine says otherwise, a call that fails leaves its arguments unchanged.

import ./[budget, coding, tables, types]

const
  MaxBlockSamples* = 4096 ## The largest area of a code-block (T.800 Table A.18).
  MaxBlockSide* = 1024 ## The largest width or height of a code-block (T.800 Table A.18).
  MaxPlanes* = 37
    ## The most bit-planes a band has without a region of interest (T.800 E-2).
  MaxShift* = 255
    ## The most bit-planes a region of interest puts on top of a band's own (T.800 A.6.3).
  MaxPasses* = 3 * (MaxPlanes + MaxShift) - 2
    ## The most coding passes of a block (`maxPasses`), with a region of interest.
  MaxPacketPasses* = 164
    ## The most coding passes one packet can bring to a block (T.800 Table B.4). Only a block
    ## with a region of interest can have more.
  FirstRawPass = 10
    # The bypass begins with the fifth bit-plane that is not empty. Before it come one pass of
    # the first and three of each of the next three (T.800 D.6). The planes that a region of
    # interest adds count like the others: Table D.9 numbers those of the coded block.
  MinCapacity = 64
  MaxLinks = int64(high(uint32)) # The most spans that `SpanLink.next` can name.
  SegmentsUnsupportedFeatures* = {j2fHighThroughput} ## The features this module refuses.

type
  BlockSpec* = object
    ## One code-block. Its bytes lie in a `BlockSpans`, so a block owns no memory.
    width*, height*: int16
    band*: SubBand
    shift*: uint8
      ## The scaling value s of a region of interest (T.800 H.1), zero without one. The block has
      ## that many bit-planes on top of the band's own.
    planes*: int16
      ## Mb: the bit-planes the band can have (T.800 E-2), without the shift.
    zeroPlanes*: int16
      ## The empty ones at the top of all, which no pass codes (T.800 B.10.5).
    passes*: int16 ## Coding passes so far. Zero until a packet includes the block.
    first, last: int ## Links to its spans: an index plus one, zero for none.

  SpanLink = object
    # One is held for every span of a tile. The two small fields share a word.
    span: Span
    next: uint32
    pass: uint16 ## The block's passes before those the span carries.

  BlockSpans* = object
    ## The spans of all blocks in one array, in the order the packets bring them. Each block
    ## chains its own: packets of one layer visit many blocks before the next layer comes back
    ## to the first, so a block's spans are rarely neighbours, and a range would have to move.
    links: seq[SpanLink]
      # A link is an index plus one, so that a zeroed block has no spans.
    used: int

  Run* = object ## Consecutive coding passes in one codeword segment.
    passes*: int
    raw*: bool ## Plain bits carry the passes, not the arithmetic coder (T.800 D.6).
    ends*: bool
      ## The style ends the segment after these passes. If false, the block's next passes go on
      ## in the same segment, also when a later packet brings them.

  Runs* = object
    ## The pieces of one `split`. Entries of `list` from `count` on mean nothing.
    count*: int
    list*: array[MaxPacketPasses, Run] ## Room for a segment a pass.

  BlockBytes* = object
    ## A block's bytes in one piece. Keep one and use it for every block.
    copied*: bool ## `span` is in `storage`. If false, it is in the caller's data.
    span*: Span
    storage*: seq[byte]
    segmentCount*: int
      ## The entries of `segments` in use, one for each segment that `cuts` gives the block's
      ## passes. Zero for a style that ends none before the block's last pass: `span` is then
      ## the only segment.
    segments*: array[MaxPasses, Span]
      ## Where the bytes of each segment lie, inside `span`. One without bytes has length zero.

  Coeff* = object
    ## The coefficients of one decoded block, row by row without gaps. The arrays hold
    ## `MaxBlockSamples` entries, of which the first `width * height` belong to the block.
    width*, height*: int
    negative*: seq[bool]
    magnitude*: seq[int64] ## Bit-plane 0 of the band is bit 0.
    known*: seq[uint16]
      ## Nb: how many planes from the top are decoded, the empty ones included (T.800 D.2.1).
      ## `decodeBlock` leaves at most the band's own Mb, also with a region of interest: it is
      ## then the Nb of T.800 H-2. Wider than a byte for the up to 292 planes before that.

proc grow*[T](
    storage: var seq[T], needed: int64, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Makes room for `needed` entries, at least twice as many as before when there are too few.
  ## The memory is charged first; a refused charge leaves `storage` as it is. What stays charged
  ## is that of all entries.
  if needed <= storage.len:
    result = j2Ok
  else:
    let
      old = storage.len
      size = max(needed, max(2 * int64(old), MinCapacity))
    # Old and new storage are both live while the entries move.
    result = budget.charge(costMemory, size * sizeof(T))
    if result == j2Ok:
      storage.setLen(int(size))
      result = budget.releaseMemory(int64(old) * sizeof(T))

func maxPasses*(planes: int): int {.raises: [].} =
  ## The most coding passes for `planes` coded bit-planes: the first has a cleanup pass only,
  ## each other one three passes (T.800 D.3). Without planes there are none.
  if planes <= 0:
    0
  else:
    3 * planes - 2

func planesOf*(passes: int): int {.inline, raises: [].} =
  ## How many coded bit-planes end with one of a block's first `passes` passes: those that have
  ## their cleanup pass. The inverse of `maxPasses`.
  (passes + 2) div 3

func codedPlanes*(spec: BlockSpec): int {.inline, raises: [].} =
  ## The bit-planes that the block's passes code: the band's own and those of the region of
  ## interest (T.800 H-3), without the empty ones at the top.
  int(spec.planes) + int(spec.shift) - int(spec.zeroPlanes)

func isBlockSize*(width, height: int64): bool {.raises: [].} =
  ## Whether a code-block can have these sides: 1 to `MaxBlockSide` each, with an area of at
  ## most `MaxBlockSamples`.
  width in 1'i64 .. MaxBlockSide and height in 1'i64 .. MaxBlockSide and
    width * height <= MaxBlockSamples

proc initBlock*(
    width, height: int64, band: SubBand, planes, shift: int, spec: var BlockSpec
): J2kStatus {.raises: [].} =
  ## Starts a block that no packet has included yet. `planes` is Mb. A header can make it zero
  ## or negative (T.800 E-2): then the band has no planes. `shift` is the scaling value s of the
  ## component's region of interest (`Region.shift`), zero without one. Its planes are not
  ## counted in `planes`.
  ## Returns `j2InvalidRequest` for a side outside 1 to `MaxBlockSide`, an area over
  ## `MaxBlockSamples`, more than `MaxPlanes` planes, or a shift outside 0 to `MaxShift`.
  if not isBlockSize(width, height):
    result = j2InvalidRequest
  elif planes > MaxPlanes or shift < 0 or shift > MaxShift:
    result = j2InvalidRequest
  else:
    spec = BlockSpec(
      width: int16(width),
      height: int16(height),
      band: band,
      shift: uint8(shift),
      planes: int16(max(planes, 0)),
    )
    result = j2Ok

proc initBlock*(
    width, height: int64,
    band: SubBand,
    planes: int,
    spec: var BlockSpec,
    feature: var J2kFeature,
    shift: int,
): J2kStatus {.raises: [], deprecated: "give `shift` before `spec`, without `feature`".} =
  ## The same with the parameters that tests/fuzz/fpasses.nim gives. `feature` stays as it is.
  initBlock(width, height, band, planes, shift, spec)

proc setZeroPlanes*(spec: var BlockSpec, count: int): J2kStatus {.raises: [].} =
  ## Records the empty bit-planes a packet header gives when it first includes the block.
  ## Returns `j2BadPacket` for more than the band and its region of interest have.
  if count < 0:
    result = j2InvalidRequest
  elif count > int(spec.planes) + int(spec.shift):
    result = j2BadPacket
  else:
    spec.zeroPlanes = int16(count)
    result = j2Ok

proc add*(
    list: var BlockSpans,
    spec: var BlockSpec,
    passes: int,
    span: Span,
    budget: var Budget,
): J2kStatus {.raises: [].} =
  ## Adds the next coding passes of a block, at least one, and the bytes that carry them. An
  ## empty span adds the passes alone. Returns `j2BadPacket` for more passes than the block's
  ## planes have, `j2InvalidRequest` for less than one pass or more than `MaxPacketPasses`, a
  ## negative offset or length, or a block that links past the end of the list, and
  ## `j2LimitReached` when the list cannot grow: memory is charged before it does, and no list
  ## holds more than 2^32 - 1 spans.
  ##
  ## Each span takes 24 bytes. A style that ends a segment after every pass has a span for each
  ## pass with bytes, the default one for each block of each packet, and the bypass lies
  ## between them: 2,743 terminated passes in a picture of 30 kB hold 66 kB. The list doubles
  ## when it is full, so it can hold twice that, and the old and the new storage are both
  ## charged while the entries move.
  ##
  ## A block from before `clear` or `release` that still lies inside the list is not
  ## recognised: it reads and extends the spans of other blocks. Start it anew with `initBlock`.
  ## A block has one `BlockSpec`: do not add to a copy of it. Both would extend the same chain,
  ## and one of them loses spans without an error.
  if passes < 1 or passes > MaxPacketPasses or span.offset < 0 or span.len < 0 or
      spec.last > list.used:
    result = j2InvalidRequest
  elif span.len > 0 and list.used >= MaxLinks:
    result = j2LimitReached
  elif passes > min(maxPasses(spec.codedPlanes), high(int16)) - spec.passes:
    # Only a block that `initBlock` did not make has planes for more than `passes` can count.
    result = j2BadPacket
  else:
    result = j2Ok
    if span.len > 0:
      result = grow(list.links, int64(list.used) + 1, budget)
      if result == j2Ok:
        list.links[list.used] = SpanLink(span: span, pass: uint16(spec.passes))
        inc list.used
        if spec.last == 0:
          spec.first = list.used
        else:
          list.links[spec.last - 1].next = uint32(list.used)
        spec.last = list.used
    if result == j2Ok:
      spec.passes += int16(passes)

iterator chain(list: BlockSpans, spec: BlockSpec): int =
  ## Yields the places of the block's entries in the order they were added.
  var link = spec.first
  # A block from before `clear` can link past the end. Links only lead forward.
  while link > 0 and link <= list.used:
    let place = link - 1
    # Read before the `yield`: the loop body may release the list.
    link = int(list.links[place].next)
    yield place

iterator spans*(list: BlockSpans, spec: BlockSpec): Span {.raises: [].} =
  ## Yields the block's spans in the order they were added.
  for place in list.chain(spec):
    let span = list.links[place].span
    yield span

proc clear*(list: var BlockSpans) {.raises: [].} =
  ## Forgets all spans and keeps the storage and its charge. Start every block anew with
  ## `initBlock` before it is used with the list again: an old one that still lies inside the
  ## list is not recognised, and it reads and extends the spans of other blocks.
  list.used = 0

func charged*(list: BlockSpans): int64 {.raises: [].} =
  ## The bytes of memory that `add` has charged and `release` gives back. `clear` keeps them.
  int64(list.links.len) * sizeof(SpanLink)

proc release*(list: var BlockSpans, budget: var Budget): J2kStatus {.raises: [].} =
  ## Drops the list and returns its charge to the budget that `add` was given. Start every
  ## block anew with `initBlock` before it is used with a list again.
  result = budget.releaseMemory(list.charged)
  if result == j2Ok:
    list = BlockSpans()

func severalSegments*(flags: set[BlockFlag]): bool {.inline, raises: [].} =
  ## Whether the style can end a segment before the block's last pass.
  flags * {flagTerminateAll, flagBypass} != {}

func passesLeft(flags: set[BlockFlag], pass: int): int =
  ## How many passes the segment of `pass` still holds, that one included. No packet says which
  ## pass is the block's last, so a segment that only this one ends has no bound.
  if flagTerminateAll in flags: # T.800 Table D.8, its right half, and D.6.
    1
  elif flagBypass notin flags: # Table D.8, its left half.
    high(int)
  elif pass < FirstRawPass: # From here on Table D.9.
    FirstRawPass - pass
  elif pass mod 3 == 1: # Significance propagation, which magnitude refinement follows.
    2
  else:
    1

iterator cuts*(flags: set[BlockFlag], first, count: int): Run {.raises: [].} =
  ## Yields `count` passes of a block, from number `first` on, cut where the style ends a
  ## segment (T.800 Tables D.8 and D.9). A `first` below zero counts as zero, and passes with
  ## a number past `high(int)` are left out.
  var
    pass = max(first, 0)
    left = min(count, high(int) - pass)
  while left > 0:
    let
      room = flags.passesLeft(pass)
      raw = flagBypass in flags and pass >= FirstRawPass and pass mod 3 != 0
      passes = min(room, left)
    yield Run(passes: passes, raw: raw, ends: room <= left)
    pass += passes
    left -= passes

func unbuilt(coding: CodingParams, feature: var J2kFeature): bool =
  result = true
  if coding.blockCoder != blockMq:
    feature = j2fHighThroughput
  else:
    result = false

proc split*(
    style: Style, first, count: int, runs: var Runs, feature: var J2kFeature
): J2kStatus {.raises: [].} =
  ## Cuts `count` coding passes, 1 to `MaxPacketPasses`, where the style ends a segment. `first`
  ## is the number of the block's passes before them. A packet header holds one length for each
  ## piece (T.800 B.10.7.2): give `add` the passes and bytes of each by themselves. For a style
  ## that is not built, returns `j2UnsupportedFeature` with its name in `feature`.
  if first < 0 or count < 1 or count > MaxPacketPasses or first > high(int) - count:
    result = j2InvalidRequest
  elif unbuilt(style.coding, feature):
    result = j2UnsupportedFeature
  else:
    runs.count = 0
    for run in cuts(style.coding.blockFlags, first, count):
      runs.list[runs.count] = run
      inc runs.count
    result = j2Ok

proc measure(
    list: BlockSpans, spec: BlockSpec, dataLen: int64, parts: var int, whole: var Span
): J2kStatus =
  ## Counts the block's spans and checks each against the data. `whole` gets the span of a
  ## single part, or the length of all parts at offset zero.
  var
    count = 0
    total = Span()
  for span in list.spans(spec):
    if span.len > dataLen - span.offset:
      return j2CutData
    if span.len > dataLen - total.len:
      return j2InvalidRequest # Only spans that overlap hold more than the data.
    total =
      Span(offset: (if count == 0: span.offset else: 0), len: total.len + span.len)
    inc count
  parts = count
  whole = total
  result = j2Ok

proc cutSegments(
    list: BlockSpans, spec: BlockSpec, flags: set[BlockFlag], joined: var BlockBytes
) =
  ## Finds the bytes of each segment in the joined ones. The pieces of a segment that several
  ## packets brought follow one another there.
  var
    segmentOf: array[MaxPasses, uint16]
    passes = 0
    at = joined.span.offset
  joined.segmentCount = 0
  for run in cuts(flags, 0, min(int(spec.passes), MaxPasses)):
    for _ in 0 ..< run.passes:
      segmentOf[passes] = uint16(joined.segmentCount)
      inc passes
    joined.segments[joined.segmentCount] = Span(offset: at)
    inc joined.segmentCount
  for place in list.chain(spec):
    let
      len = list.links[place].span.len
      pass = int(list.links[place].pass)
    # `add` counts passes by the block's own fields, which a caller can write: only a block as
    # `initBlock` makes it has a segment for each.
    if pass < passes:
      let i = int(segmentOf[pass])
      if joined.segments[i].len == 0:
        joined.segments[i].offset = at
      joined.segments[i].len += len
    at += len

proc join*(
    list: BlockSpans,
    spec: BlockSpec,
    style: Style,
    data: openArray[byte],
    joined: var BlockBytes,
    budget: var Budget,
): J2kStatus {.raises: [].} =
  ## Gives the block's bytes in one piece and, for a style of `severalSegments`, where the bytes
  ## of each segment lie, also of one that several packets brought. `style` is the one whose
  ## `split` cut the passes given to `add`. A block with one span or none is not copied:
  ## `joined.span` and the segments then lie in `data`. The storage grows to the largest block,
  ## charged before it grows. Returns `j2CutData` for a span outside `data`, `j2InvalidRequest`
  ## for spans that overlap and together hold more than `data`, and `j2LimitReached` when the
  ## storage cannot grow.
  var
    parts: int
    whole: Span
  result = measure(list, spec, data.len, parts, whole)
  if result == j2Ok and parts > 1:
    result = grow(joined.storage, whole.len, budget)
    if result == j2Ok:
      var at = 0
      for span in list.spans(spec):
        for i in int(span.offset) ..< int(span.offset + span.len):
          joined.storage[at] = data[i]
          inc at
  if result == j2Ok:
    joined.copied = parts > 1
    joined.span = whole
    joined.segmentCount = 0
    if severalSegments(style.coding.blockFlags):
      list.cutSegments(spec, style.coding.blockFlags, joined)

proc release*(joined: var BlockBytes, budget: var Budget): J2kStatus {.raises: [].} =
  ## Drops the storage and returns its charge to the budget that `join` was given.
  result = budget.releaseMemory(joined.storage.len)
  if result == j2Ok:
    joined = BlockBytes()

const CoeffBytes* = MaxBlockSamples * (sizeof(bool) + sizeof(int64) + sizeof(uint16))
  ## The memory `start` charges for the arrays of one `Coeff`, for a caller that adds up what
  ## a decode holds before it starts.

proc setAll*[T](entries: var openArray[T], value: T) {.raises: [].} =
  ## Assigns `value` to every entry in the view.
  for entry in entries.mitems:
    entry = value

proc start*(
    coeff: var Coeff, spec: BlockSpec, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Prepares for decoding a block from `initBlock`: every coefficient is zero, and only the
  ## empty planes are known, those of a region of interest among them. The first call charges
  ## and allocates the arrays, later ones use them again without a charge, whatever budget they
  ## are given: `release` `coeff` before you use another budget.
  ##
  ## Returns `j2InvalidRequest`, and leaves `coeff` as it is, for sides that `isBlockSize`
  ## refuses, and for arrays of which some but not all are there or one is shorter than
  ## `MaxBlockSamples`.
  let lengths = [coeff.magnitude.len, coeff.negative.len, coeff.known.len]
  if not isBlockSize(spec.width, spec.height):
    result = j2InvalidRequest
  elif max(lengths) == 0:
    result = budget.charge(costMemory, CoeffBytes)
    if result == j2Ok:
      coeff.negative = newSeq[bool](MaxBlockSamples)
      coeff.magnitude = newSeq[int64](MaxBlockSamples)
      coeff.known = newSeq[uint16](MaxBlockSamples)
  elif min(lengths) < MaxBlockSamples:
    result = j2InvalidRequest
  else:
    result = j2Ok
  if result == j2Ok:
    coeff.width = spec.width
    coeff.height = spec.height
    let last = coeff.width * coeff.height - 1
    coeff.negative.toOpenArray(0, last).setAll(false)
    coeff.magnitude.toOpenArray(0, last).setAll(0)
    coeff.known.toOpenArray(0, last).setAll(uint16(spec.zeroPlanes))

proc release*(coeff: var Coeff, budget: var Budget): J2kStatus {.raises: [].} =
  ## Drops the arrays, keeping no storage, and returns their charge to the budget that `start`
  ## was given.
  result = j2Ok
  if coeff.magnitude.len > 0:
    result = budget.releaseMemory(CoeffBytes)
    if result == j2Ok:
      coeff = Coeff()
