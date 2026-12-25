## Checks the plan of a request: the region and its reduction, the band windows, precincts and
## code-blocks of a tile-component, the memory of a tile, and what is refused.
## Without layout.nim the import fails. Seen to fail with the checks of layout.nim taken out one
## at a time, except four status checks whose failure the next step finds again. Also seen to fail
## with the reaches of the two wavelets swapped, with the plane sized by the highest resolution
## only, and with the memory charged one byte short.

import std/assertions
import nimJPEG2000io/[budget, coding, grid, layout, tables, types]

const
  Unlimited = high(int64)
  MaxSide = (1'i64 shl 32) - 1

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func area(r: Rect): int64 =
  (r.x1 - r.x0) * (r.y1 - r.y0)

func overlap(a, b: Rect): int64 =
  max(0, min(a.x1, b.x1) - max(a.x0, b.x0)) * max(0, min(a.y1, b.y1) - max(a.y0, b.y0))

func oneTile(image: Rect, components = 1): Canvas =
  result = Canvas(
    image: image,
    tileX: image.x0,
    tileY: image.y0,
    tileWidth: image.x1 - image.x0,
    tileHeight: image.y1 - image.y0,
  )
  for i in 0 ..< components:
    result.components.add Component(dx: 1, dy: 1, precision: 8)

func coding(
    levels: int, wavelet: Wavelet, blockSize = 6'u8, precinct = 15'u8
): CodingParams =
  result = CodingParams(
    levels: levels, blockWidth: blockSize, blockHeight: blockSize, wavelet: wavelet
  )
  for r in 0 .. levels:
    result.precincts[r] = Precinct(x: precinct, y: precinct)

func styled(params: CodingParams): CodingSet =
  let kind = if params.wavelet == wave97: quantExpounded else: quantNone
  CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(packets: PacketStyle(layers: 1), coding: params),
      hasQuant: true,
      quant: Quantisation(kind: kind, count: 1 + 3 * params.levels),
    )
  )

proc budgetOf(memory: int64): Budget =
  doAssert initBudget(memory, Unlimited, 0, result) == j2Ok

proc status(canvas: Canvas, styles: CodingSet, options = J2kOptions()): J2kStatus =
  ## The outcome of a plan that memory does not limit.
  var budget = budgetOf(Unlimited)
  var made: Plan
  var feature: J2kFeature
  plan(canvas, styles, options, budget, made, feature)

proc planned(canvas: Canvas, styles: CodingSet, options = J2kOptions()): Plan =
  var budget = budgetOf(Unlimited)
  var feature: J2kFeature
  doAssert plan(canvas, styles, options, budget, result, feature) == j2Ok

proc component(
    made: Plan, canvas: Canvas, styles: CodingSet, index = 0'i64
): TileComponent =
  var budget = budgetOf(0)
  var feature: J2kFeature
  doAssert made.tileComponent(canvas, styles, 0, index, budget, result, feature) == j2Ok

proc testWorkedExample() =
  # T.800 J.10.1: 1 by 9 samples, one level of the 5/3 wavelet, blocks of 64 by 64.
  let canvas = oneTile(rect(0, 0, 1, 9))
  let styles = styled(coding(1, wave53))

  let half = planned(canvas, styles, J2kOptions(reduce: 1))
  doAssert half.output == rect(0, 0, 1, 5), "J.10 at half size is 1 by 5"
  let low = half.component(canvas, styles)
  doAssert low.resolution == 0 and low.window == half.output
  doAssert low.windowOf(0, LL) == half.output and low.windowOf(1, LH) == Rect(),
    "Only the low band is needed at half size"
  # Five coefficients and the five samples made of them. No column is lifted.
  doAssert half.memory == TileMemory(coefficients: 5, planes: 5, column: 0, bytes: 80)

  let whole = planned(canvas, styles)
  doAssert whole.output == rect(0, 0, 1, 9)
  let full = whole.component(canvas, styles)
  doAssert full.windowOf(0, LL) == rect(0, 0, 1, 5)
  doAssert full.windowOf(1, LH) == rect(0, 0, 1, 4)
  doAssert full.synthesisWindow(1) == whole.output
  doAssert whole.memory == TileMemory(coefficients: 9, planes: 9, column: 9, bytes: 216)

