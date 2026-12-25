## Reads the packets of a tile: what their headers say of each code-block, and where the bytes
## of the blocks lie (T.800 B.9 and B.10).
## The headers of all blocks are read, because the place of the next packet follows from them.
## Only the blocks a request needs are kept.

import std/bitops
import
  ./[budget, coding, grid, layout, order, packetbits, segments, source, tables, types]

const
  PacketsUnsupportedFeatures* = {
    j2fMultipleLayers, j2fSop, j2fEph, j2fPart2AnnexA, j2fTermAll, j2fBypass,
    j2fHighThroughput,
  }
    ## The features this module refuses. `j2fPart2AnnexA` for a quantiser whose bit-planes
    ## T.800 does not give. `j2fTermAll`, `j2fBypass` and `j2fHighThroughput` because a packet
    ## can then give a block several lengths, and only one is stored.

  FirstLengthBits = 3 # T.800 B.10.7.1.
  MaxLengthBits = 48
    # The largest Lblock taken, a bound of this module: T.800 sets none, but no file needs a
    # length of more bits. The lengths in one packet, at most 164 a block, each of up to 7 bits
    # more, then add up within int64.
type
  TileBlock* = object ## A code-block that a packet includes and the request needs.
    spec*: BlockSpec ## Its spans are in the `spans` of the same `TileBlocks`.
    component*: int ## Index in the tile's components.
    resolution*: int ## Resolution level r (T.800 B.5).
    bounds*: Rect ## In the coordinates of its band, `spec.band`.

  TileBlocks* = object
    ## The blocks of a tile. One that is needed and not in the list has no coded coefficients:
    ## all of them are zero. Keep one owner for the budgeted storage and use it for every tile.
    list*: seq[TileBlock]
      ## In the order of the packets, so the blocks of a band are together.
    spans*: BlockSpans ## The bytes of all blocks of `list`.
    capacity: int
      ## The entries of `list` that are charged: the blocks the request wants.

  BandShape = object ## The part of a precinct that lies in one band.
    band: SubBand
    planes: int ## Mb (T.800 E-2).
    nodes: int64 ## Of both tag trees.
    blocks: CodeBlockGrid
    wanted: Rect ## Columns and rows of the blocks to keep.

  PrecinctShape = object
    count: int
    bands: array[3, BandShape] ## The first `count` entries, in codestream order.

  BlockState = object ## What the headers of a precinct say of one block.
    length: int64 ## Bytes in the packet at hand.
    lengthBits: uint8 ## Lblock (T.800 B.10.7.1).
    zeroPlanes: uint8
    passes: uint8 ## Passes in the packet at hand, zero when it leaves the block out.

  BandState = object
    ## What the headers of a precinct say of the blocks in one band. There is no storage until
    ## a packet includes one of them.
    size: GridSize ## What the storage is for. Zeroed while there is none.
    charged: int64 ## The bytes of the storage.
    inclusion, zeroPlanes: Tree
    blocks: seq[BlockState]
    included: bool ## The packet at hand may bring some of the blocks.

  PrecinctState = object
    ## Lives from the first packet of a precinct to its last (T.800 B.10.2 to B.10.7).
    bands: array[3, BandState]

  PacketCounts = object
    ## The memory of a tile's packets that its headers give, in bytes.
    precinct: int64 ## Tag trees and block states of the largest precinct that is read.
    list: int64 ## The list of the blocks that are wanted.
    table: int64 ## The precinct counts that the packet order takes.

  PacketScratch* = object
    ## The state of the precinct at hand: tag trees and block states. Keep one owner for the
    ## budgeted storage and use it for every tile.
    ## Storage is built as the packets ask for it, a band when a packet includes one of its
    ## blocks, and charged by its real size: at most what `packetMemory` counts for the largest
    ## precinct, less when no packet needs that much. It is used again for a band of as many
    ## rows and columns of blocks, and else dropped before the new one is built.
    ## One precinct at a time is enough because one layer is read, so that the first packet of
    ## a precinct is its last. Several layers take a state for each precinct of the tile.
    precinct: PrecinctState
    runs: Runs

