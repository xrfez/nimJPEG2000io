## Plans a request: the part of each tile-component to decode, and the memory a tile takes.
## Nothing is decoded and no sample memory is allocated here. A plan does not grow with the
## picture: it answers for one tile and component at a time, when asked.

import ./[budget, coding, grid, lift53, lift97, tables, types]

const
  LayoutUnsupportedFeatures* = {j2fMultipleTiles, j2fSubsampling, j2fPart2AnnexA}
    ## Pictures that `plan` refuses. A Part 2 wavelet is named by Annex A, whose marker segments
    ## define its filter.
  CoefficientBytes* = 8
    ## Bytes of one coefficient or sample while a tile is decoded: an int64 or a float64.

type
  TileMemory* = object
    ## What decoding one tile allocates for its coefficients and samples. Components are decoded
    ## one after the other, and the samples of all are kept until the tile is written out.
    ## Packet headers, code-block bytes and the block decoder's state are not in it.
    coefficients*: int64 ## The largest `coefficientCount` of a component.
    planes*: int64 ## The sum of `planeCount` over the components.
    column*: int64 ## The largest `columnLength` of a component.
    bytes*: int64 ## All of the above together, in bytes.

  Plan* = object ## A request that was checked against the headers.
    region*: Rect
      ## The wanted part of the image, clipped to it, on the full-size reference grid.
    reduce*: int ## Resolution levels to skip.
    output*: Rect
      ## The region on the reduced reference grid. Empty when the region lies between its points.
    tiles*: TileRange ## The tiles the region touches.
    memory*: TileMemory ## The memory of a tile. All zero when it was not worked out.

  TileComponent* = object ## What a request needs of one tile-component.
    style*: Style
    bounds*: Rect ## The whole tile-component, in its samples.
    resolution*: int ## The highest resolution to decode.
    window*: Rect ## The wanted samples of that resolution, in its coordinates.
    windows*: BandWindows
      ## The coefficients to decode in each band: what the wavelet reaches from `window`.

func windowOf*(tc: TileComponent, r: int, band: SubBand): Rect {.raises: [].} =
  ## Returns the coefficients to decode in one band, in the band's coordinates. Empty for a
  ## resolution that is not decoded and for a band it does not have.
  result = Rect()
  if r in 0 .. tc.resolution:
    for i in 0 ..< tc.windows[r].count:
      if tc.windows[r].bands[i].orientation == band:
        result = tc.windows[r].bands[i].rect

func synthesisWindow*(tc: TileComponent, r: int): Rect {.raises: [].} =
  ## Returns the interleaved samples that the synthesis of resolution `r` works on: the needed
  ## ones and the wavelet's reach around them, in the resolution's coordinates. At resolution
  ## zero it is the window of LL. Empty for a resolution that is not decoded.
  if r == 0:
    result = tc.windowOf(0, LL)
  else:
    # T.800 B-15. HL and LH each hold one half of every bound, rounded up in one of them and
    # down in the other, so their sum is the bound that was split.
    let hl = tc.windowOf(r, HL)
    let lh = tc.windowOf(r, LH)
    result =
      Rect(x0: hl.x0 + lh.x0, y0: hl.y0 + lh.y0, x1: hl.x1 + lh.x1, y1: hl.y1 + lh.y1)

func area(r: Rect, count: var int64): J2kStatus =
  checkedMul(r.x1 - r.x0, r.y1 - r.y0, count)

func coefficientCount*(tc: TileComponent, count: var int64): J2kStatus {.raises: [].} =
  ## Counts the coefficients in all band windows of a component.
  ## Returns `j2LimitReached` beyond int64.
  var total = 0'i64
  result = j2Ok
  for table in tc.windows:
    for i in 0 ..< table.count:
      var size = 0'i64
      result = area(table.bands[i].rect, size)
      if result == j2Ok:
        result = checkedAdd(total, size, total)
      if result != j2Ok:
        return
  count = total

func planeCount*(tc: TileComponent, count: var int64): J2kStatus {.raises: [].} =
  ## Counts the samples of the plane in which a component is rebuilt, one resolution after the
  ## other. Returns `j2LimitReached` beyond int64.
  var largest = 0'i64
  result = j2Ok
  # Around a small window the margins can make a lower resolution the largest.
  for r in 0 .. tc.resolution:
    var size = 0'i64
    result = area(tc.synthesisWindow(r), size)
    if result != j2Ok:
      return
    largest = max(largest, size)
  count = largest

func columnLength*(tc: TileComponent): int64 {.raises: [].} =
  ## Returns the length of the longest column to lift. Rows are lifted where they lie.
  result = 0
  for r in 1 .. tc.resolution:
    let window = tc.synthesisWindow(r)
    result = max(result, window.y1 - window.y0)

