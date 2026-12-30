## Reads the packets of a tile: what their headers say of each code-block, and where the bytes
## of the blocks lie (T.800 B.9 and B.10).
## The headers of all blocks are read, because the place of the next packet follows from them.
## Only the blocks a request needs are kept. What is known before the first packet, and the
## memory, is in packetcounts.nim.

import std/bitops
import
  ./[
    budget, coding, grid, layout, order, packetbits, packetcounts, packetmarkers,
    packetwalk, segments, source, types,
  ]

export PacketsUnsupportedFeatures, TileBlock, packetMemory

const
  FirstLengthBits = 3 # T.800 B.10.7.1.
  MaxLengthBits = 48
    # The largest Lblock taken, a bound of this module: T.800 sets none, but no file needs a
    # length of more bits. The lengths in one packet, at most 164 a block, each of up to 7 bits
    # more, then add up within int64.
  StatesAtOnce = 1 shl 12
    # Block states set between two looks at whether a question is due.
  PrecinctsPerQuestion = 1 shl 16
    # States of precincts made from one question to the next, in a tile with very many.
  PiecesPerQuestion = 1 shl 16
    # Pieces of blocks, one for each length, that the body of one packet brings from one question
    # to the next.
  PacketsPerQuestion = 1 shl 16
    # Packets that `walkPackets` reads from one question to the next, however little work they
    # charge: a packet of one byte costs about two units, so half a million of them, in a tile
    # of many components and layers, could pass without any question due by work.

type
  TileBlocks* = object
    ## The blocks of a tile. One that is needed and not in the list has no coded coefficients:
    ## all of them are zero. Keep one owner for the budgeted storage and use it for every tile.
    list*: seq[TileBlock]
      ## In the order in which the packets first bring them. With one layer the blocks of a band
      ## are together. A block has one entry, whatever number of layers bring some of it.
    spans*: BlockSpans ## The bytes of all blocks of `list`.
    capacity: int
      ## The entries of `list` that are charged: the blocks the request wants.

  Hand = object ## What the reading of any packet has at hand.
    runs: Runs
    lengths: seq[int64]
      ## Those of the packet at hand, in the order its header gives them, for a style of
      ## `severalSegments`. The others need none but `BlockState.length`, so it stays empty.
    lengthCount: int ## The entries of `lengths` in use.
    questions: Questions ## Without a callback between two calls of `readPackets`.

  PacketScratch* = object
    ## The states of the precincts: tag trees and block states. Keep one owner for the budgeted
    ## storage and use it for every tile.
    ## Storage is built as the packets ask for it, a band when a packet includes one of its
    ## blocks, and charged by its real size: at most what `packetMemory` counts, less when no
    ## packet needs that much. The lengths of the segments of one packet are not in that count.
    ## With one layer the first packet of a precinct is its last, so one state is enough. Its
    ## storage is used again for a band of as many rows and columns of blocks, and else dropped
    ## before the new one is built. With several layers the states of all precincts live side
    ## by side to the end of the tile, and the next tile starts without any.
    precinct: PrecinctState ## The precinct at hand of a tile with one layer.
    precincts: seq[PrecinctState]
      ## Of a tile with several layers, as `Walk.starts` tells.
    hand: Hand

  PacketPlace* = object ## A place between two packets of a tile.
    span*: int ## Which of the spans that hold the packets, from zero.
    offset*: int64 ## The byte in the data, inside that span or at its end.

func holds(budget: Budget, bytes: int64): J2kStatus =
  ## Refuses a budget that has less than `bytes` charged, so cannot be the one they were
  ## charged to.
  var probe = budget
  probe.releaseMemory(bytes)

func charged(scratch: PacketScratch): int64 =
  ## All that `release` gives back.
  result =
    int64(scratch.precincts.len) * sizeof(PrecinctState) +
    int64(scratch.hand.lengths.len) * sizeof(int64)
  for state in scratch.precinct.bands:
    result += state.charged
  for precinct in scratch.precincts:
    for state in precinct.bands:
      result += state.charged