const MaxListed = high(int) div (2 * sizeof(TileBlock))
  # A longer list cannot be allocated, and up to it the counts of a tile add up within int64.

func bandsOf(r: int): set[SubBand] =
  if r == 0:
    {LL}
  else:
    {HL, LH, HH}

func bandPlanes(
    style: Style, r: int, band: SubBand, planes: var int, feature: var J2kFeature
): J2kStatus =
  ## Works out Mb (T.800 E-2), which is zero or less when a band can have no planes.
  # LL first, then HL, LH and HH of each resolution (T.800 F.3.1).
  let index =
    if r == 0:
      0
    else:
      3 * (r - 1) + ord(band)
  if style.quant.kind == quantPart2:
    feature = j2fPart2AnnexA
    result = j2UnsupportedFeature
  elif index >= style.quant.count:
    result = j2InvalidRequest
  else:
    let sum = int(style.quant.guardBits) + style.quant.steps[index].exponent - 1
    if sum > MaxPlanes:
      result = j2InvalidRequest
    else:
      planes = max(sum, 0)
      result = j2Ok

func bytes(part: BandShape): int64 =
  ## The storage of one band. No sum overflows: a precinct is at most 2^15 samples a side, so a
  ## band of it has at most 2^30 blocks.
  part.nodes * NodeBytes + part.blocks.size.count * sizeof(BlockState)

func bytes(shape: PrecinctShape): int64 =
  result = 0
  for i in 0 ..< shape.count:
    result += shape.bands[i].bytes

func countNodes(part: var BandShape): J2kStatus =
  let size = part.blocks.size
  if size.count > 0:
    result = treeNodes(size.columns, size.rows, part.nodes)
    part.nodes *= 2
  else:
    result = j2Ok

func measure(
    tc: TileComponent,
    r: int,
    k: int64,
    shape: var PrecinctShape,
    feature: var J2kFeature,
): J2kStatus =
  ## Works out what precinct `k` of resolution `r` holds.
  var precincts: PrecinctGrid
  shape = PrecinctShape()
  result = tc.precinctGrid(r, precincts)
  if result == j2Ok:
    for band in bandsOf(r):
      var part = BandShape(band: band)
      result = bandPlanes(tc.style, r, band, part.planes, feature)
      if result == j2Ok:
        result = tc.codeBlocksTouched(precincts, r, band, k, part.blocks, part.wanted)
      if result == j2Ok:
        result = part.countNodes
      if result != j2Ok:
        return
      shape.bands[shape.count] = part
      inc shape.count

func levelsOf(components: openArray[TileComponent]): int =
  result = 0
  for tc in components:
    result = max(result, int(tc.style.coding.levels))

func highestWanted(components: openArray[TileComponent]): int =
  ## The highest resolution that any component wants. In LRCP with one layer, no packet that
  ## a request needs comes after those of this resolution.
  result = 0
  for tc in components:
    result = max(result, tc.resolution)

func precinctCount(tc: TileComponent, r: int, count: var int64): J2kStatus =
  ## Gives the precincts of one resolution, zero when the component has no such resolution.
  var precincts: PrecinctGrid
  if r > tc.style.coding.levels:
    count = 0
    result = j2Ok
  else:
    result = tc.precinctGrid(r, precincts)
    if result == j2Ok:
      count = precincts.size.count

func largestPrecinct(
    tc: TileComponent, r: int, largest: var int64, feature: var J2kFeature
): J2kStatus =
  ## Gives the storage of the largest precinct of a resolution, zero when it has none.
  ## The first two columns and rows are enough to look at: where there is a third, the second
  ## lies whole within the resolution, and no other holds more blocks in any band.
  var precincts: PrecinctGrid
  largest = 0
  result = tc.precinctGrid(r, precincts)
  if result == j2Ok:
    let size = precincts.size
    for y in 0 ..< min(size.rows, 2):
      for x in 0 ..< min(size.columns, 2):
        var shape: PrecinctShape
        result = tc.measure(r, y * size.columns + x, shape, feature)
        if result != j2Ok:
          return
        largest = max(largest, shape.bytes)

