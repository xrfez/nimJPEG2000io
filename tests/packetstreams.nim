## Reads files as far as the packets of their tiles, and those packets with `readPackets`, for
## tpackets.nim and tpacketpictures.nim.

import std/assertions
import
  nimJPEG2000io/[
    budget, coding, grid, jp2, layout, markers, packets, parts, segments, tables, types
  ]

const Ample = 1'i64 shl 40

type
  Tile* = object ## What `readPackets` is given.
    components*: seq[TileComponent]
    data*: seq[byte]
    span*: Span

  Opening* = object ## The tiles of a file, or the features that refuse it by name.
    tiles*: seq[Tile]
    refused*: set[J2kFeature]

  Outcome* = object
    status*: J2kStatus
    feature*: J2kFeature
    past*: int64
    blocks*: TileBlocks

  Piece* = object ## A block and its bytes, for comparing two readings.
    component*, resolution*, planes*, zeroPlanes*, passes*: int
    band*: SubBand
    bounds*: Rect
    spans*: seq[Span]

proc budgetOf*(memory = Ample, work = Ample): Budget =
  doAssert initBudget(memory, work, 0, result) == j2Ok

func span*(offset, len: int64): Span =
  Span(offset: offset, len: len)

proc planned*(
    canvas: Canvas,
    styles: CodingSet,
    refused: var set[J2kFeature],
    options = J2kOptions(),
    tile = 0'i64,
    name = "",
): seq[TileComponent] =
  ## The components of a tile, or none and the feature in `refused`. A failure tells `name`.
  var
    budget = budgetOf()
    plan: Plan
    feature: J2kFeature
  var status = plan(canvas, styles, options, budget, plan, feature)
  # Several tiles are refused, but the plan is made, and answers for each of them.
  if status == j2UnsupportedFeature and feature == j2fMultipleTiles:
    status = j2Ok
  for c in 0 ..< canvas.components.len:
    if status == j2Ok:
      var tc: TileComponent
      status = plan.tileComponent(canvas, styles, tile, c, budget, tc, feature)
      if status == j2Ok:
        result.add tc
  if status == j2UnsupportedFeature:
    doAssert feature in LayoutUnsupportedFeatures, name & ": " & $feature
    refused.incl feature
    result = @[]
  else:
    doAssert status == j2Ok, name & ": " & $status

proc tileStream*(
    file: openArray[byte], index: PartIndex, tile: TileParts
): tuple[data: seq[byte], span: Span] =
  ## Where the packets of a tile lie. Those of a tile with several parts run on from one to
  ## the next, so their data is joined.
  var part = index.parts[tile.first]
  if tile.count == 1:
    result = (@file, part.data)
  else:
    for i in 0 ..< int(tile.count):
      if i > 0:
        part = index.parts[part.next]
      let first = int(part.data.offset)
      result.data.add file.toOpenArray(first, first + int(part.data.len) - 1)
    result.span = span(0, result.data.len)

proc tilesOf*(file: openArray[byte], options = J2kOptions(), name = ""): Opening =
  ## Reads the headers and the tile-parts of a file. A failure tells `name`.
  var
    budget = budgetOf()
    wrapper: Wrapper
    canvas: Canvas
    styles: CodingSet
    header: MainHeader
    index: PartIndex
  doAssert unwrap(file, budget, wrapper) == j2Ok, name
  let main = readMainHeader(file, wrapper.codestream, budget, canvas, styles, header)
  if main == j2UnsupportedFeature:
    doAssert header.feature in MarkersUnsupportedFeatures - {j2fUnspecified},
      name & ": " & $header.feature
    result.refused.incl header.feature
  else:
    doAssert main == j2Ok, name & ": " & $main
    let walked =
      readParts(file, wrapper.codestream, canvas, header, budget, styles, index)
    if walked == j2UnsupportedFeature:
      doAssert index.feature in PartsUnsupportedFeatures, name & ": " & $index.feature
      result.refused.incl index.feature
    else:
      doAssert walked == (if wrapper.cut: j2CutData else: j2Ok), name & ": " & $walked
      for tile in index.tiles:
        let
          components =
            planned(canvas, styles, result.refused, options, int64(tile.tile), name)
          (data, packetSpan) = tileStream(file, index, tile)
        result.tiles.add Tile(components: components, data: data, span: packetSpan)
      if result.refused != {}:
        result.tiles = @[]

proc opened*(file: openArray[byte], options = J2kOptions()): Tile =
  let got = tilesOf(file, options)
  doAssert got.refused == {}, $got.refused
  got.tiles[0]

proc read*(tile: Tile, budget: var Budget): Outcome =
  var scratch: PacketScratch
  result.past = -1
  result.status = readPackets(
    tile.data, tile.span, tile.components, nil, budget, scratch, result.blocks,
    result.past, result.feature,
  )

proc read*(tile: Tile): Outcome =
  var budget = budgetOf()
  tile.read(budget)

func pieces*(blocks: TileBlocks): seq[Piece] =
  for kept in blocks.list:
    var piece = Piece(
      component: kept.component,
      resolution: kept.resolution,
      planes: kept.spec.planes,
      zeroPlanes: kept.spec.zeroPlanes,
      passes: kept.spec.passes,
      band: kept.spec.band,
      bounds: kept.bounds,
    )
    for part in blocks.spans.spans(kept.spec):
      piece.spans.add part
    result.add piece

func size*(piece: Piece): int64 =
  for part in piece.spans:
    result += part.len
