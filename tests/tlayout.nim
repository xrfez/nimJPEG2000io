## Checks the plan of a request: the region and its reduction, the band windows, precincts and
## code-blocks of a tile-component, that no memory is charged, and what is refused.
## Without layout.nim the import fails. Seen to fail with the checks of layout.nim taken out one
## at a time, except four status checks whose failure the next step finds again. Also seen to fail
## with the reaches of the two wavelets swapped, with the memory of a tile charged by `plan`, with
## the precinct exponents of another resolution or axis, with the block's sides swapped, with a
## region's height clipped by the image's spare width, with the side limits checked before the
## region or after the features, with the side limits held against the region instead of the
## image, with the plan left unfilled on a side limit, with components of any spacing refused,
## with a region taken in reference-grid points for a component's samples, with its spacings
## swapped or rounded down, with the region left unclipped to the tile, with several tiles
## let through, and with a bad spacing let through by `tileComponent`. The test of spacings across
## `plan` and `pixels.refusal` was seen to fail with each channel's spacing compared with channel 0.
## `testAllSpaced` and `testPixels` were seen to fail with the output left on the reference grid,
## and `testPixels` also with its reduction left out.
## The test of regions of interest was seen to fail without the refusal of a shift, without that of
## a style of Part 2, and with a region without a shift refused. That of the other refusals was
## seen to fail without the one of a change of the packet order.
## The test of a hand-built reduction was seen to fail with that check of `tileComponent` removed.
## `testTransformWavelets` was seen to fail with the comparison of the three components'
## transforms taken out of `checkComponents`, and with the fourth component compared too.

import std/assertions
import
  nimJPEG2000io/
    [budget, channels, coding, grid, layout, markers, parts, pixels, tables, types]
from partstreams import segment, u16, u32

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

func spaced(image: Rect, spacings: openArray[(int64, int64)]): Canvas =
  ## One tile whose components have these sample spacings, across and down.
  result = oneTile(image, components = spacings.len)
  for i, (dx, dy) in spacings:
    result.components[i].dx = dx
    result.components[i].dy = dy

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
    made: Plan, canvas: Canvas, styles: CodingSet, index = 0'i64, tile = 0'i64
): TileComponent =
  var budget = budgetOf(0)
  var feature: J2kFeature
  doAssert made.tileComponent(canvas, styles, tile, index, budget, result, feature) ==
    j2Ok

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
  styles.main.codings = @[ComponentCoding(id: 1, coding: coding(0, wave53))]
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

const
  Offset = Rect(x0: 5, y0: 3, x1: 18, y1: 14) ## A picture of 13 by 11 points.
  Spacings = [(1'i64, 1'i64), (2, 2), (2, 1), (1, 2), (3, 5)]

func samplesUnder(region: Rect, dx, dy: int64): tuple[count: int64, bounds: Rect] =
  ## Walks the points of the reference grid in `region`. A sample stands on each point that is a
  ## multiple of the spacing on both axes (T.800 B.2). Its coordinates are the multiples.
  for y in region.y0 ..< region.y1:
    for x in region.x0 ..< region.x1:
      if x mod dx == 0 and y mod dy == 0:
        let column = x div dx
        let row = y div dy
        if result.count == 0:
          result.bounds = rect(column, row, column + 1, row + 1)
        else:
          result.bounds.x1 = max(result.bounds.x1, column + 1)
          result.bounds.y1 = max(result.bounds.y1, row + 1)
        inc result.count

func holds(window: Rect, samples: tuple[count: int64, bounds: Rect]): bool =
  ## A window without samples may stand anywhere.
  window.area == samples.count and (samples.count == 0 or window == samples.bounds)

func request(image, region: Rect, reduce = 0): J2kOptions =
  ## Asks for a region given in reference-grid points.
  J2kOptions(
    reduce: reduce,
    region: J2kRect(
      x: region.x0 - image.x0,
      y: region.y0 - image.y0,
      width: region.x1 - region.x0,
      height: region.y1 - region.y0,
    ),
  )

