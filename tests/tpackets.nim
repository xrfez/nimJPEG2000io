## Checks the packets of a tile: T.800 B.9, B.10 and the worked example J.10.3.
## Without packets.nim the import fails. Each of these was taken out of packets.nim or
## packetcounts.nim alone, and a test here failed: every refusal of `checkStyle` and of a quantiser of Part 2; the checks for no
## components, too few steps, too many planes and a span outside the data; the lower end of Mb,
## the count of a component's levels, the care for bands without blocks; the bounds on Lblock, on
## empty bit-planes and on passes; the comparison of shapes;
## the cut of a body, the rest of a cut block, the end of a block with no bytes left, the choice
## of wanted blocks, the body of an empty packet; the emptying of the list and of the spans; and
## the highest wanted resolution taken from one component alone. So did: a block's inclusion
## asked of the wrong layer, every packet read with the first component's geometry or checked
## against its style, and the steps of HL and LH swapped. `packetMemory` was also left
## out of `readPackets`. What reading costs is checked in tpacketlimits.nim, resolutions of
## several precincts in tpacketprecincts.nim.
## `testSeveralLengths` fails with each name of `severalLengths` taken out alone. Without
## j2fTermAll the tile was read as j2Ok; so it was without j2fBypass once `split` took that too.
## With the block coder asked last, TERMALL in a high-throughput block was named j2fTermAll.
## `testComponentSettings` was seen to fail with the QCC of the second component cut out of the
## file, and with the style of the first component resolved for each in layout.nim.
##
## `testExponentsPastTheirBound` was seen to fail with the check for too many planes taken out of
## packetcounts.nim, and with the lower end taken out of `coding.bitPlanes`.
##
## The pictures: each of these was done by hand and failed with the name of the file: a picture
## that is read today refused in checkStyle; several layers, SOP or EPH let through there; BYPASS
## or TERMALL let through in `severalLengths`, or RESET refused in segments.nim; POC, RGN, PPM or PPT
## let through before the packets, where all but RGN are then refused for their layers; a
## picture refused by another feature, or by a name outside the sets or by none
## (j2fUnspecified); the last tile of a picture left out. A picture taken from the manifest was
## missed by the count, or by its name when a table has it.

import std/[assertions, strutils]
import
  nimJPEG2000io/[
    budget, coding, grid, jp2, layout, markers, order, packets, parts, segments, source,
    tables, types,
  ]
import refpics

const
  Ample = 1'i64 shl 40
  PicturesRead = 87
    ## Among them are those of the styles RESET, VSC, PTERM and SEGSYM alone, which change
    ## nothing in a packet, and those with a palette, channel definitions or opacity, which
    ## only the wrapper's boxes tell.
  SeveralTiles = {
    "rgb53thin.jp2": 9,
    "rgb53tiles.jp2": 4,
    "grey53offset.jp2": 4,
    "rgb97thin.jp2": 9,
    "rgb97tiles.jp2": 4,
    "grey97offset.jp2": 4,
  } ## The tiles of each picture that is read and has more than one.
  RefusedPictures = {
    j2fMultipleLayers: @[
      "rgb53layers.jp2", "rgb53lrcp.jp2", "rgb53rlcp.jp2", "rgb53rpcl.jp2",
      "rgb53pcrl.jp2", "rgb53cprl.jp2", "rgb97layers.jp2", "rgb97lrcp.jp2",
      "rgb97rlcp.jp2", "rgb97rpcl.jp2", "rgb97pcrl.jp2", "rgb97cprl.jp2",
      "rgb53tpl.j2k", "grey53sopeph.j2k", "grey53sopephtiles.j2k", "mixed53.j2k",
      "mixed53sub.j2k",
    ],
    j2fRlcp: @["rgb53tpr.j2k", "rgb53tpturns.j2k"],
    j2fCprl: @["rgb53tpc.j2k"],
    j2fPoc: @["rgb53poc2.j2k", "rgb53poc3.j2k", "rgb53pocmain.j2k"],
    j2fBypass: @[
      "grey53bypass.j2k", "grey53bypass64.j2k", "grey53bypasstermall.j2k",
      "grey53allstyles.j2k", "grey53allstyles64.j2k", "grey53bypasslayers.j2k",
    ],
    j2fTermAll: @[
      "grey53termall.j2k", "grey53resettermall.j2k", "grey53termallcausal.j2k",
      "grey53termallpterm.j2k", "grey53termalllayers.j2k",
    ],
    j2fSop: @["grey53sop.j2k"],
    j2fEph: @["grey53eph.j2k"],
    j2fPpt:
      @["grey53ppt.j2k", "grey53pptsplit.j2k", "grey53pptparts.j2k", "grey53pptsop.j2k"],
    j2fPpm: @["grey53ppm.j2k"],
    j2fRgn: @[
      "grey53roiwholecomponent.j2k", "grey53roi.j2k", "grey53roitile.j2k",
      "rgb53roi.j2k",
    ],
  } ## The pictures that are not read yet, by the feature that refuses them.
  # The whole codestream of T.800 J.10.
  Example = [
    0xFF'u8, 0x4F, 0xFF, 0x51, 0x00, 0x29, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00,
    0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x01, 0x00, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    0x01, 0x07, 0x01, 0x01, 0xFF, 0x5C, 0x00, 0x07, 0x40, 0x40, 0x48, 0x48, 0x50, 0xFF,
    0x52, 0x00, 0x0C, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x04, 0x04, 0x00, 0x01, 0xFF,
    0x90, 0x00, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1E, 0x00, 0x01, 0xFF, 0x93, 0xC7,
    0xD4, 0x0C, 0x01, 0x8F, 0x0D, 0xC8, 0x75, 0x5D, 0xC0, 0x7C, 0x21, 0x80, 0x0F, 0xB1,
    0x76, 0xFF, 0xD9,
  ]