func cellsTouched(first, past: int64, shift: int): int64 =
  ## Counts the cells of 2^shift that a half-open range touches.
  if first < past:
    ((past - 1) shr shift) - (first shr shift) + 1
  else:
    0

func addWanted(tc: TileComponent, r: int, wanted: var int64): J2kStatus =
  ## Adds the blocks to keep of one resolution, without a look at each precinct: the blocks of
  ## a band lie on one lattice, which the edges of precincts do not cut (T.800 B.7).
  let
    coding = tc.style.coding
    halved = int(r > 0)
    # T.800 B-17 and B-18.
    shiftX = min(int(coding.blockWidth), int(coding.precincts[r].x) - halved)
    shiftY = min(int(coding.blockHeight), int(coding.precincts[r].y) - halved)
  for band in bandsOf(r):
    let window = tc.windowOf(r, band)
    var blocks = 0'i64
    result = checkedMul(
      cellsTouched(window.x0, window.x1, shiftX),
      cellsTouched(window.y0, window.y1, shiftY),
      blocks,
    )
    if result == j2Ok:
      result = checkedAdd(wanted, blocks, wanted)
    if result != j2Ok:
      return

func severalLengths(coding: CodingParams, feature: var J2kFeature): bool =
  ## Whether a packet can give a block more than one length (T.800 B.10.7.2), and the feature
  ## that is the reason. The block coder is asked first, as segments.nim and passes.nim do, so
  ## that a style with two such features has one name.
  # `readLength` adds the lengths up and `keep` stores one span, so the ends of the segments
  # would be lost and the picture wrong without an error. That `split` can cut a style is not
  # enough to read it. A name goes from here when its lengths are read and stored one by one:
  # `split`, then `add` for each run in order, also for a length of zero.
  result = true
  if coding.blockCoder != blockMq:
    feature = j2fHighThroughput
  elif flagBypass in coding.blockFlags:
    feature = j2fBypass
  elif flagTerminateAll in coding.blockFlags:
    feature = j2fTermAll
  else:
    result = false

func checkStyle(style: Style, feature: var J2kFeature): J2kStatus =
  var runs: Runs
  if severalLengths(style.coding, feature):
    result = j2UnsupportedFeature
  elif style.packets.layers != 1:
    feature = j2fMultipleLayers
    result = j2UnsupportedFeature
  elif style.packets.sop:
    feature = j2fSop
    result = j2UnsupportedFeature
  elif style.packets.eph:
    feature = j2fEph
    result = j2UnsupportedFeature
  else:
    # What `split` refuses it refuses for any block, so that no packet has to be read first.
    result = split(style, 0, 1, runs, feature)

func tableBytes(components: openArray[TileComponent]): int64 =
  ## The table of precinct counts that the walk over the packets takes.
  int64(levelsOf(components) + 1) * components.len * sizeof(int64)

func countPackets(
    components: openArray[TileComponent],
    counts: var PacketCounts,
    feature: var J2kFeature,
): J2kStatus =
  ## The work is the same for any number of precincts.
  var largest, wanted = 0'i64
  let highest = highestWanted(components)
  result = if components.len == 0: j2InvalidRequest else: j2Ok
  for tc in components:
    if result == j2Ok:
      result = checkStyle(tc.style, feature)
    for r in 0 .. int(tc.style.coding.levels):
      var bytes = 0'i64
      if result == j2Ok:
        result = tc.largestPrecinct(r, bytes, feature)
      if result == j2Ok:
        result = tc.addWanted(r, wanted)
      if r <= highest:
        largest = max(largest, bytes)
  if result == j2Ok and wanted > MaxListed:
    result = j2LimitReached
  if result == j2Ok:
    counts = PacketCounts(
      precinct: largest, list: wanted * sizeof(TileBlock), table: tableBytes(components)
    )