iterator regions(image: Rect): Rect =
  for y0 in image.y0 ..< image.y1:
    for y1 in y0 + 1 .. image.y1:
      for x0 in image.x0 ..< image.x1:
        for x1 in x0 + 1 .. image.x1:
          yield rect(x0, y0, x1, y1)

proc testSpacings() =
  let canvas = spaced(Offset, Spacings)
  let styles = styled(coding(2, wave53))
  for region in regions(Offset):
    for reduce in 0 .. 2:
      let made = planned(canvas, styles, request(Offset, region, reduce))
      for i, (dx, dy) in Spacings:
        let tc = made.component(canvas, styles, i)
        # Each level that is skipped doubles the spacing of the samples that are left.
        let samples = samplesUnder(region, dx shl reduce, dy shl reduce)
        doAssert tc.bounds.holds(samplesUnder(Offset, dx, dy)), "The whole component"
        doAssert tc.window.holds(samples),
          "Component " & $i & " at reduction " & $reduce & " of " & $region

func scaled(r: Rect, dx, dy: int64): Rect =
  rect(scaled(r.x0, dx), scaled(r.y0, dy), scaled(r.x1, dx), scaled(r.y1, dy))

proc testSpacedBands() =
  # What the wavelet reaches from the samples of a component is counted on its own samples.
  let canvas = spaced(Offset, Spacings)
  for (wavelet, reach) in {wave53: 2'i64, wave97: 4'i64}:
    let styles = styled(coding(2, wavelet, blockSize = 2, precinct = 2))
    for reduce in 0 .. 2:
      for region in [Offset, rect(5, 3, 6, 4), rect(12, 10, 13, 11), rect(8, 4, 13, 11)]:
        let made = planned(canvas, styles, request(Offset, region, reduce))
        for i, (dx, dy) in Spacings:
          let tc = made.component(canvas, styles, i)
          checkWindows(
            tc, scaled(Offset, dx, dy), scaled(region, dx, dy), reduce, reach
          )
          discard countBlocks(tc)

proc testNoSample() =
  # The point (7, 4) holds a sample of the dense component only.
  let styles = styled(coding(1, wave97))
  let point = request(Offset, rect(7, 4, 8, 5))
  for (dense, sparse) in [(0, 1), (1, 0)]:
    var spacings = [(1'i64, 1'i64), (1'i64, 1'i64)]
    spacings[sparse] = (3'i64, 5'i64)
    let canvas = spaced(Offset, spacings)
    let made = planned(canvas, styles, point)
    doAssert made.component(canvas, styles, dense).window == rect(7, 4, 8, 5)
    let none = made.component(canvas, styles, sparse)
    doAssert none.window.area == 0 and none.countBlocks == 0,
      "A component without a sample in the region needs nothing"

proc testAllSpaced() =
  # A picture spaced 2 by 2 throughout is a dense one of half the size, in samples and pixels.
  let square = spaced(rect(0, 0, 16, 16), [(2'i64, 2'i64), (2'i64, 2'i64)])
  doAssert planned(square, styled(coding(1, wave53))).output == rect(0, 0, 8, 8)
  let canvas = spaced(Offset, [(2'i64, 2'i64), (2'i64, 2'i64)])
  let half = scaled(Offset, 2, 2)
  let dense = oneTile(half)
  let styles = styled(coding(2, wave97))
  for reduce in 0 .. 2:
    for region in [Offset, rect(6, 4, 7, 5), rect(7, 5, 12, 9)]:
      let made = planned(canvas, styles, request(Offset, region, reduce))
      let small = planned(dense, styles, request(half, scaled(region, 2, 2), reduce))
      doAssert made.output == small.output
      let expected = small.component(dense, styles)
      for i in 0 .. 1:
        let tc = made.component(canvas, styles, i)
        doAssert tc.bounds == expected.bounds and tc.window == expected.window
        doAssert tc.windows == expected.windows

