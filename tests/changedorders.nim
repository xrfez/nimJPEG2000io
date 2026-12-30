## The packets of a tile that changes their order, one volume after the other, by the loops of
## T.800 B.12.1 as they stand there and a set of the packets that were given (B.12.2). For
## tpacketchanges.nim and tchangeprefixes.nim. Shares nothing with the walk under test.

import std/[assertions, sets, tables]
import nimJPEG2000io/[coding, grid]
import packetstreams
from decoding import fixture

type
  Key* = tuple[layer, resolution, component, precinct: int]

  Grid* = object ## A component of the tile.
    dx*, dy*, levels*: int
    precincts*: array[33, Precinct]

  Volume* = tuple[rs, cs, lye, re, ce: int, order: ProgressionOrder]
    ## The fields of T.800 Table A.32 in their order.

  Point = tuple[y, x: int] ## On the reference grid.

const Orders* = [progLrcp, progRlcp, progRpcl, progPcrl, progCprl]

func ceilDiv(a, b: int): int =
  (a + b - 1) div b

func corners(tile: Rect, grid: Grid, r: int): seq[Point] =
  ## Where the loops over positions meet each precinct of a resolution, in raster order.
  if r <= grid.levels:
    let
      (ux, uy) = (grid.dx shl (grid.levels - r), grid.dy shl (grid.levels - r))
      (qx, qy) = (1 shl grid.precincts[r].x, 1 shl grid.precincts[r].y)
      (x0, x1) = (ceilDiv(int(tile.x0), ux), ceilDiv(int(tile.x1), ux))
      (y0, y1) = (ceilDiv(int(tile.y0), uy), ceilDiv(int(tile.y1), uy))
    if x0 < x1 and y0 < y1:
      for row in y0 div qy ..< ceilDiv(y1, qy):
        for column in x0 div qx ..< ceilDiv(x1, qx):
          result.add (
            y:
              if row * qy < y0:
                int(tile.y0)
              else:
                row * qy * uy,
            x:
              if column * qx < x0:
                int(tile.x0)
              else:
                column * qx * ux,
          )

func volumesOf*(
    tile: Rect, grids: openArray[Grid], layers: int, volumes: openArray[Volume]
): seq[seq[Key]] =
  ## The packets that each volume brings.
  var
    given: HashSet[Key]
    places: seq[seq[seq[Point]]] # Of each component and resolution.
    highest = 0
  for c, grid in grids:
    highest = max(highest, grid.levels)
    places.add @[]
    for r in 0 .. 32:
      places[c].add corners(tile, grid, r)
  for v in volumes:
    var keys: seq[Key]

    template give(l, r, c, k: int) =
      if r >= v.rs and r < v.re and c >= v.cs and c < v.ce and l < v.lye:
        let key: Key = (l, r, c, k)
        if not given.containsOrIncl(key):
          keys.add key

    template at(point: Point, r, c: int) =
      for k, corner in places[c][r]:
        if corner == point:
          for l in 0 ..< layers:
            give(l, r, c, k)

    template points(body: untyped) =
      for y {.inject.} in int(tile.y0) ..< int(tile.y1):
        for x {.inject.} in int(tile.x0) ..< int(tile.x1):
          body

    case v.order
    of progLrcp:
      for l in 0 ..< layers:
        for r in 0 .. highest:
          for c in 0 .. grids.high:
            for k in 0 .. places[c][r].high:
              give(l, r, c, k)
    of progRlcp:
      for r in 0 .. highest:
        for l in 0 ..< layers:
          for c in 0 .. grids.high:
            for k in 0 .. places[c][r].high:
              give(l, r, c, k)
    of progRpcl:
      for r in 0 .. highest:
        points:
          for c in 0 .. grids.high:
            at((y, x), r, c)
    of progPcrl:
      points:
        for c in 0 .. grids.high:
          for r in 0 .. highest:
            at((y, x), r, c)
    of progCprl:
      for c in 0 .. grids.high:
        points:
          for r in 0 .. highest:
            at((y, x), r, c)
    result.add keys

func change*(v: Volume): OrderChange =
  OrderChange(
    progression: v.order,
    firstResolution: uint8(v.rs),
    pastResolution: uint8(v.re),
    firstComponent: uint16(v.cs),
    pastComponent: uint16(v.ce),
    pastLayer: uint16(v.lye),
  )

# The picture that is put in other orders: four tiles, two layers, components at 1 by 1, 2 by 2
# and 2 by 1 points, and up to twelve precincts in a resolution.

const
  Picture* = "rgb53rpclsubtiles.j2k"
  Layers* = 2
  Whole*: Volume = (0, 0, Layers, 3, 3, progRpcl) ## The order of the picture.

type Source* = object ## A tile of the picture with its packets.
  tile*: Tile
  bounds: Rect
  grids*: array[3, Grid]
  packets: Table[Key, seq[byte]]

proc sources*(): seq[Source] =
  ## The tiles of the picture taken apart.
  for tile in tilesOf(fixture(Picture)).tiles:
    var source = Source(tile: tile, bounds: tile.components[0].bounds)
    for c, tc in tile.components:
      source.grids[c] = Grid(
        dx: [1, 2, 2][c],
        dy: [1, 2, 1][c],
        levels: int(tc.style.coding.levels),
        precincts: tc.style.coding.precincts,
      )
    let
      keys = volumesOf(source.bounds, source.grids, Layers, [Whole])[0]
      packets = tile.bounds
    doAssert keys.len == packets.len and keys.len > 40
    for i, packet in packets:
      source.packets[keys[i]] = tile.data[int(packet.first) ..< int(packet.past)]
    result.add source

proc packetsIn*(
    source: Source, volumes: openArray[Volume], layers = Layers
): seq[seq[seq[byte]]] =
  ## The packets of the tile that each volume brings.
  for keys in volumesOf(source.bounds, source.grids, layers, volumes):
    result.add @[]
    for key in keys:
      result[^1].add source.packets[key]

func changed*(tile: Tile, volumes: openArray[Volume], layers = Layers): Tile =
  ## The settings of a tile with these volumes, without data.
  result = Tile(components: tile.components)
  for v in volumes:
    result.changes.add change(v)
  for tc in result.components.mitems:
    tc.style.hasChanges = volumes.len > 0
    tc.style.packets.layers = uint16(layers)

proc reordered*(source: Source, volumes: openArray[Volume], layers = Layers): Tile =
  ## The packets of the first `layers` in the order of `volumes`, in one part.
  result = source.tile.changed(volumes, layers)
  for volume in source.packetsIn(volumes, layers):
    for packet in volume:
      result.data.add packet
  result.spans = @[span(0, result.data.len)]
