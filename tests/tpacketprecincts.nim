## Checks the packets of resolutions with several precincts: T.800 B.6, B.7, B.9 and B.10.
## The places of precincts and blocks are worked out here a second time, from the equations, and
## the headers are written by a small coder, so a file read by packets.nim can be written again
## and compared byte for byte.
## Against a packets.nim that refuses a second precinct every test here fails. Each of these was
## changed alone, in packets.nim or packetcounts.nim, and a test here failed: the largest
## precinct looked for in the first row or the first column alone, or also in the resolutions
## that are not read; the blocks of an empty window counted; the block size not halved with the
## precinct above the lowest resolution; the storage of the precinct before kept for one of
## another shape; the bit of a root that includes nothing not taken from the header; a band
## still taken as included from the packet before; and a band without blocks asked for its bit
## or counted as a tree.
## The pictures: each of these was done by hand and failed with the name of the file: a second
## precinct refused; several layers let through; and a picture left out of either table.

import std/[assertions, sequtils, strutils]
import
  nimJPEG2000io/[
    budget, coding, grid, jp2, layout, markers, packets, segments, source, tables, types
  ]
import refpics

const
  Ample = 1'i64 shl 40
  Planes = 37 ## Mb of every band of a made tile.
  PicturesRead = [
    (
      file: "grey53prec.j2k",
      precincts: @[(2, 3), (3, 4), (6, 5)],
      packets: 24,
      blocks: 54,
    ),
    (
      file: "grey53prectiny.j2k",
      precincts: @[(1, 1), (3, 3), (4, 4)],
      packets: 78,
      blocks: 132,
    ),
  ]
    ## The pictures of several precincts in a resolution that are read, all of one tile, with
    ## PPx and PPy, the lowest resolution first.
  RefusedPictures = {
    j2fMultipleLayers: @[
      "rgb53lrcp.jp2", "rgb53rlcp.jp2", "rgb53rpcl.jp2", "rgb53pcrl.jp2",
      "rgb53cprl.jp2", "rgb97lrcp.jp2", "rgb97rlcp.jp2", "rgb97rpcl.jp2",
      "rgb97pcrl.jp2", "rgb97cprl.jp2",
    ]
  } ## Those that are not read yet, by the feature that refuses them.

type
  Tile = object ## What `readPackets` is given.
    components: seq[TileComponent]
    data: seq[byte]
    span: Span

  Item = object ## What a packet brings of a block. Without passes it is left out.
    passes, zeroPlanes: int
    length: int64

  Part = object ## A precinct in one band: its blocks, row by row.
    band: SubBand
    columns: int
    blocks: seq[Rect]
    items: seq[Item]

  Packet = object
    resolution: int
    parts: seq[Part]
    empty: bool ## The first bit says that nothing follows (T.800 B.10.3).

  Layout = object ## A tile of one component.
    image: Rect
    levels: int
    precincts: seq[(int, int)] ## PPx and PPy, the lowest resolution first.
    blockSize: int ## The exponent of the width and height.

  Piece = object ## A block and its bytes, for comparing two readings.
    resolution, planes, zeroPlanes, passes: int
    band: SubBand
    bounds: Rect
    offset, length: int64 ## The offset is zero without bytes.

  Outcome = object
    status: J2kStatus
    past: int64
    pieces: seq[Piece]

proc budgetOf(memory = Ample, work = Ample): Budget =
  doAssert initBudget(memory, work, 0, result) == j2Ok

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func overlaps(a, b: Rect): bool =
  max(a.x0, b.x0) < min(a.x1, b.x1) and max(a.y0, b.y0) < min(a.y1, b.y1)

# The geometry of T.800 B.5 to B.7, written plainly.

func ceilDiv(a, b: int64): int64 =
  # For values of either sign: B-15 takes half a cell from a coordinate that may be zero.
  if a >= 0:
    (a + b - 1) div b
  else:
    -(-a div b) # `div` cuts towards zero.

