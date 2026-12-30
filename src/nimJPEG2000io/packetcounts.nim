## What the headers of the codestream say of a tile's packets before one is read: what a precinct
## holds of blocks and tree nodes, the memory that reading takes, and what is refused.
## Nothing here sees a byte of a packet or allocates. The records of a block are declared here
## because their sizes are counted; packets.nim fills them, and charges by these counts.

import
  ./[budget, coding, grid, layout, packetbits, positionorder, segments, tables, types]

const PacketsUnsupportedFeatures* = {j2fPart2AnnexA, j2fHighThroughput}
  ## The features this module refuses. `j2fPart2AnnexA` for a quantiser whose bit-planes
  ## T.800 does not give, `j2fHighThroughput` because `split` refuses its blocks.

type
  TileBlock* = object ## A code-block that a packet includes and the request needs.
    spec*: BlockSpec ## Its spans are in the `spans` of the same `TileBlocks`.
    component*: int ## Index in the tile's components.
    resolution*: int ## Resolution level r (T.800 B.5).
    bounds*: Rect ## In the coordinates of its band, `spec.band`.

  BandShape* = object ## The part of a precinct that lies in one band.
    band*: SubBand
    planes*: int ## Mb (T.800 E-2), without the planes of a region of interest.
    shift*: int
      ## The scaling value s of the component's region of interest, zero without one. A block has
      ## Mb + s bit-planes (T.800 H-3).
    nodes*: int64 ## Of both tag trees.
    blocks*: CodeBlockGrid
    wanted*: Rect ## Columns and rows of the blocks to keep.

  PrecinctShape* = object
    ## What a precinct holds in each band of its resolution, as `measure` works it out.
    count*: int ## The bands: LL alone at resolution 0, else HL, LH and HH.
    bands*: array[3, BandShape] ## The first `count` entries, in codestream order.

  BlockState* = object
    ## What the packet headers of a precinct say of one block, kept from layer to layer.
    ## packets.nim fills it.
    length*: int64 ## Bytes in the packet at hand, of all its segments together.
    entry*: uint32
      ## Its place in the list of blocks plus one, zero while it is not there.
    lengthBits*: uint8 ## Lblock (T.800 B.10.7.1).
    passes*: uint8
      ## Passes in the packet at hand, at most `MaxPacketPasses`. Zero when it leaves the block
      ## out.
    before*: uint16
      ## Passes of the packets before, at most `MaxPasses`. While zero, none has included the
      ## block. Its empty bit-planes are in the tree `BandState.zeroPlanes`.

  BandState* = object
    ## What the headers of a precinct say of the blocks in one band, kept from layer to layer.
    ## There is no storage until a packet includes one of them. packets.nim fills it.
    size*: GridSize ## What the storage is for. Zeroed while there is none.
    charged*: int64 ## The bytes of the storage.
    inclusion*, zeroPlanes*: Tree
    blocks*: seq[BlockState]
    absent*: int32
      ## The layers of which the root of the inclusion tree has said that they include none of
      ## the blocks (T.800 B.10.4). A tree that is made later starts from there.
    known*: bool
      ## A packet of this precinct has included a block, so trees and states count.
    included*: bool ## The packet at hand may bring some of the blocks.

  PrecinctState* = object
    ## Lives from the first packet of a precinct to its last (T.800 B.10.2 to B.10.7).
    bands*: array[3, BandState]

  PacketCounts* = object
    ## The memory of a tile's packets that its headers give, in bytes, but for `precincts`.
    states*: int64
      ## Tag trees and block states of the largest visited precinct with one layer. With
      ## several layers, those of all visited precincts and a `PrecinctState` for each.
      ## In RLCP and RPCL the walk ends after all layers of the highest wanted resolution.
      ## In PCRL and CPRL it visits all resolutions, even for a reduced decode.
    precincts*: int64
      ## The precincts that have a state side by side. Zero with one layer: one state is used
      ## for all.
    list*: int64 ## The list of the blocks that are wanted.
    table*: int64 ## The tables and any heap that the packet order takes.

const
  MaxListed = min(int64(high(int)) div (2 * sizeof(TileBlock)), int64(high(uint32)))
    # A longer list cannot be allocated, or not be told by `BlockState.entry`.
  MaxStates = int64(high(int)) div 4
    # With this many bytes of states and the longest list, the counts of a tile add up within
    # int64.
  MaxOrdered = MaxStates div (4 * sizeof(uint16))
    # So do they with a next layer for each of so many precincts.

func bandsOf(r: int): set[SubBand] =
  if r == 0:
    {LL}
  else:
    {HL, LH, HH}

