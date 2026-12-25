## Plans a request: the part of each tile-component to decode.
## Nothing is decoded and no sample memory is allocated here. A plan does not grow with the
## picture: it answers for one tile and component at a time, when asked. No memory is counted
## here: a module that allocates counts and charges its own, and the module that runs a tile
## adds the counts up.

import ./[budget, coding, grid, lift53, lift97, sampling, tables, types]

const LayoutUnsupportedFeatures* =
  {j2fMultipleTiles, j2fPpm, j2fPpt, j2fPoc, j2fRgn, j2fPart2AnnexA, j2fPart2AnnexL}
  ## Pictures that `plan` refuses. A Part 2 wavelet is named by Annex A, whose marker segments
  ## define its filter. `j2fPpm` and `j2fPpt` are for a tile whose packet headers stand apart from
  ## its packets, `j2fPoc` for one whose packets change their order. The region of
  ## interest of a component is `j2fRgn` when it has a shift, and `j2fPart2AnnexL` when its style
  ## is one of Part 2.

type
  Plan* = object ## A request that was checked against the headers.
    region*: Rect
      ## The wanted part of the image, clipped to it, on the full-size reference grid.
    reduce*: int ## Resolution levels to skip.
    output*: Rect
      ## The region in output pixels: each bound divided by `pixelSpacing` of the canvas and by
      ## 2^reduce, rounded up. Empty when the region lies between two pixels. In a component
      ## spaced wider than the pixels several of them show one sample: `sampling.sampleOf` tells
      ## which, and `TileComponent.window` holds them all. `pixels.refusal` refuses to write such
      ## a picture.
    pixelSpacing*: int64
      ## That of the canvas. The spacing of a component divided by it is the number of pixels
      ## that show one sample, along each axis and at every reduction.
    tiles*: TileRange ## The tiles the region touches.

  TileComponent* = object ## What a request needs of one tile-component.
    style*: Style ## The resolved coding and quantisation of the tile-component.
    bounds*: Rect ## The whole tile-component, in its samples.
    resolution*: int ## The highest resolution to decode.
    window*: Rect
      ## The samples of that resolution that the pixels of `Plan.output` show, in its coordinates,
      ## as far as they lie in this tile. Each pixel shows the last sample at or before it, on
      ## the output grid, and those before the picture's first sample show that one. So the first
      ## sample can stand left of or above the output. Empty for an empty output, and for a
      ## component without any sample.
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

func styleRefusal(style: Style, feature: var J2kFeature): J2kStatus =
  ## Refuses the packet headers that stand apart, which nothing reads yet, the changes of the
  ## packet order that the packets do not follow, and the regions of interest that no stage undoes.
  ## Every reading of a component's packets starts from its `TileComponent`, so that none gets past
  ## this.
  result = j2UnsupportedFeature
  if style.headers == headersInMain:
    feature = j2fPpm
  elif style.headers == headersInParts:
    feature = j2fPpt
  elif style.hasChanges:
    feature = j2fPoc
  elif style.region.kind == regionPart2:
    feature = j2fPart2AnnexL
  elif style.region.shift != 0:
    feature = j2fRgn
  else:
    result = j2Ok