func bandRect(image: Rect, depth: int, band: SubBand): Rect =
  ## T.800 B-15.
  let
    size = 1'i64 shl depth
    dx =
      if band in {HL, HH}:
        size div 2
      else:
        0
    dy =
      if band in {LH, HH}:
        size div 2
      else:
        0
  rect(
    ceilDiv(image.x0 - dx, size),
    ceilDiv(image.y0 - dy, size),
    ceilDiv(image.x1 - dx, size),
    ceilDiv(image.y1 - dy, size),
  )

func cut(cell, bounds: Rect): Rect =
  rect(
    max(cell.x0, bounds.x0),
    max(cell.y0, bounds.y0),
    min(cell.x1, bounds.x1),
    min(cell.y1, bounds.y1),
  )

func partOf(precinct: Rect, band: SubBand, width, height: int64): Part =
  ## The blocks of a precinct, whose bounds are those of the band already.
  result = Part(band: band)
  if precinct.x0 < precinct.x1 and precinct.y0 < precinct.y1:
    for y in precinct.y0 div height .. (precinct.y1 - 1) div height:
      result.columns = 0
      for x in precinct.x0 div width .. (precinct.x1 - 1) div width:
        let cell = rect(x * width, y * height, (x + 1) * width, (y + 1) * height)
        result.blocks.add cell.cut(precinct)
        inc result.columns
  result.items.setLen(result.blocks.len)

