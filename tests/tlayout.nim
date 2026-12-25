## Checks the plan of a request: the region and its reduction, the band windows, precincts and
## code-blocks of a tile-component, that no memory is charged, and what is refused.
## Without layout.nim the import fails. Seen to fail with the checks of layout.nim taken out one
## at a time, except four status checks whose failure the next step finds again. Also seen to fail
## with the reaches of the two wavelets swapped, with the memory of a tile charged by `plan`, with
## the precinct exponents of another resolution or axis, with the block's sides swapped, with a
## region's height clipped by the image's spare width, with the side limits checked before the
## region or after the features, with the side limits held against the region instead of the
## image, with the plan left unfilled on a side limit, and without the refusal of a spacing in
## `tileComponent`.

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

  let whole = planned(canvas, styles)
  doAssert whole.output == rect(0, 0, 1, 9)
  let full = whole.component(canvas, styles)
  doAssert full.windowOf(0, LL) == rect(0, 0, 1, 5)
  doAssert full.windowOf(1, LH) == rect(0, 0, 1, 4)

proc testNoMemoryCharged() =
  # The stages that allocate charge their own memory: a plan must not charge it twice.
  let canvas = oneTile(rect(0, 0, 20_000, 20_000))
  var budget = budgetOf(0)
  var made: Plan
  var feature: J2kFeature
  doAssert plan(canvas, styled(coding(5, wave97)), J2kOptions(), budget, made, feature) ==
    j2Ok, "A plan charges no memory"

proc testFewestLevels() =
  let canvas = oneTile(rect(0, 0, 1, 9), components = 3)
  var styles = styled(coding(1, wave53))
  styles.main.components =
    @[ComponentCoding(id: 1, hasCoding: true, coding: coding(0, wave53))]
  doAssert status(canvas, styles) == j2Ok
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

proc testPartitionSizes() =
  # Each resolution and axis has its own precinct exponent, and a block is 8 wide and 4 high.
  let canvas = oneTile(rect(0, 0, 100, 60))
  var params = coding(2, wave53)
  params.blockWidth = 3
  params.blockHeight = 2
  params.precincts[0] = Precinct(x: 4, y: 3)
  params.precincts[1] = Precinct(x: 5, y: 4)
  params.precincts[2] = Precinct(x: 6, y: 5)
  let styles = styled(params)
  let tc = planned(canvas, styles).component(canvas, styles)
  # The resolutions are 25 by 15, 50 by 30 and 100 by 60; precincts 16 by 8, 32 by 16 and 64 by 32.
  # A band above resolution 0 has half of a precinct: 16 by 8 and 32 by 16.
  const expected = [(2'i64, 2'i64, 2'i64, 2'i64), (2, 2, 2, 2), (2, 2, 4, 4)]
  for r, (columns, rows, across, down) in expected:
    var precincts: PrecinctGrid
    doAssert tc.precinctGrid(r, precincts) == j2Ok
    doAssert precincts.size.columns == columns and precincts.size.rows == rows,
      "Precincts of resolution " & $r
    var blocks: CodeBlockGrid
    var touched: Rect
    let band = if r == 0: LL else: HL
    doAssert tc.codeBlocksTouched(precincts, r, band, 0, blocks, touched) == j2Ok
    doAssert touched == rect(0, 0, across, down), "Blocks of resolution " & $r
  # LL has 4 by 4 blocks, each of the three bands of resolution 1 too, and of resolution 2 7 by 8.
  doAssert tc.countBlocks == 16 + 3 * 16 + 3 * 56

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

func windowSizes(tc: TileComponent): seq[tuple[width, height: int64]] =
  for r in 0 .. tc.resolution:
    for band in [LL, HL, LH, HH]:
      let window = tc.windowOf(r, band)
      result.add (window.x1 - window.x0, window.y1 - window.y0)

proc testReducedCost() =
  for wavelet in [wave53, wave97]:
    let large = oneTile(rect(0, 0, 20_000, 20_000))
    let small = oneTile(rect(0, 0, 1250, 1250))
    let largeStyles = styled(coding(5, wavelet))
    let smallStyles = styled(coding(1, wavelet))
    let reduced = planned(large, largeStyles, J2kOptions(reduce: 4))
    let whole = planned(small, smallStyles)
    doAssert reduced.output == whole.output
    let far = reduced.component(large, largeStyles)
    let near = whole.component(small, smallStyles)
    doAssert far.windowSizes == near.windowSizes and far.countBlocks == near.countBlocks,
      "A reduced size costs what the small picture costs"

