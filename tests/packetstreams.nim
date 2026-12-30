## Reads files as far as the packets of their tiles, and those packets with `readPackets`, for
## the tests of packets, and takes a tile apart into its packets.

import std/assertions
import
  nimJPEG2000io/[
    budget, changes, coding, grid, jp2, layout, markers, packed, packets, parts,
    segments, tables, types,
  ]

const Ample = 1'i64 shl 40

type
  Tile* = object ## What `readPackets` is given.
    components*: seq[TileComponent]
    data*: seq[byte]
    spans*: seq[Span] ## One for each tile-part.
    changes*: seq[OrderChange] ## Of the order of its packets.
    headers*: seq[byte] ## Those that stand apart from their packets, joined.

  Opening* = object ## The tiles of a file, or the features that refuse it by name.
    tiles*: seq[Tile]
    refused*: set[J2kFeature]

  Outcome* = object
    status*: J2kStatus
    feature*: J2kFeature
    past*: int64 ## The offset in the data. -1 when it was left as it is.
    inSpan*: int ## The span it lies in.
    lacksHeader*: bool
    blocks*: TileBlocks

  Bounds* = object ## A packet in the data.
    span*: int ## The tile-part it lies in.
    first*, body*, past*: int64

  Piece* = object ## A block and its bytes, for comparing two readings.
    component*, resolution*, planes*, zeroPlanes*, passes*: int
    band*: SubBand
    bounds*: Rect
    spans*: seq[Span]

proc limitsOf*(options = J2kOptions()): J2kLimits =
  doAssert limitsInForce(options, result) == j2Ok

proc budgetOf*(memory = Ample, work = Ample): Budget =
  doAssert initBudget(memory, work, 0, result) == j2Ok

func span*(offset, len: int64): Span =
  Span(offset: offset, len: len)

func inOnePart*(components: seq[TileComponent], data: seq[byte]): Tile =
  ## A tile whose packets are all of `data`.
  Tile(components: components, data: data, spans: @[span(0, data.len)])

func span*(tile: Tile): Span =
  ## The packets of a tile in one part.
  doAssert tile.spans.len == 1
  tile.spans[0]

func span*(tile: var Tile): var Span =
  doAssert tile.spans.len == 1
  tile.spans[0]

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
  var status = plan(canvas, options, limitsOf(options), plan)
  for c in 0 ..< canvas.components.len:
    if status == j2Ok:
      var tc: TileComponent
      status = plan.tileComponent(canvas, styles, tile, c, budget, tc, feature)
      if status == j2Ok:
        result.add tc
  if status == j2UnsupportedFeature:
    doAssert feature in LayoutUnsupportedFeatures, name & ": " & $feature
    refused.incl feature
    # Assigning `@[]` here leaks the existing sequence under ASan with Nim 2.4.4.
    result.setLen(0)
  else:
    doAssert status == j2Ok, name & ": " & $status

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
        var stream = Tile(
          components:
            planned(canvas, styles, result.refused, options, int64(tile.tile), name),
          data: @file,
          changes: styles.changesOf(tile.tile),
        )
        for part in index.partsOf(tile.tile):
          stream.spans.add part.data
        for i in styles.headersOf(tile.tile):
          let own = styles.packed[i].span
          stream.headers.add file[int(own.offset) ..< int(own.offset + own.len)]
        result.tiles.add stream
      if result.refused != {}:
        result.tiles = @[]

proc opened*(file: openArray[byte], options = J2kOptions()): Tile =
  let got = tilesOf(file, options)
  doAssert got.refused == {}, $got.refused
  got.tiles[0]

proc read*(tile: Tile, budget: var Budget): Outcome =
  var
    scratch: PacketScratch
    past = PacketPlace(offset: -1)
  result.status = readPackets(
    tile.data, tile.spans, tile.components, nil, budget, scratch, result.blocks, past,
    result.feature, tile.changes, tile.headers,
  )
  result.past = past.offset
  result.inSpan = past.span
  result.lacksHeader = past.lacksHeader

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

proc bounds*(tile: Tile): seq[Bounds] =
  ## The packets of a tile without markers. The place told for a tile that lacks its last byte is
  ## the end of the packet before.
  let whole = tile.read()
  doAssert whole.status == j2Ok
  var bodies: seq[int64]
  for piece in whole.blocks.pieces:
    for span in piece.spans:
      bodies.add span.offset
  var cut = tile
  while cut.spans.len > 0:
    let last = cut.spans[^1]
    if last.len == 0:
      cut.spans.setLen(cut.spans.len - 1)
    else:
      dec cut.spans[^1].len
      let
        got = cut.read()
        past = last.offset + last.len
        first = if got.inSpan == cut.spans.high: got.past else: last.offset
      doAssert got.status == j2CutData
      var body = past
      for at in bodies:
        if at in first ..< past:
          body = min(body, at)
      result.insert(
        Bounds(span: cut.spans.high, first: first, body: body, past: past), 0
      )
      cut.spans[^1].len = first - last.offset

func contents*(tile: Tile, got: Outcome): seq[(Piece, seq[byte])] =
  ## The blocks with their bytes in place of where these lie.
  for piece in got.blocks.pieces:
    var
      bytes: seq[byte]
      plain = piece
    for i, span in piece.spans:
      bytes.add tile.data[int(span.offset) ..< int(span.offset + span.len)]
      plain.spans[i].offset = 0
    result.add (plain, bytes)