func packetsOf(layout: Layout): seq[Packet] =
  ## Every packet of the tile in LRCP order (T.800 B.12.1.1), its blocks left out.
  for r in 0 .. layout.levels:
    let
      whole = bandRect(layout.image, layout.levels - r, LL) # T.800 B-14.
      (ppx, ppy) = layout.precincts[r]
      (width, height) = (1'i64 shl ppx, 1'i64 shl ppy)
      half = if r == 0: 1 else: 2
      depth =
        if r == 0:
          layout.levels
        else:
          layout.levels - r + 1
      # T.800 B-17 and B-18.
      blockWidth = min(1'i64 shl layout.blockSize, width div half)
      blockHeight = min(1'i64 shl layout.blockSize, height div half)
    if whole.x0 < whole.x1 and whole.y0 < whole.y1:
      for y in whole.y0 div height ..< ceilDiv(whole.y1, height): # T.800 B-16.
        for x in whole.x0 div width ..< ceilDiv(whole.x1, width):
          var packet = Packet(resolution: r)
          for band in (if r == 0: @[LL] else: @[HL, LH, HH]):
            let
              cell = rect(x * width, y * height, (x + 1) * width, (y + 1) * height)
              inBand = rect(
                cell.x0 div half, cell.y0 div half, cell.x1 div half, cell.y1 div half
              )
              bounds = bandRect(layout.image, depth, band)
            packet.parts.add partOf(inBand.cut(bounds), band, blockWidth, blockHeight)
          result.add packet

# The coder of a header.

type TagTree = object ## T.800 B.10.2, each level a row-major array, the leaves first.
  widths: seq[int]
  values, lower: seq[seq[int]]
  known: seq[seq[bool]]

func tagTree(columns: int, leaves: seq[int]): TagTree =
  var
    width = columns
    values = leaves
  while true:
    let height = values.len div width
    result.widths.add width
    result.values.add values
    result.lower.add newSeq[int](values.len)
    result.known.add newSeq[bool](values.len)
    if values.len == 1:
      break
    let half = (width + 1) div 2
    var parents = newSeq[int](half * ((height + 1) div 2))
    for parent in parents.mitems:
      parent = high(int)
    for i, value in values:
      let at = i div width div 2 * half + i mod width div 2
      parents[at] = min(parents[at], value)
    width = half
    values = parents

proc code(tree: var TagTree, leaf, threshold: int): string =
  ## The bits that say whether the leaf is below the threshold.
  var low = 0
  let (x, y) = (leaf mod tree.widths[0], leaf div tree.widths[0])
  for level in countdown(tree.widths.high, 0):
    let at = (y shr level) * tree.widths[level] + (x shr level)
    low = max(low, tree.lower[level][at])
    while low < threshold and not tree.known[level][at]:
      if tree.values[level][at] > low:
        result.add '0'
        inc low
      else:
        result.add '1'
        tree.known[level][at] = true
    tree.lower[level][at] = low

func passCode(passes: int): string =
  ## T.800 Table B.4.
  case passes
  of 1:
    "0"
  of 2:
    "10"
  of 3 .. 5:
    "11" & toBin(passes - 3, 2)
  of 6 .. 36:
    "1111" & toBin(passes - 6, 5)
  else:
    "111111111" & toBin(passes - 37, 7)

func lengthCode(item: Item): string =
  ## The fewest bits that hold the length, but no fewer than Lblock starts with (T.800 B-19).
  var
    passBits, lengthBits = 0
    raised = 3
  while item.passes shr (passBits + 1) > 0:
    inc passBits
  while item.length shr lengthBits > 0:
    inc lengthBits
  raised = max(raised, lengthBits - passBits)
  repeat('1', raised - 3) & "0" & toBin(item.length, raised + passBits)

proc headerBits(packet: Packet): string =
  ## T.800 B.10.8 for the first layer.
  if packet.empty:
    result = "0"
  else:
    result = "1"
    for part in packet.parts:
      if part.blocks.len > 0:
        var leftOut, zeroPlanes: seq[int]
        for item in part.items:
          leftOut.add int(item.passes == 0)
          zeroPlanes.add (if item.passes == 0: Planes else: item.zeroPlanes)
        var
          inclusion = tagTree(part.columns, leftOut)
          planes = tagTree(part.columns, zeroPlanes)
        for i, item in part.items:
          result.add inclusion.code(i, 1)
          if item.passes > 0:
            result.add planes.code(i, item.zeroPlanes + 1)
            result.add passCode(item.passes) & lengthCode(item)

proc packed(bits: string): seq[byte] =
  ## Header bits as bytes, with a zero bit stuffed after each FF (T.800 B.10.1). Blanks mean
  ## nothing.
  var
    current = 0'u8
    free = 8
  for c in bits:
    if c != ' ':
      dec free
      current = current or (uint8(c == '1') shl free)
      if free == 0:
        result.add current
        free = if current == 0xFF: 7 else: 8
        current = 0
  if free != 8:
    result.add current

type Written = object ## Packets as bytes, and what reading them has to give.
  data: seq[byte]
  pieces: seq[Piece]
  counts: seq[int] ## The pieces up to the end of each packet.
  headers, ends: seq[int64] ## Where the header and the body of each packet end.

proc write(packets: seq[Packet]): Written =
  ## The body bytes are all FF, which no header may take for its own.
  for packet in packets:
    result.data.add packed(packet.headerBits)
    result.headers.add result.data.len
    if not packet.empty:
      for part in packet.parts:
        for i, item in part.items:
          if item.passes > 0:
            result.pieces.add Piece(
              resolution: packet.resolution,
              planes: Planes,
              zeroPlanes: item.zeroPlanes,
              passes: item.passes,
              band: part.band,
              bounds: part.blocks[i],
              offset: if item.length > 0: result.data.len else: 0,
              length: item.length,
            )
            for _ in 0 ..< item.length:
              result.data.add 0xFF'u8
    result.counts.add result.pieces.len
    result.ends.add result.data.len

# What is read.

proc planned(
    canvas: Canvas, styles: CodingSet, options = J2kOptions()
): seq[TileComponent] =
  var
    budget = budgetOf()
    plan: Plan
    feature: J2kFeature
    tc: TileComponent
  doAssert plan(canvas, styles, options, budget, plan, feature) == j2Ok
  doAssert canvas.components.len == 1
  doAssert plan.tileComponent(canvas, styles, 0, 0, budget, tc, feature) == j2Ok
  @[tc]

proc tile(layout: Layout, data: seq[byte], options = J2kOptions()): Tile =
  var
    canvas = Canvas(
      image: layout.image, tileWidth: layout.image.x1, tileHeight: layout.image.y1
    )
    params = CodingParams(
      levels: layout.levels,
      blockWidth: uint8(layout.blockSize),
      blockHeight: uint8(layout.blockSize),
      wavelet: wave53,
    )
    quant = Quantisation(kind: quantNone, guardBits: 7, count: 1 + 3 * layout.levels)
  canvas.components.add Component(dx: 1, dy: 1, precision: 8)
  for r, (x, y) in layout.precincts:
    params.precincts[r] = Precinct(x: uint8(x), y: uint8(y))
  for i in 0 ..< int(quant.count):
    quant.steps[i].exponent = Planes - 6 # T.800 E-2.
  let styles = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(packets: PacketStyle(layers: 1), coding: params),
      hasQuant: true,
      quant: quant,
    )
  )
  Tile(
    components: planned(canvas, styles, options), data: data, span: Span(len: data.len)
  )

