## Walks the packets needed from a tile and records where each resolution and component starts
## in the precinct state table. A tile whose packets change their order (T.800 B.12.2) is walked
## one volume after the other.

import ./[budget, changes, coding, layout, order, packetcounts, positionorder, types]

const VolumeWork = 4 ## For each volume that is started, even when it gives nothing.

type Walk* = object ## The packets to read, in order.
  components: int ## Of the tile.
  kind: ProgressionOrder ## Of the volume at hand in a tile with changes.
  order: Progression
  positions: PositionWalk
  last: PacketBounds
    ## LRCP alone splits off the last layer, which ends at the highest wanted row.
  hasLast: bool
  starts*: seq[int64]
    ## With several layers or changes, for each resolution and component the place of its first
    ## precinct among those of the tile, laid out as the table of the packet order. Else empty.
  volumes: seq[OrderChange] ## Empty for a tile without changes.
  volume: int ## The next one to start.
  layers: uint16 ## Of the tile.
  nextLayers: seq[uint16]
    ## With changes, for each precinct the layer of its next packet. Those before were given.
  unfinished: int64 ## With changes, the precincts whose last layer is still to come.

proc openCounts(
    components: openArray[TileComponent],
    levels: int,
    layers: uint16,
    withStarts: bool,
    budget: var Budget,
    walk: var Walk,
    precincts: var int64,
): J2kStatus =
  ## Makes the table of an LRCP or RLCP walk, and `walk.starts` when it is asked for, with the
  ## precincts of the tile in `precincts`.
  let slots = (levels + 1) * components.len
  result = prepareCounts(walk.kind, slots, levels, budget)
  if result == j2Ok:
    var table = newSeqOfCap[int64](slots)
    if withStarts:
      walk.starts = newSeqOfCap[int64](slots)
    for r in 0 .. levels:
      for tc in components:
        var count = 0'i64
        result = tc.precinctCount(r, count)
        if result != j2Ok:
          return
        table.add count
        if withStarts:
          walk.starts.add precincts
          precincts += count # `countPackets` has added them up before.
    result = startCounted(walk.kind, table, levels + 1, layers, walk.order)

func splitLastLayer(
    walk: var Walk, components: openArray[TileComponent], levels: int, layers: uint16
) =
  let
    before = int64(layers) - 1
    all = Extent(past: components.len)
  walk.last = PacketBounds(
    layers: Extent(first: before, past: before + 1),
    resolutions: Extent(past: highestWanted(components) + 1),
    components: all,
  )
  walk.hasLast = before > 0
  walk.order.startWithin(
    if walk.hasLast:
      PacketBounds(
        layers: Extent(past: before),
        resolutions: Extent(past: levels + 1),
        components: all,
      )
    else:
      walk.last
  )

proc startVolume(
    walk: var Walk, budget: var Budget, questions: var Questions
): J2kStatus =
  ## Starts the next volume of a tile with changes, of which there can be thousands.
  let change = walk.volumes[walk.volume]
  inc walk.volume
  walk.kind = change.progression
  result = budget.charge(costWork, VolumeWork)
  if result == j2Ok:
    if walk.kind in PositionOrders:
      result = walk.positions.startWithin(walk.kind, change.bounds, budget, questions)
    else:
      walk.order.startWithin(walk.kind, change.bounds)

proc startVolumes(
    components: openArray[TileComponent],
    changes: openArray[OrderChange],
    levels: int,
    layers: uint16,
    budget: var Budget,
    questions: var Questions,
    walk: var Walk,
): J2kStatus =
  ## Makes the tables that the orders of the volumes need and starts the first volume.
  var precincts = 0'i64
  walk.kind = progLrcp # Its table serves RLCP too.
  result = openCounts(components, levels, layers, true, budget, walk, precincts)
  if result == j2Ok and changes.hasPositionOrder:
    result =
      preparePositions(components, levels, layers, budget, questions, walk.positions)
  if result == j2Ok:
    # The volumes were looked through and are copied, and each next layer is zeroed.
    result = budget.charge(costWork, changes.len + precincts)
  if result == j2Ok:
    walk.volumes = @changes
    walk.nextLayers = newSeq[uint16](precincts)
    walk.unfinished = precincts
    result = walk.startVolume(budget, questions)