proc testPixels() =
  # Counts the points of the grid that are pixels, in every region. Offset starts and ends
  # between the multiples of each spacing, and many regions lie between two pixels.
  let styles = styled(coding(5, wave53))
  for (spacings, spacing) in {
    @[(1'i64, 1'i64), (2'i64, 2'i64)]: 1'i64,
    @[(2'i64, 2'i64), (4'i64, 4'i64)]: 2,
    @[(2'i64, 1'i64), (2'i64, 1'i64)]: 1,
    @[(3'i64, 6'i64), (9'i64, 3'i64)]: 3,
    @[(4'i64, 4'i64)]: 4,
  }:
    let canvas = spaced(Offset, spacings)
    var between = 0
    for reduce in 0 .. 5:
      let step = spacing shl reduce
      for region in regions(Offset):
        let output = planned(canvas, styles, request(Offset, region, reduce)).output
        let pixels = samplesUnder(region, step, step)
        doAssert output.holds(pixels),
          $spacings & " at reduction " & $reduce & " of " & $region & ": " & $output
        if pixels.count == 0:
          inc between
    doAssert between > 0, "No region between two pixels was tried"

proc testUnwrittenSpacings() =
  # A component spaced wider than the pixels has too few samples to fill the output, so no
  # picture with a wider spacing may be let through.
  const
    dense = (1'i64, 1'i64)
    wide = [(2'i64, 2'i64), (2'i64, 1'i64), (1'i64, 2'i64), (3'i64, 5'i64)]
  var pictures = @[@[dense], @[dense, dense, dense]]
  for spacing in wide:
    pictures.add @[spacing]
    pictures.add @[spacing, spacing, spacing]
    pictures.add @[dense, spacing, spacing]
    pictures.add @[spacing, dense, dense]
  let styles = styled(coding(1, wave53))
  for spacings in pictures:
    let canvas = spaced(Offset, spacings)
    var feature, named: J2kFeature
    var budget = budgetOf(Unlimited)
    var made: Plan
    let planStatus = plan(canvas, styles, J2kOptions(), budget, made, feature)
    var sources: seq[ChannelSource] = @[] # Every component is a channel.
    for i in 0 ..< canvas.components.len:
      sources.add ChannelSource(component: i, column: NoColumn)
    let writeStatus = refusal(canvas.components, sources, named)
    if spacings == @[dense] or spacings == @[dense, dense, dense]:
      doAssert planStatus == j2Ok and writeStatus == j2Ok,
        "1 by 1 is built: " & $spacings
    else:
      doAssert (planStatus == j2UnsupportedFeature and feature == j2fSubsampling) or
        (writeStatus == j2UnsupportedFeature and named == j2fSubsampling),
        "Spacings let through: " & $spacings

proc testWidestSpacing() =
  let styles = styled(coding(1, wave53))
  const image = Rect(x0: 250, y0: 250, x1: 520, y1: 520)
  let canvas = spaced(image, [(255'i64, 255'i64), (255'i64, 1'i64), (1'i64, 255'i64)])
  proc window(region: Rect, index: int64, reduce = 0): Rect =
    planned(canvas, styles, request(image, region, reduce))
      .component(canvas, styles, index).window

  doAssert window(image, 0) == rect(1, 1, 3, 3)
  doAssert window(image, 1) == rect(1, 250, 3, 520)
  doAssert window(image, 2) == rect(250, 1, 520, 3)
  doAssert window(image, 0, reduce = 1) == rect(1, 1, 2, 2)
  doAssert window(rect(255, 255, 256, 256), 0) == rect(1, 1, 2, 2)
  doAssert window(rect(256, 256, 510, 510), 0).area == 0, "Between two samples"

  let bare = spaced(rect(1, 1, 255, 255), [(255'i64, 255'i64)])
  doAssert planned(bare, styles).component(bare, styles).bounds.area == 0,
    "A picture can end before the first sample of a component"
  let largest = spaced(rect(0, 0, MaxSide, MaxSide), [(255'i64, 255'i64)])
  doAssert planned(largest, styles).component(largest, styles).window ==
    rect(0, 0, 16_843_009, 16_843_009)

