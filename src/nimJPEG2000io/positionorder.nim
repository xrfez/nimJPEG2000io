## Merges the precinct positions of a tile in RPCL, PCRL or CPRL order (T.800 B.12.1.3–5).

from std/bitops import fastLog2
import ./[budget, coding, grid, layout, order, types]

type
  Lattice = object
    ## A precinct raster on the reference grid with its first position clipped to the tile.
    x, y, stepX, stepY, columns, count: int64

  Head = object
    ## The next precinct on the reference grid. A new row starts again at the lattice's x.
    x, y, precinct, resolution, component: int64

  PositionWalk* = object
    ## One heap head for each nonempty component-resolution raster within the bounds. A default
    ## walk is done.
    grids: seq[Lattice] ## Of the whole tile, resolution by resolution.
    heap: seq[Head]
    components, layers: int64 ## The whole tile.
    layersWithin: Extent ## The layers to give of each precinct.
    layer: int64
    order: ProgressionOrder

const PositionOrders* = {progRpcl, progPcrl, progCprl}
  ## Orders that merge precinct positions.

# Covers deriving the reference-grid lattice and recording it, even for an empty slot.
const GridWork = 32'i64

func positionBytes*(slots: int64): int64 {.raises: [].} =
  ## Bytes of grids and heap for the given number of component-resolution slots in a tile.
  slots * (sizeof(Lattice) + sizeof(Head))

func before(a, b: Head, order: ProgressionOrder): bool {.inline.} =
  if order == progRpcl:
    result =
      (a.resolution, a.y, a.x, a.component) < (b.resolution, b.y, b.x, b.component)
  elif order == progCprl:
    result =
      (a.component, a.y, a.x, a.resolution) < (b.component, b.y, b.x, b.resolution)
  else:
    result =
      (a.y, a.x, a.component, a.resolution) < (b.y, b.x, b.component, b.resolution)

func push(heap: var seq[Head], head: Head, order: ProgressionOrder) =
  # Capacity for every slot is reserved once during setup.
  var at = heap.len
  heap.add head
  while at > 0:
    let parent = (at - 1) div 2
    if not head.before(heap[parent], order):
      break
    heap[at] = heap[parent]
    at = parent
  heap[at] = head

func siftDown(heap: var openArray[Head], head: Head, order: ProgressionOrder) =
  var at = 0
  while at < heap.len div 2:
    var child = 2 * at + 1
    if child < heap.high and heap[child + 1].before(heap[child], order):
      inc child
    if not heap[child].before(head, order):
      break
    heap[at] = heap[child]
    at = child
  heap[at] = head

proc collectGrids(
    components: openArray[TileComponent],
    highest: int,
    budget: var Budget,
    questions: var Questions,
    grids: var seq[Lattice],
): J2kStatus =
  let
    slots = (highest + 1) * components.len
    work = GridWork * slots
  result = budget.charge(costWork, work)
  if result == j2Ok:
    questions.postpone(work)
    grids = newSeqOfCap[Lattice](slots)
    for r in 0 .. highest:
      for tc in components:
        var positions: PrecinctPositions
        if r <= tc.style.coding.levels:
          result = tc.precinctPositions(r, positions)
        if result == j2Ok:
          grids.add Lattice(
            x: positions.x,
            y: positions.y,
            stepX: positions.stepX,
            stepY: positions.stepY,
            columns: positions.size.columns,
            count: positions.size.count,
          )
          result = questions.finished(budget, GridWork)
        if result != j2Ok:
          return

func listStarts(walk: PositionWalk, starts: var seq[int64]): J2kStatus =
  ## Fills `starts` with the number of precincts before each raster.
  var precincts = 0'i64
  result = j2Ok
  starts = newSeqOfCap[int64](walk.grids.len)
  for grid in walk.grids:
    if result == j2Ok:
      starts.add precincts
      result = checkedAdd(precincts, grid.count, precincts)

proc startWithin*(
    walk: var PositionWalk,
    order: ProgressionOrder,
    bounds: PacketBounds,
    budget: var Budget,
    questions: var Questions,
): J2kStatus {.raises: [].} =
  ## Starts again at the first packet within `bounds`, whatever was given before, and gives the
  ## packets in `order`, one of `PositionOrders`, from now on. What lies outside the tile has no
  ## packets. `walk` is one that `preparePositions` made.
  ## Charges work for each raster within the bounds, and asks `questions` as work comes due.
  ## After a failure the walk has to be started again.
  let within = bounds.clip(
    walk.layers, walk.grids.len div max(walk.components, 1), walk.components
  )
  walk.order = order
  walk.layersWithin = within.layers
  walk.layer = within.layers.first
  walk.heap.setLen(0)
  result = j2Ok
  if within.layers.first < within.layers.past:
    for r in within.resolutions.first ..< within.resolutions.past:
      for c in within.components.first ..< within.components.past:
        # An insertion climbs at most log2(heap length + 1) levels, with one comparison per level.
        result = budget.charge(costWork, 8 + 4 * fastLog2(walk.heap.len + 1))
        if result == j2Ok:
          result = questions.askWhenDue(budget)
        if result != j2Ok:
          return
        let grid = walk.grids[r * walk.components + c]
        if grid.count > 0:
          walk.heap.push(Head(x: grid.x, y: grid.y, resolution: r, component: c), order)