proc testMemoryLimit() =
  let canvas = oneTile(rect(0, 0, 1, 9))
  let styles = styled(coding(1, wave53))
  var made: Plan
  var feature: J2kFeature
  var budget = budgetOf(216)
  doAssert plan(canvas, styles, J2kOptions(), budget, made, feature) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "The memory was charged"
  doAssert budget.releaseMemory(made.memory.bytes) == j2Ok

  made = Plan()
  budget = budgetOf(215)
  doAssert plan(canvas, styles, J2kOptions(), budget, made, feature) == j2LimitReached
  doAssert made.output == rect(0, 0, 1, 9) and made.memory.bytes == 216,
    "A picture past the limit can still be described"
  doAssert budget.charge(costMemory, 215) == j2Ok, "A refused plan charges no memory"

proc testComponentMemory() =
  # Components are decoded one after the other, but their samples are all kept until the end.
  let canvas = oneTile(rect(0, 0, 1, 9), components = 3)
  var styles = styled(coding(1, wave53))
  styles.main.components =
    @[ComponentCoding(id: 1, hasCoding: true, coding: coding(0, wave53))]
  let made = planned(canvas, styles)
  doAssert made.memory == TileMemory(coefficients: 9, planes: 27, column: 9, bytes: 360)
  doAssert made.component(canvas, styles, 1).columnLength == 0,
    "A component without levels lifts nothing"
  doAssert status(canvas, styles, J2kOptions(reduce: 1)) == j2InvalidRequest,
    "The component with the fewest levels bounds the reduction"

type AxisPoints = set[0 .. 31]

func mirror(point, first, stop: int64): int64 =
  result = point
  if stop - first == 1:
    result = first
  else:
    while result < first or result >= stop:
      if result < first:
        result = 2 * first - result
      else:
        result = 2 * (stop - 1) - result

func dependencies(
    wanted: AxisPoints, first, stop, reach: int64
): tuple[low, high: AxisPoints] =
  for sample in wanted:
    for offset in -reach .. reach:
      let p = mirror(int64(sample) + offset, first, stop)
      if p mod 2 == 0:
        result.low.incl p div 2
      else:
        result.high.incl p div 2

func points(first, stop: int64): AxisPoints =
  result = {}
  for p in first ..< stop:
    result.incl p

func scaled(value, step: int64): int64 =
  # The first point of a lattice at or after `value`, counted in steps.
  while result * step < value:
    inc result

proc checkBand(tc: TileComponent, r: int, band: SubBand, xs, ys: AxisPoints) =
  let window = tc.windowOf(r, band)
  if xs == {} or ys == {}:
    doAssert window.area == 0, "Nothing is needed for no samples"
  else:
    doAssert points(window.x0, window.x1) == xs, "Columns of a band window"
    doAssert points(window.y0, window.y1) == ys, "Rows of a band window"

func interleaved(axis: tuple[low, high: AxisPoints]): AxisPoints =
  result = {}
  for p in axis.low:
    result.incl 2 * p
  for p in axis.high:
    result.incl 2 * p + 1

proc checkWindows(tc: TileComponent, image, region: Rect, reduce: int, reach: int64) =
  # Follows each wanted sample down through the levels, with no use of the plan's own numbers.
  let levels = int(tc.style.coding.levels)
  var step = 1'i64 shl reduce
  var xs = points(scaled(region.x0, step), scaled(region.x1, step))
  var ys = points(scaled(region.y0, step), scaled(region.y1, step))
  for r in countdown(levels - reduce, 1):
    let x = dependencies(xs, scaled(image.x0, step), scaled(image.x1, step), reach)
    let y = dependencies(ys, scaled(image.y0, step), scaled(image.y1, step), reach)
    tc.checkBand(r, HL, x.high, y.low)
    tc.checkBand(r, LH, x.low, y.high)
    tc.checkBand(r, HH, x.high, y.high)
    let lifted = tc.synthesisWindow(r)
    if xs != {} and ys != {}:
      doAssert points(lifted.x0, lifted.x1) == interleaved(x), "Columns to lift"
      doAssert points(lifted.y0, lifted.y1) == interleaved(y), "Rows to lift"
    xs = x.low
    ys = y.low
    step *= 2
  tc.checkBand(0, LL, xs, ys)

