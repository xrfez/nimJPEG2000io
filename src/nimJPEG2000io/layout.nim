## Plans a request: the part of each tile-component to decode.
## Nothing is decoded and no sample memory is allocated here. A plan does not grow with the
## picture: it answers for one tile and component at a time, when asked. No memory is counted
## here: a module that allocates counts and charges its own, and the module that runs a tile
## adds the counts up.

import ./[budget, coding, grid, lift53, lift97, sampling, tables, types]

const
  LayoutUnsupportedFeatures* =
    {j2fPpm, j2fPpt, j2fPoc, j2fRgn, j2fPart2AnnexA, j2fPart2AnnexL}
    ## What `tileComponent` refuses. A Part 2 wavelet is named by Annex A, whose marker segments
    ## define its filter. `j2fPpm` and `j2fPpt` are for a tile whose packet headers stand apart from
    ## its packets, `j2fPoc` for one whose packets change their order. The region of
    ## interest of a component is `j2fRgn` when it has a shift, and `j2fPart2AnnexL` when its style
    ## is one of Part 2.

  # What a tile-component is charged beyond the reading of its settings: for all that is worked out
  # and asked of it before a packet is read, so that a unit takes as long there as elsewhere.
  ComponentWork = 200
  LevelWork = 25 ## For each wavelet level it has.

type
  Plan* = object ## A request that was checked against the headers.
    region*: Rect
      ## The wanted part of the image, clipped to it, on the full-size reference grid.
    reduce*: int ## Resolution levels to skip.
    output*: Rect
      ## The region in output pixels: each bound divided by `pixelSpacing` of the canvas and by
      ## 2^reduce, rounded up. Empty when the region lies between two pixels. In a component
      ## spaced wider than the pixels several of them show one sample: `sampling.sampleOf` tells
      ## which, and `TileComponent.window` holds them all.
    image*: Rect
      ## The whole picture in output pixels, of which `output` is a part. What lies before the
      ## first sample of a component depends on it.
    pixelSpacing*: int64
      ## That of the canvas. The spacing of a component divided by it is the number of pixels
      ## that show one sample, along each axis and at every reduction.
    tiles*: TileRange
      ## The smallest rectangle of tiles that holds the points of the region and the samples that
      ## its pixels show. A pixel can show one that stands in another tile than its own.

  TileComponentSampling = object
    tileX, tileY, dx, dy: int64

  TileComponent* = object ## What a request needs of one tile-component.
    style*: Style ## The resolved coding and quantisation of the tile-component.
    bounds*: Rect ## The whole tile-component, in its samples.
    sampling: TileComponentSampling ## Clipped tile origin and component sample spacing.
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

func precinctPositions*(
    tc: TileComponent, r: int, positions: var PrecinctPositions
): J2kStatus {.raises: [].} =
  ## Places the precincts of any resolution of a tile-component from `tileComponent`
  ## on the reference grid. An empty resolution gives a zero record. A resolution that
  ## does not exist returns `j2InvalidRequest`, and a count beyond int64 returns
  ## `j2LimitReached`. On failure `positions` is unchanged.
  var grid: PrecinctGrid
  result = tc.precinctGrid(r, grid)
  if result == j2Ok:
    let shift = int(tc.style.coding.levels) - r
    let s = tc.sampling
    positions =
      grid.referencePositions(s.tileX, s.tileY, s.dx shl shift, s.dy shl shift)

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

func samplesShown(
    plan: Plan, canvas: Canvas, component: int64, shown: var Rect
): J2kStatus =
  ## Returns the samples of the component that the pixels of `plan.output` show, in the whole
  ## picture and at the size that `plan.reduce` leaves. The component is there and valid, and the
  ## reduction from 0 to 32.
  let sampling = canvas.components[int(component)]
  let spacing = plan.pixelSpacing
  # Judged before the division: a hand-built plan can hold any number.
  if spacing < 1 or sampling.dx mod spacing != 0 or sampling.dy mod spacing != 0:
    result = j2InvalidRequest
  else:
    var whole, samples: Rect
    # The first sample of the picture, not that of a tile, is the one that pixels before it
    # repeat. T.800 B-12 and B-14.
    result = componentRect(canvas, component, whole)
    if result == j2Ok:
      # A reduction leaves the same samples whatever the number of levels.
      result = resolutionRect(whole, plan.reduce, 0, samples)
    if result == j2Ok:
      shown = samplesOf(
        plan.output, sampling.dx div spacing, sampling.dy div spacing, samples
      )

func componentGeometry(
    canvas: Canvas, tile, component: int64, tc: var TileComponent
): J2kStatus =
  var tileBounds: Rect
  result = tileRect(canvas, tile, tileBounds)
  if result == j2Ok:
    result = sampleRect(canvas, component, tileBounds, tc.bounds)
    if result == j2Ok:
      let spacing = canvas.components[int(component)]
      tc.sampling = TileComponentSampling(
        tileX: tileBounds.x0, tileY: tileBounds.y0, dx: spacing.dx, dy: spacing.dy
      )