type
  Tile = object ## What `readPackets` is given.
    components: seq[TileComponent]
    data: seq[byte]
    span: Span

  Opening = object ## The tiles of a file, or the features that refuse it by name.
    tiles: seq[Tile]
    refused: set[J2kFeature]

  Outcome = object
    status: J2kStatus
    feature: J2kFeature
    past: int64
    blocks: TileBlocks

  Piece = object ## A block and its bytes, for comparing two readings.
    component, resolution, planes, zeroPlanes, passes: int
    band: SubBand
    bounds: Rect
    spans: seq[Span]

proc budgetOf(memory = Ample, work = Ample): Budget =
  doAssert initBudget(memory, work, 0, result) == j2Ok

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func span(offset, len: int64): Span =
  Span(offset: offset, len: len)

proc planned(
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

proc tileStream(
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

proc tilesOf(file: openArray[byte], options = J2kOptions(), name = ""): Opening =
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

proc opened(file: openArray[byte], options = J2kOptions()): Tile =
  let got = tilesOf(file, options)
  doAssert got.refused == {}, $got.refused
  got.tiles[0]

proc read(tile: Tile, budget: var Budget): Outcome =
  var scratch: PacketScratch
  result.past = -1
  result.status = readPackets(
    tile.data, tile.span, tile.components, budget, scratch, result.blocks, result.past,
    result.feature,
  )

proc read(tile: Tile): Outcome =
  var budget = budgetOf()
  tile.read(budget)

func pieces(blocks: TileBlocks): seq[Piece] =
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

func size(piece: Piece): int64 =
  for part in piece.spans:
    result += part.len

proc packed(bits: string): seq[byte] =
  ## Header bits as bytes, with a zero bit stuffed after each FF. Blanks mean nothing.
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

func lengthCode(length: int64, passes: int, lengthBits = 3): string =
  ## Raises Lblock from 3 to `lengthBits` and writes the length (T.800 B-19).
  var width = lengthBits
  var rest = passes
  while rest > 1:
    rest = rest div 2
    inc width
  repeat('1', lengthBits - 3) & "0" & toBin(length, width)

func body(length: int): seq[byte] =
  newSeq[byte](length)

proc tile(
    data: seq[byte],
    width = 8'i64,
    height = 8'i64,
    levels = 0,
    blockSize = 6'u8,
    planes = 37,
    components = 1,
    precinct = 15'u8,
    options = J2kOptions(),
): Tile =
  ## A tile of the given shape whose bands all have `planes` bit-planes.
  var
    canvas =
      Canvas(image: rect(0, 0, width, height), tileWidth: width, tileHeight: height)
    params = CodingParams(
      levels: levels, blockWidth: blockSize, blockHeight: blockSize, wavelet: wave53
    )
    quant = Quantisation(kind: quantNone, guardBits: 7, count: 1 + 3 * levels)
  for _ in 0 ..< components:
    canvas.components.add Component(dx: 1, dy: 1, precision: 8)
  for r in 0 .. levels:
    params.precincts[r] = Precinct(x: precinct, y: precinct)
  for i in 0 ..< int(quant.count):
    quant.steps[i].exponent = int16(planes - 6) # T.800 E-2.
  let styles = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(packets: PacketStyle(layers: 1), coding: params),
      hasQuant: true,
      quant: quant,
    )
  )
  var refused: set[J2kFeature]
  result = Tile(
    components: planned(canvas, styles, refused, options),
    data: data,
    span: span(0, data.len),
  )
  doAssert refused == {}, $refused

