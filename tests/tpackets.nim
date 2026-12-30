## Checks the packets of a tile: T.800 B.9, B.10 and the worked example J.10.3.
## Without packets.nim the import fails. Each of these was taken out of packets.nim or
## packetcounts.nim alone, and a test here failed: every refusal of `checkStyle` and of a quantiser
## of Part 2; the checks for no components, too few steps, too many planes and a span outside the
## data; the lower end of Mb, the count of a component's levels, the care for bands without blocks;
## the bounds on Lblock, on empty bit-planes and on passes; the comparison of shapes;
## the cut of a body, the rest of a cut block, the end of a block with no bytes left, the choice
## of wanted blocks, the body of an empty packet; the emptying of the list and of the spans; and
## the highest wanted resolution taken from one component alone. So did: a block's inclusion
## asked of the wrong layer, every packet read with the first component's geometry or checked
## against its style, and the steps of HL and LH swapped. `packetMemory` was also left
## out of `readPackets`. What reading costs is checked in tpacketlimits.nim, resolutions of
## several precincts in tpacketprecincts.nim, the reference pictures in tpacketpictures.nim.
## `testSeveralLengths` fails with each name of `severalLengths` taken out alone. Without
## j2fTermAll the tile was read as j2Ok; so it was without j2fBypass once `split` took that too.
## With the block coder asked last, TERMALL in a high-throughput block was named j2fTermAll.
## `testExponentsPastTheirBound` was seen to fail with the check for too many planes taken out of
## packetcounts.nim, and with the lower end taken out of `coding.bitPlanes`.
## The reduced RLCP tile failed with RLCP refused, with higher resolutions walked or counted,
## and with the last layer split off as for LRCP.
## RPCL failed with higher resolutions walked or with the heap omitted from the memory count.
## Reduced PCRL failed with its order refused, the heap left out, or the higher-resolution
## states omitted from the single-layer memory count.
## Reduced CPRL failed with the higher resolutions left out of the walk, the heap omitted
## from the table count, or the higher-resolution states left out with one layer.
## One byte too few was accepted after removing the packet tables' charge.

import std/[assertions, sequtils, strutils]
import nimJPEG2000io/[coding, grid, layout, packetcounts, packets, tables, types]
import packetstreams

const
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

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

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
  result = inOnePart(planned(canvas, styles, refused, options), data)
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
    doAssert packetMemory(stream.components, bytes, feature) == j2UnsupportedFeature
    doAssert feature == result and bytes == -1

  var names: set[J2kFeature]
  names.incl refused(
    proc(s: var Style) =
      s.packets.sop = true
  )
  doAssert names == {j2fSop}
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

  # The tile-wide SOP setting also refuses from the first component.
  doAssert refused(
    proc(s: var Style) =
      s.packets.sop = true,
    component = 0,
  ) == j2fSop