func sampleWindow(
    plan: Plan, canvas: Canvas, component: int64, levels: int, tc: var TileComponent
): J2kStatus =
  ## Fills `tc.window`, from the bounds and the resolution that stand in `tc`.
  var shown, ofTile: Rect
  result = plan.samplesShown(canvas, component, shown)
  if result == j2Ok:
    result = resolutionRect(tc.bounds, levels, tc.resolution, ofTile)
  if result == j2Ok:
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
  ## Works out what the plan needs of one tile-component. `canvas` is the one the plan was
  ## made from, and `styles` are those of its tiles.
  ##
  ## Charges 200 units of work to `budget` before the style is resolved, then what `resolve` takes
  ## and 25 for each wavelet level: a file can have very many tiles and components of a few bytes.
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
  result = componentGeometry(canvas, tile, component, part)
  if result == j2Ok:
    result = budget.charge(costWork, ComponentWork)
  if result == j2Ok:
    result = resolve(styles, uint16(tile), uint16(component), budget, part.style)
  if result == j2Ok:
    # Only the resolved style tells the levels, 32 at most.
    result = budget.charge(costWork, LevelWork * part.style.coding.levels)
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

func widen(region: var Rect, plan: Plan, canvas: Canvas): J2kStatus =
  ## Widens the region to the first sample that the pixels of `plan.output` show of each component.
  ## That is to the left and above, as a pixel repeats a sample before it. Pixels before the
  ## picture's first sample show that one, which can lie to the right of the region or below it.
  result = j2Ok
  for component, sampling in canvas.components:
    var shown: Rect
    if result == j2Ok:
      result = plan.samplesShown(canvas, component, shown)
    if result == j2Ok and shown.x0 < shown.x1 and shown.y0 < shown.y1:
      # The point of a sample of the image, so the product is below 2^32.
      let x = (shown.x0 shl plan.reduce) * sampling.dx
      let y = (shown.y0 shl plan.reduce) * sampling.dy
      region = Rect(
        x0: min(region.x0, x),
        y0: min(region.y0, y),
        x1: max(region.x1, x + 1),
        y1: max(region.y1, y + 1),
      )

func locate(canvas: Canvas, options: J2kOptions, plan: var Plan): J2kStatus =
  ## Works out the region, its pixels and its tiles.
  plan.reduce = options.reduce
  result = clipRegion(canvas.image, options.region, plan.region)
  if result == j2Ok:
    # This refuses reductions outside 0..32.
    result = outputRect(canvas, plan.region, options.reduce, plan.output)
  if result == j2Ok:
    result = outputRect(canvas, canvas.image, options.reduce, plan.image)
  if result == j2Ok:
    plan.pixelSpacing = canvas.pixelSpacing
    var needed = plan.region
    result = needed.widen(plan, canvas)
    if result == j2Ok:
      # A sample lies in the tile of its own point.
      result = tilesTouched(canvas, needed, plan.tiles)

func checkSides(image: Rect, limits: J2kLimits): J2kStatus =
  if image.x1 - image.x0 > limits.maxWidth or image.y1 - image.y0 > limits.maxHeight:
    result = j2LimitReached
  else:
    result = j2Ok

func plan*(
    canvas: Canvas, options: J2kOptions, limits: J2kLimits, plan: var Plan
): J2kStatus {.raises: [].} =
  ## Checks a request against the size, the tiles and the spacings of the picture. `limits` are
  ## those of `options`, from `limitsInForce`. How the tiles are coded is not looked at:
  ## `tileComponent` tells for each whether it can be had, also that it has fewer levels than the
  ## request skips.
  ##
  ## Returns, in this order of precedence:
  ## - `j2BadHeader` for a canvas that `validate` refuses.
  ## - `j2InvalidRequest` for an empty or negative region, one outside the image, or a reduction
  ##   outside 0 to 32.
  ## - `j2LimitReached` for an image beyond `maxWidth` or `maxHeight` of `limits`.
  ##
  ## A region narrower or lower than `pixelSpacing` of the canvas times 2^reduce can hold no pixel:
  ## the status is j2Ok and the output empty. A component with a wider spacing can have no sample
  ## in the whole picture where another has some: the status is j2Ok and its window empty.
  ##
  ## `plan` is filled as well on `j2LimitReached`, so that the output of a refused picture can be
  ## told. Other failures leave it unchanged.
  var wanted: Plan
  result = validate(canvas)
  if result == j2Ok:
    result = locate(canvas, options, wanted)
  if result == j2Ok:
    result = checkSides(canvas.image, limits)
    plan = wanted