func packetMemory*(
    components: openArray[TileComponent], bytes: var int64, feature: var J2kFeature
): J2kStatus {.raises: [].} =
  ## Counts the memory `readPackets` takes for a tile whatever its packets say: the tag trees
  ## and block states of the largest precinct that is read, one of a resolution up to the
  ## highest that a component wants; the list, `sizeof(TileBlock)` for each block that the
  ## request wants; and the table of the packet order.
  ## One precinct counts, not all, because only one layer is read. The state of a precinct has
  ## to be kept from its first layer to its last, so with several layers the largest precinct
  ## becomes the sum over the precincts of the resolutions that are read.
  ## `components` are all of the tile, in codestream order. The spans of the blocks grow with
  ## the packets and are not in the count.
  ## Returns `j2UnsupportedFeature` with the name in `feature` for one of
  ## `PacketsUnsupportedFeatures` and for what `split` refuses, `j2InvalidRequest` without
  ## components or for a style that is not from `resolve`, and `j2LimitReached` for precincts
  ## or blocks beyond what can be counted or listed. `bytes` is then unchanged.
  ## A packet order that is not built is refused by `readPackets` alone.
  var counts: PacketCounts
  result = countPackets(components, counts, feature)
  if result == j2Ok:
    bytes = counts.precinct + counts.list + counts.table

func holds(budget: Budget, bytes: int64): J2kStatus =
  ## Refuses a budget that has less than `bytes` charged, so cannot be the one they were
  ## charged to.
  var probe = budget
  probe.releaseMemory(bytes)

func charged(precinct: PrecinctState): int64 =
  result = 0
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
  result = budget.holds(scratch.precinct.charged)
  for state in scratch.precinct.bands.mitems:
    if result == j2Ok:
      result = state.release(budget)

proc keepFitting(
    precinct: var PrecinctState, shape: PrecinctShape, budget: var Budget
): J2kStatus =
  ## Drops the storage that is not for a band of this shape, before any is built, so that never
  ## more than one precinct's is alive.
  result = j2Ok
  for i, state in precinct.bands.mpairs:
    if result == j2Ok and state.size != shape.bands[i].blocks.size:
      result = state.release(budget)

proc build(state: var BandState, part: BandShape, budget: var Budget): J2kStatus =
  ## Makes the storage of a band that has none.
  let size = part.blocks.size
  result = initTree(size.columns, size.rows, budget, state.inclusion)
  if result == j2Ok:
    result = initTree(size.columns, size.rows, budget, state.zeroPlanes)
  if result == j2Ok:
    result = budget.charge(costMemory, size.count * sizeof(BlockState))
  if result == j2Ok:
    state.blocks = newSeq[BlockState](int(size.count))
    state.size = size
    state.charged = part.bytes
  else:
    discard state.release(budget)

proc prepare(state: var BandState, part: BandShape, budget: var Budget): J2kStatus =
  ## Makes trees and blocks ready for the first packet of a precinct. Charges one work unit for
  ## each node and block: every one is written, whether the storage is new or used again.
  result = budget.charge(costWork, part.nodes + part.blocks.size.count)
  if result == j2Ok:
    if state.size == part.blocks.size:
      clear(state.inclusion)
      clear(state.zeroPlanes)
    else:
      result = state.build(part, budget)
  if result == j2Ok:
    for entry in state.blocks.mitems:
      entry = BlockState(lengthBits: FirstLengthBits)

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
    passes: int,
    lengthBits: uint8,
    runs: var Runs,
    budget: var Budget,
    length: var int64,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads a length for each piece the style cuts the passes into (T.800 B.10.7.2). The pieces
  ## lie one after another, so their sum is the block's part of the packet. `severalLengths`
  ## refuses the styles of more than one piece.
  length = 0
  result = split(style, 0, passes, runs, feature)
  if result == j2Ok:
    for i in 0 ..< runs.count:
      # T.800 B-19.
      let width = int(lengthBits) + fastLog2(runs.list[i].passes)
      var value: uint64
      result = bits.readBits(data, width, budget, value)
      if result != j2Ok:
        return
      length += int64(value)

