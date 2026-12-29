## Walks the packets needed from a tile and records where each resolution and component starts
## in the precinct state table.

import ./[budget, coding, layout, order, packetcounts, positionorder, types]

type Walk* = object ## The packets to read, in order.
  kind: ProgressionOrder
  order: Progression
  positions: PositionWalk
  last: PacketBounds
    ## LRCP alone splits off the last layer, which ends at the highest wanted row.
  hasLast: bool
  starts*: seq[int64]
    ## With several layers, for each resolution and component the place of its first precinct
    ## in the states, laid out as the table of the packet order. Else empty.

proc openCounts(
    components: openArray[TileComponent],
    levels: int,
    layers: uint16,
    budget: var Budget,
    walk: var Walk,
    feature: var J2kFeature,
): J2kStatus =
  let slots = (levels + 1) * components.len
  result = prepareCounts(walk.kind, slots, levels, budget, feature)
  if result == j2Ok:
    var
      table = newSeqOfCap[int64](slots)
      precincts = 0'i64
    if layers > 1:
      walk.starts = newSeqOfCap[int64](slots)
    for r in 0 .. levels:
      for tc in components:
        var count = 0'i64
        result = tc.precinctCount(r, count)
        if result != j2Ok:
          return
        table.add count
        if layers > 1:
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

proc startWalk*(
    components: openArray[TileComponent],
    budget: var Budget,
    questions: var Questions,
    walk: var Walk,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Starts the walk over the packets of a tile checked by `countPackets`. In LRCP only the
  ## last layer can end at the highest wanted resolution. RLCP and RPCL end after all layers
  ## of that resolution. PCRL reads through the end of the tile. The caller charges the
  ## memory of the tables and any heap.
  let
    packets = components[0].style.packets
    levels = packetLevels(components)
  var fresh = Walk(kind: packets.progression)
  case packets.progression
  of progLrcp, progRlcp:
    result = openCounts(components, levels, packets.layers, budget, fresh, feature)
    if result == j2Ok and packets.progression == progLrcp:
      fresh.splitLastLayer(components, levels, packets.layers)
  of PositionOrders:
    result = startPositions(
      packets.progression, components, levels, packets.layers, budget, questions,
      fresh.positions, fresh.starts,
    )
  of progCprl:
    result = refusal(packets.progression, feature)
  if result == j2Ok:
    walk = fresh

proc next*(
    walk: var Walk, budget: var Budget, key: var PacketKey, done: var bool
): J2kStatus {.raises: [].} =
  ## Gives the next packet in the order selected for this tile.
  if walk.kind in PositionOrders:
    result = walk.positions.next(budget, key, done)
  else:
    result = walk.order.next(budget, key, done)
    if result == j2Ok and done and walk.hasLast:
      walk.hasLast = false
      walk.order.startWithin(walk.last)
      result = walk.order.next(budget, key, done)
