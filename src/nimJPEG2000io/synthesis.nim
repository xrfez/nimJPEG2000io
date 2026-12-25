## Rebuilds a window of one tile-component from its sub-bands (T.800 F.3.1 to F.3.5).
## `layOut` reserves the planes and says where each band's window lies in them, the caller
## writes the coefficients there, and `reconstruct` undoes one decomposition level at a time.

import ./[budget, grid, lift53, lift97, types]

type
  Sample* = int64 | float64
    ## The sample type chooses the wavelet: 5/3 on int64, 9/7 on float64.

  Place* = object ## A window's samples in `WaveScratch.samples`, row by row.
    window*: Rect ## Bounds in the coordinates of the band or resolution it belongs to.
    offset*: int ## Index of the sample at (`window.x0`, `window.y0`).
    stride*: int ## Distance from a sample to the one below it.

  Level = object
    ## The plane of one 2D_SR step. Low halves lie left and on top, so each band is contiguous.
    ## Its rows stand `width` samples apart.
    bounds: Rect ## The rebuilt samples, margins included, at this level's resolution.
    low: Rect ## The LL window, which is what the level below has to deliver.
    offset: int
    width, height, lowWidth, lowHeight: int ## All zero when one side is empty.

  WaveScratch*[T: Sample] = object
    ## The planes of one tile-component, kept for the next one. It can be moved, not copied.
    samples*: seq[T] ## Written and read through the places. Must not be shortened.
    places: array[0 .. MaxDecompositionLevels, array[3, Place]]
    levels: array[1 .. MaxDecompositionLevels, Level]
    rebuilt: Place
    resolution: int
    used: int ## Where the last plane ends.
    charged: int64 ## Bytes that the budget of the last `layOut` counts until `release`.

proc `=copy`*[T: Sample](dest: var WaveScratch[T], source: WaveScratch[T]) {.error.}
  ## A copy would carry the charge, and releasing both would give it back twice.

func reach[T: Sample](sample: typedesc[T]): int64 =
  when T is SomeSignedInt: Lift53Reach else: Lift97Reach

func stepCount[T: Sample](sample: typedesc[T]): int =
  when T is SomeSignedInt: Lift53Steps else: Lift97Steps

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
  ## Its samples are arbitrary, perhaps those of another picture, until `reconstruct` has
  ## returned `j2Ok` or `j2DamagedData`.
  scratch.rebuilt

proc forgetPlaces[T: Sample](scratch: var WaveScratch[T]) =
  ## Drops everything but the storage and its charge.
  var kept = move(scratch.samples)
  scratch = WaveScratch[T](samples: move(kept), charged: scratch.charged)

proc release*[T: Sample](
    scratch: var WaveScratch[T], budget: var Budget
): J2kStatus {.raises: [].} =
  ## Forgets the places and returns the memory charge. `budget` must be the one that `layOut`
  ## charged: one that holds less returns `j2InvalidRequest` and the scratch keeps its charge,
  ## but one that holds as much for something else cannot be told apart.
  ## The storage stays, counted by no budget, for the next `layOut`: that one uses it again if it
  ## needs exactly as many samples, and else drops it. Without a charge there is nothing to
  ## return.
  scratch.forgetPlaces()
  result = budget.releaseMemory(scratch.charged)
  if result == j2Ok:
    scratch.charged = 0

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
    result.height = int(result.bounds.height)
    result.lowWidth = int(result.low.width)
    result.lowHeight = int(result.low.height)

func addPlane(stride, height: int64, total: var int64): J2kStatus =
  var area: int64
  result = checkedMul(stride, height, area)
  if result == j2Ok:
    result = checkedAdd(total, area, total)

func countSamples(
    windows: BandWindows, resolution: int, window: Rect, count: var int64
): J2kStatus =
  ## Adds up the planes of the levels and the one for the rebuilt window.
  count = 0
  result = addPlane(window.width, window.height, count)
  for n in 1 .. resolution:
    let hl = windows[n].bands[0].rect
    let lh = windows[n].bands[1].rect
    let shape = Rect(x1: hl.width + lh.width, y1: hl.height + lh.height)
    if result == j2Ok and not shape.empty:
      result = addPlane(shape.width, shape.height, count)

