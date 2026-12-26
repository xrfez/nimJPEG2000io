## Maps the JPEG 2000 reference grid to tiles and components, and partitions resolutions and bands.
## Geometry queries leave their output arguments unchanged on failure.

from std/math import gcd
import ./[budget, tables, types]

const
  MaxCoordinate = (1'i64 shl 32) - 1
  MaxTiles = 65_535'i64
  MaxComponents = 16_384
  MaxDecompositionLevels* = 32 ## T.800 Table A.15 limit for Part 1.

type
  Rect* = object ## Half-open bounds in the coordinate system of the operation.
    x0*, y0*, x1*, y1*: int64

  Component* = object ## SIZ component parameters.
    dx*, dy*: int64 ## Sample spacing on the reference grid.
    precision*: int64 ## Sample precision in bits, including the sign bit if present.
    signed*: bool ## Sign bit of the SIZ component field (Ssiz).

  Canvas* = object ## Image bounds, tile lattice and components signalled by SIZ.
    image*: Rect
    tileX*, tileY*: int64 ## Origin of the first tile.
    tileWidth*, tileHeight*: int64 ## Nominal tile size before clipping to the image.
    components*: seq[Component] ## In codestream order.

  TileRange* = object ## A half-open rectangle of tile indices in the tile lattice.
    indices*: Rect
    stride*: int64 ## Raster tile index at (x, y) is y * stride + x.

  Band* = object ## Bounds in the band's own coordinate system.
    rect*: Rect
    orientation*: SubBand
    depth*: int ## Decomposition level measured from the full tile-component.

  BandTable* = object
    ## The first `count` entries in codestream order, including empty bands.
    count*: int
    bands*: array[3, Band]

  BandWindows* = array[0 .. MaxDecompositionLevels, BandTable]
    ## Needed band bounds, indexed by resolution. Unneeded higher resolutions have count zero.

  GridSize* = object ## Dimensions and total count of a raster partition.
    columns*, rows*, count*: int64

  Partition = object
    firstX, firstY: int64
    width, height: int64
    size: GridSize

  PrecinctGrid* = object ## Precinct partition of a tile-component resolution.
    resolution: Rect
    bandShift: int
    cells: Partition

  TileComponentSampling* = object
    ## A tile-component's placement on the full-size reference grid.
    tileX*, tileY*: int64 ## Image-clipped start of the tile.
    dx*, dy*: int64 ## Sample spacing from SIZ along each axis.

  PrecinctPositions* = object
    ## The raster of packet positions of one tile-component resolution.
    x*, y*: int64 ## First position in reference-grid coordinates.
    stepX*, stepY*: int64 ## Spacing of the regular positions in reference-grid points.
    size*: GridSize
      ## Columns, rows and count, in the same raster order as the precincts.

  CodeBlockGrid* = object ## Code-block partition of one precinct in one band.
    bounds: Rect
    cells: Partition

func ordered(r: Rect): bool =
  r.x0 <= r.x1 and r.y0 <= r.y1

func empty(r: Rect): bool =
  r.x0 == r.x1 or r.y0 == r.y1

func clip*(r, bounds: Rect): Rect {.raises: [].} =
  ## Returns the part of `r` inside `bounds`, whose own bounds are ordered. Without a common part it
  ## is empty and stands at the edge of `bounds`.
  Rect(
    x0: clamp(r.x0, bounds.x0, bounds.x1),
    y0: clamp(r.y0, bounds.y0, bounds.y1),
    x1: clamp(r.x1, bounds.x0, bounds.x1),
    y1: clamp(r.y1, bounds.y0, bounds.y1),
  )

func ceilDiv(value, divisor: int64): int64 =
  # Grid coordinates are nonnegative and divisors have already been bounded.
  discard checkedCeilDiv(value, divisor, result)

func validAxis(first, stop, origin, size: int64): bool =
  # T.800 Table A.9 and B-3 bound the offsets before the subtraction for B-4.
  0 <= origin and origin <= first and first < stop and stop <= MaxCoordinate and 0 < size and
    size <= MaxCoordinate and size > first - origin

func gridSize(c: Canvas, columns, rows: var int64): J2kStatus =
  if not (
    validAxis(c.image.x0, c.image.x1, c.tileX, c.tileWidth) and
    validAxis(c.image.y0, c.image.y1, c.tileY, c.tileHeight)
  ):
    result = j2BadHeader
  else:
    # T.800 B-5. Each difference is positive and at most 2^32 - 1.
    columns = ceilDiv(c.image.x1 - c.tileX, c.tileWidth)
    rows = ceilDiv(c.image.y1 - c.tileY, c.tileHeight)
    # T.800 Table A.5. Isot 65534 is the last tile index. Check before multiplying.
    if rows > MaxTiles div columns:
      result = j2BadHeader
    else:
      result = j2Ok

func validComponent(c: Component): bool =
  # T.800 Tables A.9 and A.11.
  c.dx in 1 .. 255 and c.dy in 1 .. 255 and c.precision in 1 .. 38

func validate*(c: Canvas): J2kStatus {.raises: [].} =
  ## Validates SIZ geometry, component fields and the raster tile count.
  ## Values outside the codestream's bounds return `j2BadHeader`.
  var columns, rows: int64
  result = gridSize(c, columns, rows)
  if result == j2Ok:
    if c.components.len notin 1 .. MaxComponents:
      result = j2BadHeader
    else:
      for component in c.components:
        if not validComponent(component):
          return j2BadHeader

func tileCount*(c: Canvas, count: var int64): J2kStatus {.raises: [].} =
  ## Returns the tile count of a valid image and tile lattice.
  var columns, rows: int64
  result = gridSize(c, columns, rows)
  if result == j2Ok:
    count = columns * rows

func tileRect*(c: Canvas, tile: int64, bounds: var Rect): J2kStatus {.raises: [].} =
  ## Returns the image-clipped bounds of a raster tile on the reference grid.
  ## An out-of-range tile returns `j2InvalidRequest`.
  var columns, rows: int64
  result = gridSize(c, columns, rows)
  if result == j2Ok:
    if tile < 0 or tile >= columns * rows:
      result = j2InvalidRequest
    else:
      # T.800 B-6 to B-10. A tile starts below the image end (at most 2^32 - 1).
      # Its unclipped end adds one size of at most 2^32 - 1.
      let x = c.tileX + (tile mod columns) * c.tileWidth
      let y = c.tileY + (tile div columns) * c.tileHeight
      bounds = Rect(
        x0: max(x, c.image.x0),
        y0: max(y, c.image.y0),
        x1: min(x + c.tileWidth, c.image.x1),
        y1: min(y + c.tileHeight, c.image.y1),
      )

func tilesTouched*(
    c: Canvas, region: Rect, tiles: var TileRange
): J2kStatus {.raises: [].} =
  ## Returns the tile indices touched by an absolute reference-grid region.
  ## A region outside the image or with no area returns an empty range.
  ## Reversed region bounds return `j2InvalidRequest`.
  if not region.ordered:
    result = j2InvalidRequest
  else:
    var columns, rows: int64
    result = gridSize(c, columns, rows)
    if result == j2Ok:
      let window = clip(region, c.image)
      tiles = TileRange(stride: columns)
      if not window.empty:
        # After clipping, each difference from the lattice origin is in 0..2^32 - 1.
        tiles.indices = Rect(
          x0: (window.x0 - c.tileX) div c.tileWidth,
          y0: (window.y0 - c.tileY) div c.tileHeight,
          x1: ceilDiv(window.x1 - c.tileX, c.tileWidth),
          y1: ceilDiv(window.y1 - c.tileY, c.tileHeight),
        )

func divideRect(r: Rect, dx, dy: int64): Rect =
  Rect(
    x0: ceilDiv(r.x0, dx),
    y0: ceilDiv(r.y0, dy),
    x1: ceilDiv(r.x1, dx),
    y1: ceilDiv(r.y1, dy),
  )

func sampleRect*(
    c: Canvas, component: int64, region: Rect, bounds: var Rect
): J2kStatus {.raises: [].} =
  ## Returns the samples of a component that stand on the reference-grid points of `region`.
  ## An out-of-range component and reversed or negative region bounds return `j2InvalidRequest`,
  ## a bad spacing or depth of the component `j2BadHeader`. On failure `bounds` is unchanged.
  if component < 0 or component >= int64(c.components.len) or not region.ordered or
      region.x0 < 0 or region.y0 < 0:
    result = j2InvalidRequest
  else:
    let sampling = c.components[int(component)]
    if not validComponent(sampling):
      result = j2BadHeader
    else:
      # T.800 B-1 and B-12. Divide each bounded coordinate by a spacing in 1..255.
      bounds = divideRect(region, sampling.dx, sampling.dy)
      result = j2Ok

func componentRect*(
    c: Canvas, component: int64, bounds: var Rect
): J2kStatus {.raises: [].} =
  ## Returns the entire image's bounds in a component's sample coordinates.
  ## An out-of-range component returns `j2InvalidRequest`.
  var columns, rows: int64
  result = gridSize(c, columns, rows)
  if result == j2Ok:
    result = sampleRect(c, component, c.image, bounds)

func tileComponentRect*(
    c: Canvas, tile, component: int64, bounds: var Rect
): J2kStatus {.raises: [].} =
  ## Returns the tile's bounds in a component's sample coordinates, which may be empty.
  ## Out-of-range tiles and components return `j2InvalidRequest`.
  var tileBounds: Rect
  result = tileRect(c, tile, tileBounds)
  if result == j2Ok:
    result = sampleRect(c, component, tileBounds, bounds)

func validResolution(tc: Rect, levels, r: int): bool =
  tc.ordered and tc.x0 >= 0 and tc.y0 >= 0 and tc.x1 <= MaxCoordinate and
    tc.y1 <= MaxCoordinate and 0 <= r and r <= levels and
    levels <= MaxDecompositionLevels

func reduced(tc: Rect, shift: int): Rect =
  # T.800 B-14. Shift is in 0..32. The divisor and each bound fit in int64.
  let step = 1'i64 shl shift
  divideRect(tc, step, step)

func resolutionRect*(
    tc: Rect, levels, r: int, bounds: var Rect
): J2kStatus {.raises: [].} =
  ## Returns the tile-component's bounds at resolution `r` in 0..`levels`.
  ## Invalid tile-component bounds or levels return `j2InvalidRequest`.
  if not validResolution(tc, levels, r):
    result = j2InvalidRequest
  else:
    bounds = reduced(tc, levels - r)
    result = j2Ok

func pixelSpacing*(c: Canvas): int64 {.raises: [].} =
  ## Returns the reference-grid points from one output pixel to the next at full size, along both
  ## axes: the greatest common divisor of all spacings of all components, also of one that no
  ## channel uses (T.800 I.5.3.1.1). At most 255. Zero without components, and when `validate`
  ## refuses one of them.
  result = 0
  for component in c.components:
    if not validComponent(component):
      return 0
    result = gcd(result, gcd(component.dx, component.dy))

func outputRect*(
    c: Canvas, region: Rect, reduce: int, bounds: var Rect
): J2kStatus {.raises: [].} =
  ## Returns the output pixels that stand on the reference-grid points of `region`: at full size
  ## one on each multiple of `pixelSpacing`, and each step of `reduce` leaves every second one.
  ## Empty for a region between them.
  ##
  ## Reversed, negative or too large region bounds and a reduction outside 0 to 32 return
  ## `j2InvalidRequest`, a canvas without a `pixelSpacing` `j2BadHeader`. On failure `bounds` is
  ## unchanged.
  let spacing = c.pixelSpacing
  var points: Rect
  # T.800 B-14, seen from the lowest resolution.
  result = resolutionRect(region, reduce, 0, points)
  if result == j2Ok:
    if spacing == 0:
      result = j2BadHeader
    else:
      # T.800 I-1 and I-2. Rounding up twice gives what one division by the product gives.
      bounds = divideRect(points, spacing, spacing)

func half(value: int64, highPass: bool): int64 =
  # T.800 B-15 and Table B.1. On the B-14 grid, ceil((v - 1) / 2) is v div 2.
  # For the low pass, adding one to v (at most 2^32 - 1) is safe.
  (value + int64(not highPass)) div 2

func split(r: Rect, highX, highY: bool): Rect =
  Rect(
    x0: half(r.x0, highX),
    y0: half(r.y0, highY),
    x1: half(r.x1, highX),
    y1: half(r.y1, highY),
  )

func lowBand(bounds: Rect, depth: int): BandTable =
  result.count = 1
  result.bands[0] = Band(rect: bounds, orientation: LL, depth: depth)

func detailBands(bounds: Rect, depth: int): BandTable =
  BandTable(
    count: 3,
    bands: [
      Band(rect: split(bounds, true, false), orientation: HL, depth: depth),
      Band(rect: split(bounds, false, true), orientation: LH, depth: depth),
      Band(rect: split(bounds, true, true), orientation: HH, depth: depth),
    ],
  )

func bandTable*(
    tc: Rect, levels, r: int, bands: var BandTable
): J2kStatus {.raises: [].} =
  ## Returns LL at resolution zero or HL, LH and HH at a higher resolution.
  var bounds: Rect
  result = resolutionRect(tc, levels, r, bounds)
  if result == j2Ok:
    if r == 0:
      bands = lowBand(bounds, levels)
    else:
      bands = detailBands(bounds, levels - r + 1)

func support(window, bounds: Rect, reach: int64): Rect =
  result = window
  if not window.empty:
    # T.800 F.3.7. The expanded interval contains the in-tile window. If it extends
    # past an edge, the symmetric reach on the other side already includes every
    # reflected point, even when the expansion covers the entire tile axis.
    # Limit the reach to the in-tile margins before arithmetic, even at high(int64).
    result = Rect(
      x0: window.x0 - min(reach, window.x0 - bounds.x0),
      y0: window.y0 - min(reach, window.y0 - bounds.y0),
      x1: window.x1 + min(reach, bounds.x1 - window.x1),
      y1: window.y1 + min(reach, bounds.y1 - window.y1),
    )

func bandWindows*(
    tc: Rect, levels, r: int, window: Rect, reach: int64, windows: var BandWindows
): J2kStatus {.raises: [].} =
  ## Back-projects a window in resolution `r` through all its synthesis levels.
  ## Reach is the nonnegative number of samples on each side per axis and per level.
  ## The request is clipped to the tile resolution. Only tile edges reflect support.
  ## Reversed window bounds, negative reach and invalid resolution inputs return
  ## `j2InvalidRequest`.
  var bounds: Rect
  result = resolutionRect(tc, levels, r, bounds)
  if result == j2Ok:
    if not window.ordered or reach < 0:
      result = j2InvalidRequest
    else:
      windows = default(BandWindows)
      var needed = clip(window, bounds)
      for level in countdown(r, 1):
        let expanded = support(needed, bounds, reach)
        windows[level] = detailBands(expanded, levels - level + 1)
        needed = split(expanded, false, false)
        bounds = split(bounds, false, false)
      windows[0] = lowBand(needed, levels)

func size*(grid: PrecinctGrid | CodeBlockGrid): GridSize {.inline, raises: [].} =
  ## Returns the raster dimensions and count. An empty partition has both axes zero.
  grid.cells.size

func cellIndices(
    bounds: Rect, width, height: int64, firstX = 0'i64, firstY = 0'i64
): Rect =
  # T.800 B-16 and B.7. The first cell can start before the first sample.
  if not bounds.empty:
    result = Rect(
      x0: bounds.x0 div width - firstX,
      y0: bounds.y0 div height - firstY,
      x1: ceilDiv(bounds.x1, width) - firstX,
      y1: ceilDiv(bounds.y1, height) - firstY,
    )
  else:
    result = Rect()

func partition(bounds: Rect, width, height: int64): Partition =
  let indices = cellIndices(bounds, width, height)
  Partition(
    firstX: indices.x0,
    firstY: indices.y0,
    width: width,
    height: height,
    size: GridSize(columns: indices.x1 - indices.x0, rows: indices.y1 - indices.y0),
  )

func precinctGrid*(
    resolution: Rect, r, ppx, ppy: int, precincts: var PrecinctGrid
): J2kStatus {.raises: [].} =
  ## Partitions resolution bounds from `resolutionRect` using actual precinct exponents.
  ## Exponents are 0..15 at resolution zero and 1..15 at higher resolutions.
  ## Invalid bounds, levels or exponents return `j2InvalidRequest`. A count beyond
  ## int64 returns `j2LimitReached`. An empty resolution has zero precincts.
  let bandShift = int(r > 0)
  if not validResolution(resolution, MaxDecompositionLevels, r):
    result = j2InvalidRequest
  elif ppx notin bandShift .. 15 or ppy notin bandShift .. 15:
    result = j2InvalidRequest
  else:
    var cells = partition(resolution, 1'i64 shl ppx, 1'i64 shl ppy)
    result = checkedMul(cells.size.columns, cells.size.rows, cells.size.count)
    if result == j2Ok:
      # T.800 B.6 and B.7. Detail precinct edges are even on the resolution
      # grid, so both coefficient parities map them to the same band lattice.
      cells.width = cells.width shr bandShift
      cells.height = cells.height shr bandShift
      precincts =
        PrecinctGrid(resolution: resolution, bandShift: bandShift, cells: cells)

func validPositionAxis(
    tileStart, sampleStep, samplesPerCell, firstSample, pastSample: int64
): bool =
  # T.800 B-12 and B-14. The resolution must be obtainable from a nonempty tile axis.
  # The end check also rejects a default grid before dividing by its cell width.
  if firstSample != ceilDiv(tileStart, sampleStep) or
      pastSample < ceilDiv(tileStart + 1, sampleStep):
    result = false
  else:
    let last = (pastSample - 1) div samplesPerCell
    let limit = MaxCoordinate div (sampleStep * samplesPerCell)
    # The last index bounds the first in a nonempty resolution. Test before scaling.
    # In the final possible precinct, the resolution can extend only as far as SIZ allows.
    result =
      last <= limit and
      (last != limit or pastSample <= ceilDiv(MaxCoordinate, sampleStep))

func precinctPositions*(
    grid: PrecinctGrid,
    sampling: TileComponentSampling,
    shift: int,
    positions: var PrecinctPositions,
): J2kStatus {.raises: [].} =
  ## Places the precincts of a resolution on the reference grid in constant time.
  ## `shift` is the component's decomposition level count minus the resolution index.
  ## After the first position on an axis, each position is the next multiple of its step.
  ## An empty resolution gives a zero record. Invalid or incompatible geometry returns
  ## `j2InvalidRequest` and leaves `positions` unchanged.
  let cells = grid.cells
  if shift notin 0 .. (MaxDecompositionLevels - grid.bandShift) or
      sampling.dx notin 1 .. 255 or sampling.dy notin 1 .. 255 or
      sampling.tileX notin 0 ..< MaxCoordinate or
      sampling.tileY notin 0 ..< MaxCoordinate:
    result = j2InvalidRequest
  else:
    let
      bounds = grid.resolution
      ux = sampling.dx shl shift
      uy = sampling.dy shl shift
      qx = cells.width shl grid.bandShift
      qy = cells.height shl grid.bandShift
    if not (
      validPositionAxis(sampling.tileX, ux, qx, bounds.x0, bounds.x1) and
      validPositionAxis(sampling.tileY, uy, qy, bounds.y0, bounds.y1)
    ):
      result = j2InvalidRequest
    elif cells.size.count == 0:
      positions = PrecinctPositions()
      result = j2Ok
    else:
      # T.800 B.12.1.3 to B.12.1.5. A precinct crossing the tile edge starts at the
      # tile origin. Otherwise its first position is the regular precinct boundary.
      let stepX = ux * qx
      let stepY = uy * qy
      positions = PrecinctPositions(
        x: max(sampling.tileX, cells.firstX * stepX),
        y: max(sampling.tileY, cells.firstY * stepY),
        stepX: stepX,
        stepY: stepY,
        size: cells.size,
      )
      result = j2Ok

func cellRect(cells: Partition, i: int64, bounds: Rect, cell: var Rect): J2kStatus =
  if i < 0 or i >= cells.size.count:
    result = j2InvalidRequest
  else:
    # Lattice coordinates are bounded by a SIZ coordinate plus one cell (at
    # most 32768). An in-range index also implies a nonzero column count.
    let x = (cells.firstX + i mod cells.size.columns) * cells.width
    let y = (cells.firstY + i div cells.size.columns) * cells.height
    cell = clip(Rect(x0: x, y0: y, x1: x + cells.width, y1: y + cells.height), bounds)
    result = j2Ok

func validBand(precincts: PrecinctGrid, band: SubBand): bool =
  (band == LL) == (precincts.bandShift == 0)

func bandBounds(precincts: PrecinctGrid, band: SubBand): Rect =
  if band == LL:
    result = precincts.resolution
  else:
    result = split(precincts.resolution, band in {HL, HH}, band in {LH, HH})

func precinctRect*(
    precincts: PrecinctGrid, band: SubBand, k: int64, bounds: var Rect
): J2kStatus {.raises: [].} =
  ## Returns raster precinct `k` clipped to `band`, in the band's coordinates.
  ## An existing precinct can have empty bounds. An absent index, or a band
  ## unavailable at this resolution, returns `j2InvalidRequest`.
  if validBand(precincts, band):
    result = cellRect(precincts.cells, k, bandBounds(precincts, band), bounds)
  else:
    result = j2InvalidRequest

func codeBlockGrid*(
    precincts: PrecinctGrid,
    band: SubBand,
    k: int64,
    xcb, ycb: int,
    blocks: var CodeBlockGrid,
): J2kStatus {.raises: [].} =
  ## Partitions raster precinct `k` in `band`. Supply nominal block exponents
  ## directly (0..10 per axis). Effective sizes are capped by the precinct.
  ## An existing precinct with no coefficients yields zero blocks. An invalid
  ## band, precinct index or exponent returns `j2InvalidRequest`.
  if xcb notin 0 .. 10 or ycb notin 0 .. 10:
    result = j2InvalidRequest
  else:
    var bounds: Rect
    result = precinctRect(precincts, band, k, bounds)
    if result == j2Ok:
      # T.800 B-17 and B-18. Each cell size is a power of two. Taking the
      # minimum of the sizes is equivalent to taking the minimum exponent.
      let width = min(1'i64 shl xcb, precincts.cells.width)
      let height = min(1'i64 shl ycb, precincts.cells.height)
      var cells = partition(bounds, width, height)
      # The precinct spans at most 32768 coefficients on each axis.
      cells.size.count = cells.size.columns * cells.size.rows
      blocks = CodeBlockGrid(bounds: bounds, cells: cells)

func codeBlockRect*(
    blocks: CodeBlockGrid, i: int64, bounds: var Rect
): J2kStatus {.raises: [].} =
  ## Returns raster block `i` clipped to the band and precinct, in band coordinates.
  ## An absent block index returns `j2InvalidRequest`.
  cellRect(blocks.cells, i, blocks.bounds, bounds)

func touched(cells: Partition, bounds, window: Rect, indices: var Rect): J2kStatus =
  if window.ordered:
    indices = cellIndices(
      clip(window, bounds), cells.width, cells.height, cells.firstX, cells.firstY
    )
    result = j2Ok
  else:
    result = j2InvalidRequest

func precinctsTouched*(
    precincts: PrecinctGrid, band: SubBand, window: Rect, indices: var Rect
): J2kStatus {.raises: [].} =
  ## Returns the half-open range of local precinct columns and rows that contain
  ## coefficients in the band-coordinate window. Raster stride is `size.columns`.
  ## Empty overlap yields a zero rectangle. A reversed window or unavailable
  ## band returns `j2InvalidRequest`.
  if validBand(precincts, band):
    result = touched(precincts.cells, bandBounds(precincts, band), window, indices)
  else:
    result = j2InvalidRequest

func codeBlocksTouched*(
    blocks: CodeBlockGrid, window: Rect, indices: var Rect
): J2kStatus {.raises: [].} =
  ## Returns the half-open range of local block columns and rows touched by the
  ## band-coordinate window. Raster stride is `size.columns`. Empty overlap
  ## yields a zero rectangle. A reversed window returns `j2InvalidRequest`.
  touched(blocks.cells, blocks.bounds, window, indices)
