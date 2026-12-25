## Plans a request: the part of each tile-component to decode.
## Nothing is decoded and no sample memory is allocated here. A plan does not grow with the
## picture: it answers for one tile and component at a time, when asked. No memory is counted
## here: a module that allocates counts and charges its own, and the module that runs a tile
## adds the counts up.

import ./[budget, coding, grid, lift53, lift97, tables, types]

const LayoutUnsupportedFeatures* = {j2fMultipleTiles, j2fPart2AnnexA}
  ## Pictures that `plan` refuses. A Part 2 wavelet is named by Annex A, whose marker segments
  ## define its filter.

type
  Plan* = object ## A request that was checked against the headers.
    region*: Rect
      ## The wanted part of the image, clipped to it, on the full-size reference grid.
    reduce*: int ## Resolution levels to skip.
    output*: Rect
      ## The region on the reference grid at the reduction. Empty when the region lies between its
      ## points. It is not the number of samples of a component with a wider spacing, which is
      ## its `TileComponent.window`; `pixels.refusal` refuses to write such a picture.
    tiles*: TileRange ## The tiles the region touches.

  TileComponent* = object ## What a request needs of one tile-component.
    style*: Style ## The resolved coding and quantisation of the tile-component.
    bounds*: Rect ## The whole tile-component, in its samples.
    resolution*: int ## The highest resolution to decode.
    window*: Rect
      ## The wanted samples of that resolution, in its coordinates: those that stand on points of
      ## the region. Empty when the component has none there.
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

func precinctGrid*(
    tc: TileComponent, r: int, precincts: var PrecinctGrid
): J2kStatus {.raises: [].} =
  ## Partitions any resolution of the component, decoded or not: the packets of the others lie
  ## between those that are wanted. A resolution that does not exist returns `j2InvalidRequest`,
  ## more precincts than int64 holds `j2LimitReached`.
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

func ceilDiv(value, divisor: int64): int64 =
  # Grid coordinates are nonnegative, and a spacing was found to be in 1..255.
  discard checkedCeilDiv(value, divisor, result)

func samplesIn(region: Rect, component: Component): Rect =
  ## Returns the samples of a component that stand on the reference-grid points of a region.
  ## T.800 B-12, with the region clipped to the tile in place of the tile.
  Rect(
    x0: ceilDiv(region.x0, component.dx),
    y0: ceilDiv(region.y0, component.dy),
    x1: ceilDiv(region.x1, component.dx),
    y1: ceilDiv(region.y1, component.dy),
  )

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
  ## `j2InvalidRequest`. A Part 2 wavelet returns `j2UnsupportedFeature` with the name in
  ## `feature`. A bad tile lattice, a bad spacing or depth of this component and a style that does
  ## not resolve return `j2BadHeader`, a budget without the work to resolve it `j2LimitReached`.
  ## On failure `tc` is unchanged.
  var part: TileComponent
  var wanted: Rect
  var reach = 0'i64
  # This finds a bad spacing, which is divided by below.
  result = tileComponentRect(canvas, tile, component, part.bounds)
  if result == j2Ok:
    result = resolve(styles, uint16(tile), uint16(component), budget, part.style)
  if result == j2Ok:
    result = waveletReach(part.style.coding.wavelet, reach, feature)
  if result == j2Ok:
    result = tileWindow(canvas, tile, plan.region, wanted)
  if result == j2Ok:
    # Skipping more levels than there are gives a negative resolution, which grid refuses.
    let levels = int(part.style.coding.levels)
    part.resolution = levels - plan.reduce
    let samples = samplesIn(wanted, canvas.components[component])
    # T.800 B-14. Rounding up twice gives the samples that are left on points of the region.
    result = resolutionRect(samples, levels, part.resolution, part.window)
    if result == j2Ok:
      result = bandWindows(
        part.bounds, levels, part.resolution, part.window, reach, part.windows
      )
  if result == j2Ok:
    tc = part

proc checkComponents(
    plan: Plan,
    canvas: Canvas,
    styles: CodingSet,
    tile: int64,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Asks for each tile-component once, so that the plan refuses what a later query would.
  result = j2Ok
  for component in 0 ..< canvas.components.len:
    var tc: TileComponent
    result = plan.tileComponent(canvas, styles, tile, component, budget, tc, feature)
    if result != j2Ok:
      return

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
  var tiles = 0'i64
  result = tileCount(canvas, tiles)
  if result == j2Ok:
    if tiles > 1:
      feature = j2fMultipleTiles
      result = j2UnsupportedFeature

proc plan*(
    canvas: Canvas,
    styles: CodingSet,
    options: J2kOptions,
    budget: var Budget,
    plan: var Plan,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Checks a request against the headers. Resolving the styles charges its work to `budget`; no
  ## memory is charged.
  ##
  ## Returns, in this order of precedence:
  ## - `j2BadHeader` for a canvas that `validate` refuses.
  ## - `j2InvalidRequest` for an empty or negative region, one outside the image, or a reduction
  ##   outside 0 to 32.
  ## - `j2InvalidRequest` for a negative `maxWidth` or `maxHeight`, `j2LimitReached` for an image
  ##   beyond one of them. The other limits in `options` are those of `budget`.
  ## - `j2UnsupportedFeature` for one of `LayoutUnsupportedFeatures`, named in `feature`.
  ## - `j2BadHeader` for a component whose style does not resolve, `j2InvalidRequest` for one with
  ##   fewer levels than the reduction, `j2UnsupportedFeature` for a Part 2 wavelet,
  ##   `j2LimitReached` for more work than the budget has left. Components are checked in turn,
  ##   and the first failure ends the plan.
  ##
  ## With a reduction, a region narrower or lower than 2^reduce can hold no sample: the status is
  ## j2Ok and the output empty. A component with a wider spacing can have no sample in a region
  ## where another has some: the status is j2Ok and its window empty.
  ##
  ## `plan` is filled as well on `j2LimitReached` and `j2UnsupportedFeature`, so that the output of
  ## a refused picture can be told. Other failures leave it unchanged.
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
      result = wanted.checkComponents(canvas, styles, 0, budget, feature)
    if result in {j2Ok, j2LimitReached, j2UnsupportedFeature}:
      plan = wanted