proc clear[T: Sample](samples: var openArray[T]) =
  for sample in samples.mitems:
    sample = T(0)

proc reserve[T: Sample](
    scratch: var WaveScratch[T], count: int64, budget: var Budget
): J2kStatus =
  ## Provides storage for exactly `count` samples, whose values are arbitrary, and charges it.
  if int64(scratch.samples.len) != count:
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
    if int64(scratch.samples.len) != count:
      scratch.samples = newSeqUninit[T](int(count))

func placeIn(level: Level, window: Rect, column, row: int): Place =
  Place(
    window: window,
    offset: level.offset + row * level.width + column,
    stride: level.width,
  )

proc setLevels[T: Sample](
    scratch: var WaveScratch[T], windows: BandWindows, resolution: int, window: Rect
) =
  ## Cuts the reserved storage into planes, lowest resolution first and the result last.
  var offset = 0
  for n in 1 .. resolution:
    let level = levelOf(windows[n], offset)
    let bands = windows[n].bands
    scratch.places[n] = [
      level.placeIn(bands[0].rect, level.lowWidth, 0),
      level.placeIn(bands[1].rect, 0, level.lowHeight),
      level.placeIn(bands[2].rect, level.lowWidth, level.lowHeight),
    ]
    scratch.levels[n] = level
    offset += level.width * level.height
  scratch.resolution = resolution
  scratch.rebuilt = Place(window: window)
  scratch.used = offset
  if not window.empty:
    scratch.rebuilt.offset = offset
    scratch.rebuilt.stride = int(window.width)
    scratch.used += scratch.rebuilt.stride * int(window.height)
  scratch.places[0][0] =
    if resolution == 0:
      scratch.rebuilt
    else:
      scratch.levels[1].placeIn(windows[0].bands[0].rect, 0, 0)

proc clearCoefficients[T: Sample](scratch: var WaveScratch[T]) =
  ## Zeroes the bands: a block that the codestream leaves out has zero coefficients. The other
  ## samples are overwritten before they are read: the LL quarter of a level above the first by
  ## the level below it, and the rebuilt window by the last level.
  if scratch.resolution == 0:
    # The window is the LL band itself.
    clear(scratch.samples.toOpenArray(0, scratch.used - 1))
  for n in 1 .. scratch.resolution:
    let level = scratch.levels[n]
    let firstDetail = if n == 1: 0 else: level.lowWidth
    for row in 0 ..< level.lowHeight:
      let start = level.offset + row * level.width
      clear(scratch.samples.toOpenArray(start + firstDetail, start + level.width - 1))
    let highRows = level.offset + level.lowHeight * level.width
    let stop = level.offset + level.height * level.width
    clear(scratch.samples.toOpenArray(highRows, stop - 1))

func plan[T: Sample](
    sample: typedesc[T],
    tc: Rect,
    levels, resolution: int,
    window: Rect,
    windows: var BandWindows,
    clipped: var Rect,
    count: var int64,
): J2kStatus =
  ## Works out which part of each band `window` needs, and how many samples the planes hold.
  result = bandWindows(tc, levels, resolution, window, reach(T), windows)
  if result == j2Ok:
    var bounds: Rect
    # Cannot fail: bandWindows has accepted the same arguments.
    discard resolutionRect(tc, levels, resolution, bounds)
    clipped = Rect(
      x0: clamp(window.x0, bounds.x0, bounds.x1),
      y0: clamp(window.y0, bounds.y0, bounds.y1),
      x1: clamp(window.x1, bounds.x0, bounds.x1),
      y1: clamp(window.y1, bounds.y0, bounds.y1),
    )
    result = countSamples(windows, resolution, clipped, count)