proc testTiledExample() =
  # T.800 B.4: 1280 by 720 and 640 by 360 samples in 4 by 4 tiles. The plan is refused for its
  # tiles, but is filled and can be asked for each of them.
  const image = Rect(x0: 152, y0: 234, x1: 1432, y1: 954)
  const edges = [
    (x: [152'i64, 396, 792, 1188, 1432], y: [234'i64, 297, 594, 891, 954]),
    (x: [76'i64, 198, 396, 594, 716], y: [117'i64, 149, 297, 446, 477]),
  ]
  var canvas = spaced(image, [(1'i64, 1'i64), (2'i64, 2'i64)])
  canvas.tileX = 0
  canvas.tileY = 0
  canvas.tileWidth = 396
  canvas.tileHeight = 297
  let styles = styled(coding(1, wave53))
  # This one ends inside the outer tiles, on an odd row and an odd column.
  const crop = Rect(x0: 395, y0: 296, x1: 793, y1: 595)
  for region in [image, crop]:
    var budget = budgetOf(Unlimited)
    var made: Plan
    var feature: J2kFeature
    doAssert plan(canvas, styles, request(image, region), budget, made, feature) ==
      j2UnsupportedFeature and feature == j2fMultipleTiles
    for i, (xs, ys) in edges:
      let spacing = int64(i + 1)
      var covered = 0'i64
      for tile in 0 .. 15:
        let tc = made.component(canvas, styles, i, tile)
        let (q, p) = (tile div 4, tile mod 4)
        doAssert tc.bounds == rect(xs[p], ys[q], xs[p + 1], ys[q + 1]),
          "Tile " & $tile & " of component " & $i
        doAssert overlap(tc.window, tc.bounds) == tc.window.area
        covered += tc.window.area
      doAssert covered == samplesUnder(region, spacing, spacing).count,
        "The tiles share out the samples under the region"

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