proc preparePositions*(
    components: openArray[TileComponent],
    highest: int,
    layers: uint16,
    budget: var Budget,
    questions: var Questions,
    walk: var PositionWalk,
): J2kStatus {.raises: [].} =
  ## Collects the rasters of a tile through resolution `highest` inclusive for the walks that
  ## `startWithin` starts, any number of them. Until then there is no packet to give.
  ## The caller charges the memory of its grids and heap. Charges work for each slot.
  ## On failure `walk` is unchanged.
  if components.len notin 1 .. MaxComponents or highest notin 0 .. MaxDecompositionLevels or
      layers == 0:
    result = j2InvalidRequest
  else:
    var fresh = PositionWalk(components: components.len, layers: int64(layers))
    result = collectGrids(components, highest, budget, questions, fresh.grids)
    if result == j2Ok:
      fresh.heap = newSeqOfCap[Head](fresh.grids.len)
      walk = fresh

proc startPositions*(
    order: ProgressionOrder,
    components: openArray[TileComponent],
    highest: int,
    layers: uint16,
    budget: var Budget,
    questions: var Questions,
    walk: var PositionWalk,
    starts: var seq[int64],
): J2kStatus {.raises: [].} =
  ## Sets up an RPCL, PCRL or CPRL walk from tile-components through resolution `highest` inclusive.
  ## The caller charges the memory of its grids and heap, and of `starts` with several layers.
  ## Charges work for each slot and for seeding the heap. Asks `questions` as work comes due.
  ## An order outside `PositionOrders` returns `j2InvalidRequest`.
  ## On failure `walk` and `starts` are unchanged.
  if order notin PositionOrders:
    result = j2InvalidRequest
  else:
    var
      fresh: PositionWalk
      offsets: seq[int64] = @[]
    result = preparePositions(components, highest, layers, budget, questions, fresh)
    if result == j2Ok and layers > 1:
      result = fresh.listStarts(offsets)
    if result == j2Ok:
      let whole = PacketBounds(
        layers: Extent(past: int64(layers)),
        resolutions: Extent(past: highest + 1),
        components: Extent(past: components.len),
      )
      result = fresh.startWithin(order, whole, budget, questions)
    if result == j2Ok:
      walk = fresh
      starts = offsets

func advance(walk: var PositionWalk, head: Head) =
  let grid = walk.grids[head.resolution * walk.components + head.component]
  if head.precinct == grid.count - 1:
    let last = walk.heap.pop()
    if walk.heap.len > 0:
      walk.heap.siftDown(last, walk.order)
  else:
    var next = head
    inc next.precinct
    # The lattice has bounded reference coordinates. Only advance axes with a cell left.
    if next.precinct mod grid.columns == 0:
      next.x = grid.x
      next.y += grid.stepY - next.y mod grid.stepY
    else:
      next.x += grid.stepX - next.x mod grid.stepX
    walk.heap.siftDown(next, walk.order)

proc next*(
    walk: var PositionWalk, budget: var Budget, key: var PacketKey, done: var bool
): J2kStatus {.raises: [].} =
  ## Gives a packet in the chosen order, or sets `done` and leaves `key` unchanged at the end.
  ## Charges one unit per packet and the cost of advancing the heap on the last layer to give.
  ## If the work is refused, the walk and both outputs are unchanged.
  if walk.heap.len == 0:
    done = true
    result = j2Ok
  else:
    let
      last = walk.layer == walk.layersWithin.past - 1
      advanceWork =
        if last:
          # Sifting down compares the children and then the chosen child against the head.
          8 + 8 * fastLog2(walk.heap.len)
        else:
          0
    result = budget.charge(costWork, 1 + advanceWork)
    if result == j2Ok:
      let head = walk.heap[0]
      key = PacketKey(
        layer: walk.layer,
        resolution: head.resolution,
        component: head.component,
        precinct: head.precinct,
      )
      done = false
      if last:
        walk.layer = walk.layersWithin.first
        walk.advance(head)
      else:
        inc walk.layer