func sampleCount*[T: Sample](
    sample: typedesc[T],
    tc: Rect,
    levels, resolution: int,
    window: Rect,
    count: var int64,
): J2kStatus {.raises: [].} =
  ## Counts the samples, of 8 bytes each, that `layOut` holds and charges for the same
  ## arguments. Lets a caller add up what is live together, and compare it with a limit, before
  ## anything is allocated. `layOut` also charges one work unit for each.
  ## A window without decomposition levels takes its own samples once, one with many levels
  ## about 7/3 of them. The margins add to that, which shows only in a small window.
  ## A failure is one that `layOut` returns too, and leaves `count` unchanged.
  var windows: BandWindows
  var clipped: Rect
  var planned: int64
  result = plan(T, tc, levels, resolution, window, windows, clipped, planned)
  if result == j2Ok:
    count = planned

proc layOut*[T: Sample](
    scratch: var WaveScratch[T],
    tc: Rect,
    levels, resolution: int,
    window: Rect,
    budget: var Budget,
): J2kStatus {.raises: [].} =
  ## Prepares to rebuild `window`, given in the coordinates of `resolution` and clipped to it.
  ## `tc` holds the tile-component's bounds and `levels` its number of decomposition levels.
  ## Every coefficient starts at zero, but the window at `rebuilt` is arbitrary, perhaps another
  ## picture's, until `reconstruct` has returned `j2Ok` or `j2DamagedData`.
  ## Before allocating, charges one work unit and 8 bytes a sample of `sampleCount`, whatever the
  ## scratch held before: nothing for an empty window. Storage kept from before is used again if it
  ## holds exactly that many samples, and else is dropped before the new one is made.
  ## A scratch that still holds a charge returns `j2InvalidRequest`: call `release` first, with
  ## the budget that was charged. So do reversed windows and invalid resolutions.
  ## A failure leaves no places.
  scratch.forgetPlaces()
  var windows: BandWindows
  var clipped: Rect
  var count: int64
  if scratch.charged > 0:
    result = j2InvalidRequest
  else:
    result = plan(T, tc, levels, resolution, window, windows, clipped, count)
  if result == j2Ok:
    result = budget.charge(costWork, count)
  if result == j2Ok:
    result = scratch.reserve(count, budget)
  if result == j2Ok:
    scratch.setLevels(windows, resolution, clipped)
    scratch.clearCoefficients()

func largest[T: SomeSignedInt](samples: openArray[T]): T =
  ## The largest magnitude. The one of low(T), which has none, counts as high(T).
  var least, most = T(0)
  for sample in samples:
    least = min(least, sample)
    most = max(most, sample)
  max(most, -max(least, -high(T)))

func raiseBound[T: SomeSignedInt](bound: var T, detail: T): bool =
  ## Turns the bound on LL into the one on the level rebuilt from it and from details of at
  ## most `detail`, if that fits.
  # A line whose low and high halves are bounded by L and H stays within L + H at every step.
  # F-5 takes at most ceil(H / 2) from a low sample. What it takes from the two beside a high
  # coefficient d lies between floor((d - H + 2) / 4) and floor((d + H + 2) / 4). Subtracted
  # from d in F-6, these bounds give monotone functions of d, whose extreme values on [-H, H]
  # are -H and H. With details of at most C the rows then stay within L + C and 2C, and the
  # columns within L + 3C.
  result = detail <= (high(T) - bound) div 3
  if result:
    bound += 3 * detail

func isOdd(origin: int64, i: int): bool {.inline.} =
  ((origin + i) and 1) == 1

func rowStart(level: Level, row: int): int =
  ## Index of the first coefficient of a row, counted as the rows of the rebuilt level are.
  ## The low rows belong to even absolute positions (F.3.3).
  let half = if isOdd(level.bounds.y0, row): level.lowHeight else: 0
  level.offset + (half + row div 2) * level.width

func columnStart(level: Level, column: int): int =
  ## Where in a row the coefficient of a column of the rebuilt level lies.
  let half = if isOdd(level.bounds.x0, column): level.lowWidth else: 0
  half + column div 2