proc opened(file: string, options = J2kOptions()): Tile =
  ## A picture of one tile in one tile-part.
  let bytes = reference(file, 0).fileBytes
  var
    budget = budgetOf()
    wrapper: Wrapper
    canvas: Canvas
    styles: CodingSet
    header: MainHeader
    cursor: Cursor
    segment: Segment
    length: uint32
  doAssert unwrap(bytes, budget, wrapper) == j2Ok
  doAssert readMainHeader(bytes, wrapper.codestream, budget, canvas, styles, header) ==
    j2Ok
  # Psot, the length of the tile-part from its SOT marker on, follows Lsot and Isot.
  doAssert initCursor(bytes, header.sot + 6, 4, cursor) == j2Ok
  doAssert cursor.readU32(bytes, length) == j2Ok
  doAssert initCursor(bytes, header.sot, int64(length), cursor) == j2Ok
  while segment.marker != MarkerSod:
    doAssert cursor.readSegment(bytes, budget, segment) == j2Ok
  Tile(
    components: planned(canvas, styles, options),
    data: bytes,
    span: Span(offset: cursor.position, len: cursor.remaining),
  )

type Reader = object ## Storage that is used again, and the budget it is charged to.
  budget: Budget
  scratch: PacketScratch
  blocks: TileBlocks

proc read(reader: var Reader, tile: Tile): Outcome =
  var feature: J2kFeature
  result.past = -1
  result.status = readPackets(
    tile.data, tile.span, tile.components, reader.budget, reader.scratch, reader.blocks,
    result.past, feature,
  )
  for kept in reader.blocks.list:
    var piece = Piece(
      resolution: kept.resolution,
      planes: kept.spec.planes,
      zeroPlanes: kept.spec.zeroPlanes,
      passes: kept.spec.passes,
      band: kept.spec.band,
      bounds: kept.bounds,
    )
    for span in reader.blocks.spans.spans(kept.spec):
      doAssert piece.length == 0, "One layer brings one span"
      piece.offset = span.offset
      piece.length = span.len
    result.pieces.add piece

proc read(tile: Tile): Outcome =
  var reader = Reader(budget: budgetOf())
  reader.read(tile)

proc countedMemory(tile: Tile): int64 =
  var feature: J2kFeature
  doAssert packetMemory(tile.components, result, feature) == j2Ok

func wantedOf(pieces: seq[Piece], tile: Tile): seq[Piece] =
  ## Those that lie in the windows of the request.
  let tc = tile.components[0]
  for piece in pieces:
    if piece.bounds.overlaps(tc.windowOf(piece.resolution, piece.band)):
      result.add piece

