## Without grid this test cannot compile. It also fails with any one of the checks for
## SIZ axis, tile count, component count or fields, tile or component index, ordered
## regions, empty crops, valid resolution, or synthesis window and reach bypassed.
## The brute-force checks also fail if synthesis expansion is removed.
## Precinct tests fail with full-size detail cells, skipped empty-grid handling,
## wrapped counts, or bypassed exponent, resolution, band, index or window checks.
## They also fail if a failed precinct lookup overwrites the caller's block grid.
## The test of `sampleRect` was seen to fail with each of its index, ordered, negative and
## component checks removed.
## `pixelSpacings` was seen to fail with only the first component or only the spacing across
## counted, and with the check of a component removed; `outputRects` with the picture left on the
## reference grid, with the reduction left out, and with the check for no spacing removed.
## The sample oracle also fails if the precinct or block lattice starts at the tile.

import std/assertions
import nimJPEG2000io/[grid, tables, types]

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func empty(r: Rect): bool =
  r.x0 == r.x1 or r.y0 == r.y1

func contains(r: Rect, x, y: int64): bool =
  x >= r.x0 and x < r.x1 and y >= r.y0 and y < r.y1

func component(dx, dy: int64): Component =
  Component(dx: dx, dy: dy, precision: 8)

func canvas(image: Rect, tileX, tileY, tileWidth, tileHeight: int64): Canvas =
  Canvas(
    image: image,
    tileX: tileX,
    tileY: tileY,
    tileWidth: tileWidth,
    tileHeight: tileHeight,
    components: @[component(1, 1)],
  )

block standardExample:
  var c = canvas(rect(152, 234, 1432, 954), 0, 0, 396, 297)
  c.components.add component(2, 2)
  doAssert validate(c) == j2Ok
  var count: int64
  doAssert tileCount(c, count) == j2Ok and count == 16, "B.4 tile count"
  var bounds: Rect
  doAssert componentRect(c, 0, bounds) == j2Ok
  doAssert bounds == rect(152, 234, 1432, 954), "B.4 1280 by 720 component"
  doAssert componentRect(c, 1, bounds) == j2Ok
  doAssert bounds == rect(76, 117, 716, 477), "B.4 640 by 360 component"
  doAssert tileRect(c, 0, bounds) == j2Ok and bounds == rect(152, 234, 396, 297)
  doAssert tileRect(c, 15, bounds) == j2Ok and bounds == rect(1188, 891, 1432, 954)
  doAssert tileComponentRect(c, 5, 1, bounds) == j2Ok
  doAssert bounds == rect(198, 149, 396, 297), "B.4 198 by 148 interior"
  doAssert tileComponentRect(c, 9, 1, bounds) == j2Ok
  doAssert bounds == rect(198, 297, 396, 446), "B.4 198 by 149 interior"
  var touched: TileRange
  doAssert tilesTouched(c, rect(396, 297, 1188, 891), touched) == j2Ok
  doAssert touched == TileRange(indices: rect(1, 1, 3, 3), stride: 4)
  doAssert tilesTouched(
    c, rect(low(int64), low(int64), high(int64), high(int64)), touched
  ) == j2Ok
  doAssert touched == TileRange(indices: rect(0, 0, 4, 4), stride: 4)
  doAssert tilesTouched(c, rect(200, 250, 200, 260), touched) == j2Ok and
    touched.indices.empty, "zero-width region inside a tile"

block offsetsAndEmpty:
  var c = canvas(rect(1, 1, 4, 4), 1, 1, 1, 1)
  c.components.add component(2, 3)
  var bounds: Rect
  doAssert tileRect(c, 0, bounds) == j2Ok and bounds == rect(1, 1, 2, 2)
  doAssert tileWindow(c, 0, rect(0, 0, 2, 2), bounds) == j2Ok and
    bounds == rect(1, 1, 2, 2)
  doAssert tileWindow(c, 0, rect(2, 2, 4, 4), bounds) == j2Ok and bounds.empty
  var touched: TileRange
  doAssert tilesTouched(c, rect(2, 1, 2, 4), touched) == j2Ok and touched.indices.empty
  doAssert tilesTouched(c, rect(-3, -3, 1, 1), touched) == j2Ok and touched.indices.empty
  doAssert tileComponentRect(c, 0, 1, bounds) == j2Ok and bounds == rect(1, 1, 1, 1)
  var singleTile = canvas(rect(1, 1, 2, 2), 1, 1, 1, 1)
  singleTile.components[0] = component(2, 3)
  doAssert componentRect(singleTile, 0, bounds) == j2Ok and bounds == rect(1, 1, 1, 1)
  doAssert tileComponentRect(c, 0, 0, bounds) == j2Ok
  var table: BandTable
  doAssert bandTable(bounds, 1, 1, table) == j2Ok
  doAssert table.count == 3
  doAssert table.bands[0] == Band(rect: rect(0, 1, 1, 1), orientation: HL, depth: 1)
  doAssert table.bands[1] == Band(rect: rect(1, 0, 1, 1), orientation: LH, depth: 1)
  doAssert table.bands[2] == Band(rect: rect(0, 0, 1, 1), orientation: HH, depth: 1)
  var windows: BandWindows
  doAssert bandWindows(bounds, 1, 1, bounds, 4, windows) == j2Ok
  doAssert windows[1] == table, "one odd sample comes only from HH"
  doAssert windows[0].bands[0].rect.empty
  doAssert bandWindows(rect(1, 1, 9, 9), 2, 2, rect(4, 2, 4, 8), 4, windows) == j2Ok
  for level in 0 .. 2:
    for i in 0 ..< windows[level].count:
      doAssert windows[level].bands[i].rect.empty, "empty crop has no dependencies"
  doAssert bandWindows(rect(0, 0, 9, 9), 2, 1, rect(1, 1, 2, 2), 0, windows) == j2Ok
  doAssert windows[2].count == 0 and windows[1].bands[2].rect == rect(0, 0, 1, 1)