proc undoStep[T: Sample](
    target: var openArray[T], before, after: openArray[T], step: int
) {.inline.} =
  when T is SomeSignedInt:
    step53(target, before, after, step)
  else:
    step97(target, before, after, step)

proc undoScale[T: Sample](samples: var openArray[T], isHigh: bool) {.inline.} =
  when T is SomeFloat:
    scale97(samples, isHigh)

proc halve[T: Sample](samples: var openArray[T]) {.inline.} =
  when T is SomeSignedInt:
    halve53(samples)
  else:
    halve97(samples)

proc undoHalf[T: Sample](
    target: var openArray[T], other: openArray[T], leads: bool, step: int
) =
  ## Undoes one step on the low or the high half of a row. Sample i of the half that `leads`,
  ## the one with the row's first sample, lies between samples i - 1 and i of the other, and
  ## sample i of the half that follows between samples i and i + 1.
  let lead = int(leads)
  # Samples from `stop` on have no neighbour after them: at most the last one.
  let stop = min(target.len, other.len - 1 + lead)
  template undo(first, last, before, after: int) =
    undoStep(
      target.toOpenArray(first, last),
      other.toOpenArray(before, before + last - first),
      other.toOpenArray(after, after + last - first),
      step,
    )

  # Reflect about the first and last samples (F.3.7).
  if leads:
    undo(0, 0, 0, 0)
  undo(lead, stop - 1, 0, 1)
  if stop < target.len:
    undo(stop, stop, other.high, other.high)

proc liftRow[T: Sample](low, high: var openArray[T], lowLeads: bool) =
  ## 1D_SR (F.3.6) of one row that is still parted into its halves.
  if low.len + high.len > 1:
    undoScale(low, false)
    undoScale(high, true)
    for step in 0 ..< stepCount(T):
      if (step and 1) == 0:
        undoHalf(low, high, lowLeads, step)
      else:
        undoHalf(high, low, not lowLeads, step)
  else:
    halve(high)

proc prepareRow[T: Sample](
    samples: var openArray[T], level: Level, row: int, detail: var T
) =
  ## Rebuilds a row horizontally, and readies it for the vertical steps. Raises `detail` to
  ## the largest magnitude of the row's 5/3 detail coefficients.
  let isHigh = isOdd(level.bounds.y0, row)
  let first = level.rowStart(row)
  let firstHigh = first + level.lowWidth
  let last = first + level.width - 1
  when T is SomeSignedInt:
    # The left half of a low row is LL, not a detail band.
    let firstDetail = if isHigh: first else: firstHigh
    detail = max(detail, samples.toOpenArray(firstDetail, last).largest)
  liftRow(
    samples.toOpenArray(first, firstHigh - 1),
    samples.toOpenArray(firstHigh, last),
    not isOdd(level.bounds.x0, 0),
  )
  if level.height > 1:
    undoScale(samples.toOpenArray(first, last), isHigh)
  elif isHigh:
    halve(samples.toOpenArray(first, last))

proc undoRow[T: Sample](samples: var openArray[T], level: Level, row, step: int) =
  ## Undoes one vertical step on a whole row, between the rows above and below it.
  # Reflect about the first and last rows (F.3.7).
  let above = level.rowStart(abs(row - 1))
  let below = level.rowStart(
    if row == level.height - 1:
      row - 1
    else:
      row + 1
  )
  let first = level.rowStart(row)
  let span = level.width - 1
  undoStep(
    samples.toOpenArray(first, first + span),
    samples.toOpenArray(above, above + span),
    samples.toOpenArray(below, below + span),
    step,
  )

proc weave[T: Sample](target: var openArray[T], evens, odds: openArray[T]) =
  ## Interleaves two halves. `evens` holds the samples 0, 2, 4 and so on of `target`.
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< target.len div 2:
    target[2 * i] = evens[i]
    target[2 * i + 1] = odds[i]
  if (target.len and 1) == 1:
    target[target.high] = evens[target.len div 2]
  {.pop.}

