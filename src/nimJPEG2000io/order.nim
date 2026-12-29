## Walks the packets of a tile in LRCP or RLCP order (T.800 B.12.1.1 and B.12.1.2).
## The caller says what there is to walk with a table of precinct counts, which the walk takes.
## It has one row per resolution through the tile's largest level count in LRCP, or through
## the highest wanted resolution in RLCP. Each row has one entry per component, indexed by
## `resolution * components + component`.
## An entry is zero where a component has no such resolution or the resolution is empty.

import ./[budget, coding, grid, types]

type
  Extent* = object ## A half-open range of indices.
    first*, past*: int64

  PacketBounds* = object ## The part of a tile's packets to walk (T.800 B.12.2).
    layers*, resolutions*, components*: Extent

  PacketKey* = object ## Names one packet of a tile (T.800 B.9).
    layer*, resolution*, component*: int64
    precinct*: int64 ## Raster index within the resolution (T.800 B.6).

  Progression* = object
    ## The next packet to look for, and the bounds of the walk. A default one is done.
    components, rows, layers: int64 ## The whole tile.
    bounds: PacketBounds ## Within the whole tile.
    at: PacketKey
    populated: bool ## An entry with precincts was met in the LRCP volume or RLCP row.
    order: ProgressionOrder
    table: seq[int64]
      ## The caller's counts; an empty entry holds minus the length of the run it starts.

const
  OrderFeatures: array[ProgressionOrder, J2kFeature] =
    [j2fUnspecified, j2fUnspecified, j2fUnspecified, j2fPcrl, j2fCprl]
  OrderUnsupportedFeatures* = {j2fPcrl, j2fCprl}
    ## The packet orders that are refused (T.800 B.12.1.4 and B.12.1.5).

func refusal*(
    order: ProgressionOrder, feature: var J2kFeature
): J2kStatus {.raises: [].} =
  ## Tells which packet orders are refused before looking at anything else. Returns
  ## `j2UnsupportedFeature` with the name in `feature` for one of `OrderUnsupportedFeatures`,
  ## and `j2Ok` for any other order, leaving `feature` as it is.
  let name = OrderFeatures[order]
  if name in OrderUnsupportedFeatures:
    feature = name
    result = j2UnsupportedFeature
  else:
    result = j2Ok

func clip(extent: Extent, size: int64): Extent =
  let first = clamp(extent.first, 0, size)
  Extent(first: first, past: clamp(extent.past, first, size))

func startWithin*(progression: var Progression, bounds: PacketBounds) {.raises: [].} =
  ## Starts again at the first packet within `bounds`, whatever the bounds were before.
  ## What lies outside the tile has no packets. Packets given before are given again.
  ## A progression order change (T.800 B.12.2) is more than new bounds: it also names an order
  ## and starts each precinct at its own next layer.
  var clipped = PacketBounds(
    layers: clip(bounds.layers, progression.layers),
    resolutions: clip(bounds.resolutions, progression.rows),
    components: clip(bounds.components, progression.components),
  )
  if clipped.resolutions.first == clipped.resolutions.past or
      clipped.components.first == clipped.components.past:
    # Without an entry to look at there is no layer to walk.
    clipped.layers.past = clipped.layers.first
  progression.bounds = clipped
  progression.at = PacketKey(
    layer: clipped.layers.first,
    resolution: clipped.resolutions.first,
    component: clipped.components.first,
  )
  progression.populated = false

