## Walks the packets needed from a tile and records where each resolution and component starts
## in the precinct state table.

import ./[budget, coding, layout, order, packetcounts, types]

type Walk* = object ## The packets to read, in order.
  order: Progression
  last: PacketBounds
    ## LRCP alone splits off the last layer, which ends at the highest wanted row.
  inLast: bool
  starts*: seq[int64]
    ## With several layers, for each resolution and component the place of its first precinct
    ## in the states, laid out as the table of the packet order. Else empty.

proc startWalk*(
    components: openArray[TileComponent],
    budget: var Budget,
    walk: var Walk,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Starts the walk over the packets. In LRCP order those of all resolutions lie between a layer
  ## and the next, so only the last layer can end with the highest resolution that is wanted.
  ## In RLCP the table ends at that resolution and the walk visits all layers of each row.
  ## The memory of the tables is charged by the caller.
  let
    levels = packetLevels(components)
    packets = components[0].style.packets
    before = int64(packets.layers) - 1 # The layers before the last.
    all = Extent(past: components.len)
  var
    table = newSeqOfCap[int64]((levels + 1) * components.len)
    precincts = 0'i64
  if before > 0:
    walk.starts = newSeqOfCap[int64]((levels + 1) * components.len)
  result = j2Ok
  for r in 0 .. levels:
    for tc in components:
      var count = 0'i64
      if result == j2Ok:
        result = tc.precinctCount(r, count)
      table.add count
      if before > 0:
        walk.starts.add precincts
        precincts += count # `countPackets` has added them up before.
  if result == j2Ok:
    result = initProgression(
      packets.progression, table, levels, packets.layers, budget, walk.order, feature
    )
  if result == j2Ok and packets.progression == progLrcp:
    walk.last = PacketBounds(
      layers: Extent(first: before, past: before + 1),
      resolutions: Extent(past: highestWanted(components) + 1),
      components: all,
    )
    walk.inLast = before == 0
    walk.order.startWithin(
      if walk.inLast:
        walk.last
      else:
        PacketBounds(
          layers: Extent(past: before),
          resolutions: Extent(past: levels + 1),
          components: all,
        )
    )

proc next*(
    walk: var Walk,
    budget: var Budget,
    key: var PacketKey,
    done: var bool,
    rlcp: static bool,
): J2kStatus {.raises: [].} =
  ## Gives the next packet in the order selected for this tile.
  when rlcp:
    result = walk.order.nextRlcp(budget, key, done)
  else:
    result = walk.order.nextLrcp(budget, key, done)
    if result == j2Ok and done and not walk.inLast:
      walk.inLast = true
      walk.order.startWithin(walk.last)
      result = walk.order.nextLrcp(budget, key, done)