proc deliverRow[T: Sample](
    samples: var openArray[T], level: Level, goal: Place, row: int
) =
  ## Writes the part of a finished row that `goal` needs. Skips a row outside it, also one
  ## that the level does not have. The margin was mirrored at the window's edge, not the
  ## tile's, and is wrong: it stays behind.
  let target = row - int(goal.window.y0 - level.bounds.y0)
  if target in 0 ..< int(goal.window.height):
    let width = int(goal.window.width)
    let left = int(goal.window.x0 - level.bounds.x0)
    let start = goal.offset + target * goal.stride
    let evens = level.rowStart(row) + level.columnStart(left)
    let odds = level.rowStart(row) + level.columnStart(left + 1)
    weave(
      samples.toOpenArray(start, start + width - 1),
      samples.toOpenArray(evens, evens + (width + 1) div 2 - 1),
      samples.toOpenArray(odds, odds + width div 2 - 1),
    )

proc rebuildLevel[T: Sample](
    samples: var openArray[T], level: Level, goal: Place, detail: var T
) =
  ## 2D_SR (T.800 F.3.2) in one pass from the top row to the bottom one. Each row is lifted
  ## horizontally when it is reached. A vertical step follows one row behind the step before
  ## it, as soon as the rows around its own have had that one, so only the few rows that are
  ## still being lifted have to stay in the cache. `detail` is that of `prepareRow`.
  const steps = stepCount(T)
  if level.height == 1:
    samples.prepareRow(level, 0, detail)
    samples.deliverRow(level, goal, 0)
  else:
    # Even steps change even absolute rows, so all of them have a row to do when the row just
    # reached is odd. After the last row the steps still have to catch up.
    let firstOdd = 1 - int(level.bounds.y0 and 1)
    for reached in countup(firstOdd, level.height + steps - 1, 2):
      for row in max(reached - 1, 0) .. min(reached, level.height - 1):
        samples.prepareRow(level, row, detail)
      for step in 0 ..< steps:
        let row = reached - 1 - step
        if row in 0 ..< level.height:
          samples.undoRow(level, row, step)
      # Two rows had their last step in this round: the upper one, an odd row, the last odd
      # step, and the even row below it the last even step.
      for row in reached - steps .. reached - steps + 1:
        samples.deliverRow(level, goal, row)

proc reconstruct*[T: Sample](scratch: var WaveScratch[T]): J2kStatus {.raises: [].} =
  ## Rebuilds the window from the coefficients written since `layOut`, which it overwrites:
  ## the samples are at `rebuilt`. Without decomposition levels they are the LL band itself.
  ## Returns `j2DamagedData`, with the window unfinished, for 5/3 coefficients so large that
  ## the lifting could leave the sample type. 9/7 samples can be infinite or NaN: the caller
  ## checks them before it converts them. Shortening `samples` below what the places need
  ## returns `j2InvalidRequest`.
  result = j2Ok
  if scratch.samples.len < scratch.used:
    result = j2InvalidRequest
  else:
    when T is SomeSignedInt:
      var bound = T(0)
      let lowest = scratch.levels[1]
      for row in 0 ..< lowest.lowHeight:
        let first = lowest.offset + row * lowest.width
        let last = first + lowest.lowWidth - 1
        bound = max(bound, scratch.samples.toOpenArray(first, last).largest)
    for n in 1 .. scratch.resolution:
      let goal =
        if n == scratch.resolution:
          scratch.rebuilt
        else:
          scratch.levels[n + 1].placeIn(scratch.levels[n + 1].low, 0, 0)
      var detail = T(0)
      rebuildLevel(scratch.samples, scratch.levels[n], goal, detail)
      when T is SomeSignedInt:
        # Only now is every detail known. A level that wrapped is refused with the others.
        if not bound.raiseBound(detail):
          if n < scratch.resolution:
            # Nothing has been written to the window yet, which holds arbitrary values.
            clear(scratch.samples.toOpenArray(scratch.rebuilt.offset, scratch.used - 1))
          return j2DamagedData