func precinctGrid*(
    tc: TileComponent, r: int, precincts: var PrecinctGrid
): J2kStatus {.raises: [].} =
  ## Partitions any resolution of the component, decoded or not: the packets of the others lie
  ## between those that are wanted. A resolution that does not exist returns `j2InvalidRequest`.
  let coding = tc.style.coding
  var bounds: Rect
  result = resolutionRect(tc.bounds, int(coding.levels), r, bounds)
  if result == j2Ok:
    let size = coding.precincts[r]
    result = precinctGrid(bounds, r, int(size.x), int(size.y), precincts)

func precinctsTouched*(
    tc: TileComponent, precincts: PrecinctGrid, r: int, band: SubBand, indices: var Rect
): J2kStatus {.raises: [].} =
  ## Returns the columns and rows of the precincts with coefficients to decode in `band`.
  ## `precincts` is the partition of resolution `r`. Empty when the resolution is not decoded.
  precinctsTouched(precincts, band, tc.windowOf(r, band), indices)

func codeBlocksTouched*(
    tc: TileComponent,
    precincts: PrecinctGrid,
    r: int,
    band: SubBand,
    k: int64,
    blocks: var CodeBlockGrid,
    indices: var Rect,
): J2kStatus {.raises: [].} =
  ## Partitions raster precinct `k` in `band` into `blocks`, and returns the columns and rows of
  ## those to decode. `precincts` is the partition of resolution `r`.
  let coding = tc.style.coding
  result = codeBlockGrid(
    precincts, band, k, int(coding.blockWidth), int(coding.blockHeight), blocks
  )
  if result == j2Ok:
    result = codeBlocksTouched(blocks, tc.windowOf(r, band), indices)

func waveletReach(
    wavelet: Wavelet, reach: var int64, feature: var J2kFeature
): J2kStatus =
  case wavelet
  of wave53:
    reach = Lift53Reach
    result = j2Ok
  of wave97:
    reach = Lift97Reach
    result = j2Ok
  of wavePart2:
    feature = j2fPart2AnnexA
    result = j2UnsupportedFeature

