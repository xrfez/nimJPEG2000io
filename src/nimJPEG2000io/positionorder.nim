## Merges the precinct positions of a tile in RPCL order (T.800 B.12.1.3).

from std/bitops import fastLog2
import ./[budget, grid, layout, order, types]

type
  Lattice = object
    ## A precinct raster on the reference grid with its first position clipped to the tile.
    x, y, stepX, stepY, columns, count: int64

  Head = object
    ## The next precinct on the reference grid. A new row starts again at the lattice's x.
    x, y, precinct, resolution, component: int64

  PositionWalk* = object
    ## One heap head for each nonempty component-resolution raster. A default walk is done.
    grids: seq[Lattice]
    heap: seq[Head]
    components, layers, layer: int64

# Covers deriving the reference-grid lattice and recording it, even for an empty slot.
const GridWork = 32'i64

func positionBytes*(slots: int64): int64 {.raises: [].} =
  ## Bytes of grids and heap for the given number of component-resolution slots in a tile.
  slots * (sizeof(Lattice) + sizeof(Head))

func before(a, b: Head): bool {.inline.} =
  (a.resolution, a.y, a.x, a.component) < (b.resolution, b.y, b.x, b.component)

func push(heap: var seq[Head], head: Head) =
  # Capacity for every slot is reserved once during setup.
  var at = heap.len
  heap.add head
  while at > 0:
    let parent = (at - 1) div 2
    if not head.before(heap[parent]):
      break
    heap[at] = heap[parent]
    at = parent
  heap[at] = head

func siftDown(heap: var openArray[Head], head: Head) =
  var at = 0
  while at < heap.len div 2:
    var child = 2 * at + 1
    if child < heap.high and heap[child + 1].before(heap[child]):
      inc child
    if not heap[child].before(head):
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

proc seed(
    walk: var PositionWalk,
    starts: var seq[int64],
    budget: var Budget,
    questions: var Questions,
): J2kStatus =
  walk.heap = newSeqOfCap[Head](walk.grids.len)
  if walk.layers > 1:
    starts = newSeqOfCap[int64](walk.grids.len)
  var precincts = 0'i64
  result = j2Ok
  for slot, grid in walk.grids:
    # An insertion climbs at most log2(heap length + 1) levels, with one comparison per level.
    result = budget.charge(costWork, 8 + 4 * fastLog2(walk.heap.len + 1))
    if result == j2Ok:
      result = questions.askWhenDue(budget)
    if result == j2Ok and walk.layers > 1:
      starts.add precincts
      result = checkedAdd(precincts, grid.count, precincts)
    if result != j2Ok:
      return
    if grid.count > 0:
      walk.heap.push Head(
        x: grid.x,
        y: grid.y,
        resolution: slot div walk.components,
        component: slot mod walk.components,
      )

proc startPositions*(
    components: openArray[TileComponent],
    highest: int,
    layers: uint16,
    budget: var Budget,
    questions: var Questions,
    walk: var PositionWalk,
    starts: var seq[int64],
): J2kStatus {.raises: [].} =
  ## Sets up an RPCL walk from tile-components through resolution `highest` inclusive.
  ## The caller charges the memory of its grids and heap, and of `starts` with several layers.
  ## Charges work for each slot and for seeding the heap. Asks `questions` as work comes due.
  ## On failure `walk` and `starts` are unchanged.
  if components.len notin 1 .. MaxComponents or highest notin 0 .. MaxDecompositionLevels or
      layers == 0:
    result = j2InvalidRequest
  else:
    var
      fresh = PositionWalk(components: components.len, layers: int64(layers))
      offsets: seq[int64] = @[]
    result = collectGrids(components, highest, budget, questions, fresh.grids)
    if result == j2Ok:
      result = fresh.seed(offsets, budget, questions)
    if result == j2Ok:
      walk = fresh
      starts = offsets

func advance(walk: var PositionWalk, head: Head) =
  let grid = walk.grids[head.resolution * walk.components + head.component]
  if head.precinct == grid.count - 1:
    let last = walk.heap.pop()
    if walk.heap.len > 0:
      walk.heap.siftDown(last)
  else:
    var next = head
    inc next.precinct
    # The lattice has bounded reference coordinates. Only advance axes with a cell left.
    if next.precinct mod grid.columns == 0:
      next.x = grid.x
      next.y += grid.stepY - next.y mod grid.stepY
    else:
      next.x += grid.stepX - next.x mod grid.stepX
    walk.heap.siftDown(next)

proc next*(
    walk: var PositionWalk, budget: var Budget, key: var PacketKey, done: var bool
): J2kStatus {.raises: [].} =
  ## Gives a packet in RPCL order, or sets `done` and leaves `key` unchanged at the end.
  ## Charges one unit per packet and the cost of advancing the heap on the final layer.
  ## If the work is refused, the walk and both outputs are unchanged.
  if walk.heap.len == 0:
    done = true
    result = j2Ok
  else:
    let
      last = walk.layer == walk.layers - 1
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
        walk.layer = 0
        walk.advance(head)
      else:
        inc walk.layer
