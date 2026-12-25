## Rebuilds a window of one tile-component from its sub-bands (T.800 F.3.1 to F.3.5).
## `layOut` reserves the planes and says where each band's window lies in them, the caller
## writes the coefficients there, and `reconstruct` undoes one decomposition level at a time.

import ./[budget, grid, lift53, lift97, types]

const ColumnLanes = 16
  ## Columns lifted side by side. A column alone misses the cache on every sample. Rebuilding
  ## 512 by 8192 samples with 5/3 (AVX2) took 21 ns a sample with 1 column, 16 with 8, and 13
  ## with 16 as with 32. The strip of a 1024-row tile is 128 KiB and stays in a small L2 cache.

type
  Sample* = int64 | float64
    ## The sample type chooses the wavelet: 5/3 on int64, 9/7 on float64.

  Place* = object ## A window's samples in `WaveScratch.samples`, row by row.
    window*: Rect ## Bounds in the coordinates of the band or resolution it belongs to.
    offset*: int ## Index of the sample at (`window.x0`, `window.y0`).
    stride*: int ## Distance from a sample to the one below it.

  Level = object
    ## The plane of one 2D_SR step. Low halves lie left and on top, so each band is contiguous.
    bounds: Rect ## The rebuilt samples, margins included, at this level's resolution.
    low: Rect ## The LL window, which is what the level below has to deliver.
    offset, stride, width, height, lowWidth, lowHeight: int

  WaveScratch*[T: Sample] = object
    ## The planes of one tile-component, kept for the next one. Keep one owner.
    samples*: seq[T] ## Written and read through the places. Its length must not change.
    places: array[0 .. MaxDecompositionLevels, array[3, Place]]
    levels: array[1 .. MaxDecompositionLevels, Level]
    rebuilt: Place
    resolution: int
    line, strip, used: int ## Where the work areas start, and where the last one ends.
    charged: int64 ## Bytes charged to the budget of the last `layOut`.

func strideOf(width: int64): int64 =
  ## Rows a multiple of 512 bytes apart share so few cache sets that a column evicts itself.
  ## Tile sizes are mostly powers of two, so such planes get one cache line more a row.
  if width mod 64 == 0:
    width + 8
  else:
    width

func reach[T: Sample](sample: typedesc[T]): int64 =
  when T is SomeSignedInt: Lift53Reach else: Lift97Reach

func empty(r: Rect): bool =
  r.x0 >= r.x1 or r.y0 >= r.y1

func width(r: Rect): int64 =
  r.x1 - r.x0

func height(r: Rect): int64 =
  r.y1 - r.y0

func place*[T: Sample](
    scratch: WaveScratch[T], resolution, band: int
): Place {.raises: [].} =
  ## Returns where to write a band's window. The indices are those of `BandWindows`: LL is
  ## band 0 of resolution 0, and HL, LH and HH are bands 0 to 2 of each higher one.
  ## Bands that the last `layOut` does not need have an empty window.
  if resolution in 0 .. scratch.resolution and band in 0 .. 2:
    result = scratch.places[resolution][band]

func rebuilt*[T: Sample](scratch: WaveScratch[T]): Place {.raises: [].} =
  ## Returns where the requested window lies after `reconstruct`, clipped to the tile-component.
  scratch.rebuilt

proc release*[T: Sample](
    scratch: var WaveScratch[T], budget: var Budget
): J2kStatus {.raises: [].} =
  ## Returns the memory charge to the budget that `layOut` charged, and forgets the places.
  ## The storage stays for the next `layOut`, which charges it again.
  result = budget.releaseMemory(scratch.charged)
  if result == j2Ok:
    var kept = move(scratch.samples)
    scratch = WaveScratch[T](samples: move(kept))