func sampleWindow(
    plan: Plan, canvas: Canvas, component: int64, levels: int, tc: var TileComponent
): J2kStatus =
  ## Fills `tc.window`, from the bounds and the resolution that stand in `tc`.
  let sampling = canvas.components[int(component)]
  let spacing = plan.pixelSpacing
  # Judged before the division: a hand-built plan can hold any number.
  if spacing < 1 or sampling.dx mod spacing != 0 or sampling.dy mod spacing != 0:
    result = j2InvalidRequest
  else:
    var whole, samples, ofTile: Rect
    # The first sample of the picture, not that of the tile, is the one that pixels before it
    # repeat. T.800 B-12 and B-14.
    result = componentRect(canvas, component, whole)
    if result == j2Ok:
      result = resolutionRect(whole, levels, tc.resolution, samples)
    if result == j2Ok:
      result = resolutionRect(tc.bounds, levels, tc.resolution, ofTile)
    if result == j2Ok:
      let shown = samplesOf(
        plan.output, sampling.dx div spacing, sampling.dy div spacing, samples
      )
      tc.window = clip(shown, ofTile)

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
  ## The window holds the samples that the pixels of `plan.output` show: with k pixels to a
  ## sample along an axis, pixel m shows sample m div k, held within the samples that the
  ## component has in the whole picture at that resolution. A region that starts between two
  ## samples needs the one before it.
  ##
  ## An absent tile or component, fewer levels than the plan skips, or a `plan.pixelSpacing` that
  ## does not divide the component's spacing, return `j2InvalidRequest`. A tile with packet headers
  ## in PPM or PPT or with changes of the packet order, a Part 2 wavelet and a region of interest,
  ## with a shift or of Part 2, return `j2UnsupportedFeature` with the name in `feature`. A bad tile
  ## lattice, a bad spacing or depth of this component and a style that does not resolve return
  ## `j2BadHeader`, a budget without the work to resolve it `j2LimitReached`. On failure `tc` is
  ## unchanged.
  var part: TileComponent
  var reach = 0'i64
  result = tileComponentRect(canvas, tile, component, part.bounds)
  if result == j2Ok:
    result = resolve(styles, uint16(tile), uint16(component), budget, part.style)
  if result == j2Ok:
    result = styleRefusal(part.style, feature)
  if result == j2Ok:
    result = waveletReach(part.style.coding.wavelet, reach, feature)
  if result == j2Ok:
    let levels = int(part.style.coding.levels)
    # Judged before the subtraction, which a hand-built plan could overflow.
    if plan.reduce notin 0 .. levels:
      result = j2InvalidRequest
    else:
      part.resolution = levels - plan.reduce
      result = plan.sampleWindow(canvas, component, levels, part)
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
  ## Asks for each tile-component once, so that the plan refuses what a later query would, and
  ## compares what only all of them together show.
  result = j2Ok
  var transform = ctNone # That of the first component.
  for component in 0 ..< canvas.components.len:
    var tc: TileComponent
    result = plan.tileComponent(canvas, styles, tile, component, budget, tc, feature)
    if result == j2Ok:
      # T.800 G.2 and G.3: the reversible transform goes with the 5/3 wavelet and the
      # irreversible one with the 9/7, so the three it takes resolve to the same transform.
      if component == 0:
        transform = tc.style.transform
      elif component < 3 and tc.style.transform != transform:
        result = j2BadHeader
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
    # This refuses reductions outside 0..32.
    result = outputRect(canvas, plan.region, options.reduce, plan.output)
  if result == j2Ok:
    plan.pixelSpacing = canvas.pixelSpacing
    # This holds every sample that is needed while a picture has one tile. A sample lies in the
    # tile of its own reference point, so with several tiles the first pixels of one can show a
    # sample of the tile to the left or above: decoding them takes the range here from the
    # region widened to the points of the samples in the windows.
    result = tilesTouched(canvas, plan.region, plan.tiles)

func checkSides(image: Rect, limits: J2kLimits): J2kStatus =
  if image.x1 - image.x0 > limits.maxWidth or image.y1 - image.y0 > limits.maxHeight:
    result = j2LimitReached
  else:
    result = j2Ok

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
    limits: J2kLimits,
    budget: var Budget,
    plan: var Plan,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Checks a request against the headers. Resolving the styles charges its work to `budget`; no
  ## memory is charged. `limits` are those of `options`, from `limitsInForce`, and `budget` was
  ## made with them.
  ##
  ## Returns, in this order of precedence:
  ## - `j2BadHeader` for a canvas that `validate` refuses.
  ## - `j2InvalidRequest` for an empty or negative region, one outside the image, or a reduction
  ##   outside 0 to 32.
  ## - `j2LimitReached` for an image beyond `maxWidth` or `maxHeight` of `limits`.
  ## - `j2UnsupportedFeature` for one of `LayoutUnsupportedFeatures`, named in `feature`.
  ## - `j2BadHeader` for a component whose style does not resolve, `j2InvalidRequest` for one with
  ##   fewer levels than the reduction, `j2UnsupportedFeature` for packet headers in PPM or PPT,
  ##   a change of the packet order, a Part 2 wavelet or a region of interest with a shift or of a
  ##   Part 2 style, `j2LimitReached` for more work than the budget has left. Components are
  ##   checked in turn, and the first failure ends the plan.
  ## - `j2BadHeader` for a component transform over two wavelets: the first three components,
  ##   which it takes, need the same one. It is told in the turn of the component that differs.
  ##
  ## A region narrower or lower than `pixelSpacing` of the canvas times 2^reduce can hold no pixel:
  ## the status is j2Ok and the output empty. A component with a wider spacing can have no sample
  ## in the whole picture where another has some: the status is j2Ok and its window empty.
  ##
  ## `plan` is filled as well on `j2LimitReached` and `j2UnsupportedFeature`, so that the output of
  ## a refused picture can be told. Other failures leave it unchanged.
  var wanted: Plan
  result = validate(canvas)
  if result == j2Ok:
    result = locate(canvas, options, wanted)
  if result == j2Ok:
    result = checkSides(canvas.image, limits)
    if result == j2Ok:
      result = refusal(canvas, feature)
    if result == j2Ok:
      # What is left has one tile.
      result = wanted.checkComponents(canvas, styles, 0, budget, feature)
    if result in {j2Ok, j2LimitReached, j2UnsupportedFeature}:
      plan = wanted

proc plan*(
    canvas: Canvas,
    styles: CodingSet,
    options: J2kOptions,
    budget: var Budget,
    plan: var Plan,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## The same with the limits that `options` ask for, for a caller who has not worked them out.
  ## A negative limit is `j2InvalidRequest`, and is told before anything else.
  var limits: J2kLimits
  result = limitsInForce(options, limits)
  if result == j2Ok:
    result = plan(canvas, styles, options, limits, budget, plan, feature)