proc countBlocks(tc: TileComponent): int64 =
  ## Counts the needed blocks, after a check that they cover the band windows and no more.
  for r in 0 .. int(tc.style.coding.levels):
    var precincts: PrecinctGrid
    doAssert tc.precinctGrid(r, precincts) == j2Ok
    for band in (if r == 0: {LL} else: {HL, LH, HH}):
      let window = tc.windowOf(r, band)
      var covered = 0'i64
      var cells: Rect
      doAssert tc.precinctsTouched(precincts, r, band, cells) == j2Ok
      for py in cells.y0 ..< cells.y1:
        for px in cells.x0 ..< cells.x1:
          let k = py * precincts.size.columns + px
          var blocks: CodeBlockGrid
          var touched: Rect
          doAssert tc.codeBlocksTouched(precincts, r, band, k, blocks, touched) == j2Ok
          doAssert touched.area > 0, "A needed precinct has a needed block"
          for y in touched.y0 ..< touched.y1:
            for x in touched.x0 ..< touched.x1:
              var bounds: Rect
              doAssert codeBlockRect(blocks, y * blocks.size.columns + x, bounds) == j2Ok
              let shared = overlap(bounds, window)
              doAssert shared > 0, "A needed block touches the window"
              covered += shared
              inc result
      doAssert covered == window.area, "The needed blocks hold the whole window"

proc testCorners() =
  const image = Rect(x0: 5, y0: 3, x1: 18, y1: 14)
  let canvas = oneTile(image)
  for (wavelet, reach) in {wave53: 2'i64, wave97: 4'i64}:
    let styles = styled(coding(3, wavelet, blockSize = 2, precinct = 3))
    for reduce in 0 .. 3:
      for (x, y) in [(0'i64, 0'i64), (12'i64, 0'i64), (0'i64, 10'i64), (12'i64, 10'i64)]:
        let options =
          J2kOptions(reduce: reduce, region: J2kRect(x: x, y: y, width: 1, height: 1))
        let made = planned(canvas, styles, options)
        let left = image.x0 + x
        let top = image.y0 + y
        doAssert made.region == rect(left, top, left + 1, top + 1)
        doAssert made.tiles == TileRange(indices: rect(0, 0, 1, 1), stride: 1)
        let tc = made.component(canvas, styles)
        doAssert tc.window == made.output, "One tile makes the whole output"
        checkWindows(tc, image, made.region, reduce, reach)
        discard countBlocks(tc)

proc testReducedCost() =
  for wavelet in [wave53, wave97]:
    let large = oneTile(rect(0, 0, 20_000, 20_000))
    let small = oneTile(rect(0, 0, 1250, 1250))
    let largeStyles = styled(coding(5, wavelet))
    let smallStyles = styled(coding(1, wavelet))
    let reduced = planned(large, largeStyles, J2kOptions(reduce: 4))
    let whole = planned(small, smallStyles)
    doAssert reduced.output == whole.output and reduced.memory == whole.memory,
      "A reduced size costs what the small picture costs"
    doAssert reduced.component(large, largeStyles).countBlocks ==
      whole.component(small, smallStyles).countBlocks

proc testCornerCost() =
  let canvas = oneTile(rect(0, 0, 20_000, 20_000))
  let styles = styled(coding(5, wave97))
  for (x, y) in [(0'i64, 0'i64), (19_900'i64, 19_900'i64), (9_950'i64, 9_950'i64)]:
    let options = J2kOptions(region: J2kRect(x: x, y: y, width: 100, height: 100))
    let made = planned(canvas, styles, options)
    # Four samples of margin on each side at the first level, and what they grow to below it.
    doAssert made.memory.planes <= 108 * 108 and made.memory.column <= 108
    doAssert made.memory.coefficients <= 120 * 120
    doAssert made.component(canvas, styles).countBlocks <= 5 * 3 * 9 + 9

proc testSmallWindowGrows() =
  # The margins of one sample outgrow it: the lower levels need the larger plane.
  let canvas = oneTile(rect(0, 0, 20_000, 20_000))
  let styles = styled(coding(5, wave97))
  let made = planned(
    canvas, styles, J2kOptions(region: J2kRect(x: 9_999, y: 9_999, width: 1, height: 1))
  )
  let tc = made.component(canvas, styles)
  doAssert tc.synthesisWindow(5).area == 81
  var largest, tallest = 0'i64
  for r in 0 .. 5:
    let window = tc.synthesisWindow(r)
    largest = max(largest, window.area)
    tallest = max(tallest, window.y1 - window.y0)
  doAssert largest > 81 and made.memory.planes == largest
  doAssert tallest > 9 and made.memory.column == tallest