proc testHandBuiltReduction() =
  let canvas = oneTile(Offset)
  let styles = styled(coding(1, wave53))
  for reduce in [low(int), -1, 2, high(int)]:
    var made = planned(canvas, styles)
    made.reduce = reduce
    var budget = budgetOf(Unlimited)
    var tc: TileComponent
    var feature: J2kFeature
    doAssert made.tileComponent(canvas, styles, 0, 0, budget, tc, feature) ==
      j2InvalidRequest, "No resolution for a reduction of " & $reduce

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
  doAssert j2fSubsampling notin LayoutUnsupportedFeatures
  checkRefused(oneTile(image), styled(coding(1, wavePart2)), j2fPart2AnnexA)
  # A change of the packet order refuses the tiles it is for, and comes before the others.
  var changed = styled(coding(1, wavePart2))
  changed.main.changes = @[OrderChange()]
  checkRefused(oneTile(image), changed, j2fPoc)
  # Packet headers that stand apart come before that: those in the main header are for every
  # tile, the others for the tiles that have some.
  changed.packed = @[PackedSpan(span: Span(len: 1))]
  checkRefused(oneTile(image), changed, j2fPpt)
  changed.ppm.numbers = {0'u8}
  checkRefused(oneTile(image), changed, j2fPpm)
  changed.packed = @[]
  checkRefused(oneTile(image), changed, j2fPpm)
  var ofOneTile = styles
  ofOneTile.tiles =
    @[TileCoding(id: 1, header: CodingHeader(changes: @[OrderChange()]))]
  for tile in 0 .. 1:
    var
      budget = budgetOf(Unlimited)
      tc: TileComponent
      feature: J2kFeature
    let got =
      Plan(region: image).tileComponent(tiles, ofOneTile, tile, 0, budget, tc, feature)
    if tile == 0:
      doAssert got == j2Ok, "another tile's change"
    else:
      doAssert got == j2UnsupportedFeature and feature == j2fPoc
  var apart = styles
  apart.packed = @[PackedSpan(id: 1, span: Span(len: 1))]
  for tile in 0 .. 1:
    var
      budget = budgetOf(Unlimited)
      tc: TileComponent
      feature: J2kFeature
    let got =
      Plan(region: image).tileComponent(tiles, apart, tile, 0, budget, tc, feature)
    if tile == 0:
      doAssert got == j2Ok, "another tile's packet headers"
    else:
      doAssert got == j2UnsupportedFeature and feature == j2fPpt

func sizSegment(components: int): seq[byte] =
  # T.800 A.5.1: 16 by 16 samples in one tile, every component of 8 bits.
  var body = u16(0) & u32(16) & u32(16) & u32(0) & u32(0)
  body.add u32(16) & u32(16) & u32(0) & u32(0) & u16(components)
  for c in 0 ..< components:
    body.add [7'u8, 1, 1]
  segment(0xFF51, body)

func spBytes(wavelet: Wavelet, levels: int, blockSize: byte): seq[byte] =
  # T.800 Table A.15, with Table A.20's numbers for the wavelet.
  @[byte(levels), blockSize - 2, blockSize - 2, 0, byte(ord(wavelet == wave53))]

func stepBytes(wavelet: Wavelet, levels: int): seq[byte] =
  # Two guard bits: without quantisation beside 5/3, expounded beside 9/7 (Table A.28).
  result = @[if wavelet == wave53: 0x40'u8 else: 0x42'u8]
  for band in 0 .. 3 * levels:
    if wavelet == wave53:
      result.add 0x48'u8
    else:
      result.add [0x48'u8, 0'u8]

func codSegments(
    wavelet: Wavelet, transform: bool, levels = 1, blockSize = 6'u8
): seq[byte] =
  ## A COD and the QCD that fits it.
  let body = @[0'u8, 0, 0, 1, byte(ord(transform))]
  segment(0xFF52, body & spBytes(wavelet, levels, blockSize)) &
    segment(0xFF5C, stepBytes(wavelet, levels))

func cocSegments(
    component: int, wavelet: Wavelet, levels = 1, blockSize = 6'u8
): seq[byte] =
  ## A COC and the QCC that fits it.
  let id = byte(component)
  segment(0xFF53, @[id, 0'u8] & spBytes(wavelet, levels, blockSize)) &
    segment(0xFF5D, @[id] & stepBytes(wavelet, levels))

proc planStatus(main: seq[byte], tileHeader: seq[byte] = @[]): J2kStatus =
  ## Reads the headers of a four-component codestream with one tile-part, and plans it.
  var data = u16(0xFF4F) & sizSegment(4) & main
  # Psot counts from SOT: its segment, the tile's header and SOD.
  data.add segment(0xFF90, u16(0) & u32(tileHeader.len + 14) & @[0'u8, 1])
  data.add tileHeader & u16(0xFF93) & u16(0xFFD9)
  var
    budget = budgetOf(1 shl 20)
    canvas: Canvas
    styles: CodingSet
    header: MainHeader
    index: PartIndex
    made: Plan
    feature: J2kFeature
  let whole = Span(len: data.len)
  doAssert readMainHeader(data, whole, budget, canvas, styles, header) == j2Ok
  doAssert readParts(data, whole, canvas, header, budget, styles, index) == j2Ok
  plan(canvas, styles, J2kOptions(), budget, made, feature)

proc testTransformWavelets() =
  # T.800 G.2 and G.3: with a component transform the first three components have one wavelet.
  for (usual, odd) in [(wave53, wave97), (wave97, wave53)]:
    for component in 0 .. 3:
      for transform in [false, true]:
        let expected = if transform and component < 3: j2BadHeader else: j2Ok
        let name = $usual & ", component " & $component & ", transform " & $transform
        let defaults = codSegments(usual, transform)
        let override = cocSegments(component, odd)
        doAssert planStatus(defaults & override) == expected, "main header: " & name
        doAssert planStatus(defaults, override) == expected, "tile COC: " & name
        doAssert planStatus(codSegments(odd, false), defaults & override) == expected,
          "tile COD and COC: " & name

    # A tile's COD decides about the transform, and beats a COC of the main header.
    let mixed = codSegments(usual, false) & cocSegments(1, odd)
    doAssert planStatus(mixed, codSegments(usual, true)) == j2Ok,
      "a tile's COD gives all one wavelet"
    doAssert planStatus(
      codSegments(usual, true) & cocSegments(1, odd), codSegments(usual, false)
    ) == j2Ok, "a tile without the transform"

    # Levels, block sizes and quantiser steps may differ.
    let unlike =
      codSegments(usual, true) & cocSegments(1, usual, levels = 2) &
      cocSegments(2, usual, blockSize = 5)
    doAssert planStatus(unlike) == j2Ok, "one wavelet, other settings: " & $usual

proc testRegionsOfInterest() =
  # Nothing here undoes a shift yet, so that no component with one gets a plan, whatever part of
  # the picture is asked for.
  let image = rect(0, 0, 16, 16)
  let canvas = oneTile(image, components = 3)
  func withRegion(region: Region): CodingSet =
    result = styled(coding(1, wave53))
    result.main.regions = @[ComponentRegion(id: 2, region: region)]

  for shift in [1'u8, 37, 255]:
    checkRefused(canvas, withRegion(Region(shift: shift)), j2fRgn)
  let other = Region(kind: regionPart2, kindId: 1)
  checkRefused(canvas, withRegion(other), j2fPart2AnnexL)
  doAssert status(
    canvas, withRegion(Region(shift: 1)), request(image, rect(3, 3, 4, 4), reduce = 1)
  ) == j2UnsupportedFeature
  doAssert status(canvas, withRegion(Region())) == j2Ok, "No shift, nothing to undo"

  # Each tile is asked with its own settings: tile 1 takes the region away, tile 2 brings one.
  var tiled = canvas
  tiled.tileWidth = 4
  var styles = withRegion(Region(shift: 9))
  for (tile, component, shift) in [(1, 2, 0), (2, 0, 5)]:
    let region =
      ComponentRegion(id: uint16(component), region: Region(shift: uint8(shift)))
    styles.tiles.add TileCoding(
      id: uint16(tile), header: CodingHeader(regions: @[region])
    )
  let wanted = Plan(region: image)
  for tile in 0 .. 3:
    for component in 0 .. 2:
      var budget = budgetOf(Unlimited)
      var tc: TileComponent
      var feature: J2kFeature
      let got =
        wanted.tileComponent(tiled, styles, tile, component, budget, tc, feature)
      let shifted = (component == 2 and tile != 1) or (component == 0 and tile == 2)
      let message = "tile " & $tile & ", component " & $component
      if shifted:
        doAssert got == j2UnsupportedFeature and feature == j2fRgn, message
        doAssert tc == TileComponent(), message & ": a refused one was given"
      else:
        doAssert got == j2Ok, message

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

  # The spacing is divided by, so a query looks at it again.
  for spacing in [(0'i64, 1'i64), (1'i64, 0'i64), (256'i64, 1'i64), (1'i64, 256'i64)]:
    let bad = spaced(rect(0, 0, 16, 16), [(1'i64, 1'i64), spacing])
    tc = TileComponent(resolution: 7)
    doAssert made.tileComponent(bad, styles, 0, 1, budget, tc, feature) == j2BadHeader and
      tc.resolution == 7, "No such spacing"

testWorkedExample()
testTransformWavelets()
testNoMemoryCharged()
testFewestLevels()
testPartitionSizes()
testCorners()
testSpacings()
testSpacedBands()
testNoSample()
testAllSpaced()
testPixels()
testUnwrittenSpacings()
testWidestSpacing()
testTiledExample()
testReducedCost()
testCornerCost()
testLargestPicture()
testRegions()
testReductions()
testHandBuiltReduction()
testSourceLimits()
testBadHeaders()
testRefusals()
testRegionsOfInterest()
testOrderOfOutcomes()
testQueries()