proc testReducedResolutionOrder(order: ProgressionOrder) =
  # One precinct per resolution, two layers. The two packets of resolution 0 are empty.
  var stream = tile(@[0'u8, 0], levels = 1, options = J2kOptions(reduce: 1))
  stream.components[0].style.packets.layers = 2
  stream.components[0].style.packets.progression = order
  let got = stream.read()
  doAssert got.status == j2Ok and got.past == 2 and got.inSpan == 0,
    $order & " at the last wanted packet: " & $got.status & " at " & $got.past
  stream.data.add @[0xFF'u8, 0xFF]
  stream.span.len = stream.data.len
  let beforeHigh = stream.read()
  doAssert beforeHigh.status == j2Ok and beforeHigh.past == 2,
    $order & " stops before the next resolution"
  stream.span.len = 1
  let cut = stream.read()
  doAssert cut.status == j2CutData and cut.past == 1, $order & " needs both layers"
  var reducedBytes, lowBytes, lrcpBytes: int64
  var feature: J2kFeature
  doAssert packetMemory(stream.components, reducedBytes, feature) == j2Ok
  var low = tile(@[0'u8, 0], width = 4, height = 4)
  low.components[0].style.packets.layers = 2
  doAssert packetMemory(low.components, lowBytes, feature) == j2Ok
  let tableExtra = if order == progRpcl: 80 else: 0
  doAssert reducedBytes == lowBytes + tableExtra,
    $order & " counts only the states and entries of the wanted row"
  stream.components[0].style.packets.progression = progLrcp
  doAssert packetMemory(stream.components, lrcpBytes, feature) == j2Ok
  doAssert reducedBytes - tableExtra < lrcpBytes,
    $order & " counts no states above the highest wanted resolution"

proc testPositionMemory(order: ProgressionOrder) =
  var stream = tile(@[0'u8, 0])
  stream.components[0].style.packets = PacketStyle(progression: order, layers: 2)
  var
    counts: PacketCounts
    feature: J2kFeature
  doAssert countPackets(stream.components, counts, feature) == j2Ok
  doAssert counts.table == 96 and counts.precincts == 1,
    $order & " counts a grid, head and offset"
  let memory = counts.list + sizeof(PrecinctState) + 96
  var short = budgetOf(memory = memory - 1)
  doAssert stream.read(short).status == j2LimitReached,
    $order & " needs every byte of its tables"
  var enough = budgetOf(memory = memory)
  doAssert stream.read(enough).status == j2Ok,
    $order & " succeeds at the exact packet memory limit"
  var
    shortWork = budgetOf(work = 52)
    enoughWork = budgetOf(work = 53)
  doAssert stream.read(shortWork).status == j2LimitReached,
    $order & " needs every unit of packet work"
  doAssert stream.read(enoughWork).status == j2Ok,
    $order & " succeeds at the exact packet work limit"

proc testReducedPositionOrder(order: ProgressionOrder) =
  for layers in [1'u16, 2]:
    let packets = newSeq[byte](2 * int(layers))
    var
      full = tile(packets, levels = 1)
      reduced = tile(packets, levels = 1, options = J2kOptions(reduce: 1))
      fullCounts, reducedCounts: PacketCounts
      feature: J2kFeature
    let style = PacketStyle(progression: order, layers: layers)
    full.components[0].style.packets = style
    reduced.components[0].style.packets = style
    let got = reduced.read()
    doAssert got.status == j2Ok and got.past == packets.len,
      $order & " reads both resolutions at layer count " & $layers
    doAssert countPackets(full.components, fullCounts, feature) == j2Ok
    doAssert countPackets(reduced.components, reducedCounts, feature) == j2Ok
    doAssert reducedCounts.states == fullCounts.states,
      $order & " counts higher-resolution states"
    doAssert reducedCounts.precincts == fullCounts.precincts
    doAssert reducedCounts.list < fullCounts.list, $order & " lists only wanted blocks"
    let table = if layers == 1: 176 else: 192
    doAssert reducedCounts.table == table, $order & " tables include all resolutions"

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

proc testTileInTwoParts(order: ProgressionOrder) =
  # The worked example cut in two between its packets, which T.800 B.11 allows, and inside the
  # first one, which it does not. More of this is in tpacketparts.nim.
  let
    whole = opened(Example)
    first = int(whole.span.offset)
    packets = whole.data[first ..< first + int(whole.span.len)]
  var lead = Example[0 ..< first - 14]
  lead[59] = byte(ord(order)) # The progression byte of COD (T.800 A.6.1).
  proc part(number: uint8, data: seq[byte]): seq[byte] =
    # T.800 A.4.2: SOT with the length of the part and two parts in all, then SOD.
    @[0xFF'u8, 0x90, 0, 10, 0, 0, 0, 0, 0, byte(14 + data.len), number, 2, 0xFF, 0x93] &
      data

  for (cut, status, blocks) in [(9, j2Ok, 2), (5, j2CutData, 1)]:
    let
      file =
        lead & part(0, packets[0 ..< cut]) & part(1, packets[cut .. ^1]) &
        @[0xFF'u8, 0xD9]
      stream = opened(file)
      got = stream.read()
    doAssert stream.spans.mapIt(it.len) == @[int64(cut), packets.len - cut]
    doAssert got.status == status and got.blocks.list.len == blocks,
      $order & " at " & $cut
    if status == j2Ok:
      doAssert got.past == stream.spans[1].offset + stream.spans[1].len
      doAssert got.inSpan == 1
    else:
      doAssert got.past == stream.spans[0].offset and got.inSpan == 0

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
testReducedResolutionOrder(progRlcp)
testReducedResolutionOrder(progRpcl)
testReducedPositionOrder(progPcrl)
testReducedPositionOrder(progCprl)
testPositionMemory(progRpcl)
testPositionMemory(progPcrl)
testPositionMemory(progCprl)
testSeveralLengths()
testInvalidRequests()
testExponentsPastTheirBound()
testTileInTwoParts(progLrcp)
testTileInTwoParts(progPcrl)
testTileInTwoParts(progCprl)