func levelOf(bands: BandTable, offset: int): Level =
  # The three windows were split from one interval on each axis, whose ends are the sums of
  # their low and high ends: ceil(v / 2) + floor(v / 2) = v (T.800 B-15).
  let highLow = bands.bands[0].rect
  let lowHigh = bands.bands[1].rect
  result = Level(
    bounds: Rect(
      x0: lowHigh.x0 + highLow.x0,
      y0: highLow.y0 + lowHigh.y0,
      x1: lowHigh.x1 + highLow.x1,
      y1: highLow.y1 + lowHigh.y1,
    ),
    low: Rect(x0: lowHigh.x0, y0: highLow.y0, x1: lowHigh.x1, y1: highLow.y1),
    offset: offset,
  )
  if not result.bounds.empty:
    result.width = int(result.bounds.width)
    result.stride = int(strideOf(result.bounds.width))
    result.height = int(result.bounds.height)
    result.lowWidth = int(result.low.width)
    result.lowHeight = int(result.low.height)

func addPlane(stride, height: int64, total: var int64): J2kStatus =
  var area: int64
  result = checkedMul(stride, height, area)
  if result == j2Ok:
    result = checkedAdd(total, area, total)

func countSamples(windows: BandWindows, resolution: int, count: var int64): J2kStatus =
  ## Adds up every plane, the longest row and the tallest strip.
  var total, longest, tallest: int64
  if resolution == 0:
    let lowest = windows[0].bands[0].rect
    result = addPlane(lowest.width, lowest.height, total)
  for n in countdown(resolution, 1):
    let hl = windows[n].bands[0].rect
    let lh = windows[n].bands[1].rect
    let shape = Rect(x1: hl.width + lh.width, y1: hl.height + lh.height)
    if result == j2Ok and not shape.empty:
      result = addPlane(strideOf(shape.width), shape.height, total)
      longest = max(longest, shape.width)
      tallest = max(tallest, shape.height)
  if result == j2Ok:
    # Both axes are below 2^32, so the work areas cannot overflow.
    result = checkedAdd(total, longest + tallest * ColumnLanes, count)

proc reserve[T: Sample](
    scratch: var WaveScratch[T], count: int64, budget: var Budget
): J2kStatus =
  ## Provides `count` zeros: a block that the codestream leaves out has zero coefficients.
  let held = int64(scratch.samples.len) * sizeof(T)
  if count <= int64(scratch.samples.len) and budget.charge(costMemory, held) == j2Ok:
    scratch.charged = held
    for sample in scratch.samples.toOpenArray(0, int(count) - 1).mitems:
      sample = T(0)
    result = j2Ok
  else:
    # Drop the old storage first, so that the two are never live together.
    scratch.samples = @[]
    var bytes: int64
    result = checkedMul(count, sizeof(T), bytes)
    if result == j2Ok and bytes > int64(high(int)):
      result = j2LimitReached
    if result == j2Ok:
      result = budget.charge(costMemory, bytes)
    if result == j2Ok:
      scratch.charged = bytes
      scratch.samples = newSeq[T](int(count))

func placeIn(level: Level, window: Rect, column, row: int): Place =
  Place(
    window: window,
    offset: level.offset + row * level.stride + column,
    stride: level.stride,
  )

proc setLevels[T: Sample](
    scratch: var WaveScratch[T], windows: BandWindows, resolution: int, window: Rect
) =
  ## Cuts the reserved storage into planes, lowest resolution first, then the work areas.
  var offset, longest, tallest = 0
  for n in 1 .. resolution:
    let level = levelOf(windows[n], offset)
    let bands = windows[n].bands
    scratch.places[n] = [
      level.placeIn(bands[0].rect, level.lowWidth, 0),
      level.placeIn(bands[1].rect, 0, level.lowHeight),
      level.placeIn(bands[2].rect, level.lowWidth, level.lowHeight),
    ]
    scratch.levels[n] = level
    offset += level.stride * level.height
    longest = max(longest, level.width)
    tallest = max(tallest, level.height)
  scratch.resolution = resolution

  let lowest = windows[0].bands[0].rect
  if resolution == 0:
    scratch.rebuilt = Place(window: lowest)
    if not lowest.empty:
      scratch.rebuilt.stride = int(lowest.width)
      offset = scratch.rebuilt.stride * int(lowest.height)
    scratch.places[0][0] = scratch.rebuilt
  else:
    let top = scratch.levels[resolution]
    let column = int(window.x0 - top.bounds.x0)
    let row = int(window.y0 - top.bounds.y0)
    scratch.rebuilt = top.placeIn(window, column, row)
    scratch.places[0][0] = scratch.levels[1].placeIn(lowest, 0, 0)
  scratch.line = offset
  scratch.strip = scratch.line + longest
  scratch.used = scratch.strip + tallest * ColumnLanes