proc testWorkedExample() =
  # T.800 Tables J.20 and J.21. Of the bands at resolution 1 only LH has a block.
  let
    stream = opened(Example)
    got = stream.read()
  doAssert stream.span == span(82, 16)
  doAssert got.status == j2Ok and got.past == 98, "Both packets end where the tile does"
  doAssert got.blocks.pieces ==
    @[
      Piece(
        planes: 9,
        zeroPlanes: 3,
        passes: 16,
        band: LL,
        bounds: rect(0, 0, 1, 5),
        spans: @[span(85, 6)],
      ),
      Piece(
        resolution: 1,
        planes: 10,
        zeroPlanes: 7,
        passes: 7,
        band: LH,
        bounds: rect(0, 0, 1, 4),
        spans: @[span(95, 3)],
      ),
    ]

proc testEveryPrefix() =
  # Headers of 3 and 4 bytes, bodies of 6 and 3.
  let
    stream = opened(Example)
    whole = stream.read().blocks.pieces
  for length in 0'i64 .. 16:
    var cut = stream
    cut.span.len = length
    let
      got = cut.read()
      left = [length - 3, length - 13]
      full = [6'i64, 3]
    doAssert got.status == (if length == 16: j2Ok else: j2CutData), $length
    doAssert got.past - 82 == (if length < 9: 0 elif length < 16: 9 else: 16)
    var want: seq[Piece]
    for i in 0 .. 1:
      if left[i] > 0:
        want.add whole[i]
        want[^1].spans[0].len = min(left[i], full[i])
    doAssert got.blocks.pieces == want, "What a cut leaves of the example at " & $length

proc testPassCounts() =
  for passes in [1, 2, 3, 4, 5, 6, 7, 35, 36, 37, 38, 108, 109]:
    let
      header = packed("1 1 1" & passCode(passes) & lengthCode(5, passes))
      got = tile(header & body(5)).read()
    doAssert got.status == j2Ok, $passes
    doAssert got.blocks.pieces[0].passes == passes, "T.800 Table B.4: " & $passes
    doAssert got.blocks.pieces[0].spans == @[span(header.len, 5)], $passes
    doAssert got.past == header.len + 5
  # 37 planes have 109 passes at most, so the rest of the table can be read and not be true.
  for passes in [110, 163, 164]:
    let header = packed("1 1 1" & passCode(passes) & lengthCode(5, passes))
    doAssert tile(header & body(5)).read().status == j2BadPacket, $passes

proc testPassesOfUnwantedBlocks() =
  # The left one of two blocks has a pass too many. A request for the right one hears of it.
  let
    header = packed("1 11 1 1100 0 0000  1 1 0 0 000")
    right = J2kOptions(region: J2kRect(x: 64, width: 64, height: 64))
  for (planes, want) in [(2, j2Ok), (1, j2BadPacket)]:
    let stream =
      tile(header, width = 128, height = 64, planes = planes, options = right)
    doAssert stream.read().status == want, "Passes for " & $planes & " planes"

proc testZeroPlanes() =
  # With 8 planes, 7 empty ones leave one to code.
  for zero in [0, 7]:
    let got = tile(packed("1 1" & repeat('0', zero) & "1 0 0 000"), planes = 8).read()
    doAssert got.status == j2Ok and got.blocks.pieces[0].zeroPlanes == zero
  let all = tile(packed("1 1" & repeat('0', 8) & "1 0 0 000"), planes = 8)
  doAssert all.read().status == j2BadPacket, "No pass can code an empty band"
  # A longer run ends at the bound, not at the end of the data.
  let run = tile(packed("1 1" & repeat('0', 9)), planes = 8)
  doAssert run.read().status == j2BadPacket, "More empty planes than the band has"
  for planes in [0, -3]:
    let none = tile(packed("1 1 1 0 0 000"), planes = planes)
    doAssert none.read().status == j2BadPacket, "A band without planes has no passes"

proc testLengths() =
  # Lblock takes any number of bits up to a bound, and a length need not use them.
  for lengthBits in [3, 4, 32, 33, 48]:
    let
      header = packed("1 1 1 0" & lengthCode(5, 1, lengthBits))
      got = tile(header & body(5)).read()
    doAssert got.status == j2Ok and got.blocks.pieces[0].spans == @[span(header.len, 5)],
      "A length of " & $lengthBits & " bits"
  doAssert tile(packed("1 1 1 0" & repeat('1', 46))).read().status == j2BadPacket,
    "A run of ones ends at a bound"
  for length in [6'i64, 1'i64 shl 32 + 5, 1'i64 shl 48 - 1]:
    let
      header = packed("1 1 1 0" & lengthCode(length, 1, 48))
      got = tile(header & body(5)).read()
    doAssert got.status == j2CutData, "A length past the end: " & $length
    doAssert got.blocks.pieces[0].spans == @[span(header.len, 5)]
    doAssert got.past == 0

proc testEmptyPackets() =
  # What a header does not need of its last byte is padding.
  let got = tile(@[0x7F'u8, 0x00, 0xC0], levels = 2).read()
  doAssert got.status == j2CutData and got.past == 2 and got.blocks.list.len == 0
  # The packet after an empty one is read with trees of its own.
  let filled = packed("1 1 1 0 0 011") & body(3)
  let later = tile(@[0x00'u8] & filled, components = 2).read()
  doAssert later.status == j2Ok and later.past == 5
  doAssert later.blocks.pieces.len == 1 and later.blocks.pieces[0].component == 1
  # One after a full packet has no body, whatever the one before said.
  let before = tile(filled & @[0x00'u8] & body(9), components = 2).read()
  doAssert before.status == j2Ok and before.past == 5
  doAssert before.blocks.pieces.len == 1 and before.blocks.pieces[0].component == 0

proc testNoBlocks() =
  # Resolution 1 of a single sample has a precinct, and none of its bands has a sample. Its
  # packet should be empty. One that says it is not has nothing more to say.
  for last in [0x00'u8, 0x80]:
    let got = tile(@[0x00'u8, last], width = 1, height = 1, levels = 1).read()
    doAssert got.status == j2Ok and got.past == 2 and got.blocks.list.len == 0

proc testUnequalLevels() =
  # The second component has resolution 0 alone. Its shape differs from that of the packets
  # before and after, so the trees are built anew for each.
  let
    low = packed("1 1 1 0 0 001") & body(1)
    high = packed("1 1 1 0 0 001 1 1 0 0 001 1 1 0 0 001") & body(3)
  var stream = tile(low & low & high, levels = 1, components = 2)
  let other = tile(@[], levels = 0, components = 2, planes = 20)
  stream.components[1] = other.components[1]
  let got = stream.read()
  doAssert got.status == j2Ok and got.past == stream.data.len
  var places: seq[(int, int, SubBand, Rect, int)]
  for p in got.blocks.pieces:
    places.add (p.component, p.resolution, p.band, p.bounds, p.planes)
  let small = rect(0, 0, 4, 4)
  doAssert places ==
    @[
      (0, 0, LL, small, 37),
      (1, 0, LL, rect(0, 0, 8, 8), 20),
      (0, 1, HL, small, 37),
      (0, 1, LH, small, 37),
      (0, 1, HH, small, 37),
    ]

proc testBlockAfterOneLeftOut() =
  # Two blocks, of which the packet leaves out the first (T.800 B.10.4). The second has 5 of
  # 10 planes empty, 13 passes and 200 bytes.
  let
    header = packed("1 101 0010001 111100111 110 11001000")
    got = tile(header & body(200), width = 128, height = 64, planes = 10).read()
  doAssert header == @[0xD2'u8, 0x3E, 0x7D, 0x90]
  doAssert got.status == j2Ok and got.past == 204
  doAssert got.blocks.pieces ==
    @[
      Piece(
        planes: 10,
        zeroPlanes: 5,
        passes: 13,
        bounds: rect(64, 0, 128, 64),
        spans: @[span(4, 200)],
      )
    ]

proc testBandExponents() =
  # HL, LH and HH of one resolution have exponents of their own (T.800 E-2), and so their own
  # planes. Each block has all but one of them empty.
  var header = "1"
  for planes in [10, 14, 18]:
    header.add "1" & repeat('0', planes - 1) & "1 0 0 001"
  let data = @[0x00'u8] & packed(header) & body(3)
  var stream = tile(data, levels = 1)
  for i, exponent in [4, 8, 12]:
    stream.components[0].style.quant.steps[i + 1].exponent = int16(exponent)
  let got = stream.read()
  doAssert got.status == j2Ok and got.past == data.len
  var bands: seq[(SubBand, int, int)]
  for p in got.blocks.pieces:
    bands.add (p.band, p.planes, p.zeroPlanes)
  doAssert bands == @[(HL, 10, 9), (LH, 14, 13), (HH, 18, 17)]

const
  # The first packet of T.800 Table B.5: 3 by 2 blocks, of which it includes the first two.
  TableB5 = "1 111 000111 1100 0 0100 1 01 10 10 00100 0 0 0"
  TableB5Bytes = 5

proc testPlannedBlocks() =
  let data = packed(TableB5) & body(8)
  doAssert data.len == TableB5Bytes + 8
  let whole = tile(data, width = 192, height = 128).read()
  doAssert whole.status == j2Ok and whole.past == data.len
  let
    first = Piece(
      planes: 37,
      zeroPlanes: 3,
      passes: 3,
      bounds: rect(0, 0, 64, 64),
      spans: @[span(5, 4)],
    )
    second = Piece(
      planes: 37,
      zeroPlanes: 4,
      passes: 2,
      bounds: rect(64, 0, 128, 64),
      spans: @[span(9, 4)],
    )
  doAssert whole.blocks.pieces == @[first, second]
  for (x, y, want) in [
    (63, 0, @[first]),
    (64, 0, @[second]),
    (127, 63, @[second]),
    (128, 0, @[]),
    (64, 64, @[]),
  ]:
    let
      options = J2kOptions(region: J2kRect(x: x, y: y, width: 1, height: 1))
      got = tile(data, width = 192, height = 128, options = options).read()
    doAssert got.status == j2Ok and got.past == whole.past
    doAssert got.blocks.pieces == want, "Blocks for the sample at " & $x & ", " & $y

proc testCutInTheBody() =
  # A header is whole or worth nothing. After the cut no block is kept, wanted or not.
  let data = packed(TableB5) & body(8)
  for length in 0 .. data.len:
    var stream = tile(data, width = 192, height = 128)
    stream.span.len = length
    let got = stream.read()
    doAssert got.status == (if length == data.len: j2Ok else: j2CutData)
    var sizes: seq[int64]
    for piece in got.blocks.pieces:
      sizes.add piece.size
    let there = length - TableB5Bytes
    let want =
      if there <= 0:
        @[]
      elif there <= 4:
        @[int64(there)]
      else:
        @[4'i64, there - 4]
    doAssert sizes == want, "Bytes of the blocks after " & $length
  # The first block is not wanted, and the cut in it still ends the packet.
  let right = J2kOptions(region: J2kRect(x: 64, width: 64, height: 64))
  var stream = tile(data, width = 192, height = 128, options = right)
  stream.span.len = TableB5Bytes + 2
  let got = stream.read()
  doAssert got.status == j2CutData and got.blocks.list.len == 0

proc testDamageKeepsWhatCame() =
  # Damage in the second header of the example: the block of the first packet stays.
  for (at, value) in [(91, 0xC0'u8), (91, 0xFF), (92, 0x00)]:
    var stream = opened(Example)
    if value == 0xFF:
      stream.data[at] = value
      stream.data[at + 1] = 0x80 # Not a stuffed zero bit.
    else:
      stream.data[at] = value
      stream.data[at + 1] = 0x00 # More empty planes than the band has.
    let got = stream.read()
    doAssert got.status == j2BadPacket, $at
    doAssert got.past == 91
    doAssert got.blocks.pieces == opened(Example).read().blocks.pieces[0 .. 0]

proc testRefusals() =
  let sound = opened(Example)

  proc refused(change: proc(style: var Style), component = 1): J2kFeature =
    # A second component, so that the last one's style is looked at too.
    var stream = sound
    stream.components.add stream.components[0]
    change(stream.components[component].style)
    let got = stream.read()
    doAssert got.status == j2UnsupportedFeature
    doAssert got.blocks.list.len == 0, "A refusal comes before any packet"
    result = got.feature
    var bytes = -1'i64
    var feature: J2kFeature
    if result notin {j2fRlcp}:
      doAssert packetMemory(stream.components, bytes, feature) == j2UnsupportedFeature
      doAssert feature == result and bytes == -1

  var names: set[J2kFeature]
  names.incl refused(
    proc(s: var Style) =
      s.packets.layers = 2
  )
  doAssert names == {j2fMultipleLayers}
  names.incl refused(
    proc(s: var Style) =
      s.packets.sop = true
  )
  names.incl refused(
    proc(s: var Style) =
      s.packets.eph = true
  )
  names.incl refused(
    proc(s: var Style) =
      s.quant.kind = quantPart2
  )
  names.incl refused(
    proc(s: var Style) =
      s.coding.blockFlags = {flagTerminateAll}
  )
  names.incl refused(
    proc(s: var Style) =
      s.coding.blockFlags = {flagBypass}
  )
  names.incl refused(
    proc(s: var Style) =
      s.coding.blockCoder = blockHt
  )
  doAssert names == PacketsUnsupportedFeatures, $names

  # The order of the tile's packets is taken from the first component.
  doAssert refused(
    proc(s: var Style) =
      s.packets.progression = progRlcp,
    component = 0,
  ) == j2fRlcp

proc testSeveralLengths() =
  # A block of two passes and three bytes, with a length for each pass (T.800 B.10.7.2). Read
  # as one length, or as two that are added, it would be j2Ok and give a wrong picture.
  let sound = tile(packed("1 1 1" & passCode(2) & "0 001 010") & body(3))
  for (flags, coder, name) in [
    ({flagTerminateAll}, blockMq, j2fTermAll),
    ({flagTerminateAll, flagPredictable}, blockMq, j2fTermAll),
    ({flagBypass}, blockMq, j2fBypass),
    ({flagBypass, flagTerminateAll}, blockMq, j2fBypass),
    ({}, blockHt, j2fHighThroughput),
    ({}, blockHtMixed, j2fHighThroughput),
    ({flagTerminateAll}, blockHt, j2fHighThroughput),
  ]:
    # `split` is asked after the markers. A name that came from it alone would be j2fSop here.
    for sop in [false, true]:
      var stream = sound
      stream.components[0].style.coding.blockFlags = flags
      stream.components[0].style.coding.blockCoder = coder
      stream.components[0].style.packets.sop = sop
      let got = stream.read()
      doAssert got.status == j2UnsupportedFeature, $name & ": " & $got.status
      doAssert got.feature == name, $name & ": " & $got.feature
      doAssert got.blocks.list.len == 0, $name
  # The other flags leave a block one length.
  var others = sound
  others.components[0].style.coding.blockFlags =
    {flagReset, flagCausal, flagPredictable, flagSegmentation}
  doAssert others.read().status == j2Ok

proc testInvalidRequests() =
  let sound = opened(Example)
  var none = sound
  none.components.setLen(0)
  doAssert none.read().status == j2InvalidRequest, "A tile has a component"
  var steps = sound
  steps.components[0].style.quant.count = 3
  doAssert steps.read().status == j2InvalidRequest, "A step for each band"
  var planes = sound
  planes.components[0].style.quant.steps[0].exponent = 37 # With 2 guard bits.
  doAssert planes.read().status == j2InvalidRequest, "38 planes are no style's"
  var before = sound
  before.span.offset = -1
  doAssert before.read().status == j2InvalidRequest, "A span before the data"
  var beyond = sound
  beyond.span.len = high(int64)
  let got = beyond.read()
  doAssert got.status == j2CutData and got.past == -1, "A span past the data"

proc testExponentsPastTheirBound() =
  # `resolve` gives an exponent from -31 to 31. A style made by hand can hold any other.
  proc read(exponent: int, guardBits = 2'u8): Outcome =
    var stream = opened(Example)
    stream.components[0].style.quant.guardBits = guardBits
    stream.components[0].style.quant.steps[0].exponent = int16(exponent)
    stream.read()

  for (exponent, guardBits) in [(37, 2'u8), (high(int16).int, 2), (0, 39), (0, 255)]:
    let got = read(exponent, guardBits)
    doAssert got.status == j2InvalidRequest, $exponent & " and " & $guardBits
    doAssert got.blocks.list.len == 0 and got.past == 82, "Refused before any packet"
  # The most planes there are, and the example's block reads with them.
  let most = read(36)
  doAssert most.status == j2Ok and most.blocks.pieces[0].planes == 37
  # A band without planes is let in, and the block that a packet brings of it is damage.
  for exponent in [-1, -2, int(low(int16))]:
    let got = read(exponent)
    doAssert got.status == j2BadPacket and got.blocks.list.len == 0, $exponent

func tilesToRead(file: string): int =
  result = 1
  for (name, tiles) in SeveralTiles:
    if name == file:
      result = tiles

func refusals(file: string): set[J2kFeature] =
  for (feature, files) in RefusedPictures:
    if file in files:
      result.incl feature

proc testPictures() =
  # Each tile ends with its last packet, so one wrong length anywhere misses the end. A
  # picture that needs a feature not built yet is refused by the name of that feature.
  const Refusable =
    PacketsUnsupportedFeatures + OrderUnsupportedFeatures + SegmentsUnsupportedFeatures
  var
    seen: seq[string]
    pictures = 0
  for r in references():
    if r.file notin seen:
      seen.add r.file
      let file = tilesOf(r.fileBytes, name = r.file)
      var
        features = file.refused
        read = 0
      for i, stream in file.tiles:
        let
          got = stream.read()
          name = r.file & ", tile " & $i
        if got.status == j2UnsupportedFeature:
          doAssert got.feature in Refusable, name & ": " & $got.feature
          features.incl got.feature
        else:
          doAssert got.status == j2Ok, name & ": " & $got.status
          doAssert got.past == stream.span.offset + stream.span.len,
            name & " to its end"
          inc read
      let known = r.file.refusals
      doAssert features == known,
        r.file & ": refused for " & $features & ", in the table for " & $known
      let tiles = if known == {}: r.file.tilesToRead else: 0
      doAssert read == tiles, r.file & ": " & $read & " tiles read, not " & $tiles
      if read > 0:
        inc pictures
  for (_, files) in RefusedPictures:
    for file in files:
      doAssert file in seen, file & " is not in the manifest"
  for (file, _) in SeveralTiles:
    doAssert file in seen, file & " is not in the manifest"
  doAssert pictures == PicturesRead, $pictures & " pictures read, not " & $PicturesRead

proc testComponentSettings() =
  # The components of mixed53.j2k have 8, 12 and 5 bits and steps of their own: the last two by
  # a QCC each. Of its two layers the first is read, so that it need not wait for layers.
  const Gains: array[SubBand, int] = [LL: 0, HL: 1, LH: 1, HH: 2] # T.800 Table E.1.
  var stream = opened(reference("mixed53.j2k", 0).fileBytes)
  for tc in stream.components.mitems:
    doAssert tc.style.packets.layers == 2
    tc.style.packets.layers = 1
  let got = stream.read()
  doAssert got.status == j2Ok and got.past < stream.span.offset + stream.span.len
  var blocks: array[3, int]
  for p in got.blocks.pieces:
    # T.800 E-2 with two guard bits, and E-4.
    let planes = 2 + [8, 12, 5][p.component] + Gains[p.band] - 1
    doAssert p.planes == planes, "Component " & $p.component & ", " & $p.band
    inc blocks[p.component]
  doAssert 0 notin blocks, $blocks

proc testTileInTwoParts() =
  # The worked example cut in two, so that joining parts needs no picture that may be refused.
  let
    whole = opened(Example)
    first = int(whole.span.offset)
    packets = whole.data[first ..< first + int(whole.span.len)]
  proc part(number: uint8, data: seq[byte]): seq[byte] =
    # T.800 A.4.2: SOT with the length of the part and two parts in all, then SOD.
    @[0xFF'u8, 0x90, 0, 10, 0, 0, 0, 0, 0, byte(14 + data.len), number, 2, 0xFF, 0x93] &
      data

  let
    file =
      Example[0 ..< first - 14] & part(0, packets[0 ..< 5]) & part(1, packets[5 .. ^1]) &
      @[0xFF'u8, 0xD9]
    stream = opened(file)
    got = stream.read()
  doAssert stream.data == packets, "The data of both parts"
  doAssert got.status == j2Ok and got.past == packets.len
  doAssert got.blocks.pieces.len == whole.read().blocks.pieces.len

proc testPartsOfPictures() =
  # A smaller request keeps the blocks of the whole one that lie in its windows, no others.
  for file in ["grey53blocks.jp2", "rgb53.jp2", "rgb97mct.jp2", "grey53offset.jp2"]:
    let
      data = reference(file, 0).fileBytes
      all = opened(data).read().blocks.pieces
    for options in [
      J2kOptions(reduce: 1),
      J2kOptions(reduce: 2),
      J2kOptions(region: J2kRect(x: 40, y: 30, width: 1, height: 1)),
      J2kOptions(reduce: 1, region: J2kRect(x: 3, y: 5, width: 9, height: 20)),
    ]:
      let
        stream = opened(data, options)
        got = stream.read()
      var want: seq[Piece]
      for piece in all:
        let
          window =
            stream.components[piece.component].windowOf(piece.resolution, piece.band)
          b = piece.bounds
        if max(b.x0, window.x0) < min(b.x1, window.x1) and
            max(b.y0, window.y0) < min(b.y1, window.y1):
          want.add piece
      doAssert got.status == j2Ok
      # The packets of the resolutions that a reduced size leaves out are not read.
      let tileEnd = stream.span.offset + stream.span.len
      doAssert (got.past < tileEnd) == (options.reduce > 0), file
      doAssert options.reduce == 0 or want.len < all.len, "Fewer levels, fewer blocks"
      doAssert got.blocks.pieces == want, file

proc testPrefixesOfAPicture() =
  let
    stream = opened(reference("grey53blocks.jp2", 0).fileBytes)
    whole = stream.read().blocks.pieces
  for length in 0'i64 ..< stream.span.len:
    var cut = stream
    cut.span.len = length
    let
      got = cut.read()
      kept = got.blocks.pieces
    doAssert got.status == j2CutData, $length
    doAssert kept.len <= whole.len
    for i, piece in kept:
      var want = whole[i]
      if i == kept.high and piece.size < want.size:
        doAssert want.spans[0].offset + piece.size == stream.span.offset + length
        want.spans[0].len = piece.size
      doAssert piece == want, "Block " & $i & " of the first " & $length & " bytes"

testWorkedExample()
testEveryPrefix()
testPassCounts()
testPassesOfUnwantedBlocks()
testZeroPlanes()
testLengths()
testEmptyPackets()
testNoBlocks()
testUnequalLevels()
testBlockAfterOneLeftOut()
testBandExponents()
testPlannedBlocks()
testCutInTheBody()
testDamageKeepsWhatCame()
testRefusals()
testSeveralLengths()
testInvalidRequests()
testExponentsPastTheirBound()
testPictures()
testComponentSettings()
testTileInTwoParts()
testPartsOfPictures()
testPrefixesOfAPicture()