proc readBlock(
    bits: var Bits,
    data: openArray[byte],
    style: Style,
    leaf, layer, planes: int,
    band: var BandState,
    runs: var Runs,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads what a header says of a block that no packet before has included (T.800 B.10.8).
  var
    included = false
    zeroPlanes, passes = 0
  result = bits.below(band.inclusion, data, leaf, layer + 1, budget, included)
  if result == j2Ok and included:
    result = bits.readValue(band.zeroPlanes, data, leaf, planes + 1, budget, zeroPlanes)
    if result == j2Ok:
      result = bits.readPasses(data, budget, passes)
    if result == j2Ok and passes > maxPasses(planes - zeroPlanes):
      # `segments.add` says the same, but only of the blocks that are kept.
      result = j2BadPacket
    if result == j2Ok:
      result = bits.raiseLengthBits(data, budget, band.blocks[leaf].lengthBits)
    if result == j2Ok:
      result = bits.readLength(
        data,
        style,
        passes,
        band.blocks[leaf].lengthBits,
        runs,
        budget,
        band.blocks[leaf].length,
        feature,
      )
    if result == j2Ok:
      band.blocks[leaf].zeroPlanes = uint8(zeroPlanes)
      band.blocks[leaf].passes = uint8(passes)

proc readRoot(
    bits: var Bits, data: openArray[byte], budget: var Budget, included: var bool
): J2kStatus =
  ## Reads what the root of an inclusion tree says to the first layer. A zero bit leaves out
  ## every block below it, which is the whole band (T.800 B.10.2 and B.10.4): the tree is then
  ## not needed. A one bit is left for the tree to read.
  var
    ahead = bits
    probe = budget
  result = ahead.bit(data, probe, included)
  if result == j2Ok and not included:
    bits = ahead
    budget = probe

proc readBlocks(
    precinct: var PrecinctState,
    shape: PrecinctShape,
    bits: var Bits,
    data: openArray[byte],
    style: Style,
    layer: int,
    runs: var Runs,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads the header of a packet that is not empty, after its first bit, into the state of its
  ## precinct. Only bands of which the packet includes a block cost more than a bit.
  result = precinct.keepFitting(shape, budget)
  for i in 0 ..< shape.count:
    let part = shape.bands[i]
    var included = false
    if result == j2Ok and part.blocks.size.count > 0:
      result = bits.readRoot(data, budget, included)
    precinct.bands[i].included = included
    if result == j2Ok and included:
      result = precinct.bands[i].prepare(part, budget)
      if result == j2Ok:
        for leaf in 0 ..< int(part.blocks.size.count):
          result = bits.readBlock(
            data,
            style,
            leaf,
            layer,
            part.planes,
            precinct.bands[i],
            runs,
            budget,
            feature,
          )
          if result != j2Ok:
            return

func wants(part: BandShape, leaf: int64): bool =
  let
    columns = part.blocks.size.columns
    x = leaf mod columns
    y = leaf div columns
  x >= part.wanted.x0 and x < part.wanted.x1 and y >= part.wanted.y0 and
    y < part.wanted.y1

proc keep(
    blocks: var TileBlocks,
    key: PacketKey,
    part: BandShape,
    leaf: int64,
    state: BlockState,
    bytes: Span,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  var kept = TileBlock(component: int(key.component), resolution: int(key.resolution))
  result = codeBlockRect(part.blocks, leaf, kept.bounds)
  if result == j2Ok:
    let
      width = kept.bounds.x1 - kept.bounds.x0
      height = kept.bounds.y1 - kept.bounds.y0
    result = initBlock(width, height, part.band, part.planes, kept.spec, feature)
  if result == j2Ok:
    result = kept.spec.setZeroPlanes(int(state.zeroPlanes))
  if result == j2Ok:
    result = blocks.spans.add(kept.spec, int(state.passes), bytes, budget)
  if result == j2Ok:
    blocks.list.add kept

proc readBody(
    precinct: PrecinctState,
    shape: PrecinctShape,
    cursor: var Cursor,
    key: PacketKey,
    budget: var Budget,
    blocks: var TileBlocks,
    feature: var J2kFeature,
): J2kStatus =
  ## Steps over the body of a packet and keeps the blocks that are wanted. Where the data end
  ## inside a block, the bytes that are there are kept, and the blocks after it are left out.
  result = j2Ok
  for i in 0 ..< shape.count:
    if precinct.bands[i].included:
      let part = shape.bands[i]
      for leaf in 0 ..< int(part.blocks.size.count):
        let state = precinct.bands[i].blocks[leaf]
        if state.passes > 0:
          var bytes: Span
          let taken = cursor.take(state.length, bytes)
          if taken != j2Ok:
            discard cursor.take(cursor.remaining, bytes)
          if part.wants(leaf) and (taken == j2Ok or bytes.len > 0):
            result = blocks.keep(key, part, leaf, state, bytes, budget, feature)
          if result == j2Ok:
            result = taken
          if result != j2Ok:
            return

proc readPacket(
    data: openArray[byte],
    span: Span,
    tc: TileComponent,
    key: PacketKey,
    budget: var Budget,
    scratch: var PacketScratch,
    blocks: var TileBlocks,
    past: var int64,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads the packet at the start of `span`, and gives the offset after it in `past`.
  var
    bits: Bits
    shape: PrecinctShape
    filled = false
    body = 0'i64
  result = initBits(data, span, bits)
  if result == j2Ok:
    result = bits.bit(data, budget, filled) # T.800 B.10.3.
  if result == j2Ok and filled:
    result = tc.measure(int(key.resolution), key.precinct, shape, feature)
    if result == j2Ok:
      result = scratch.precinct.readBlocks(
        shape, bits, data, tc.style, int(key.layer), scratch.runs, budget, feature
      )
  if result == j2Ok:
    result = bits.finish(data, budget, body)
  if result == j2Ok:
    var cursor: Cursor
    result = initCursor(data, body, span.offset + span.len - body, cursor)
    if result == j2Ok and filled:
      result = scratch.precinct.readBody(shape, cursor, key, budget, blocks, feature)
    if result == j2Ok:
      past = cursor.position

proc startWalk(
    components: openArray[TileComponent],
    budget: var Budget,
    walk: var Progression,
    feature: var J2kFeature,
): J2kStatus =
  ## Starts the walk over the packets of the resolutions up to the highest that is wanted.
  ## The memory of its table is charged by the caller.
  let levels = levelsOf(components)
  var table = newSeqOfCap[int64]((levels + 1) * components.len)
  result = j2Ok
  for r in 0 .. levels:
    for tc in components:
      var count = 0'i64
      if result == j2Ok:
        result = tc.precinctCount(r, count)
      table.add count
  if result == j2Ok:
    let packets = components[0].style.packets
    result = initProgression(
      packets.progression, table, levels, packets.layers, budget, walk, feature
    )
  if result == j2Ok:
    walk.startWithin(
      PacketBounds(
        layers: Extent(past: int64(components[0].style.packets.layers)),
        resolutions: Extent(past: highestWanted(components) + 1),
        components: Extent(past: components.len),
      )
    )

proc walkPackets(
    data: openArray[byte],
    span: Span,
    components: openArray[TileComponent],
    budget: var Budget,
    scratch: var PacketScratch,
    blocks: var TileBlocks,
    past: var int64,
    feature: var J2kFeature,
): J2kStatus =
  var
    walk: Progression
    key: PacketKey
    done = false
  result = startWalk(components, budget, walk, feature)
  while result == j2Ok and not done:
    result = walk.next(budget, key, done)
    if result == j2Ok and not done:
      let rest = Span(offset: past, len: span.offset + span.len - past)
      result = readPacket(
        data,
        rest,
        components[int(key.component)],
        key,
        budget,
        scratch,
        blocks,
        past,
        feature,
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

proc fit(
    scratch: var PacketScratch,
    blocks: var TileBlocks,
    counts: PacketCounts,
    budget: var Budget,
): J2kStatus =
  ## Drops what the storage of the tile before has beyond this tile's counts, and makes its
  ## list. Refuses, before anything is touched, a budget that the storage is not charged to.
  let wanted = int(counts.list div sizeof(TileBlock))
  result = budget.holds(scratch.precinct.charged + blocks.charged)
  if result == j2Ok and scratch.precinct.charged > counts.precinct:
    result = scratch.release(budget)
  if result == j2Ok and blocks.capacity != wanted:
    result = blocks.release(budget)
    if result == j2Ok:
      result = budget.charge(costMemory, counts.list)
    if result == j2Ok:
      blocks.list = newSeqOfCap[TileBlock](wanted)
      blocks.capacity = wanted

proc readPackets*(
    data: openArray[byte],
    span: Span,
    components: openArray[TileComponent],
    budget: var Budget,
    scratch: var PacketScratch,
    blocks: var TileBlocks,
    past: var int64,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Reads the packets of a tile from `span`, which starts after the SOD marker, and fills
  ## `blocks` anew. `components` are all of the tile, in codestream order.
  ## Only the packets of the resolutions up to the highest that a component wants are read, so
  ## a reduced size costs what the smaller picture does.
  ## `past` is the offset after the last packet that was read as a whole. It is not the end of
  ## the tile when packets were left unread: the length of the tile-part gives that. The bytes
  ## from `past` on are not looked at after a success, so data that ends there or later is
  ## `j2Ok`, whether or not the file was cut.
  ##
  ## Charges, before the first packet, the list of blocks and the table of the packet order;
  ## trees and states as they are built; and the spans as they come. All but the spans are at
  ## most what `packetMemory` counts. The storage of `scratch` and `blocks` stays charged until
  ## its `release`: give every call the same budget. A call with storage of an earlier one
  ## uses it again where it is as large as this tile needs, and drops it first where it is
  ## larger. Charges work for each packet and header byte. A band of a precinct costs work and
  ## storage only when the packet includes one of its blocks: then for each block and tree node
  ## once, and for each step in a tag tree.
  ##
  ## Give a `budget` with limits on memory and work that you can afford when you do not trust
  ## the file: the size of the data bounds neither. One header byte can say that a packet
  ## includes some block of a band, and that takes about 80 bytes of memory and 17 units of work
  ## for every block that its precinct has in the band. With 10000 by 10000 samples in one
  ## precinct of blocks of 4 by 4, the byte C0 takes 500 MB and 10^8 units. The work is taken
  ## again by every such packet.
  ##
  ## On failure `blocks` keeps what the packets before the failure brought. Returns
  ## - `j2CutData` when the span ends before the last packet to be read does. A block whose
  ##   bytes are cut is kept with the bytes that are there, and so are the blocks before it in
  ##   the packet;
  ## - `j2BadPacket` for a header that cannot be: a bit after an FF byte that is not zero, more
  ##   empty bit-planes or passes than the band has. Also for an Lblock above 48, a bound of
  ##   this module: T.800 sets none (B.10.7.1). Nothing of that packet is kept;
  ## - `j2UnsupportedFeature`, before any packet is read, as `packetMemory` and
  ##   `initProgression` do, named in `feature`;
  ## - `j2LimitReached` when the budget lacks the memory or the work;
  ## - `j2InvalidRequest` as `packetMemory` does, for a span with a negative offset or
  ##   length, and for a budget that has less charged than the storage holds.
  var
    counts: PacketCounts
    cursor: Cursor
  blocks.list.setLen(0)
  blocks.spans.clear()
  result = initCursor(data, span.offset, span.len, cursor)
  if result == j2Ok:
    past = span.offset
    result = countPackets(components, counts, feature)
  if result == j2Ok:
    result = scratch.fit(blocks, counts, budget)
  if result == j2Ok:
    result = budget.charge(costMemory, counts.table)
    if result == j2Ok:
      result =
        walkPackets(data, span, components, budget, scratch, blocks, past, feature)
      discard budget.releaseMemory(counts.table) # Charged just above.