proc tileComponent*(
    plan: Plan,
    canvas: Canvas,
    styles: CodingSet,
    tile, component: int64,
    budget: var Budget,
    tc: var TileComponent,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Works out what the plan needs of one tile-component. `canvas` and `styles` are the ones the
  ## plan was made from. The style is resolved here, which charges its work to `budget`.
  ##
  ## An absent tile or component, or fewer levels than the plan skips, return
  ## `j2InvalidRequest`. A Part 2 wavelet returns `j2UnsupportedFeature` with its name in
  ## `feature`. On failure `tc` is unchanged.
  var part: TileComponent
  var wanted: Rect
  var reach = 0'i64
  result = tileComponentRect(canvas, tile, component, part.bounds)
  if result == j2Ok:
    result = resolve(styles, uint16(tile), uint16(component), budget, part.style)
  if result == j2Ok:
    result = waveletReach(part.style.coding.wavelet, reach, feature)
  if result == j2Ok:
    result = tileWindow(canvas, tile, plan.region, wanted)
  if result == j2Ok:
    # With a spacing of 1 by 1, points of the reference grid are samples of the component.
    # Skipping more levels than there are gives a negative resolution, which grid refuses.
    let levels = int(part.style.coding.levels)
    part.resolution = levels - plan.reduce
    result = resolutionRect(wanted, levels, part.resolution, part.window)
    if result == j2Ok:
      result = bandWindows(
        part.bounds, levels, part.resolution, part.window, reach, part.windows
      )
  if result == j2Ok:
    tc = part

func addComponent(memory: var TileMemory, tc: TileComponent): J2kStatus =
  var coefficients, plane = 0'i64
  result = coefficientCount(tc, coefficients)
  if result == j2Ok:
    result = planeCount(tc, plane)
  if result == j2Ok:
    result = checkedAdd(memory.planes, plane, memory.planes)
  if result == j2Ok:
    memory.coefficients = max(memory.coefficients, coefficients)
    memory.column = max(memory.column, columnLength(tc))

func addUp(memory: var TileMemory): J2kStatus =
  var count = 0'i64
  result = checkedAdd(memory.coefficients, memory.planes, count)
  if result == j2Ok:
    result = checkedAdd(count, memory.column, count)
  if result == j2Ok:
    result = checkedMul(count, CoefficientBytes, memory.bytes)

proc tileMemory(
    plan: Plan,
    canvas: Canvas,
    styles: CodingSet,
    tile: int64,
    budget: var Budget,
    memory: var TileMemory,
    feature: var J2kFeature,
): J2kStatus =
  var total: TileMemory
  result = j2Ok
  for component in 0 ..< canvas.components.len:
    var tc: TileComponent
    result = plan.tileComponent(canvas, styles, tile, component, budget, tc, feature)
    if result == j2Ok:
      result = total.addComponent(tc)
    if result != j2Ok:
      return
  result = total.addUp()
  if result == j2Ok:
    memory = total

func clipRegion(image: Rect, wanted: J2kRect, region: var Rect): J2kStatus =
  let width = image.x1 - image.x0
  let height = image.y1 - image.y0
  if wanted == J2kRect():
    region = image
    result = j2Ok
  elif wanted.x notin 0 ..< width or wanted.y notin 0 ..< height or wanted.width <= 0 or
      wanted.height <= 0:
    result = j2InvalidRequest
  else:
    # The size is cut to the image before it is added, so no sum passes the image's end.
    region = Rect(
      x0: image.x0 + wanted.x,
      y0: image.y0 + wanted.y,
      x1: image.x0 + wanted.x + min(wanted.width, width - wanted.x),
      y1: image.y0 + wanted.y + min(wanted.height, height - wanted.y),
    )
    result = j2Ok

func locate(canvas: Canvas, options: J2kOptions, plan: var Plan): J2kStatus =
  plan.reduce = options.reduce
  result = clipRegion(canvas.image, options.region, plan.region)
  if result == j2Ok:
    # T.800 B-14, seen from the lowest resolution. It refuses reductions outside 0..32.
    result = resolutionRect(plan.region, options.reduce, 0, plan.output)
  if result == j2Ok:
    result = tilesTouched(canvas, plan.region, plan.tiles)

func checkSide(size, value, defaultLimit: int64): J2kStatus =
  let limit = limitInForce(value, defaultLimit)
  if limit < 0:
    result = j2InvalidRequest
  elif size > limit:
    result = j2LimitReached
  else:
    result = j2Ok

func checkSides(image: Rect, options: J2kOptions): J2kStatus =
  result = checkSide(image.x1 - image.x0, options.maxWidth, DefaultMaxWidth)
  if result == j2Ok:
    result = checkSide(image.y1 - image.y0, options.maxHeight, DefaultMaxHeight)

func refusal(canvas: Canvas, feature: var J2kFeature): J2kStatus =
  var used: set[J2kFeature] = {}
  var tiles = 0'i64
  result = tileCount(canvas, tiles)
  if result == j2Ok:
    if tiles > 1:
      used.incl j2fMultipleTiles
    for component in canvas.components:
      if component.dx != 1 or component.dy != 1:
        used.incl j2fSubsampling
    for reason in used * LayoutUnsupportedFeatures:
      feature = reason
      return j2UnsupportedFeature

proc plan*(
    canvas: Canvas,
    styles: CodingSet,
    options: J2kOptions,
    budget: var Budget,
    plan: var Plan,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Checks a request against the headers and charges the memory of a tile, `plan.memory.bytes`,
  ## to `budget`. Whoever allocates it does not charge it again, and releases it at the end.
  ##
  ## Returns, in this order of precedence:
  ## - `j2BadHeader` for a canvas that `validate` refuses.
  ## - `j2InvalidRequest` for an empty or negative region, one outside the image, or a reduction
  ##   outside 0 to 32.
  ## - `j2InvalidRequest` for a negative `maxWidth` or `maxHeight`, `j2LimitReached` for an image
  ##   beyond one of them. The other limits in `options` are those of `budget`.
  ## - `j2UnsupportedFeature` for one of `LayoutUnsupportedFeatures`, named in `feature`.
  ## - `j2BadHeader` for a component whose style does not resolve, `j2InvalidRequest` for one with
  ##   fewer levels than the reduction, `j2UnsupportedFeature` for a Part 2 wavelet.
  ## - `j2LimitReached` for more work or memory than the budget has left.
  ##
  ## `plan` is filled as well on `j2LimitReached` and `j2UnsupportedFeature`, so that the output of
  ## a refused picture can be told. Other failures leave it unchanged. No failure charges memory.
  var wanted: Plan
  result = validate(canvas)
  if result == j2Ok:
    result = locate(canvas, options, wanted)
  if result == j2Ok:
    result = checkSides(canvas.image, options)
    if result == j2Ok:
      result = refusal(canvas, feature)
    if result == j2Ok:
      # What is left has one tile.
      result = wanted.tileMemory(canvas, styles, 0, budget, wanted.memory, feature)
    if result == j2Ok:
      result = budget.charge(costMemory, wanted.memory.bytes)
    if result in {j2Ok, j2LimitReached, j2UnsupportedFeature}:
      plan = wanted
