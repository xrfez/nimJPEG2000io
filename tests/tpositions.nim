## Checks the reference-grid positions of the packets of one tile-component resolution.
## Without the position API this file does not compile. It fails with either first-position
## rule reversed on either axis, either detail cell left halved, or the resolution shift
## or component's own level count ignored. The empty-resolution test fails when the zero record is
## skipped. The resolution test fails when the upper resolution bound is removed or when a
## failed lookup overwrites positions.

import std/[assertions, random]
import nimJPEG2000io/[budget, coding, grid, layout, tables, tile, types]

const MaxCoordinate = (1'i64 shl 32) - 1

type Point = tuple[x, y: int64]

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func ceilSample(position, spacing: int64): int64 =
  (position + spacing - 1) div spacing

func at(positions: PrecinctPositions, k: int64): Point =
  let column = k mod positions.size.columns
  let row = k div positions.size.columns
  result = (positions.x, positions.y)
  if column > 0:
    result.x = (positions.x div positions.stepX + column) * positions.stepX
  if row > 0:
    result.y = (positions.y div positions.stepY + row) * positions.stepY

proc checkPrecinct(grid: PrecinctGrid, k: int64, sample: Point, r: int) =
  var bounds: Rect
  var (x, y) = sample
  var band = LL
  if r > 0:
    case (x mod 2) + 2 * (y mod 2)
    of 1:
      band = HL
    of 2:
      band = LH
    of 3:
      band = HH
    else:
      return # The even-even sample belongs to the previous resolution's low-pass band.
    x = x div 2
    y = y div 2
  doAssert grid.precinctRect(band, k, bounds) == j2Ok
  doAssert x in bounds.x0 ..< bounds.x1 and y in bounds.y0 ..< bounds.y1,
    "the raster precinct must contain the sample at its packet position"

proc tileComponent(tile: Rect, dx, dy: int64, levels, ppx, ppy: int): TileComponent =
  let canvas = Canvas(
    image: tile,
    tileX: tile.x0,
    tileY: tile.y0,
    tileWidth: tile.x1 - tile.x0,
    tileHeight: tile.y1 - tile.y0,
    components: @[Component(dx: dx, dy: dy, precision: 8)],
  )
  var coding =
    CodingParams(levels: levels, wavelet: wave53, blockWidth: 2, blockHeight: 2)
  for r in 0 .. levels:
    coding.precincts[r] =
      Precinct(x: uint8(max(ppx, int(r > 0))), y: uint8(max(ppy, int(r > 0))))
  let styles = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(coding: coding, packets: PacketStyle(layers: 1)),
      hasQuant: true,
      quant: Quantisation(kind: quantNone, count: 1 + 3 * levels),
    )
  )
  var
    budget: Budget
    feature: J2kFeature
  doAssert initBudget(high(int64), high(int64), 0, budget) == j2Ok
  doAssert Plan(pixelSpacing: 1).tileComponent(
    canvas, styles, 0, 0, budget, result, feature
  ) == j2Ok, "the tile-component must be valid"