proc prepareCounts*(
    order: ProgressionOrder,
    slots, levels: int,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Checks the shape of an LRCP or RLCP table and charges one work unit per slot before
  ## the counts are collected. `levels` is the highest resolution in the table.
  ## Returns what `refusal` does for a refused order, or `j2InvalidRequest` for a
  ## position order, an out-of-range level, an empty table or a partial row.
  result = refusal(order, feature)
  if result == j2Ok:
    if order notin {progLrcp, progRlcp} or levels notin 0 .. MaxDecompositionLevels or
        slots == 0 or slots mod (levels + 1) != 0:
      result = j2InvalidRequest
    else:
      result = budget.charge(costWork, slots)

func linkEmpty(precincts: var openArray[int64]): J2kStatus =
  # Every layer passes the same empty entries. Each gets minus the number of entries to the end
  # of its run, so that a run is one step from wherever it is entered.
  var run = 0'i64
  for i in countdown(precincts.high, 0):
    if precincts[i] > 0:
      run = 0
    elif precincts[i] == 0:
      dec run
      precincts[i] = run
    else:
      return j2InvalidRequest
  result = j2Ok

proc startCounted*(
    order: ProgressionOrder,
    precincts: sink seq[int64],
    rows: int,
    layers: uint16,
    progression: var Progression,
): J2kStatus {.raises: [].} =
  ## Takes a complete table checked and charged by `prepareCounts`, with `rows` equal to
  ## the highest resolution plus one. A negative count returns `j2InvalidRequest` and leaves
  ## `progression` unchanged. The caller charges the memory of the table, 8 bytes per slot.
  result = linkEmpty(precincts)
  if result == j2Ok:
    progression = Progression(
      components: precincts.len div rows,
      rows: rows,
      table: precincts,
      order: order,
      layers: int64(layers),
    )
    progression.startWithin(
      PacketBounds(
        layers: Extent(past: progression.layers),
        resolutions: Extent(past: progression.rows),
        components: Extent(past: progression.components),
      )
    )

func moveTo(progression: var Progression, entry: int64) =
  # Goes to a later entry of the table, or to the first one within the bounds after it.
  let bounds = progression.bounds
  var at = PacketKey(
    layer: progression.at.layer,
    resolution: entry div progression.components,
    component: max(entry mod progression.components, bounds.components.first),
  )
  if at.component >= bounds.components.past:
    at.component = bounds.components.first
    inc at.resolution
  if at.resolution >= bounds.resolutions.past:
    at.resolution = bounds.resolutions.first
    at.component = bounds.components.first
    # The table is the same for each layer: one without a packet is followed by none with any.
    at.layer =
      if progression.populated:
        at.layer + 1
      else:
        bounds.layers.past
  progression.at = at

proc nextLrcp(
    progression: var Progression, budget: var Budget, key: var PacketKey, done: var bool
): J2kStatus {.raises: [].} =
  ## Advances an LRCP walk, with the results and charges of `next`.
  var found = false
  result = j2Ok
  while result == j2Ok and not found and
      progression.at.layer < progression.bounds.layers.past:
    result = budget.charge(costWork, 1)
    if result == j2Ok:
      let
        at = progression.at
        entry = at.resolution * progression.components + at.component
        count = progression.table[entry]
      if count > at.precinct:
        key = at
        found = true
        progression.populated = true
        if count - at.precinct > 1:
          inc progression.at.precinct
        else:
          progression.moveTo(entry + 1)
      else:
        progression.moveTo(entry - count)
  if result == j2Ok:
    done = not found

func moveWithinRow(progression: var Progression, component: int64) =
  let bounds = progression.bounds
  progression.at.precinct = 0
  progression.at.component = component
  if component == bounds.components.past:
    progression.at.component = bounds.components.first
    inc progression.at.layer
    if not progression.populated or progression.at.layer == bounds.layers.past:
      inc progression.at.resolution
      progression.at.layer = bounds.layers.first
      progression.populated = false

proc nextRlcp(
    progression: var Progression, budget: var Budget, key: var PacketKey, done: var bool
): J2kStatus {.raises: [].} =
  ## Advances an RLCP walk, with the results and charges of `next`.
  var found = false
  result = j2Ok
  while result == j2Ok and not found and
      progression.at.layer < progression.bounds.layers.past and
      progression.at.resolution < progression.bounds.resolutions.past
  :
    result = budget.charge(costWork, 1)
    if result == j2Ok:
      let
        at = progression.at
        entry = at.resolution * progression.components + at.component
        count = progression.table[entry]
      if count > at.precinct:
        key = at
        found = true
        progression.populated = true
        if count - at.precinct > 1:
          inc progression.at.precinct
        else:
          progression.moveWithinRow(at.component + 1)
      else:
        # The link may cross the component bound or lead into another resolution's row.
        let remaining = progression.bounds.components.past - at.component
        progression.moveWithinRow(at.component + min(-count, remaining))
  if result == j2Ok:
    done = not found

proc next*(
    progression: var Progression, budget: var Budget, key: var PacketKey, done: var bool
): J2kStatus {.raises: [].} =
  ## Gives the next packet in `key`, or sets `done` and leaves `key` unchanged when there is none.
  ## A precinct without coefficients has packets like any other (T.800 B.6).
  ## Charges one work unit for each packet and for each run of empty entries passed. In RLCP
  ## each run ends at its row's component bound, and an empty row is passed once.
  ## Returns `j2LimitReached` when the budget lacks the work: the walk can go on from there.
  if progression.order == progRlcp:
    result = progression.nextRlcp(budget, key, done)
  else:
    result = progression.nextLrcp(budget, key, done)