proc testLargestPicture() =
  let canvas = oneTile(rect(0, 0, MaxSide, MaxSide))
  let reserved = getTotalMem()
  for levels in [0, 1, 32]:
    let styles = styled(coding(levels, wave53))
    for memory in [DefaultMaxBytes, Unlimited]:
      var budget = budgetOf(memory)
      var made: Plan
      var feature: J2kFeature
      doAssert plan(canvas, styles, J2kOptions(), budget, made, feature) ==
        j2LimitReached
      doAssert made.output == canvas.image
  let point = planned(canvas, styled(coding(32, wave53)), J2kOptions(reduce: 32))
  doAssert point.output == rect(0, 0, 1, 1) and point.memory.bytes == 16
  doAssert getTotalMem() - reserved < 1 shl 20, "Nothing large was allocated"

proc testCountsPastInt64() =
  # One plane has 2^60 samples: their bytes, or the samples of 16 planes, pass an int64.
  for components in [1, 16]:
    let canvas = oneTile(rect(0, 0, 1 shl 30, 1 shl 30), components)
    doAssert status(canvas, styled(coding(0, wave53))) == j2LimitReached

  # Coefficients and samples each fit an int64, but not together.
  let canvas = oneTile(rect(0, 0, MaxSide, 1'i64 shl 31))
  var budget = budgetOf(Unlimited)
  var made: Plan
  var feature: J2kFeature
  doAssert plan(canvas, styled(coding(0, wave53)), J2kOptions(), budget, made, feature) ==
    j2LimitReached
  doAssert made.memory == TileMemory(), "Counts that do not add up are not reported"

  # A window past an int64 is not forgotten for the small ones after it.
  var tc = TileComponent(resolution: 1)
  tc.windows[0].count = 1
  tc.windows[0].bands[0] = Band(rect: rect(0, 0, MaxSide, MaxSide), orientation: LL)
  tc.windows[1] = BandTable(
    count: 3,
    bands: [
      Band(rect: rect(0, 0, 1, 1), orientation: HL),
      Band(rect: rect(0, 0, 1, 1), orientation: LH),
      Band(rect: rect(0, 0, 1, 1), orientation: HH),
    ],
  )
  var count = 5'i64
  doAssert tc.coefficientCount(count) == j2LimitReached and count == 5
  doAssert tc.planeCount(count) == j2LimitReached and count == 5

proc testRegions() =
  let canvas = oneTile(rect(5, 3, 18, 14))
  let styles = styled(coding(1, wave53))
  proc regionStatus(x, y, w, h: int64): J2kStatus =
    status(canvas, styles, J2kOptions(region: J2kRect(x: x, y: y, width: w, height: h)))

  doAssert regionStatus(12, 10, 1, 1) == j2Ok
  doAssert regionStatus(-1, 0, 5, 5) == j2InvalidRequest, "negative left edge"
  doAssert regionStatus(0, -1, 5, 5) == j2InvalidRequest, "negative top edge"
  doAssert regionStatus(1, 1, 0, 5) == j2InvalidRequest, "no width"
  doAssert regionStatus(1, 1, 5, 0) == j2InvalidRequest, "no height"
  doAssert regionStatus(1, 1, -1, 5) == j2InvalidRequest, "negative width"
  doAssert regionStatus(1, 1, 5, -1) == j2InvalidRequest, "negative height"
  doAssert regionStatus(13, 0, 1, 1) == j2InvalidRequest, "right of the image"
  doAssert regionStatus(0, 11, 1, 1) == j2InvalidRequest, "below the image"
  doAssert regionStatus(low(int64), 0, high(int64), 1) == j2InvalidRequest

  let clipped = planned(
    canvas,
    styles,
    J2kOptions(region: J2kRect(x: 11, y: 9, width: high(int64), height: high(int64))),
  )
  doAssert clipped.region == rect(16, 12, 18, 14), "A region is clipped to the image"
  let point =
    planned(canvas, styles, J2kOptions(reduce: 1, region: J2kRect(width: 1, height: 1)))
  doAssert point.output == rect(3, 2, 3, 2) and point.memory.bytes == 0,
    "A region between the samples of a reduced size has none"

proc testReductions() =
  let canvas = oneTile(rect(0, 0, 16, 16))
  let styles = styled(coding(2, wave53))
  doAssert status(canvas, styles, J2kOptions(reduce: 2)) == j2Ok
  for reduce in [-1, 3, 33, 64, low(int), high(int)]:
    doAssert status(canvas, styles, J2kOptions(reduce: reduce)) == j2InvalidRequest,
      "reduction " & $reduce

proc testSourceLimits() =
  let canvas = oneTile(rect(5, 3, 18, 14))
  let styles = styled(coding(1, wave53))
  doAssert status(canvas, styles, J2kOptions(maxWidth: 13, maxHeight: 11)) == j2Ok
  doAssert status(canvas, styles, J2kOptions(maxWidth: 12)) == j2LimitReached
  doAssert status(canvas, styles, J2kOptions(maxHeight: 10)) == j2LimitReached
  doAssert status(canvas, styles, J2kOptions(maxWidth: -1)) == j2InvalidRequest
  doAssert status(canvas, styles, J2kOptions(maxHeight: -1)) == j2InvalidRequest

proc testBadHeaders() =
  let styles = styled(coding(1, wave53))
  doAssert status(oneTile(rect(0, 0, 4, 4), components = 0), styles) == j2BadHeader
  var canvas = oneTile(rect(0, 0, 4, 4))
  canvas.components[0].dx = 0
  doAssert status(canvas, styles) == j2BadHeader, "A bad spacing is not a feature"
  doAssert status(oneTile(rect(0, 0, 4, 4)), CodingSet()) == j2BadHeader,
    "No coding defaults"

proc checkRefused(canvas: Canvas, styles: CodingSet, expected: J2kFeature) =
  var budget = budgetOf(Unlimited)
  var made: Plan
  var feature: J2kFeature
  doAssert plan(canvas, styles, J2kOptions(), budget, made, feature) ==
    j2UnsupportedFeature
  doAssert feature == expected and feature in LayoutUnsupportedFeatures
  doAssert made.output == canvas.image, "A refused picture can still be described"

proc testRefusals() =
  let image = rect(0, 0, 16, 16)
  let styles = styled(coding(1, wave53))
  var tiles = oneTile(image)
  tiles.tileWidth = 8
  checkRefused(tiles, styles, j2fMultipleTiles)
  for (dx, dy) in [(2'i64, 1'i64), (1'i64, 2'i64)]:
    var canvas = oneTile(image, components = 3)
    canvas.components[2].dx = dx
    canvas.components[2].dy = dy
    checkRefused(canvas, styles, j2fSubsampling)
  var sparse = oneTile(image)
  sparse.components[0] = Component(dx: 2, dy: 2, precision: 8)
  checkRefused(sparse, styles, j2fSubsampling)
  checkRefused(oneTile(image), styled(coding(1, wavePart2)), j2fPart2AnnexA)

proc testQueries() =
  let canvas = oneTile(rect(0, 0, 16, 16))
  let styles = styled(coding(2, wave53))
  let made = planned(canvas, styles, J2kOptions(reduce: 1))
  var budget = budgetOf(0)
  var feature: J2kFeature
  var tc = TileComponent(resolution: 7)
  for (tile, index) in [
    (-1'i64, 0'i64), (1'i64, 0'i64), (0'i64, -1'i64), (0'i64, 1'i64)
  ]:
    doAssert made.tileComponent(canvas, styles, tile, index, budget, tc, feature) ==
      j2InvalidRequest and tc.resolution == 7, "No such tile or component"

  tc = made.component(canvas, styles)
  doAssert tc.resolution == 1
  for r in [-1, 2, 3, 40]:
    doAssert tc.synthesisWindow(r) == Rect() and tc.windowOf(r, HL) == Rect(),
      "Nothing is needed outside the planned resolutions"
  doAssert tc.windowOf(1, LL) == Rect() and tc.windowOf(0, HL) == Rect()
  # The packets of a resolution that is left out are still there, to be passed over.
  var precincts: PrecinctGrid
  doAssert tc.precinctGrid(2, precincts) == j2Ok and precincts.size.count == 1
  doAssert tc.precinctGrid(3, precincts) == j2InvalidRequest
  doAssert tc.precinctGrid(-1, precincts) == j2InvalidRequest

  var blocks: CodeBlockGrid
  var touched: Rect
  doAssert tc.precinctGrid(1, precincts) == j2Ok
  doAssert tc.codeBlocksTouched(precincts, 1, HL, 1, blocks, touched) == j2InvalidRequest,
    "No such precinct"

testWorkedExample()
testMemoryLimit()
testComponentMemory()
testCorners()
testReducedCost()
testCornerCost()
testSmallWindowGrows()
testLargestPicture()
testCountsPastInt64()
testRegions()
testReductions()
testSourceLimits()
testBadHeaders()
testRefusals()
testQueries()