proc release(state: var BandState, budget: var Budget): J2kStatus =
  # Each piece gives back its own size, so that a storage half built can go too.
  result = releaseTree(state.inclusion, budget)
  if result == j2Ok:
    result = releaseTree(state.zeroPlanes, budget)
  if result == j2Ok:
    result = budget.releaseMemory(int64(state.blocks.len) * sizeof(BlockState))
  if result == j2Ok:
    state = BandState()

proc release*(
    scratch: var PacketScratch, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Drops the storage and returns its charge to the budget that `readPackets` was given.
  result = budget.holds(scratch.charged)
  for state in scratch.precinct.bands.mitems:
    if result == j2Ok:
      result = state.release(budget)
  for precinct in scratch.precincts.mitems:
    for state in precinct.bands.mitems:
      if result == j2Ok and state.charged > 0:
        result = state.release(budget)
  if result == j2Ok:
    result = budget.releaseMemory(int64(scratch.precincts.len) * sizeof(PrecinctState))
  if result == j2Ok:
    scratch.precincts = @[]
    result = budget.releaseMemory(int64(scratch.hand.lengths.len) * sizeof(int64))
  if result == j2Ok:
    scratch.hand.lengths = @[]

proc start(
    precinct: var PrecinctState, shape: PrecinctShape, budget: var Budget
): J2kStatus =
  ## Forgets what the packets of another precinct said. Drops the storage that is not for a
  ## band of this shape, before any is built, so that never more than one precinct's is alive.
  result = j2Ok
  for i, state in precinct.bands.mpairs:
    if result == j2Ok and state.size != shape.bands[i].blocks.size:
      result = state.release(budget)
    state.known = false
    state.absent = 0

proc build(
    state: var BandState, part: BandShape, budget: var Budget, questions: var Questions
): J2kStatus =
  ## Makes the storage of a band that has none. The caller fills the block states.
  let size = part.blocks.size
  result = initTree(size.columns, size.rows, budget, questions, state.inclusion)
  if result == j2Ok:
    result = initTree(size.columns, size.rows, budget, questions, state.zeroPlanes)
  if result == j2Ok:
    result = budget.charge(costMemory, size.count * sizeof(BlockState))
  if result == j2Ok:
    state.blocks = newSeqUninit[BlockState](int(size.count))
    state.size = size
    state.charged = part.bytes
  else:
    discard state.release(budget)

proc forget(blocks: var openArray[BlockState]) {.inline.} =
  ## Sets the states to what they are before the first packet.
  for entry in blocks.mitems:
    entry = BlockState(lengthBits: FirstLengthBits)

proc forgetInPieces(
    blocks: var openArray[BlockState], budget: Budget, questions: var Questions
): J2kStatus =
  ## The same for a large band, with a question when one is due.
  var first = 0
  result = j2Ok
  while result == j2Ok and first < blocks.len:
    let past = min(first + StatesAtOnce, blocks.len)
    forget(blocks.toOpenArray(first, past - 1))
    result = questions.finished(budget, past - first)
    first = past

proc prepare(
    state: var BandState, part: BandShape, budget: var Budget, questions: var Questions
): J2kStatus =
  ## Makes trees and blocks ready for the first packet of a precinct that includes some block
  ## of the band. Charges one work unit for each node and block: every one is written, whether
  ## the storage is new or used again.
  let work = part.nodes + part.blocks.size.count
  result = budget.charge(costWork, work)
  if result == j2Ok:
    questions.postpone(work)
    if state.size == part.blocks.size:
      result = state.inclusion.clear(budget, questions)
      if result == j2Ok:
        result = state.zeroPlanes.clear(budget, questions)
    else:
      result = state.build(part, budget, questions)
  if result == j2Ok:
    if state.blocks.len <= StatesAtOnce:
      forget(state.blocks)
    else:
      result = state.blocks.forgetInPieces(budget, questions)
  if result == j2Ok:
    if state.absent > 0:
      state.inclusion.raiseRoot(state.absent)
    state.known = true

proc readPasses(
    bits: var Bits, data: openArray[byte], budget: var Budget, passes: var int
): J2kStatus =
  ## Reads the number of coding passes, 1 to 164 (T.800 Table B.4).
  # Each longer codeword starts with the shorter one before it, all ones.
  const Steps = [(bits: 1, first: 1), (1, 2), (2, 3), (5, 6), (7, 37)]
  for i, step in Steps:
    var value: uint64
    result = bits.readBits(data, step.bits, budget, value)
    if result != j2Ok:
      return
    if i == Steps.high or value < (1'u64 shl step.bits) - 1:
      passes = step.first + int(value)
      return

proc raiseLengthBits(
    bits: var Bits, data: openArray[byte], budget: var Budget, lengthBits: var uint8
): J2kStatus =
  ## Adds one to Lblock for each one bit before the next zero bit (T.800 B.10.7.1).
  var one = true
  result = j2Ok
  while result == j2Ok and one:
    result = bits.bit(data, budget, one)
    if result == j2Ok and one:
      if lengthBits == MaxLengthBits:
        result = j2BadPacket
      else:
        inc lengthBits

proc readLength(
    bits: var Bits,
    data: openArray[byte],
    style: Style,
    entry: var BlockState,
    hand: var Hand,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads a length for each piece the style cuts the passes into (T.800 B.10.7.2). The pieces
  ## lie one after another, so their sum is the block's part of the packet. Where there can be
  ## several, each is also kept for the body.
  let several = severalSegments(style.coding.blockFlags)
  entry.length = 0
  result = split(style, int(entry.before), int(entry.passes), hand.runs, feature)
  if result == j2Ok and several:
    result = grow(hand.lengths, int64(hand.lengthCount) + hand.runs.count, budget)
  if result == j2Ok:
    for i in 0 ..< hand.runs.count:
      # T.800 B-19.
      let width = int(entry.lengthBits) + fastLog2(hand.runs.list[i].passes)
      var value: uint64
      result = bits.readBits(data, width, budget, value)
      if result != j2Ok:
        return
      entry.length += int64(value)
      if several:
        hand.lengths[hand.lengthCount] = int64(value)
        inc hand.lengthCount

proc readBlock(
    bits: var Bits,
    data: openArray[byte],
    style: Style,
    leaf, layer, planes: int,
    inclusion, zeroPlanes: var Tree,
    entry: var BlockState,
    hand: var Hand,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads what a header says of a block (T.800 B.10.8). One that a packet before has included
  ## takes a bit, any other the tag trees (B.10.4 and B.10.5).
  var
    included = false
    empty = int(entry.zeroPlanes)
    passes = 0
  if entry.before > 0:
    result = bits.bit(data, budget, included)
  else:
    result = bits.below(inclusion, data, leaf, layer + 1, budget, included)
    if result == j2Ok and included:
      result = bits.readValue(zeroPlanes, data, leaf, planes + 1, budget, empty)
  if result == j2Ok and included:
    result = bits.readPasses(data, budget, passes)
    if result == j2Ok and passes > maxPasses(planes - empty) - int(entry.before):
      # `segments.add` says the same, but only of the blocks that are kept.
      result = j2BadPacket
    if result == j2Ok:
      # Both fit: a band has at most `MaxPlanes` planes and `MaxPasses` passes.
      entry.zeroPlanes = uint8(empty)
      entry.passes = uint8(passes)
      result = bits.raiseLengthBits(data, budget, entry.lengthBits)
    if result == j2Ok:
      result = bits.readLength(data, style, entry, hand, budget, feature)

proc readRoot(
    bits: var Bits,
    data: openArray[byte],
    layer: int,
    budget: var Budget,
    state: var BandState,
): J2kStatus =
  ## Reads what the root of an inclusion tree says up to this layer, for a band of which no
  ## packet has included a block. A zero bit leaves out every block below the root, which is the
  ## whole band, from one layer (T.800 B.10.2 and B.10.4): the tree is then not needed. A header
  ## has such a bit also for each layer whose packet was empty (B.10.3). A one bit is left for
  ## the tree to read.
  result = j2Ok
  state.included = false
  while result == j2Ok and not state.included and state.absent <= layer:
    var
      ahead = bits
      probe = budget
    result = ahead.bit(data, probe, state.included)
    if result == j2Ok and not state.included:
      bits = ahead
      budget = probe
      inc state.absent

proc readBand(
    bits: var Bits,
    data: openArray[byte],
    style: Style,
    part: BandShape,
    layer: int,
    state: var BandState,
    hand: var Hand,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads what a header says of a band that has blocks. Only a band of which a packet has
  ## included a block costs more than the bits of its root.
  state.included = state.known
  result = j2Ok
  if not state.known:
    result = bits.readRoot(data, layer, budget, state)
    if result == j2Ok and state.included:
      result = state.prepare(part, budget, hand.questions)
  if result == j2Ok and state.included:
    for leaf, entry in state.blocks.mpairs:
      result = bits.readBlock(
        data, style, leaf, layer, part.planes, state.inclusion, state.zeroPlanes, entry,
        hand, budget, feature,
      )
      if result == j2Ok:
        result = hand.questions.askWhenDue(budget)
      if result != j2Ok:
        return

proc readBlocks(
    precinct: var PrecinctState,
    shape: PrecinctShape,
    bits: var Bits,
    data: openArray[byte],
    style: Style,
    layer: int,
    hand: var Hand,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads the header of a packet that is not empty, after its first bit, into the state of its
  ## precinct.
  result = j2Ok
  hand.lengthCount = 0
  if layer == 0:
    # No packet of the precinct came before, so the state may still be that of another one.
    result = precinct.start(shape, budget)
  for i in 0 ..< shape.count:
    if result == j2Ok and shape.bands[i].blocks.size.count > 0:
      result = bits.readBand(
        data, style, shape.bands[i], layer, precinct.bands[i], hand, budget, feature
      )
    else:
      precinct.bands[i].included = false

func wants(part: BandShape, leaf: int64): bool =
  let
    columns = part.blocks.size.columns
    x = leaf mod columns
    y = leaf div columns
  x >= part.wanted.x0 and x < part.wanted.x1 and y >= part.wanted.y0 and
    y < part.wanted.y1

proc startBlock(
    key: PacketKey,
    part: BandShape,
    leaf: int64,
    state: BlockState,
    kept: var TileBlock,
    feature: var J2kFeature,
): J2kStatus =
  ## Starts the entry of a block that a packet includes for the first time.
  kept = TileBlock(component: int(key.component), resolution: int(key.resolution))
  result = codeBlockRect(part.blocks, leaf, kept.bounds)
  if result == j2Ok:
    let
      width = kept.bounds.x1 - kept.bounds.x0
      height = kept.bounds.y1 - kept.bounds.y0
    result = initBlock(width, height, part.band, part.planes, kept.spec, feature)
  if result == j2Ok:
    result = kept.spec.setZeroPlanes(int(state.zeroPlanes))

func pieceCount(flags: set[BlockFlag], state: BlockState): int =
  ## How many entries of `Hand.lengths` are the block's.
  result = 0
  if severalSegments(flags):
    for _ in cuts(flags, int(state.before), int(state.passes)):
      inc result

proc addPieces(
    spans: var BlockSpans,
    spec: var BlockSpec,
    state: BlockState,
    flags: set[BlockFlag],
    lengths: openArray[int64],
    bytes: Span,
    budget: var Budget,
): J2kStatus =
  ## Adds the passes that a packet brings of a block: with all of `bytes`, or cut by `lengths`
  ## where the style has them. When `bytes` end early, the piece they end in is the last: the
  ## passes behind it have no data and are not the block's.
  if lengths.len == 0:
    result = spans.add(spec, int(state.passes), bytes, budget)
  else:
    var
      rest = bytes
      i = 0
    result = j2Ok
    for run in cuts(flags, int(state.before), int(state.passes)):
      let there = min(lengths[i], rest.len)
      if there > 0 or lengths[i] == 0:
        result =
          spans.add(spec, run.passes, Span(offset: rest.offset, len: there), budget)
      if result != j2Ok or there < lengths[i]:
        return
      rest = Span(offset: rest.offset + there, len: rest.len - there)
      inc i

proc keep(
    blocks: var TileBlocks,
    key: PacketKey,
    part: BandShape,
    leaf: int64,
    state: var BlockState,
    flags: set[BlockFlag],
    lengths: openArray[int64],
    bytes: Span,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Adds what a packet brings of a block that is wanted to its entry in the list, which the
  ## first such packet makes.
  if state.entry == 0:
    var kept: TileBlock
    result = startBlock(key, part, leaf, state, kept, feature)
    if result == j2Ok:
      result = blocks.spans.addPieces(kept.spec, state, flags, lengths, bytes, budget)
    if result == j2Ok:
      blocks.list.add kept
      state.entry = uint32(blocks.list.len) # `countPackets` bounds the list.
  else:
    result = blocks.spans.addPieces(
      blocks.list[int(state.entry) - 1].spec, state, flags, lengths, bytes, budget
    )

proc readBody(
    precinct: var PrecinctState,
    shape: PrecinctShape,
    cursor: var Cursor,
    key: PacketKey,
    flags: set[BlockFlag],
    hand: Hand,
    budget: var Budget,
    blocks: var TileBlocks,
    feature: var J2kFeature,
): J2kStatus =
  ## Steps over the body of a packet and keeps the blocks that are wanted. Where the data end
  ## inside a block, the bytes that are there are kept, and the blocks after it are left out.
  ## The passes of the packet then count among those before the next one.
  var
    brought = 0 # Pieces since the last question.
    past = 0 # Lengths of the blocks up to the one at hand.
  result = j2Ok
  for i in 0 ..< shape.count:
    if precinct.bands[i].included:
      let part = shape.bands[i]
      for leaf, entry in precinct.bands[i].blocks.mpairs:
        if entry.passes > 0:
          let first = past
          past += pieceCount(flags, entry)
          var bytes: Span
          let taken = cursor.take(entry.length, bytes)
          if taken != j2Ok:
            discard cursor.take(cursor.remaining, bytes)
          if part.wants(leaf) and (taken == j2Ok or bytes.len > 0):
            result = blocks.keep(
              key,
              part,
              leaf,
              entry,
              flags,
              hand.lengths.toOpenArray(first, past - 1),
              bytes,
              budget,
              feature,
            )
          entry.before += entry.passes # At most `MaxPasses`, as `readBlock` checks.
          entry.passes = 0
          brought += max(past - first, 1)
          if result == j2Ok:
            result = taken
          if result == j2Ok and brought >= PiecesPerQuestion:
            brought = 0
            result = hand.questions.askNow()
          if result != j2Ok:
            return

proc readPacket(
    data: openArray[byte],
    span: Span,
    tc: TileComponent,
    key: PacketKey,
    number: int64,
    budget: var Budget,
    precinct: var PrecinctState,
    hand: var Hand,
    blocks: var TileBlocks,
    past: var int64,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads the packet at the start of `span`, the one with this `number` in the tile, and gives
  ## the offset after it in `past`.
  var
    cursor: Cursor
    bits: Bits
    shape: PrecinctShape
    filled = false
    body = 0'i64
  result = initCursor(data, span.offset, span.len, cursor)
  if result == j2Ok and tc.style.packets.sop:
    result = cursor.skipSop(data, number)
  if result == j2Ok:
    result = initBits(data, Span(offset: cursor.position, len: cursor.remaining), bits)
  if result == j2Ok:
    result = bits.bit(data, budget, filled) # T.800 B.10.3.
  if result == j2Ok and filled:
    result = tc.measure(int(key.resolution), key.precinct, shape, feature)
    if result == j2Ok:
      result = precinct.readBlocks(
        shape, bits, data, tc.style, int(key.layer), hand, budget, feature
      )
  if result == j2Ok:
    result = bits.finish(data, budget, body)
  if result == j2Ok:
    result = initCursor(data, body, span.offset + span.len - body, cursor)
  if result == j2Ok and tc.style.packets.eph:
    result = cursor.skipEph(data)
  if result == j2Ok and filled:
    result = precinct.readBody(
      shape, cursor, key, tc.style.coding.blockFlags, hand, budget, blocks, feature
    )
  if result == j2Ok:
    past = cursor.position

func stateOf(
    scratch: var PacketScratch, walk: Walk, key: PacketKey, components: int
): var PrecinctState =
  ## The state of the precinct that a packet belongs to.
  if walk.starts.len == 0:
    result = scratch.precinct
  else:
    let first = walk.starts[int(key.resolution) * components + int(key.component)]
    result = scratch.precincts[int(first + key.precinct)]

func moveOn(spans: openArray[Span], place: var PacketPlace, limit: var int64) =
  ## Leaves a span that is used up for the next one that has bytes, or for the last one, and
  ## gives the end of it in `limit` (T.800 B.11: a packet lies in one tile-part).
  while place.offset == limit and place.span < spans.high:
    inc place.span
    place.offset = spans[place.span].offset
    limit = place.offset + spans[place.span].len

proc walkPackets(
    data: openArray[byte],
    spans: openArray[Span],
    components: openArray[TileComponent],
    budget: var Budget,
    scratch: var PacketScratch,
    blocks: var TileBlocks,
    past: var PacketPlace,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads one packet after the other. A question that is due, by work or by the packets read,
  ## is asked between two of them.
  var
    place = PacketPlace(span: -1) # Of the next packet, at first behind no span at all.
    limit = 0'i64 # Where the span of `place` ends.
    walk: Walk
    key: PacketKey
    done = false
    packets = 0'i64 # Those read, so the number of the next one.
  result = startWalk(components, budget, scratch.hand.questions, walk)
  while result == j2Ok and not done:
    result = walk.next(budget, key, done)
    if result == j2Ok and not done:
      if place.offset == limit:
        spans.moveOn(place, limit)
      let rest = Span(offset: place.offset, len: limit - place.offset)
      result = readPacket(
        data,
        rest,
        components[int(key.component)],
        key,
        packets,
        budget,
        scratch.stateOf(walk, key, components.len),
        scratch.hand,
        blocks,
        place.offset,
        feature,
      )
      if result == j2Ok:
        past = place
        inc packets
        result = scratch.hand.questions.askWhenDue(
          budget, anyway = packets mod PacketsPerQuestion == 0
        )

func charged(blocks: TileBlocks): int64 =
  ## All that `release` gives back.
  blocks.spans.charged + int64(blocks.capacity) * sizeof(TileBlock)

proc release*(blocks: var TileBlocks, budget: var Budget): J2kStatus {.raises: [].} =
  ## Drops the blocks and their spans and returns the charge to the budget that `readPackets`
  ## was given. Another budget, with less charged than that, returns `j2InvalidRequest` and
  ## changes nothing.
  result = budget.holds(blocks.charged)
  if result == j2Ok:
    result = blocks.spans.release(budget)
  if result == j2Ok:
    result = budget.releaseMemory(int64(blocks.capacity) * sizeof(TileBlock))
  if result == j2Ok:
    blocks = TileBlocks()

proc build(
    precincts: var seq[PrecinctState],
    count: int64,
    budget: var Budget,
    questions: Questions,
): J2kStatus =
  ## Makes a state for each precinct of a tile with several layers. Charges a unit of work each,
  ## because all are zeroed, however few packets there are. When these units alone are due a
  ## question, one is asked after every `PrecinctsPerQuestion`: a state takes much longer than
  ## its unit tells.
  result = budget.charge(costWork, count)
  if result == j2Ok:
    result = budget.charge(costMemory, count * sizeof(PrecinctState))
  if result == j2Ok:
    precincts = newSeqOfCap[PrecinctState](int(count))
    while result == j2Ok and precincts.len < count:
      let more = min(count - precincts.len, PrecinctsPerQuestion)
      precincts.setLen(precincts.len + int(more))
      if count >= WorkPerQuestion:
        result = questions.askNow()
    if result != j2Ok:
      precincts = @[]
      discard budget.releaseMemory(count * sizeof(PrecinctState)) # Charged just above.

proc fit(
    scratch: var PacketScratch,
    blocks: var TileBlocks,
    counts: PacketCounts,
    budget: var Budget,
): J2kStatus =
  ## Drops what the storage of the tile before has beyond this tile's counts, and makes its
  ## list and, for several layers, a state for each precinct. Refuses, before anything is
  ## touched, a budget that the storage is not charged to.
  let
    wanted = int(counts.list div sizeof(TileBlock))
    several = counts.precincts > 0
    # Trees of another tile could stand beside those of this one until its packets come to
    # them, and both together pass the counts.
    stale = several or scratch.precincts.len > 0 or scratch.charged > counts.states
  result = budget.holds(scratch.charged + blocks.charged)
  if result == j2Ok and stale:
    result = scratch.release(budget)
  if result == j2Ok and blocks.capacity != wanted:
    result = blocks.release(budget)
    if result == j2Ok:
      result = budget.charge(costMemory, counts.list)
    if result == j2Ok:
      blocks.list = newSeqOfCap[TileBlock](wanted)
      blocks.capacity = wanted
  if result == j2Ok and several:
    result = scratch.precincts.build(counts.precincts, budget, scratch.hand.questions)

proc readPackets*(
    data: openArray[byte],
    spans: openArray[Span],
    components: openArray[TileComponent],
    stop: StopAsked,
    budget: var Budget,
    scratch: var PacketScratch,
    blocks: var TileBlocks,
    past: var PacketPlace,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Reads the packets of a tile and fills `blocks` anew. `components` are all of the tile, in
  ## codestream order. `spans` hold the packets with their headers: what follows the SOD marker
  ## in each tile-part of the tile, in the order of the parts. Some may be empty. Parts divide
  ## between two packets (T.800 B.11), so each packet has to end in the span it starts in, and
  ## the next one starts where the next span does when that span is used up.
  ##
  ## A block gets what each layer brings of it, joined by `join`: a span a layer, or in a style of
  ## `severalSegments` one for each piece of a segment that has bytes.
  ## In LRCP order, the layers before the last are read whole, and the last stops at the highest
  ## resolution a component wants. In RLCP and RPCL, all layers stop at that resolution.
  ## In PCRL and CPRL, every packet of the tile is read.
  ##
  ## `stop` is asked, unless it is nil, each time that `WorkPerQuestion` more units of work are
  ## done, during setup of any position order, between packets, inside packets with many blocks,
  ## and after each 65,536 packets. It is asked more often while a packet brings the bytes of more
  ## than 65,536 blocks, or pieces of segments, and while the states of 2^20 precincts or more are
  ## made. It is not asked again after it said true, and not kept after the call. A tile with less
  ## work, fewer packets and fewer pieces asks nothing, nor does the precinct count before setup.
  ##
  ## `past` is the place after the last packet that was read as a whole, in the span of that
  ## packet, and the start of the first span when there is none. An SOP behind it is no part of
  ## it. It is not the end of the tile when packets were left unread: the lengths of the
  ## tile-parts give that. The bytes from `past` on are not looked at after a success, so data
  ## that ends there or later is `j2Ok`, whether or not the file was cut.
  ##
  ## Charges, before the first packet, the list of blocks and the tables and any heap of the order;
  ## trees and states as they are built; and, as they come, the spans and, in a style of
  ## `severalSegments`, the lengths of one packet. All but the spans and the lengths are at most
  ## what `packetMemory` counts. The storage of `scratch` and `blocks` stays charged until
  ## its `release`: give every call the same budget. A call with storage of an earlier one
  ## uses it again where it is as large as this tile needs, and drops it first where it is
  ## larger, or where either tile has several layers. Charges work for each packet and header
  ## byte, and with several layers a unit for each precinct. A band of a precinct costs more work
  ## and storage only when a packet includes one of its blocks: then for each block and tree node
  ## once, and for each step in a tag tree.
  ##
  ## A packet takes at least a byte, and an empty one 2 units of work. The markers SOP and EPH
  ## beside it cost none. Where the data end the walk does too, so 65,535 layers of empty packets
  ## cost what their bytes do, and a header that claims them without the bytes costs nothing more.
  ##
  ## Give a `budget` with limits on memory and work that you can afford when you do not trust
  ## the file: the size of the data bounds neither. One header byte can say that a packet
  ## includes some block of a band, and that takes about 80 bytes of memory and 17 units of work
  ## for every block that its precinct has in the band. With 10000 by 10000 samples in one
  ## precinct of blocks of 4 by 4, the byte C0 takes 500 MB and 10^8 units. With one layer the
  ## work is taken again by every such packet. With several, a precinct's trees and states are
  ## made once, but the tag trees are walked again in each layer for the blocks that are not
  ## included yet, and the states of all precincts, 360 bytes each, are made before the first
  ## packet. A length of a segment takes at least 3 bits of the header and 8 bytes of memory: past
  ## the first kilobyte up to 43 bytes for a header byte, as the storage doubles, and 64 while it
  ## moves.
  ##
  ## On failure `blocks` keeps what the packets before the failure brought. Returns
  ## - `j2CutData` when a span ends inside a packet or a marker, also when more spans follow, as
  ##   nobody knows which packet the next one starts with, and when the spans end, or there is
  ##   none, before the last packet to be read. A block whose bytes are cut is kept with the bytes
  ##   that are there, without the passes of the segments behind them, and so are the blocks
  ##   before it in the packet. Also for a span that is not all inside `data`, before any packet
  ##   is read;
  ## - `j2BadPacket` for a header that cannot be: a bit after an FF byte that is not zero, more
  ##   empty bit-planes or passes than the band has. Also for an Lblock above 48, a bound of
  ##   this module: T.800 sets none (B.10.7.1). And for an SOP whose length or counter is not
  ##   that of the packet, or an EPH that is missing. Nothing of that packet is kept;
  ## - `j2UnsupportedFeature`, before any packet is read, as `packetMemory` does, named in `feature`;
  ## - `j2LimitReached` when the budget lacks the memory or the work;
  ## - `j2Stopped` when `stop` said true, including setup of any position order. A stop in a
  ##   header keeps nothing of that packet, and one in its body keeps the blocks before it.
  ##   `scratch` and `blocks` can be used again or released as after any other failure;
  ## - `j2InvalidRequest` as `packetMemory` does, for a span with a negative offset or
  ##   length, and for a budget that has less charged than the storage holds.
  var
    counts: PacketCounts
    within: Cursor
  scratch.hand.questions = initQuestions(stop, budget)
  blocks.list.setLen(0)
  blocks.spans.clear()
  result = j2Ok
  for span in spans:
    if result == j2Ok:
      result = initCursor(data, span.offset, span.len, within)
  if result == j2Ok:
    past = PacketPlace()
    if spans.len > 0:
      past.offset = spans[0].offset
    result = countPackets(components, counts, feature)
  if result == j2Ok:
    result = scratch.fit(blocks, counts, budget)
  if result == j2Ok:
    result = budget.charge(costMemory, counts.table)
    if result == j2Ok:
      result =
        walkPackets(data, spans, components, budget, scratch, blocks, past, feature)
      discard budget.releaseMemory(counts.table) # Charged just above.
  scratch.hand.questions = Questions() # The callback is not kept beyond the call.