proc filled(layout: Layout, seed = 0): seq[Packet] =
  ## Packets with blocks of many kinds, bands and packets that bring nothing among them.
  result = packetsOf(layout)
  var n = seed
  for packet in result.mitems:
    inc n
    packet.empty = n mod 7 == 3
    for part in packet.parts.mitems:
      inc n
      if n mod 5 != 1:
        for item in part.items.mitems:
          n = (n * 37 + 11) mod 1009
          if n mod 4 != 0:
            item = Item(passes: 1 + n mod 90, zeroPlanes: n mod 6, length: n mod 23)

proc full(layout: Layout): seq[Packet] =
  ## Packets that include every block and bring no byte, so that no span takes memory.
  result = packetsOf(layout)
  for packet in result.mitems:
    for part in packet.parts.mitems:
      for item in part.items.mitems:
        item = Item(passes: 1)

func layoutOf(image: Rect, precincts: openArray[(int, int)], blockSize = 2): Layout =
  Layout(
    image: image, levels: precincts.len - 1, precincts: @precincts, blockSize: blockSize
  )

let Layouts = [
  # The two fixtures, smaller.
  layoutOf(rect(5, 3, 36, 27), [(2, 3), (3, 4), (6, 5)], 4),
  layoutOf(rect(5, 3, 36, 27), [(1, 1), (3, 3), (4, 4)], 4),
  # Precincts of 1 by 1 at the lowest resolution, and of 2 by 2, a sample a band.
  layoutOf(rect(3, 2, 12, 9), [(0, 0), (1, 1)]),
  # First and last precincts of one row or column, which some bands or all have no part of.
  layoutOf(rect(7, 7, 17, 17), [(2, 2), (3, 3)]),
  # One column of samples: no band with high frequencies across.
  layoutOf(rect(0, 0, 1, 37), [(1, 1), (2, 2), (3, 3)]),
  layoutOf(rect(0, 5, 41, 6), [(1, 1), (2, 2), (3, 3)]),
  # Resolutions without a sample, which have no precinct and no packet.
  layoutOf(rect(1, 0, 2, 9), [(0, 0), (1, 1), (2, 2)]),
  # At resolution 1 a precinct with one odd row, in LH and HH alone, and then one with an even
  # row, in HL alone: what was made for the one is of no use to the other.
  layoutOf(rect(0, 7, 64, 9), [(5, 2), (6, 3)]),
  # Wide precincts of few rows, and the largest blocks cut by them.
  layoutOf(rect(100, 30, 301, 99), [(5, 2), (6, 3), (7, 3)], 6),
  layoutOf(rect(0, 0, 64, 48), [(4, 3)], 3),
]

proc testFixtures() =
  # Every bit of a header and every byte of a body is written again from what was read.
  for (file, precincts, count, blocks) in PicturesRead:
    let
      stream = opened(file)
      got = stream.read()
      quant = stream.components[0].style.quant
    var packets = packetsOf(layoutOf(rect(5, 3, 66, 46), precincts, 4))
    doAssert packets.len == count, file
    doAssert got.status == j2Ok, file & ": " & $got.status
    doAssert got.past == stream.span.offset + stream.span.len, file & " to its end"
    var
      next = 0
      bytes: seq[byte]
    for packet in packets.mitems:
      var body: seq[byte]
      for part in packet.parts.mitems:
        let step =
          if packet.resolution == 0:
            0
          else:
            3 * packet.resolution - 3 + ord(part.band)
        for i, bounds in part.blocks:
          if next < got.pieces.len:
            let piece = got.pieces[next]
            if (piece.resolution, piece.band, piece.bounds) ==
                (packet.resolution, part.band, bounds):
              doAssert piece.planes ==
                int(quant.guardBits) + quant.steps[step].exponent - 1, file
              part.items[i] = Item(
                passes: piece.passes, zeroPlanes: piece.zeroPlanes, length: piece.length
              )
              for at in piece.offset ..< piece.offset + piece.length:
                body.add stream.data[at]
              inc next
      # The encoder may call a packet empty or say of each band that it brings nothing.
      let first = stream.data[stream.span.offset + bytes.len]
      packet.empty = first < 0x80
      doAssert not packet.empty or body.len == 0, file
      bytes.add packed(packet.headerBits) & body
    doAssert next == got.pieces.len, file & ": a block that is in no precinct"
    doAssert next == blocks, file & ": " & $next & " blocks"
    let start = int(stream.span.offset)
    doAssert bytes == stream.data[start ..< start + int(stream.span.len)], file