proc checkWalk(tile: Rect, dx, dy: int64, levels, r, ppx, ppy: int) =
  let
    ux = dx * (1'i64 shl (levels - r))
    uy = dy * (1'i64 shl (levels - r))
    qx = 1'i64 shl ppx
    qy = 1'i64 shl ppy
    ax = ceilSample(tile.x0, ux)
    ay = ceilSample(tile.y0, uy)
    tc = tileComponent(tile, dx, dy, levels, ppx, ppy)
  var
    grid: PrecinctGrid
    positions: PrecinctPositions
  doAssert tc.precinctGrid(r, grid) == j2Ok
  doAssert tc.precinctPositions(r, positions) == j2Ok,
    "the tile's own grid must be accepted"
  doAssert positions.size == grid.size, "position dimensions and count match the grid"
  if ax == ceilSample(tile.x1, ux) or ay == ceilSample(tile.y1, uy):
    doAssert positions.size.count == 0, "an empty resolution has no precincts"
  else:
    doAssert (positions.stepX, positions.stepY) == (ux * qx, uy * qy),
      "steps use the full resolution precinct and spacings"
    var k = 0'i64
    # T.800 B.12.1.3 tests reference points, including the tile start on each axis.
    for y in tile.y0 ..< tile.y1:
      for x in tile.x0 ..< tile.x1:
        if (y mod (uy * qy) == 0 or (y == tile.y0 and ay mod qy != 0)) and
            (x mod (ux * qx) == 0 or (x == tile.x0 and ax mod qx != 0)):
          doAssert k < positions.size.count and positions.at(k) == (x, y),
            "the next position agrees with the reference-grid walk"
          let sample = (x: ceilSample(x, ux), y: ceilSample(y, uy))
          doAssert sample.x div qx - ax div qx == k mod grid.size.columns and
            sample.y div qy - ay div qy == k div grid.size.columns,
            "the sample at the packet position belongs to raster precinct k"
          grid.checkPrecinct(k, sample, r)
          inc k
    doAssert k == positions.size.count, "the reference-grid walk visits every precinct"

proc positions(tc: TileComponent, r: int): PrecinctPositions =
  doAssert tc.precinctPositions(r, result) == j2Ok

block workedExamples:
  let x = tileComponent(rect(7, 5, 18, 18), 3, 3, 0, 1, 1).positions(0)
  doAssert x.at(0) == (7'i64, 6'i64) and x.at(1) == (12'i64, 6'i64),
    "x starts inside its precinct, y starts before its first boundary"
  let y = tileComponent(rect(5, 7, 18, 18), 3, 3, 0, 1, 1).positions(0)
  doAssert y.at(0) == (6'i64, 7'i64) and y.at(2) == (6'i64, 12'i64),
    "y starts inside its precinct, x starts before its first boundary"

block randomTiles:
  var rng = initRand(0x800)
  for _ in 1 .. 20_000:
    let
      x = int64(rng.rand(60))
      y = int64(rng.rand(60))
      tile = rect(x, y, x + rng.rand(1 .. 40), y + rng.rand(1 .. 40))
      levels = rng.rand(4)
      r = rng.rand(levels)
    checkWalk(
      tile,
      rng.rand(1 .. 5),
      rng.rand(1 .. 5),
      levels,
      r,
      rng.rand(int(r > 0) .. 4),
      rng.rand(int(r > 0) .. 4),
    )

block emptyResolution:
  let tc = tileComponent(rect(4, 0, 5, 10), 2, 1, 2, 1, 1)
  var output = PrecinctPositions(x: 13, y: 14, stepX: 2, stepY: 3)
  doAssert tc.precinctPositions(0, output) == j2Ok
  doAssert output == PrecinctPositions(), "an empty resolution clears the positions"

block precinctWithoutCoefficients:
  let tc = tileComponent(rect(2, 4, 3, 5), 1, 1, 1, 1, 1)
  var grid: PrecinctGrid
  doAssert tc.precinctGrid(1, grid) == j2Ok
  for band in [HL, LH, HH]:
    var blocks: CodeBlockGrid
    doAssert grid.codeBlockGrid(band, 0, 2, 2, blocks) == j2Ok and blocks.size.count == 0
  let p = tc.positions(1)
  doAssert p.size.count == 1 and p.at(0) == (2'i64, 4'i64),
    "a precinct without detail coefficients still has a position"

block coordinateLimits:
  let p = tileComponent(rect(0, 0, MaxCoordinate, MaxCoordinate), 255, 255, 32, 15, 15)
    .positions(0)
  doAssert p.at(0) == (0'i64, 0'i64) and p.size.count == 1
  doAssert p.stepX == 255'i64 shl 47 and p.stepY == p.stepX,
    "32 levels and exponent 15 fit in the step at spacing 255"
  # Align two samples and clip the first packet to a start near the largest SIZ coordinate.
  let x = (MaxCoordinate div 510 - 1) * 510
  checkWalk(rect(x + 1, 0, MaxCoordinate, 1), 255, 1, 32, 32, 1, 1)

block largePartition:
  let tc = tileComponent(rect(0, 0, MaxCoordinate, MaxCoordinate), 1, 1, 0, 0, 1)
  var grid: PrecinctGrid
  doAssert tc.precinctGrid(0, grid) == j2Ok
  let p = tc.positions(0)
  doAssert p.size == grid.size and p.size.count > 1'i64 shl 62,
    "position calculation also handles a partition too large to walk"
  doAssert p.at(p.size.count - 1) == (MaxCoordinate - 1, MaxCoordinate - 1),
    "the final valid column and row fit"

proc mixedCoding(): CodingSet =
  var tall = CodingParams(levels: 3, wavelet: wave53, blockWidth: 2, blockHeight: 2)
  for r in 0 .. 3:
    tall.precincts[r] = Precinct(x: 1, y: 2)
  var short = tall
  short.levels = 1
  result = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(coding: tall, packets: PacketStyle(layers: 1)),
      hasQuant: true,
      quant: Quantisation(kind: quantNone, count: 10),
      codings: @[ComponentCoding(id: 1, coding: short)],
    )
  )

block tileComponents:
  let
    canvas = Canvas(
      image: rect(16, 7, 29, 32),
      tileX: 11,
      tileY: 3,
      tileWidth: 11,
      tileHeight: 30,
      components:
        @[Component(dx: 1, dy: 1, precision: 8), Component(dx: 3, dy: 2, precision: 8)],
    )
    styles = mixedCoding()
    request = Plan(pixelSpacing: 1, reduce: 1, output: rect(8, 4, 15, 16))
  var
    budget: Budget
    feature: J2kFeature
    components: array[2, TileComponent]
    grid: PrecinctGrid
  doAssert initBudget(high(int64), high(int64), 0, budget) == j2Ok
  doAssert request.tileComponents(canvas, styles, 1, budget, components, feature) == j2Ok
  doAssert components[0].style.coding.levels == 3 and
    components[1].style.coding.levels == 1
  let tc = components[1]
  let p = tc.positions(0)
  doAssert p.at(0) == (24'i64, 7'i64) and (p.stepX, p.stepY) == (12'i64, 16'i64),
    "resolution zero uses the shorter component's own levels"
  doAssert tc.resolution == 0 and tc.precinctGrid(1, grid) == j2Ok,
    "a resolution skipped by the request still has a precinct grid"
  doAssert tc.positions(1).size == grid.size,
    "a resolution skipped by the request still has positions"

  var output = p
  for r in [2, -1, low(int), high(int)]:
    doAssert tc.precinctPositions(r, output) == j2InvalidRequest,
      "the shorter component has no resolution " & $r
    doAssert output == p, "a failed resolution lookup preserves positions"

  var first: TileComponent
  doAssert request.tileComponent(canvas, styles, 0, 1, budget, first, feature) == j2Ok
  let firstPositions = first.positions(0)
  doAssert firstPositions.at(0) == (16'i64, 7'i64),
    "first tile starts at the clipped image edge"
  doAssert request.tileComponent(canvas, styles, 2, 1, budget, first, feature) ==
    j2InvalidRequest, "tile validation precedes sampling"
  doAssert request.tileComponent(canvas, styles, 0, 2, budget, first, feature) ==
    j2InvalidRequest, "component validation precedes saving the spacing"
  doAssert first.positions(0) == firstPositions,
    "failed layout preserves the caller's positions"