proc layOut*[T: Sample](
    scratch: var WaveScratch[T],
    tc: Rect,
    levels, resolution: int,
    window: Rect,
    budget: var Budget,
): J2kStatus {.raises: [].} =
  ## Prepares to rebuild `window`, given in the coordinates of `resolution` and clipped to it.
  ## `tc` holds the tile-component's bounds and `levels` its number of decomposition levels.
  ## Every coefficient starts at zero. Charges the memory held and one work unit a sample
  ## before allocating, after giving back the charge of the call before: call `release` when
  ## the next one uses another budget. A failure leaves no places.
  ## Reversed windows and invalid resolutions return `j2InvalidRequest`.
  result = scratch.release(budget)
  var windows: BandWindows
  if result == j2Ok:
    result = bandWindows(tc, levels, resolution, window, reach(T), windows)
  var count: int64
  if result == j2Ok:
    result = countSamples(windows, resolution, count)
  if result == j2Ok:
    result = budget.charge(costWork, count)
  if result == j2Ok:
    result = scratch.reserve(count, budget)
  if result == j2Ok:
    var bounds: Rect
    # Cannot fail: bandWindows has accepted the same arguments.
    discard resolutionRect(tc, levels, resolution, bounds)
    let clipped = Rect(
      x0: clamp(window.x0, bounds.x0, bounds.x1),
      y0: clamp(window.y0, bounds.y0, bounds.y1),
      x1: clamp(window.x1, bounds.x0, bounds.x1),
      y1: clamp(window.y1, bounds.y0, bounds.y1),
    )
    scratch.setLevels(windows, resolution, clipped)

func largest[T: SomeSignedInt](samples: openArray[T], place: Place): T =
  ## The largest magnitude in a window. The one of low(T), which has none, counts as high(T).
  var least, most = T(0)
  for row in 0 ..< int(place.window.height):
    let start = place.offset + row * place.stride
    for sample in samples.toOpenArray(start, start + int(place.window.width) - 1):
      least = min(least, sample)
      most = max(most, sample)
  max(most, -max(least, -high(T)))

func staysInRange[T: SomeSignedInt](
    samples: openArray[T], details: array[3, Place], bound: var T
): bool =
  ## Raises the bound on LL to the one on the rebuilt level. Lifting a line whose low and high
  ## halves are bounded by L and H stays within L + H at every step (see lift53), so the rows
  ## stay within L + C and 2C, and the columns within L + 3C.
  var detail = T(0)
  for place in details:
    detail = max(detail, samples.largest(place))
  result = detail <= (high(T) - bound) div 3
  if result:
    bound += 3 * detail

proc lift[T: Sample](strip: var openArray[T], lanes: static int, origin: int64) =
  when T is SomeSignedInt:
    columns53(strip, lanes, origin)
  else:
    columns97(strip, lanes, origin)