proc severalPrecincts(tc: TileComponent): bool =
  for r in 0 .. int(tc.style.coding.levels):
    var precincts: PrecinctGrid
    doAssert tc.precinctGrid(r, precincts) == j2Ok
    if precincts.size.count > 1:
      result = true

proc firstTile(r: Reference): seq[TileComponent] =
  ## The first tile as the main header gives it, or none when that or the plan refuses the
  ## picture: tpacketpictures.nim says which do.
  let data = r.fileBytes
  var
    budget = budgetOf()
    wrapper: Wrapper
    canvas: Canvas
    styles: CodingSet
    header: MainHeader
    plan: Plan
    feature: J2kFeature
  doAssert unwrap(data, budget, wrapper) == j2Ok, r.file
  var status = readMainHeader(data, wrapper.codestream, budget, canvas, styles, header)
  if status == j2Ok:
    status = plan(canvas, styles, J2kOptions(), budget, plan, feature)
    # Several tiles are refused, but the plan is made, and answers for each of them.
    if status == j2UnsupportedFeature and feature == j2fMultipleTiles:
      status = j2Ok
  for c in 0 ..< canvas.components.len:
    if status == j2Ok:
      var tc: TileComponent
      status = plan.tileComponent(canvas, styles, 0, c, budget, tc, feature)
      if status == j2Ok:
        result.add tc
  if status != j2Ok:
    doAssert status == j2UnsupportedFeature, r.file & ": " & $status
    result = @[]

proc testPictures() =
  # Every picture of several precincts is in one of the tables: those of the first are read by
  # `testFixtures`, those of the second are refused by name.
  var seen, found: seq[string]
  for r in references():
    if r.file notin seen:
      seen.add r.file
      let components = r.firstTile
      if components.anyIt(it.severalPrecincts):
        found.add r.file
        var
          bytes: int64
          feature: J2kFeature
          refused, known: set[J2kFeature]
        let status = packetMemory(components, bytes, feature)
        if status == j2UnsupportedFeature:
          refused.incl feature
        else:
          doAssert status == j2Ok, r.file & ": " & $status
        for (reason, files) in RefusedPictures:
          if r.file in files:
            known.incl reason
        doAssert refused == known,
          r.file & ": refused for " & $refused & ", in the table for " & $known
        doAssert (refused == {}) == PicturesRead.anyIt(it.file == r.file),
          r.file & " is in the wrong table or in none"
  for picture in PicturesRead:
    doAssert picture.file in found,
      picture.file & " is not found to have several precincts"
  for (_, files) in RefusedPictures:
    for file in files:
      doAssert file in found, file & " is not found to have several precincts"