func bandPlanes(
    style: Style, r: int, band: SubBand, planes: var int, feature: var J2kFeature
): J2kStatus =
  ## Works out the most bit-planes of a band, zero when it can have none.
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
    # The one place that both the counts and the reading of packets have the planes from.
    planes = style.quant.bitPlanes(index)
    result = if planes > MaxPlanes: j2InvalidRequest else: j2Ok

func bytes*(part: BandShape): int64 {.raises: [].} =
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

func measure*(
    tc: TileComponent,
    r: int,
    k: int64,
    shape: var PrecinctShape,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Works out what precinct `k` of resolution `r` holds.
  var precincts: PrecinctGrid
  shape = PrecinctShape()
  result = tc.precinctGrid(r, precincts)
  if result == j2Ok:
    for band in bandsOf(r):
      var part = BandShape(band: band, shift: int(tc.style.region.shift))
      result = bandPlanes(tc.style, r, band, part.planes, feature)
      if result == j2Ok:
        result = tc.codeBlocksTouched(precincts, r, band, k, part.blocks, part.wanted)
      if result == j2Ok:
        result = part.countNodes
      if result != j2Ok:
        return
      shape.bands[shape.count] = part
      inc shape.count

func levelsOf*(components: openArray[TileComponent]): int {.raises: [].} =
  ## The most levels that any component has.
  result = 0
  for tc in components:
    result = max(result, int(tc.style.coding.levels))

func highestWanted*(components: openArray[TileComponent]): int {.raises: [].} =
  ## The highest resolution that any component wants.
  result = 0
  for tc in components:
    result = max(result, tc.resolution)

func packetLevels*(
    components: openArray[TileComponent], changes: openArray[OrderChange]
): int {.raises: [].} =
  ## The highest row of the packet walk's tables for a tile with components.
  ## PCRL and CPRL need all rows because the wanted resolutions occur throughout the walk, and so
  ## do they through the volumes of a tile that changes its order.
  if changes.len == 0 and components[0].style.packets.progression in {
    progRlcp, progRpcl
  }:
    result = highestWanted(components)
  else:
    result = levelsOf(components)

func precinctCount*(
    tc: TileComponent, r: int, count: var int64
): J2kStatus {.raises: [].} =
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

func alike(count: int64): array[3, tuple[first, count: int64]] =
  ## The columns, or the rows, of a resolution's precincts in groups of as many blocks and nodes:
  ## the edges of the resolution can cut the first and the last, those between are whole.
  [(0'i64, min(count, 1)), (1'i64, max(count - 2, 0)), (count - 1, int64(count > 1))]

func addStates(
    tc: TileComponent, r: int, counts: var PacketCounts, feature: var J2kFeature
): J2kStatus =
  ## Adds the states of all precincts of a resolution, with a look at nine of them at most.
  var precincts: PrecinctGrid
  result = tc.precinctGrid(r, precincts)
  if result == j2Ok:
    let size = precincts.size
    for (y, rows) in alike(size.rows):
      for (x, columns) in alike(size.columns):
        if result == j2Ok and rows > 0 and columns > 0:
          var
            shape: PrecinctShape
            bytes = 0'i64
          result = tc.measure(r, y * size.columns + x, shape, feature)
          if result == j2Ok:
            # No more than all precincts, whose number is an int64.
            result =
              checkedMul(rows * columns, shape.bytes + sizeof(PrecinctState), bytes)
          if result == j2Ok:
            result = checkedAdd(counts.states, bytes, counts.states)
    if result == j2Ok:
      # Fewer than the bytes just added.
      counts.precincts += size.count
      if counts.states > MaxStates:
        result = j2LimitReached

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

func addPrecincts(tc: TileComponent, r: int, precincts: var int64): J2kStatus =
  ## Adds the precincts of a resolution whose next layers are to be kept.
  var count = 0'i64
  result = tc.precinctCount(r, count)
  if result == j2Ok:
    result = checkedAdd(precincts, count, precincts)
  if result == j2Ok and precincts > MaxOrdered:
    result = j2LimitReached

func checkStyle(
    style: Style, layers: uint16, hasChanges: bool, feature: var J2kFeature
): J2kStatus =
  ## `layers` are those of the tile: no component has a number of its own (T.800 A.6.1).
  ## `hasChanges` tells whether the caller gave the changes of the order that the style asks for.
  # What `split` refuses it refuses for any block, so that no packet has to be read first.
  var runs: Runs
  result = split(style, 0, 1, runs, feature)
  if result == j2Ok:
    if layers == 0 or style.packets.layers != layers or style.hasChanges != hasChanges:
      result = j2InvalidRequest

func hasPositionOrder*(changes: openArray[OrderChange]): bool {.raises: [].} =
  ## Whether one of the volumes is in an order that takes the tables of the positions.
  result = false
  for change in changes:
    if change.progression in PositionOrders:
      return true

func changeBytes(
    changes: openArray[OrderChange], components, levels: int, precincts: int64
): int64 =
  ## What the walk of a tile that changes its order holds: the volumes, the next layer of each
  ## precinct, the count and the start of each resolution's precincts, and the positions if a
  ## volume needs them.
  let slots = int64(components) * (levels + 1)
  result =
    int64(changes.len) * sizeof(OrderChange) + precincts * sizeof(uint16) +
    slots * (2 * sizeof(int64))
  if changes.hasPositionOrder:
    result += positionBytes(slots)

func tableBytes(
    order: ProgressionOrder, components, levels: int, layers: uint16
): int64 =
  ## The order's tables, plus the start of each resolution's states with several layers.
  let slots = int64(components) * (levels + 1)
  result =
    if order in PositionOrders:
      positionBytes(slots)
    else:
      slots * sizeof(int64)
  if layers > 1:
    result += slots * sizeof(int64)

func countPackets*(
    components: openArray[TileComponent],
    counts: var PacketCounts,
    feature: var J2kFeature,
    changes: openArray[OrderChange] = [],
): J2kStatus {.raises: [].} =
  ## Checks the styles of a tile and counts what its packets take, as `packetMemory` tells it.
  ## `counts` is unchanged on failure. The work is the same for any number of precincts, and at
  ## most a look at each of `changes` more.
  var
    fresh: PacketCounts
    wanted, precincts = 0'i64
  let
    highest = highestWanted(components)
    packets =
      if components.len > 0:
        components[0].style.packets
      else:
        PacketStyle()
    order = packets.progression
    layers = packets.layers
    levels =
      if components.len > 0:
        packetLevels(components, changes)
      else:
        0
    stateLevels =
      if changes.len > 0 or order in {progPcrl, progCprl}: levels else: highest
  result = if components.len == 0: j2InvalidRequest else: j2Ok
  for tc in components:
    if result == j2Ok:
      result = checkStyle(tc.style, layers, changes.len > 0, feature)
    for r in 0 .. min(int(tc.style.coding.levels), levels):
      var bytes = 0'i64
      if result == j2Ok:
        if layers > 1:
          result = tc.addStates(r, fresh, feature)
        else:
          result = tc.largestPrecinct(r, bytes, feature)
      if result == j2Ok:
        result = tc.addWanted(r, wanted)
      if result == j2Ok and changes.len > 0:
        result = tc.addPrecincts(r, precincts)
      if r <= stateLevels:
        fresh.states = max(fresh.states, bytes)
  if result == j2Ok and wanted > MaxListed:
    result = j2LimitReached
  if result == j2Ok:
    fresh.list = wanted * sizeof(TileBlock)
    fresh.table =
      if changes.len > 0:
        changeBytes(changes, components.len, levels, precincts)
      else:
        tableBytes(order, components.len, levels, layers)
    counts = fresh

func packetMemory*(
    components: openArray[TileComponent],
    bytes: var int64,
    feature: var J2kFeature,
    changes: openArray[OrderChange] = [],
): J2kStatus {.raises: [].} =
  ## Counts the memory `readPackets` takes for a tile whatever its packets say: the tag trees
  ## and block states of its precincts; the list, `sizeof(TileBlock)` for each block that the
  ## request wants; and the tables and any heap of the packet order.
  ## With one layer the largest precinct visited counts, since the first packet of a precinct
  ## is its last. With several layers each visited precinct has a `PrecinctState`, and each
  ## component-resolution slot has an offset into those states. In LRCP the walk visits
  ## every resolution between layers.
  ## In RLCP and RPCL it ends after all layers of the highest wanted resolution, and the
  ## tables end there too. In PCRL and CPRL the walk and tables cover all resolutions, and so they
  ## do with `changes`, which `changes.changesOf` gives for the tile. Then the tables also hold
  ## these, and two bytes for each precinct of the tile.
  ## `components` are all of the tile, in codestream order. The spans of the blocks and, in a
  ## style of `severalSegments`, the lengths that one packet gives grow with the packets and are
  ## not in the count.
  ## Returns `j2UnsupportedFeature` with the name in `feature` for one of
  ## `PacketsUnsupportedFeatures` and for what `split` refuses, `j2InvalidRequest` without
  ## components, for a style that is not from `resolve`, for components that differ in their
  ## number of layers and for `changes` missing where the style has some, or there where it has
  ## none, and `j2LimitReached` for precincts or blocks beyond what can be counted or
  ## listed. `bytes` is then unchanged.
  var counts: PacketCounts
  result = countPackets(components, counts, feature, changes)
  if result == j2Ok:
    bytes = counts.states + counts.list + counts.table