proc liftRows[T: Sample](samples: var openArray[T], level: Level, line: int) =
  ## HOR_SR (T.800 F.3.4): interleaves the halves of each row, lifts it and puts it back.
  # Low coefficients belong to even absolute positions (F.3.3).
  let firstLow = line + int(level.bounds.x0 and 1)
  let firstHigh = line + int(1 - (level.bounds.x0 and 1))
  for row in 0 ..< level.height:
    let low = level.offset + row * level.stride
    let high = low + level.lowWidth
    {.push boundChecks: off, overflowChecks: off.}
    for i in 0 ..< level.lowWidth:
      samples[firstLow + 2 * i] = samples[low + i]
    for i in 0 ..< level.width - level.lowWidth:
      samples[firstHigh + 2 * i] = samples[high + i]
    lift(samples.toOpenArray(line, line + level.width - 1), 1, level.bounds.x0)
    for i in 0 ..< level.width:
      samples[low + i] = samples[line + i]
    {.pop.}

proc copyLanes[T: Sample](samples: var openArray[T], source, target, count: int) =
  {.push boundChecks: off, overflowChecks: off.}
  if count == ColumnLanes:
    # A count known to the compiler makes this a few vector moves.
    for lane in 0 ..< ColumnLanes:
      samples[target + lane] = samples[source + lane]
  else:
    for lane in 0 ..< count:
      samples[target + lane] = samples[source + lane]
  {.pop.}

proc liftColumns[T: Sample](
    samples: var openArray[T], level: Level, goal: Place, strip: int
) =
  ## VER_SR (T.800 F.3.5) for the columns that `goal` needs, a strip at a time. Only its rows
  ## are kept: those in the margin were mirrored at the window's edge and are wrong.
  let firstLow = int(level.bounds.y0 and 1)
  let left = level.offset + int(goal.window.x0 - level.bounds.x0)
  let top = int(goal.window.y0 - level.bounds.y0)
  let columns = int(goal.window.width)
  for first in countup(0, columns - 1, ColumnLanes):
    # The last strip may be narrower. Its spare lanes are lifted too, and dropped.
    let count = min(ColumnLanes, columns - first)
    for i in 0 ..< level.height:
      let half = if (i and 1) == firstLow: 0 else: level.lowHeight
      let source = left + first + (half + i div 2) * level.stride
      copyLanes(samples, source, strip + i * ColumnLanes, count)
    lift(
      samples.toOpenArray(strip, strip + level.height * ColumnLanes - 1),
      ColumnLanes,
      level.bounds.y0,
    )
    # At the top level the goal lies in this same plane, in the columns just read.
    for row in 0 ..< int(goal.window.height):
      let target = goal.offset + first + row * goal.stride
      copyLanes(samples, strip + (top + row) * ColumnLanes, target, count)

proc reconstruct*[T: Sample](scratch: var WaveScratch[T]): J2kStatus {.raises: [].} =
  ## Rebuilds the window from the coefficients written since `layOut`, which it overwrites:
  ## the samples are at `rebuilt`. Without decomposition levels they are the LL band itself.
  ## Returns `j2DamagedData`, with the window unfinished, for 5/3 coefficients so large that
  ## the lifting could leave the sample type. 9/7 samples can be infinite or NaN: the caller
  ## checks them before it converts them. Changing the length of `samples` returns
  ## `j2InvalidRequest`.
  result = j2Ok
  if scratch.samples.len < scratch.used:
    result = j2InvalidRequest
  else:
    when T is SomeSignedInt:
      var bound = T(0)
    for n in 1 .. scratch.resolution:
      let level = scratch.levels[n]
      # An empty level can still be 2^32 - 1 rows or columns long: do not visit them.
      if level.width > 0:
        when T is SomeSignedInt:
          if n == 1:
            bound = scratch.samples.largest(scratch.places[0][0])
          if not scratch.samples.staysInRange(scratch.places[n], bound):
            return j2DamagedData
        let goal =
          if n == scratch.resolution:
            scratch.rebuilt
          else:
            scratch.levels[n + 1].placeIn(scratch.levels[n + 1].low, 0, 0)
        liftRows(scratch.samples, level, scratch.line)
        liftColumns(scratch.samples, level, goal, scratch.strip)