proc testFourPrecincts() =
  # Written by hand: 16 by 8 samples in precincts of 8 by 4 with blocks of 8 by 4 at most. The
  # first precinct has a block of 2 bytes, the second is empty, the third says that it is not
  # and leaves its block out, the last has 1 byte.
  let
    layout = layoutOf(rect(0, 0, 16, 8), [(3, 2)], 3)
    data = @[0b11100010'u8, 0x11, 0x22, 0x00, 0x80, 0b11100001, 0x33]
    got = layout.tile(data).read()
  proc piece(bounds: Rect, offset, length: int64): Piece =
    Piece(planes: Planes, passes: 1, bounds: bounds, offset: offset, length: length)

  doAssert got ==
    Outcome(
      past: 7, pieces: @[piece(rect(0, 0, 8, 4), 1, 2), piece(rect(8, 4, 16, 8), 6, 1)]
    ), $got

proc testPrecinctsWithoutBlocks() =
  # Samples 7 to 16 a side: at resolution 1 three by three precincts of 8 by 8, of which the
  # first ones hold one odd row or column and the last ones one even row or column.
  let
    layout = layoutOf(rect(7, 7, 17, 17), [(2, 2), (3, 3)])
    packets = packetsOf(layout)
  var bands: seq[set[SubBand]]
  for packet in packets:
    if packet.resolution == 1:
      bands.add {}
      for part in packet.parts:
        if part.blocks.len > 0:
          bands[^1].incl part.band
  doAssert bands == @[
    {HH}, {LH, HH}, {LH}, {HL, HH}, {HL, LH, HH}, {LH}, {HL}, {HL}, {}
  ], $bands
  # The last precinct has no block in any band, and a packet of one bit, of either value.
  for last in [0x00'u8, 0x80]:
    var written = write(filled(layout)[0 .. ^2])
    written.data.add last
    let got = layout.tile(written.data).read()
    doAssert got.status == j2Ok and got.past == written.data.len
    doAssert got.pieces == written.pieces
    # Without that packet the tile is cut.
    let cut = layout.tile(written.data[0 .. ^2]).read()
    doAssert cut.status == j2CutData and cut.past == written.data.len - 1

proc testLayouts() =
  for i, layout in Layouts:
    var reader = Reader(budget: budgetOf())
    for seed in 0 .. 9:
      let
        written = write(filled(layout, seed))
        name = "layout " & $i & ", seed " & $seed
        got = layout.tile(written.data & @[0xFF'u8]).read()
      doAssert got.status == j2Ok and got.past == written.data.len, name
      doAssert got.pieces == written.pieces, name
      doAssert reader.read(layout.tile(written.data)).pieces == written.pieces,
        name & " with the storage of the one before"

proc testNoPrecinct() =
  # Column 1 alone has no sample at the lower resolutions: their packets do not exist.
  let packets = packetsOf(Layouts[6])
  doAssert packets.len == 3 and packets[0].resolution == 2, $packets.len
  let written = write(full(Layouts[6]))
  doAssert Layouts[6].tile(written.data).read().pieces.len == written.pieces.len

proc testRegions() =
  # Four by three precincts of 16 by 16 samples, a block each, of 1 to 12 bytes.
  let layout = layoutOf(rect(0, 0, 64, 48), [(4, 4)], 4)
  var packets = full(layout)
  for i, packet in packets.mpairs:
    packet.parts[0].items[0].length = i + 1
  let written = write(packets)
  for (region, precincts) in [
    (J2kRect(x: 5, y: 5, width: 1, height: 1), @[0]),
    (J2kRect(x: 15, y: 15, width: 2, height: 2), @[0, 1, 4, 5]), # The corner of four.
    (J2kRect(x: 63, y: 47, width: 1, height: 1), @[11]),
    (J2kRect(x: 16, y: 0, width: 16, height: 48), @[1, 5, 9]),
  ]:
    let got = layout.tile(written.data, J2kOptions(region: region)).read()
    var want: seq[Piece]
    for k in precincts:
      want.add written.pieces[k]
    doAssert got == Outcome(past: written.data.len, pieces: want), $region
  # At half the size sample 1, 1 is not there, so no precinct is wanted. All headers of the
  # resolution that is left are read.
  let
    halved = layoutOf(rect(0, 0, 32, 32), [(3, 3), (3, 3)])
    data = write(filled(halved))
    between = J2kOptions(reduce: 1, region: J2kRect(x: 1, y: 1, width: 1, height: 1))
    got = halved.tile(data.data, between).read()
  doAssert got == Outcome(past: data.ends[3]), "Four precincts of resolution 0"

iterator requests(layout: Layout): J2kOptions =
  ## The whole tile, its corners, a part of its middle and its second column, which can lie
  ## between the samples of a reduced size. All at every reduced size, the whole tile first.
  let
    width = layout.image.x1 - layout.image.x0
    height = layout.image.y1 - layout.image.y0
  for reduce in 0 .. layout.levels:
    for region in [
      J2kRect(),
      J2kRect(width: 1, height: 1),
      J2kRect(x: width - 1, y: height - 1, width: 1, height: 1),
      J2kRect(x: width div 3, y: height div 2, width: 1 + width div 5, height: 3),
      J2kRect(x: min(1, width - 1), width: 1, height: height),
    ]:
      yield J2kOptions(reduce: reduce, region: region)

proc testRequests() =
  # Each reading gives the blocks of the whole that lie in its windows, and no others.
  for i, layout in Layouts:
    let written = write(filled(layout, i))
    var reader = Reader(budget: budgetOf())
    for options in layout.requests:
      let
        stream = layout.tile(written.data, options)
        got = reader.read(stream)
      doAssert got.status == j2Ok
      doAssert got.pieces == written.pieces.wantedOf(stream), $i & ": " & $options

proc testMemory() =
  # When every block is included, the count is what is taken, whichever precinct is the largest
  # and however many of the blocks are wanted. Blocks without bytes have no spans.
  for i, layout in Layouts:
    let data = write(full(layout)).data
    var whole: tuple[memory, blocks: int64]
    for options in layout.requests:
      let
        stream = layout.tile(data, options)
        exact = stream.countedMemory
      var reader = Reader(budget: budgetOf(memory = exact))
      let got = reader.read(stream)
      doAssert got.status == j2Ok, $i & ": " & $options
      if options.region == J2kRect():
        whole = (exact, int64(got.pieces.len))
      # A region of the same reduced size differs by its blocks alone.
      doAssert whole.memory - exact ==
        (whole.blocks - got.pieces.len) * sizeof(TileBlock), $i & ": " & $options
      reader = Reader(budget: budgetOf(memory = exact - 1))
      doAssert reader.read(stream).status == j2LimitReached, $i & ": " & $options

proc testReductions() =
  for i, layout in Layouts:
    let
      packets = filled(layout, i)
      written = write(packets)
    for reduce in 0 .. layout.levels:
      let
        stream = layout.tile(written.data, J2kOptions(reduce: reduce))
        got = stream.read()
      var past, count = 0'i64
      for k, packet in packets:
        if packet.resolution <= layout.levels - reduce:
          past = written.ends[k]
          count = written.counts[k]
      doAssert got.status == j2Ok and got.past == past, $i & " reduced by " & $reduce
      doAssert got.pieces == written.pieces[0 ..< count], $i & " reduced by " & $reduce

proc testEveryPrefix() =
  let
    layout = Layouts[1]
    packets = filled(layout, 4)
    written = write(packets)
  doAssert written.pieces.len > 20, $written.pieces.len
  for length in 0 .. written.data.len:
    var want = Outcome(status: j2CutData)
    var k = 0
    while k < packets.len and written.ends[k] <= length:
      want.past = written.ends[k]
      want.pieces = written.pieces[0 ..< written.counts[k]]
      inc k
    if k == packets.len:
      want.status = j2Ok
    elif written.headers[k] <= length:
      # The cut is in the body: the blocks before it stay, and what is there of the one in it.
      for piece in written.pieces[want.pieces.len ..< written.counts[k]]:
        let there = min(piece.length, length - piece.offset)
        if there > 0 or piece.length == 0:
          want.pieces.add piece
          want.pieces[^1].length = there
        if there < piece.length:
          break
    let got = layout.tile(written.data[0 ..< length]).read()
    doAssert got == want, "The first " & $length & " bytes"

testFixtures()
testPictures()
testFourPrecincts()
testPrecinctsWithoutBlocks()
testLayouts()
testNoPrecinct()
testRegions()
testRequests()
testReductions()
testMemory()
testEveryPrefix()
