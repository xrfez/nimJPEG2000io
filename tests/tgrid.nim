## Without grid this test cannot compile. It also fails with any one of the checks for
## SIZ axis, tile count, component count or fields, tile or component index, ordered
## regions, empty crops, valid resolution, or synthesis window and reach bypassed.
## The brute-force checks also fail if synthesis expansion is removed.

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