block limits:
  const edge = (1'i64 shl 32) - 1
  var c = canvas(rect(0, 0, edge, edge), 0, 0, edge, edge)
  c.components = @[Component(dx: 255, dy: 255, precision: 38, signed: true)]
  var bounds: Rect
  var count: int64
  doAssert validate(c) == j2Ok
  doAssert tileCount(c, count) == j2Ok and count == 1
  doAssert tileRect(c, 0, bounds) == j2Ok and bounds == c.image
  doAssert componentRect(c, 0, bounds) == j2Ok and
    bounds == rect(0, 0, 16_843_009, 16_843_009)
  doAssert resolutionRect(c.image, 32, 0, bounds) == j2Ok and bounds == rect(0, 0, 1, 1)
  var table: BandTable
  doAssert bandTable(c.image, 32, 0, table) == j2Ok
  doAssert table.count == 1 and
    table.bands[0] == Band(rect: bounds, orientation: LL, depth: 32)
  doAssert bandTable(c.image, 32, 1, table) == j2Ok
  doAssert table.bands[2] == Band(rect: bounds, orientation: HH, depth: 32)
  var windows: BandWindows
  doAssert bandWindows(
    c.image, 32, 32, rect(edge - 1, edge - 1, edge, edge), high(int64), windows
  ) == j2Ok
  doAssert windows[1] == table and windows[0].bands[0].rect == bounds
  doAssert windows[32].bands[2].rect == rect(0, 0, edge div 2, edge div 2)

  c.image = rect(edge - 1, edge - 1, edge, edge)
  c.tileX = edge - 1
  c.tileY = edge - 1
  doAssert tileCount(c, count) == j2Ok and count == 1
  doAssert tileRect(c, 0, bounds) == j2Ok and bounds == c.image
  c = canvas(rect(0, 0, 255, 257), 0, 0, 1, 1)
  doAssert tileCount(c, count) == j2Ok and count == 65_535,
    "last addressable tile count"
  doAssert tileRect(c, 65_534, bounds) == j2Ok and bounds == rect(254, 256, 255, 257)

block invalidInputs:
  let good = canvas(rect(1, 1, 9, 9), 0, 0, 2, 2)
  var c = good
  c.tileX = 2
  doAssert validate(c) == j2BadHeader, "B-3 tile origin after image origin"
  c.tileX = -1
  doAssert validate(c) == j2BadHeader, "B-3 negative tile origin"
  c = good
  c.tileHeight = 1
  doAssert validate(c) == j2BadHeader, "B-4 first tile misses image"
  c = good
  c.image.x1 = c.image.x0
  doAssert validate(c) == j2BadHeader, "SIZ image extent"
  c.image.x1 = high(int64)
  doAssert validate(c) == j2BadHeader, "SIZ image end"
  c = good
  c.tileHeight = high(int64)
  doAssert validate(c) == j2BadHeader, "SIZ tile size"
  c.tileHeight = 0
  doAssert validate(c) == j2BadHeader, "SIZ zero tile size"
  c = canvas(rect(0, 0, 256, 256), 0, 0, 1, 1)
  var count = -1'i64
  doAssert tileCount(c, count) == j2BadHeader and count == -1, "SOT tile count limit"
  var bounds = rect(5, 6, 7, 8)
  let sentinel = bounds
  doAssert tileRect(c, 0, bounds) == j2BadHeader and bounds == sentinel,
    "invalid tile lattice"
  doAssert componentRect(c, 0, bounds) == j2BadHeader and bounds == sentinel,
    "invalid component lattice"
  var touched = TileRange(indices: sentinel, stride: 9)
  doAssert tilesTouched(c, c.image, touched) == j2BadHeader and
    touched.indices == sentinel, "invalid region lattice"
  c.image = rect(0, 0, 4_294_967_295, 4_294_967_295)
  doAssert validate(c) == j2BadHeader, "tile product would exceed int64"
  c = good
  c.components = @[]
  doAssert validate(c) == j2BadHeader, "SIZ needs a component"
  c.components = newSeq[Component](16_385)
  for i in 0 ..< c.components.len:
    c.components[i] = component(1, 1)
  doAssert validate(c) == j2BadHeader, "SIZ component count limit"
  c = good
  c.components[0].dx = 0
  doAssert componentRect(c, 0, bounds) == j2BadHeader and bounds == sentinel,
    "SIZ horizontal sampling range"
  doAssert validate(c) == j2BadHeader, "validate checks component fields"
  c.components[0].dx = 1
  c.components[0].dy = 256
  doAssert validate(c) == j2BadHeader, "SIZ vertical sampling range"
  c.components[0].dy = 1
  c.components[0].precision = 39
  doAssert validate(c) == j2BadHeader, "SIZ precision range"
  doAssert componentRect(good, -1, bounds) == j2InvalidRequest and bounds == sentinel,
    "negative component index"
  doAssert tileComponentRect(good, 0, 1, bounds) == j2InvalidRequest and
    bounds == sentinel, "component index at length"
  doAssert tileRect(good, -1, bounds) == j2InvalidRequest and bounds == sentinel,
    "negative tile index"
  doAssert tileRect(good, 25, bounds) == j2InvalidRequest and bounds == sentinel,
    "tile index at count"
  doAssert tileComponentRect(good, 25, 0, bounds) == j2InvalidRequest and
    bounds == sentinel, "tile-component index at tile count"
  doAssert tileWindow(good, 25, good.image, bounds) == j2InvalidRequest and
    bounds == sentinel, "tile window index at count"
  doAssert tileRect(c, high(int64), bounds) == j2InvalidRequest
  doAssert tilesTouched(good, rect(2, 1, 1, 3), touched) == j2InvalidRequest,
    "reversed region"
  doAssert tileWindow(good, 0, rect(0, 2, 3, 1), bounds) == j2InvalidRequest,
    "reversed tile crop"
  doAssert resolutionRect(rect(-1, 0, 3, 3), 1, 0, bounds) == j2InvalidRequest,
    "invalid tile-component rectangle"
  doAssert resolutionRect(rect(0, 0, 3, 3), 33, 0, bounds) == j2InvalidRequest,
    "maximum decomposition depth"
  var table = BandTable(count: 1)
  doAssert bandTable(rect(0, 0, 3, 3), 2, 3, table) == j2InvalidRequest and
    table.count == 1, "resolution above decomposition depth"
  doAssert bandTable(rect(0, 0, 3, 3), 2, -1, table) == j2InvalidRequest,
    "negative resolution"
  var windows: BandWindows
  windows[0].count = 1
  doAssert bandWindows(rect(0, 0, 3, 3), -1, 0, rect(1, 1, 2, 2), 2, windows) ==
    j2InvalidRequest and windows[0].count == 1, "invalid synthesis resolution"
  doAssert bandWindows(rect(0, 0, 3, 3), 1, 1, rect(1, 1, 2, 2), -1, windows) ==
    j2InvalidRequest, "negative kernel reach"
  doAssert bandWindows(rect(0, 0, 3, 3), 1, 1, rect(2, 1, 1, 2), 2, windows) ==
    j2InvalidRequest, "reversed synthesis window"

func sourcePoint(b: Band, x, y: int64): tuple[x, y: int64] =
  let step = 1'i64 shl b.depth
  let half = step div 2
  (
    x * step + (if b.orientation in {HL, HH}: half else: 0),
    y * step + (if b.orientation in {LH, HH}: half else: 0),
  )

proc checkPartition(tc: Rect, levels: int) =
  var found: array[19, array[19, int]]
  for r in 0 .. levels:
    var table: BandTable
    doAssert bandTable(tc, levels, r, table) == j2Ok
    doAssert table.count == (if r == 0: 1 else: 3), "bands per resolution"
    for i in 0 ..< table.count:
      let b = table.bands[i]
      doAssert b.orientation == (if r == 0: LL else: [HL, LH, HH][i])
      doAssert b.depth == (if r == 0: levels else: levels - r + 1)
      for y in b.rect.y0 ..< b.rect.y1:
        for x in b.rect.x0 ..< b.rect.x1:
          let p = sourcePoint(b, x, y)
          doAssert tc.contains(p.x, p.y), "band position outside tile-component"
          inc found[int(p.y)][int(p.x)]
  for y in tc.y0 ..< tc.y1:
    for x in tc.x0 ..< tc.x1:
      doAssert found[int(y)][int(x)] == 1,
        "each tile-component position belongs to one band"

func firstLatticeIndex(bound, spacing: int64): int64 =
  while result * spacing < bound:
    inc result

block sampleRects:
  var c = canvas(rect(0, 0, 9, 9), 0, 0, 9, 9)
  c.components = @[component(2, 3)]
  var bounds: Rect
  doAssert sampleRect(c, 0, rect(1, 4, 5, 7), bounds) == j2Ok and
    bounds == rect(1, 2, 3, 3), "T.800 B-12 for any region"
  let sentinel = bounds
  for index in [-1'i64, 1, high(int64)]:
    doAssert sampleRect(c, index, c.image, bounds) == j2InvalidRequest and
      bounds == sentinel, "component index " & $index
  for region in [
    rect(2, 0, 1, 1), rect(0, 2, 1, 1), rect(-1, 0, 1, 1), rect(0, low(int64), 1, 1)
  ]:
    doAssert sampleRect(c, 0, region, bounds) == j2InvalidRequest and bounds == sentinel,
      "reversed or negative region " & $region
  c.components[0].dx = 0
  doAssert sampleRect(c, 0, c.image, bounds) == j2BadHeader and bounds == sentinel,
    "spacing that cannot be divided by"

func spaced(image: Rect, spacings: openArray[(int64, int64)]): Canvas =
  ## One tile whose components have these spacings, across and down.
  result = canvas(image, image.x0, image.y0, image.x1 - image.x0, image.y1 - image.y0)
  result.components = @[]
  for (dx, dy) in spacings:
    result.components.add component(dx, dy)

block pixelSpacings:
  let image = rect(0, 0, 16, 16)
  for (spacings, expected) in {
    @[(1'i64, 1'i64), (2'i64, 2'i64), (2'i64, 2'i64)]: 1'i64,
    @[(2'i64, 2'i64), (2'i64, 2'i64)]: 2,
    @[(2'i64, 2'i64), (4'i64, 4'i64), (4'i64, 4'i64)]: 2,
    @[(4'i64, 4'i64), (4'i64, 4'i64)]: 4,
    @[(2'i64, 1'i64), (2'i64, 1'i64)]: 1, # The shape is kept, not every sample's width.
    @[(4'i64, 4'i64), (4'i64, 6'i64)]: 2,
    @[(6'i64, 6'i64), (10'i64, 10'i64), (15'i64, 15'i64)]: 1, # No two of them give 1.
    @[(255'i64, 255'i64)]: 255,
  }:
    doAssert spaced(image, spacings).pixelSpacing == expected, $spacings
  doAssert spaced(image, []).pixelSpacing == 0, "no components"
  for bad in [0'i64, -2, 256, low(int64), high(int64)]:
    doAssert spaced(image, [(2'i64, 2'i64), (bad, 2'i64)]).pixelSpacing == 0
    doAssert spaced(image, [(2'i64, bad), (2'i64, 2'i64)]).pixelSpacing == 0

block outputRects:
  # The note in T.800 I.5.3.1.1: Xsiz = Ysiz = 1024, XOsiz = 3, YOsiz = 2, and its examples a to d.
  let image = rect(3, 2, 1024, 1024)
  for (spacings, size) in {
    @[(2'i64, 1'i64), (2'i64, 2'i64)]: image, # 1021 by 1022
    @[(2'i64, 4'i64)]: rect(2, 1, 512, 512), # 510 by 511
    @[(4'i64, 4'i64), (4'i64, 4'i64), (4'i64, 4'i64)]: rect(1, 1, 256, 256),
      # 255 by 255
    @[(2'i64, 2'i64), (3'i64, 3'i64), (2'i64, 2'i64)]: image,
  }:
    var bounds: Rect
    doAssert outputRect(spaced(image, spacings), image, 0, bounds) == j2Ok
    doAssert bounds == size, $spacings & " gave " & $bounds
  const edge = (1'i64 shl 32) - 1
  let four = spaced(rect(0, 0, 1017, 1020), [(4'i64, 4'i64)])
  let wide = spaced(rect(0, 0, edge, edge), [(255'i64, 255'i64)])
  var bounds: Rect
  doAssert outputRect(four, four.image, 0, bounds) == j2Ok
  doAssert bounds == rect(0, 0, 255, 255)
  # The position is absolute: points 3 to 9 hold the multiples 4 and 8.
  doAssert outputRect(four, rect(3, 5, 10, 8), 0, bounds) == j2Ok
  doAssert bounds == rect(1, 2, 3, 2), "two columns, and no row between 4 and 8"
  doAssert outputRect(four, four.image, 3, bounds) == j2Ok
  doAssert bounds == rect(0, 0, 32, 32)
  doAssert outputRect(wide, wide.image, 0, bounds) == j2Ok
  doAssert bounds == rect(0, 0, 16_843_009, 16_843_009)
  doAssert outputRect(wide, wide.image, 32, bounds) == j2Ok
  doAssert bounds == rect(0, 0, 1, 1)

  let sentinel = bounds
  for reduce in [-1, 33, high(int), low(int)]:
    doAssert outputRect(four, four.image, reduce, bounds) == j2InvalidRequest and
      bounds == sentinel, "reduction " & $reduce
  for region in [rect(2, 0, 1, 1), rect(-1, 0, 1, 1), rect(0, 0, 1, edge + 1)]:
    doAssert outputRect(four, region, 0, bounds) == j2InvalidRequest and
      bounds == sentinel, "region " & $region
  for none in [spaced(four.image, []), spaced(four.image, [(0'i64, 4'i64)])]:
    doAssert outputRect(none, four.image, 0, bounds) == j2BadHeader and
      bounds == sentinel, "nothing to divide by"

proc checkSampling(region: Rect, dx, dy: int64) =
  var c = canvas(region, region.x0, region.y0, 9, 9)
  c.components[0] = component(dx, dy)
  var tc: Rect
  doAssert tileComponentRect(c, 0, 0, tc) == j2Ok
  doAssert tc ==
    rect(
      firstLatticeIndex(region.x0, dx),
      firstLatticeIndex(region.y0, dy),
      firstLatticeIndex(region.x1, dx),
      firstLatticeIndex(region.y1, dy),
    ), "component bounds match the reference grid lattice"
  for shift in 0 .. 3:
    let spacing = 1'i64 shl shift
    var bounds: Rect
    doAssert resolutionRect(tc, 3, 3 - shift, bounds) == j2Ok
    doAssert bounds ==
      rect(
        firstLatticeIndex(tc.x0, spacing),
        firstLatticeIndex(tc.y0, spacing),
        firstLatticeIndex(tc.x1, spacing),
        firstLatticeIndex(tc.y1, spacing),
      ), "resolution bounds match the component lattice"

block bruteSampling:
  for origin in 0 .. 9:
    for size in 1 .. 9:
      for spacing in 1 .. 9:
        checkSampling(rect(origin, 1, origin + size, 8), spacing, 3)
        checkSampling(rect(1, origin, 8, origin + size), 3, spacing)

block brutePartitions:
  # Exhaust both axes by separability. The other axis has odd origin and mixed parity.
  for origin in 0 .. 9:
    for size in 0 .. 9:
      for levels in 0 .. 3:
        checkPartition(rect(origin, 1, origin + size, 8), levels)
        checkPartition(rect(1, origin, 8, origin + size), levels)

proc checkTileAxis(origin, size, tileSize, tileOrigin: int64) =
  let c = canvas(rect(origin, 1, origin + size, 4), tileOrigin, 1, tileSize, 2)
  var count: int64
  doAssert tileCount(c, count) == j2Ok
  let columns = (origin + size - 1 - tileOrigin) div tileSize + 1
  doAssert count == 2 * columns
  for a in origin - 1 .. origin + size:
    for b in a .. origin + size + 1:
      let region = rect(a, 2, b, 4)
      var touched: TileRange
      doAssert tilesTouched(c, region, touched) == j2Ok and touched.stride == columns
      for t in 0 ..< count:
        let col = t mod columns
        let row = t div columns
        var bounds: Rect
        doAssert tileRect(c, t, bounds) == j2Ok
        var hit = false
        for y in c.image.y0 ..< c.image.y1:
          for x in c.image.x0 ..< c.image.x1:
            let inTile = (x - tileOrigin) div tileSize == col and (y - 1) div 2 == row
            doAssert bounds.contains(x, y) == inTile,
              "tile bounds match reference points"
            hit = hit or (inTile and region.contains(x, y))
        doAssert touched.indices.contains(col, row) == hit,
          "tile selection matches points"

block bruteTiles:
  for origin in 0'i64 .. 9:
    for size in 1'i64 .. 9:
      for tileSize in 1'i64 .. 9:
        for tileOrigin in max(0'i64, origin - tileSize + 1) .. origin:
          checkTileAxis(origin, size, tileSize, tileOrigin)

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

type AxisPoints = set[0 .. 18]

func splitDependencies(
    wanted: AxisPoints, first, stop, reach: int64
): tuple[low, high: AxisPoints] =
  for sample in wanted:
    for offset in -reach .. reach:
      let p = mirror(int64(sample) + offset, first, stop)
      if p mod 2 == 0:
        result.low.incl p div 2
      else:
        result.high.incl p div 2

func hasAxis(r: Rect, p: int64, horizontal: bool): bool =
  if horizontal:
    p >= r.x0 and p < r.x1
  else:
    p >= r.y0 and p < r.y1

proc checkWindows(tc, crop: Rect, levels: int, reach: int64) =
  var windows: BandWindows
  doAssert bandWindows(tc, levels, levels, crop, reach, windows) == j2Ok
  if not crop.empty:
    var xs, ys: AxisPoints
    for x in max(tc.x0, crop.x0) ..< min(tc.x1, crop.x1):
      xs.incl x
    for y in max(tc.y0, crop.y0) ..< min(tc.y1, crop.y1):
      ys.incl y
    for r in countdown(levels, 0):
      var bounds: Rect
      doAssert resolutionRect(tc, levels, r, bounds) == j2Ok
      let table = windows[r]
      if xs == {} or ys == {}:
        for i in 0 ..< table.count:
          doAssert table.bands[i].rect.empty
      else:
        if r == 0:
          for p in 0'i64 .. 18:
            doAssert table.bands[0].rect.hasAxis(p, true) == (p in xs),
              "LL horizontal support"
            doAssert table.bands[0].rect.hasAxis(p, false) == (p in ys),
              "LL vertical support"
        else:
          let x = splitDependencies(xs, bounds.x0, bounds.x1, reach)
          let y = splitDependencies(ys, bounds.y0, bounds.y1, reach)
          for i in 0 ..< table.count:
            let b = table.bands[i]
            let expectedX = if b.orientation in {HL, HH}: x.high else: x.low
            let expectedY = if b.orientation in {LH, HH}: y.high else: y.low
            for p in 0'i64 .. 18:
              doAssert b.rect.hasAxis(p, true) == (p in expectedX),
                "reflected horizontal support"
              doAssert b.rect.hasAxis(p, false) == (p in expectedY),
                "reflected vertical support"
          xs = x.low
          ys = y.low

block bruteDependencies:
  # Enumerate the kernel support at each output coordinate and trace its LL inputs recursively.
  # Swap the axes to exhaust sizes and origins for both high-pass orientations.
  for start in 0'i64 .. 9:
    for size in 1'i64 .. 9:
      let stop = start + size
      for a in start - 1 .. stop:
        for b in a + 1 .. stop + 1:
          for levels in 0 .. 3:
            for reach in [0'i64, 1, 2, 4, 9]:
              checkWindows(rect(start, 1, stop, 8), rect(a, 3, b, 4), levels, reach)
              checkWindows(rect(1, start, 8, stop), rect(3, a, 4, b), levels, reach)

block precinctExample:
  # T.800 J.10.1 and J.10.3, including the two bands with no coefficients.
  let tc = rect(0, 0, 1, 9)
  for r in 0 .. 1:
    var resolution: Rect
    var precincts: PrecinctGrid
    doAssert resolutionRect(tc, 1, r, resolution) == j2Ok
    doAssert precinctGrid(resolution, r, 15, 15, precincts) == j2Ok
    doAssert precincts.size == GridSize(columns: 1, rows: 1, count: 1), "J.10 precinct"
    let bands =
      if r == 0:
        {LL}
      else:
        {HL, LH, HH}
    for band in bands:
      var bounds: Rect
      var blocks: CodeBlockGrid
      doAssert precinctRect(precincts, band, 0, bounds) == j2Ok
      doAssert codeBlockGrid(precincts, band, 0, 6, 6, blocks) == j2Ok
      if band in {LL, LH}:
        let height = if band == LL: 5'i64 else: 4'i64
        doAssert bounds == rect(0, 0, 1, height), "J.10 precinct bounds"
        doAssert blocks.size == GridSize(columns: 1, rows: 1, count: 1), "J.10 block"
        doAssert codeBlockRect(blocks, 0, bounds) == j2Ok
        doAssert bounds == rect(0, 0, 1, height), "J.10 block bounds"
      else:
        doAssert bounds.empty and blocks.size == GridSize(), "J.10 empty band"

block explicitPrecincts:
  var precincts: PrecinctGrid
  var blocks: CodeBlockGrid
  var bounds: Rect
  doAssert precinctGrid(rect(3, 1, 7, 4), 0, 1, 1, precincts) == j2Ok
  doAssert precincts.size == GridSize(columns: 3, rows: 2, count: 6),
    "offset precinct count"
  doAssert precinctRect(precincts, LL, 0, bounds) == j2Ok
  doAssert bounds == rect(3, 1, 4, 2), "tile starts inside precinct"
  doAssert precinctRect(precincts, LL, 4, bounds) == j2Ok
  doAssert bounds == rect(4, 2, 6, 4), "precinct raster order"
  doAssert codeBlockGrid(precincts, LL, 4, 0, 1, blocks) == j2Ok
  doAssert blocks.size == GridSize(columns: 2, rows: 1, count: 2)
  doAssert codeBlockRect(blocks, 1, bounds) == j2Ok
  doAssert bounds == rect(5, 2, 6, 4), "block raster order"

  doAssert precinctGrid(rect(3, 1, 6, 4), 0, 0, 0, precincts) == j2Ok
  doAssert precincts.size == GridSize(columns: 3, rows: 3, count: 9),
    "one-sample precincts"
  doAssert codeBlockGrid(precincts, LL, 8, 10, 2, blocks) == j2Ok
  doAssert blocks.size == GridSize(columns: 1, rows: 1, count: 1)
  doAssert codeBlockRect(blocks, 0, bounds) == j2Ok
  doAssert bounds == rect(5, 3, 6, 4), "one-sample block"

  doAssert precinctGrid(rect(1, 1, 5, 5), 1, 1, 1, precincts) == j2Ok
  doAssert precincts.size == GridSize(columns: 3, rows: 3, count: 9)
  doAssert precinctRect(precincts, HH, 4, bounds) == j2Ok
  doAssert bounds == rect(1, 1, 2, 2), "half-size detail precinct"
  doAssert precinctRect(precincts, HH, 8, bounds) == j2Ok
  doAssert bounds.empty, "lower-right precinct has no HH coefficients"
  doAssert codeBlockGrid(precincts, HH, 8, 6, 6, blocks) == j2Ok
  doAssert blocks.size == GridSize(), "empty precinct has zero blocks"
  doAssert codeBlockRect(blocks, 0, bounds) == j2InvalidRequest,
    "empty precinct has no block"
  doAssert precinctsTouched(precincts, HH, rect(2, 2, 3, 3), bounds) == j2Ok
  doAssert bounds == Rect(), "window over an empty band's precinct"
  doAssert codeBlocksTouched(blocks, rect(0, 0, 3, 3), bounds) == j2Ok
  doAssert bounds == Rect(), "no blocks touched in an empty precinct"

  doAssert precinctGrid(rect(3, 2, 3, 7), 0, 1, 1, precincts) == j2Ok
  doAssert precincts.size == GridSize(), "empty resolution has no precincts"
  doAssert precinctRect(precincts, LL, 0, bounds) == j2InvalidRequest,
    "no precinct at index zero"

block partitionLimits:
  let maxSiz = (1'i64 shl 32) - 1
  let resolution = rect(0, 0, maxSiz, maxSiz)
  var precincts: PrecinctGrid
  var bounds: Rect
  doAssert precinctGrid(resolution, 0, 0, 1, precincts) == j2Ok
  let size =
    GridSize(columns: maxSiz, rows: 1'i64 shl 31, count: maxSiz * (1'i64 shl 31))
  doAssert precincts.size == size, "precinct count above 2^62"
  doAssert precinctRect(precincts, LL, size.count - 1, bounds) == j2Ok
  doAssert bounds == rect(maxSiz - 1, maxSiz - 1, maxSiz, maxSiz),
    "last clipped precinct"
  doAssert precinctsTouched(precincts, LL, bounds, bounds) == j2Ok
  doAssert bounds == rect(maxSiz - 1, size.rows - 1, maxSiz, size.rows),
    "last precinct indices"
  let overflow = precinctGrid(resolution, 0, 0, 0, precincts)
  doAssert overflow == j2LimitReached and precincts.size == size,
    "precinct product overflow"

  doAssert precinctGrid(rect(0, 0, 32768, 32768), 0, 15, 15, precincts) == j2Ok
  var blocks: CodeBlockGrid
  doAssert codeBlockGrid(precincts, LL, 0, 0, 0, blocks) == j2Ok
  let blockCount = 1'i64 shl 30
  doAssert blocks.size == GridSize(columns: 32768, rows: 32768, count: blockCount)
  doAssert codeBlockRect(blocks, blockCount - 1, bounds) == j2Ok
  doAssert bounds == rect(32767, 32767, 32768, 32768), "last block of largest precinct"

block invalidPartitions:
  let resolution = rect(1, 1, 9, 9)
  let sentinel = rect(4, 5, 6, 7)
  var precincts: PrecinctGrid
  var blocks: CodeBlockGrid
  var bounds = sentinel
  doAssert precinctGrid(resolution, 1, 2, 2, precincts) == j2Ok
  let size = precincts.size
  doAssert precinctGrid(rect(-1, 1, 9, 9), 1, 2, 2, precincts) == j2InvalidRequest,
    "invalid partition resolution"
  doAssert precinctGrid(resolution, 33, 2, 2, precincts) == j2InvalidRequest,
    "invalid partition resolution level"
  doAssert precinctGrid(resolution, 1, 0, 2, precincts) == j2InvalidRequest,
    "zero detail PPx"
  doAssert precinctGrid(resolution, 1, 2, 0, precincts) == j2InvalidRequest,
    "zero detail PPy"
  doAssert precinctGrid(resolution, 0, -1, 0, precincts) == j2InvalidRequest,
    "negative PPx"
  doAssert precinctGrid(resolution, 0, 0, 16, precincts) == j2InvalidRequest,
    "oversized PPy"
  doAssert precincts.size == size, "failed precinct initialization preserves output"
  doAssert precinctRect(precincts, LL, 0, bounds) == j2InvalidRequest,
    "LL at detail resolution"
  doAssert precinctRect(precincts, HH, -1, bounds) == j2InvalidRequest,
    "negative precinct index"
  doAssert precinctsTouched(precincts, LL, resolution, bounds) == j2InvalidRequest,
    "LL window at detail resolution"
  let reversed = rect(1, 2, 0, 3)
  doAssert precinctsTouched(precincts, HH, reversed, bounds) == j2InvalidRequest,
    "reversed precinct window"
  doAssert precinctRect(precincts, HH, size.count, bounds) == j2InvalidRequest,
    "out-of-range precinct index"
  doAssert codeBlockGrid(precincts, HH, 0, 1, 0, blocks) == j2Ok
  let blockSize = blocks.size
  doAssert codeBlockGrid(precincts, HH, 0, -1, 0, blocks) == j2InvalidRequest,
    "negative block exponent"
  doAssert codeBlockGrid(precincts, HH, 0, 0, 11, blocks) == j2InvalidRequest,
    "oversized block exponent"
  doAssert codeBlockGrid(precincts, HH, size.count, 0, 0, blocks) == j2InvalidRequest,
    "block grid of absent precinct"
  doAssert blocks.size == blockSize, "failed block initialization preserves output"
  doAssert codeBlockRect(blocks, blockSize.count, bounds) == j2InvalidRequest,
    "out-of-range block index"
  doAssert codeBlocksTouched(blocks, reversed, bounds) == j2InvalidRequest,
    "reversed block window"
  doAssert bounds == sentinel, "failed partition queries preserve output"

func includeIndex(indices: Rect, i, columns: int64): Rect =
  let x = i mod columns
  let y = i div columns
  if indices.empty:
    result = rect(x, y, x + 1, y + 1)
  else:
    result = rect(
      min(indices.x0, x),
      min(indices.y0, y),
      max(indices.x1, x + 1),
      max(indices.y1, y + 1),
    )

func intersects(a, b: Rect): bool =
  max(a.x0, b.x0) < min(a.x1, b.x1) and max(a.y0, b.y0) < min(a.y1, b.y1)

proc checkBlockWindows(
    blocks: CodeBlockGrid, cells: openArray[Rect], windows: openArray[Rect]
) =
  for window in windows:
    var expected, actual: Rect
    for i, cell in cells:
      if cell.intersects(window):
        expected = includeIndex(expected, int64(i), blocks.size.columns)
    doAssert codeBlocksTouched(blocks, window, actual) == j2Ok
    doAssert actual == expected, "exact touched block range"
    for i, cell in cells:
      let k = int64(i)
      doAssert actual.contains(k mod blocks.size.columns, k div blocks.size.columns) ==
        cell.intersects(window), "block range membership"

proc checkBandPartition(
    precincts: PrecinctGrid,
    b: Band,
    r, ppx, ppy, xcb, ycb: int,
    resolution: Rect,
    windows: openArray[Rect],
) =
  let width = 1'i64 shl ppx
  let height = 1'i64 shl ppy
  let firstX = resolution.x0 div width
  let firstY = resolution.y0 div height
  var visits: array[19, array[19, int]]
  var expectedPrecincts = newSeq[Rect](windows.len)
  for k in 0'i64 ..< precincts.size.count:
    var precinct: Rect
    var blocks: CodeBlockGrid
    doAssert precinctRect(precincts, b.orientation, k, precinct) == j2Ok
    doAssert b.rect.x0 <= precinct.x0 and precinct.x1 <= b.rect.x1 and
      b.rect.y0 <= precinct.y0 and precinct.y1 <= b.rect.y1,
      "precinct is clipped to the band"
    doAssert codeBlockGrid(precincts, b.orientation, k, xcb, ycb, blocks) == j2Ok
    let px = firstX + k mod precincts.size.columns
    let py = firstY + k div precincts.size.columns
    for y in b.rect.y0 ..< b.rect.y1:
      for x in b.rect.x0 ..< b.rect.x1:
        let sample =
          if r == 0:
            (x: x, y: y)
          else:
            sourcePoint(b, x, y)
        doAssert precinct.contains(x, y) ==
          (sample.x div width == px and sample.y div height == py),
          "precinct follows the coefficient's position on the resolution grid"
    var cells = newSeq[Rect](int(blocks.size.count))
    for i in 0'i64 ..< blocks.size.count:
      var cell: Rect
      doAssert codeBlockRect(blocks, i, cell) == j2Ok
      doAssert not cell.empty, "listed block has coefficients"
      let blockWidth = 1'i64 shl min(xcb, ppx - int(r > 0))
      let blockHeight = 1'i64 shl min(ycb, ppy - int(r > 0))
      let bx = precinct.x0 div blockWidth + i mod blocks.size.columns
      let by = precinct.y0 div blockHeight + i div blocks.size.columns
      for y in precinct.y0 ..< precinct.y1:
        for x in precinct.x0 ..< precinct.x1:
          doAssert cell.contains(x, y) ==
            (x div blockWidth == bx and y div blockHeight == by),
            "block follows the absolute block lattice"
      for y in cell.y0 ..< cell.y1:
        for x in cell.x0 ..< cell.x1:
          doAssert b.rect.contains(x, y) and precinct.contains(x, y), "block is clipped"
          inc visits[y][x]
      cells[i] = cell
    checkBlockWindows(blocks, cells, windows)
    for i, window in windows:
      if precinct.intersects(window):
        expectedPrecincts[i] =
          includeIndex(expectedPrecincts[i], k, precincts.size.columns)
  for i, window in windows:
    var actual: Rect
    doAssert precinctsTouched(precincts, b.orientation, window, actual) == j2Ok
    doAssert actual == expectedPrecincts[i], "exact touched precinct range"
  for y in b.rect.y0 ..< b.rect.y1:
    for x in b.rect.x0 ..< b.rect.x1:
      doAssert visits[y][x] == 1, "each band coefficient belongs to exactly one block"

proc checkSmallPartitions(
    resolution: Rect, r, ppx, ppy, xcb, ycb: int, horizontal: bool
) =
  var precincts: PrecinctGrid
  var bands: BandTable
  doAssert precinctGrid(resolution, r, ppx, ppy, precincts) == j2Ok
  doAssert bandTable(resolution, r, r, bands) == j2Ok
  let width = 1'i64 shl ppx
  let height = 1'i64 shl ppy
  var columns, rows: int64
  if not resolution.empty:
    for x in resolution.x0 ..< resolution.x1:
      if x == resolution.x0 or x mod width == 0:
        inc columns
    for y in resolution.y0 ..< resolution.y1:
      if y == resolution.y0 or y mod height == 0:
        inc rows
  doAssert precincts.size ==
    GridSize(columns: columns, rows: rows, count: columns * rows),
    "precinct axes against enumerated resolution samples"
  for i in 0 ..< bands.count:
    let b = bands.bands[i]
    let first = if horizontal: b.rect.x0 else: b.rect.y0
    let stop = if horizontal: b.rect.x1 else: b.rect.y1
    var windows = @[rect(low(int64), low(int64), high(int64), high(int64))]
    for a in first - 1 .. stop + 1:
      for z in a .. stop + 1:
        if horizontal:
          windows.add rect(a, b.rect.y0 - 1, z, b.rect.y1)
          windows.add rect(a, b.rect.y0, z, b.rect.y0 + 1)
        else:
          windows.add rect(b.rect.x0 - 1, a, b.rect.x1, z)
          windows.add rect(b.rect.x0, a, b.rect.x0 + 1, z)
    checkBandPartition(precincts, b, r, ppx, ppy, xcb, ycb, resolution, windows)

block brutePrecinctsAndBlocks:
  for origin in 0'i64 .. 9:
    for size in 0'i64 .. 9:
      for r in 0 .. 1:
        for pp in r .. 3:
          for cb in 0 .. 3:
            checkSmallPartitions(
              rect(origin, 1, origin + size, 6), r, pp, 2, cb, 1, true
            )
            checkSmallPartitions(
              rect(1, origin, 6, origin + size), r, 2, pp, 1, cb, false
            )