proc startWalk*(
    components: openArray[TileComponent],
    changes: openArray[OrderChange],
    budget: var Budget,
    questions: var Questions,
    walk: var Walk,
): J2kStatus {.raises: [].} =
  ## Starts the walk over the packets of a tile checked by `countPackets` with the same `changes`.
  ## In LRCP only the last layer can end at the highest wanted resolution. RLCP and RPCL end after
  ## all layers of that resolution. PCRL and CPRL read through the end of the tile, and a tile with
  ## changes through the end of its volumes, whatever resolution is wanted. The caller charges the
  ## memory of the tables and any heap.
  let
    packets = components[0].style.packets
    levels = packetLevels(components, changes)
    layers = packets.layers
  var
    fresh = Walk(components: components.len, kind: packets.progression, layers: layers)
    precincts = 0'i64
  if changes.len > 0:
    result = startVolumes(components, changes, levels, layers, budget, questions, fresh)
  elif packets.progression in PositionOrders:
    result = startPositions(
      packets.progression, components, levels, layers, budget, questions,
      fresh.positions, fresh.starts,
    )
  else:
    result =
      openCounts(components, levels, layers, layers > 1, budget, fresh, precincts)
    if result == j2Ok and packets.progression == progLrcp:
      fresh.splitLastLayer(components, levels, layers)
  if result == j2Ok:
    walk = fresh

func lacksPackets*(walk: Walk): bool {.raises: [].} =
  ## Whether packets of a tile with changes were not given yet. When the walk is done, these are
  ## in none of its volumes.
  walk.unfinished > 0

func placeOf*(walk: Walk, key: PacketKey): int {.inline, raises: [].} =
  ## The place of a packet's precinct among those of the tile, with several layers or changes.
  let slot = int(key.resolution) * walk.components + int(key.component)
  int(walk.starts[slot] + key.precinct)

proc nextInOrder(
    walk: var Walk, budget: var Budget, key: var PacketKey, done: var bool
): J2kStatus =
  ## Gives the next packet of a tile without changes, or of the volume at hand.
  if walk.kind in PositionOrders:
    result = walk.positions.next(budget, key, done)
  else:
    result = walk.order.next(budget, key, done)
    if result == j2Ok and done and walk.hasLast:
      walk.hasLast = false
      walk.order.startWithin(walk.last)
      result = walk.order.next(budget, key, done)

proc nextOfVolumes(
    walk: var Walk,
    budget: var Budget,
    questions: var Questions,
    key: var PacketKey,
    done: var bool,
): J2kStatus =
  ## Gives the next packet that no volume gave before. Every volume starts at layer zero, so a
  ## precinct goes on with its next layer and the layers before that are passed over.
  var found = false
  result = j2Ok
  done = walk.unfinished == 0
  while result == j2Ok and not found and not done:
    var
      packet: PacketKey
      ended = false
    result = walk.nextInOrder(budget, packet, ended)
    if result == j2Ok and ended:
      if walk.volume < walk.volumes.len:
        result = walk.startVolume(budget, questions)
      else:
        done = true
    elif result == j2Ok:
      let precinct = walk.placeOf(packet)
      if packet.layer == int64(walk.nextLayers[precinct]):
        found = true
        key = packet
        inc walk.nextLayers[precinct]
        if walk.nextLayers[precinct] == walk.layers:
          dec walk.unfinished
    if result == j2Ok and not found:
      result = questions.askWhenDue(budget)

proc next*(
    walk: var Walk,
    budget: var Budget,
    questions: var Questions,
    key: var PacketKey,
    done: var bool,
): J2kStatus {.raises: [].} =
  ## Gives the next packet of the tile, or sets `done` and leaves `key` unchanged when there is
  ## none. In a tile with changes that is when all packets were given,
  ## whatever volumes are left, or when the last volume ends. Packets passed over there are
  ## charged as if they were given, and `questions` are asked meanwhile as work comes due.
  if walk.volumes.len > 0:
    result = walk.nextOfVolumes(budget, questions, key, done)
  else:
    result = walk.nextInOrder(budget, key, done)