proc testCornerCost() =
  let canvas = oneTile(rect(0, 0, 20_000, 20_000))
  let styles = styled(coding(5, wave97))
  for (x, y) in [(0'i64, 0'i64), (19_900'i64, 19_900'i64), (9_950'i64, 9_950'i64)]:
    let options = J2kOptions(region: J2kRect(x: x, y: y, width: 100, height: 100))
    let tc = planned(canvas, styles, options).component(canvas, styles)
    # Half the region and four samples of margin on each side at the first level.
    for (width, height) in tc.windowSizes:
      doAssert width <= 60 and height <= 60
    doAssert tc.countBlocks <= 5 * 3 * 9 + 9

proc testLargestPicture() =
  let canvas = oneTile(rect(0, 0, MaxSide, MaxSide))
  let reserved = getTotalMem()
  for levels in [0, 1, 32]:
    let styles = styled(coding(levels, wave53))
    doAssert planned(canvas, styles).output == canvas.image
  let point = planned(canvas, styled(coding(32, wave53)), J2kOptions(reduce: 32))
  doAssert point.output == rect(0, 0, 1, 1)
  let tiny = styled(coding(0, wave53, precinct = 0))
  var precincts: PrecinctGrid
  doAssert planned(canvas, tiny).component(canvas, tiny).precinctGrid(0, precincts) ==
    j2LimitReached, "More precincts than int64 holds"
  doAssert getTotalMem() - reserved < 1 shl 20, "Nothing large was allocated"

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
  # The image has two columns and seven rows to spare here.
  let uneven = planned(
    canvas,
    styles,
    J2kOptions(region: J2kRect(x: 11, y: 4, width: high(int64), height: high(int64))),
  )
  doAssert uneven.region == rect(16, 7, 18, 14), "Each axis is clipped by its own side"
  let point =
    planned(canvas, styles, J2kOptions(reduce: 1, region: J2kRect(width: 1, height: 1)))
  doAssert point.output == rect(3, 2, 3, 2),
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
  let point = J2kRect(x: 0, y: 0, width: 1, height: 1)
  for options in [
    J2kOptions(region: point, maxWidth: 12), J2kOptions(region: point, maxHeight: 10)
  ]:
    doAssert status(canvas, styles, options) == j2LimitReached,
      "The limits are for the image, however small the region"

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

proc testOrderOfOutcomes() =
  # Each picture has two things wrong, and the one that `plan` promises to tell first wins.
  let image = rect(0, 0, 16, 16)
  let styles = styled(coding(1, wave53))
  let outside = J2kRect(x: 16, y: 0, width: 1, height: 1)
  doAssert status(oneTile(image, components = 0), styles, J2kOptions(region: outside)) ==
    j2BadHeader
  doAssert status(oneTile(image), styles, J2kOptions(region: outside, maxWidth: 1)) ==
    j2InvalidRequest, "The region comes before the limits"
  var tiles = oneTile(image)
  tiles.tileWidth = 8
  var budget = budgetOf(Unlimited)
  var made: Plan
  var feature: J2kFeature
  for options in [J2kOptions(maxWidth: 15), J2kOptions(maxHeight: 15)]:
    made = Plan()
    doAssert plan(tiles, styles, options, budget, made, feature) == j2LimitReached,
      "The limits come before the features"
    doAssert made.output == image, "A picture past a side limit can still be described"
  made = Plan(reduce: 7)
  doAssert plan(tiles, styles, J2kOptions(maxWidth: -1), budget, made, feature) ==
    j2InvalidRequest
  doAssert made.reduce == 7, "A bad request leaves the plan unchanged"
  checkRefused(tiles, CodingSet(), j2fMultipleTiles)

  # Resolving a style takes work.
  var idle: Budget
  doAssert initBudget(Unlimited, 0, 0, idle) == j2Ok
  made = Plan()
  doAssert plan(oneTile(image), styles, J2kOptions(), idle, made, feature) ==
    j2LimitReached
  doAssert made.output == image
  var tc: TileComponent
  doAssert planned(oneTile(image), styles).tileComponent(
    oneTile(image), styles, 0, 0, idle, tc, feature
  ) == j2LimitReached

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
    doAssert tc.windowOf(r, HL) == Rect(),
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

  # A plan that was refused is filled, and may still be asked.
  var sparse = oneTile(rect(0, 0, 16, 16), components = 3)
  sparse.components[2] = Component(dx: 2, dy: 1, precision: 8)
  for spacing in [(2'i64, 1'i64), (1'i64, 2'i64)]:
    (sparse.components[2].dx, sparse.components[2].dy) = spacing
    feature = j2fUnspecified
    tc = TileComponent(resolution: 7)
    doAssert made.tileComponent(sparse, styles, 0, 2, budget, tc, feature) ==
      j2UnsupportedFeature
    doAssert feature == j2fSubsampling and tc.resolution == 7

testWorkedExample()
testNoMemoryCharged()
testFewestLevels()
testPartitionSizes()
testCorners()
testReducedCost()
testCornerCost()
testLargestPicture()
testRegions()
testReductions()
testSourceLimits()
testBadHeaders()
testRefusals()
testOrderOfOutcomes()
testQueries()
