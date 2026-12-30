## Checks the markers among the packets of a tile (T.800 A.8): SOP, which may stand before a
## packet, and EPH, which ends every header where Scod asks for it. The packets are those of
## reference pictures of every order, with markers put between them here, and some made by hand.
## tdecode.nim holds the pictures that come with markers to their samples.
## While packetcounts.nim refused both, the first test failed with j2UnsupportedFeature. Each of
## these was changed alone, and a test here failed. In packetmarkers.nim: the look whether an SOP
## is there, the step over it, the checks of its length and of its counter, the turn of the
## counter to zero, the check of EPH, and the first byte of a marker judged alone. In packets.nim:
## either flag of Scod asked for, the EPH behind the header of an empty packet, the layer given in
## place of the number of the packet, and `past` moved behind an SOP.

import std/[assertions, sequtils, strutils]
import nimJPEG2000io
import nimJPEG2000io/[budget, coding, grid, tables, types]
import decoding except stream
import packetstreams
from packetwriter import packed, rect

const
  Sop = [0xFF'u8, 0x91]
  Eph = [0xFF'u8, 0x92]
  SopBytes = 6

type
  Bounds = object ## A packet in the data.
    span: int ## The tile-part it lies in.
    first, body, past: int64

  Rule = enum ## Before which packets an SOP is put.
    none
    everySecond
    all

func sop(number: int): seq[byte] =
  @Sop & @[0'u8, 4, uint8(number shr 8 and 0xFF), uint8(number and 0xFF)]

proc bounds(tile: Tile): seq[Bounds] =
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

proc marked(tile: Tile, packets: seq[Bounds], rule: Rule, eph: bool): Tile =
  ## The same packets with markers between them, each part still with its own.
  result = Tile(components: tile.components)
  for tc in result.components.mitems:
    tc.style.packets.sop = rule != none
    tc.style.packets.eph = eph
  for i, packet in packets:
    while result.spans.len <= packet.span:
      result.spans.add span(result.data.len, 0)
    if rule == all or rule == everySecond and i mod 2 == 1:
      result.data.add sop(i)
    result.data.add tile.data[int(packet.first) ..< int(packet.body)]
    if eph:
      result.data.add Eph
    result.data.add tile.data[int(packet.body) ..< int(packet.past)]
    result.spans[^1].len = result.data.len - result.spans[^1].offset

func contents(tile: Tile, got: Outcome): seq[(Piece, seq[byte])] =
  ## The blocks with their bytes in place of where these lie.
  for piece in got.blocks.pieces:
    var
      bytes: seq[byte]
      plain = piece
    for i, span in piece.spans:
      bytes.add tile.data[int(span.offset) ..< int(span.offset + span.len)]
      plain.spans[i].offset = 0
    result.add (plain, bytes)

proc testEveryOrder() =
  # Layers, precincts and tile-parts, whole and as a smaller size of a region.
  let requests = [ # Clang takes no constant that holds a nil closure.
    J2kOptions(),
    J2kOptions(reduce: 1),
    J2kOptions(reduce: 1, region: J2kRect(x: 3, y: 2, width: 9, height: 20)),
  ]
  for file in [
    "rgb53lrcp.jp2", "rgb53rlcp.jp2", "rgb53rpcl.jp2", "rgb53pcrl.jp2", "rgb53cprl.jp2",
    "rgb53tpr.j2k", "rgb53rpclparts.j2k", "grey53prectiny.j2k", "grey53termallparts.j2k",
  ]:
    let
      data = fixture(file)
      packets = opened(data).bounds
    doAssert packets.len > 5, file
    for options in requests:
      let
        plain = opened(data, options)
        want = plain.read()
      doAssert want.status == j2Ok and want.blocks.list.len > 0, file
      for rule in Rule:
        for eph in [false, true]:
          let
            tile = plain.marked(packets, rule, eph)
            got = tile.read()
            name = file & ", SOP " & $rule & ", EPH " & $eph
          doAssert got.status == j2Ok, name & ": " & $got.status
          doAssert tile.contents(got) == plain.contents(want), name
          if options == J2kOptions():
            doAssert got.past == tile.data.len and got.inSpan == tile.spans.high, name

proc empties(
    data: seq[byte],
    layers = 2,
    levels = 0,
    sop = true,
    eph = false,
    spans: seq[Span] = @[],
): Tile =
  ## A tile of 8 by 8 samples, one component and one block a band, for packets made by hand.
  let canvas = Canvas(
    image: rect(0, 0, 8, 8),
    tileWidth: 8,
    tileHeight: 8,
    components: @[Component(dx: 1, dy: 1, precision: 8)],
  )
  var
    params =
      CodingParams(levels: levels, blockWidth: 6, blockHeight: 6, wavelet: wave53)
    quant = Quantisation(kind: quantNone, guardBits: 7, count: 1 + 3 * levels)
    refused: set[J2kFeature]
  for r in 0 .. levels:
    params.precincts[r] = Precinct(x: 15, y: 15)
  for step in 0 ..< int(quant.count):
    quant.steps[step].exponent = 31
  let packets = PacketStyle(layers: uint16(layers), sop: sop, eph: eph)
  result = inOnePart(
    planned(
      canvas,
      CodingSet(
        main: CodingHeader(
          hasCod: true,
          cod: Cod(packets: packets, coding: params),
          hasQuant: true,
          quant: quant,
        )
      ),
      refused,
    ),
    data,
  )
  doAssert refused == {}, $refused
  if spans.len > 0:
    result.spans = spans

proc expect(tile: Tile, status: J2kStatus, past: int, name: string) =
  let got = tile.read()
  doAssert (got.status, got.past) == (status, int64(past)),
    name & ": " & $got.status & " at " & $got.past

proc testDamagedSop() =
  # The marker of the first packet, or of the second behind one with a marker or without.
  for before in [@[], sop(0) & @[0'u8], @[0'u8]]:
    let
      number = int(before.len > 0)
      layers = number + 1
    empties(before & sop(number) & @[0'u8], layers).expect(
      j2Ok, before.len + SopBytes + 1, "sound"
    )
    for (at, value) in [
      (2, 1), (3, 3), (3, 5), (4, 1), (5, number + 1), (5, (number + 255) and 0xFF)
    ]:
      var data = before & sop(number) & @[0'u8]
      data[before.len + at] = uint8(value)
      empties(data, layers).expect(
        j2BadPacket, before.len, "byte " & $at & " is " & $value
      )
    # A wrong byte tells more than the end of the data behind it.
    empties(before & @Sop & @[1'u8], layers).expect(j2BadPacket, before.len, "length")
  empties(sop(0) & sop(0) & @[0'u8], 1).expect(j2BadPacket, 0, "two markers")

proc testCounterStartsAgain() =
  # 131,070 packets of one byte, all with a marker, or only the first behind 65,535.
  const
    Layers = 65_535
    Turn = 1 shl 16
  var every, one = newSeqOfCap[byte](2 * Layers * (SopBytes + 1))
  for i in 0 ..< 2 * Layers:
    every.add sop(i)
    every.add 0
    if i == Turn:
      one.add sop(0)
    one.add 0
  empties(every, Layers, levels = 1).expect(j2Ok, every.len, "all with a marker")
  empties(one, Layers, levels = 1).expect(j2Ok, one.len, "one marker")
  one[Turn + 5] = 1
  empties(one, Layers, levels = 1).expect(j2BadPacket, Turn, "one off, behind the turn")

proc testMissingEph() =
  proc tile(data: seq[byte]): Tile =
    empties(data, sop = false, eph = true)

  let two = @[0'u8] & @Eph & @[0'u8] & @Eph
  tile(two).expect(j2Ok, 6, "sound")
  tile(@[0'u8, 0] & @Eph).expect(j2BadPacket, 0, "missing behind the first")
  tile(two[0 .. 3] & @[0'u8, 0]).expect(j2BadPacket, 3, "missing behind the second")
  tile(two[0 .. 4] & @[0x93'u8]).expect(j2BadPacket, 3, "another marker")
  tile(two[0 .. 3] & @[0'u8]).expect(j2BadPacket, 3, "one byte, not of the marker")
  tile(two[0 .. 3]).expect(j2CutData, 3, "no byte")
  tile(two[0 .. 4]).expect(j2CutData, 3, "half a marker")

proc testHeadersWithFF() =
  # One pass of 255 bytes in a block with six empty planes: the last header byte is FF, so a byte
  # is stuffed behind it. And 32 passes of one byte: the first byte is FF and no marker.
  let
    ending = packed("1 1 0000001 0 111110 11111111")
    starting = packed("1 1 1 111111010 0 00000001")
  doAssert ending == @[0xC0'u8, 0xBE, 0xFF, 0]
  doAssert starting[0] == 0xFF and starting[^1] != 0xFF
  for (header, length) in [(ending, 255), (starting, 1)]:
    for before in [@[], sop(0)]:
      let
        data = before & header & @Eph & newSeqWith(length, 0x55'u8)
        tile = empties(data, layers = 1, eph = true)
      tile.expect(j2Ok, data.len, $header)
      doAssert tile.read().blocks.pieces[0].spans == @[span(data.len - length, length)],
        $header
  empties(ending[0 .. 2] & @Eph & newSeq[byte](255), layers = 1, eph = true).expect(
    j2BadPacket, 0, "without the stuffed byte"
  )

proc testNotSignalled() =
  # No marker is looked for, and none is a header.
  empties(sop(0) & @[0'u8, 0], sop = false).expect(j2BadPacket, 0, "SOP")
  empties(@[0'u8] & @Eph & @[0'u8]).expect(j2BadPacket, 1, "EPH")

proc testCutBetweenMarkerAndHeader() =
  # A part that ends behind an SOP, though the header is the first of the next one.
  let data = sop(0) & @[0'u8] & sop(1) & @[0'u8]
  proc parts(cut: int): Tile =
    empties(data, spans = @[span(0, cut), span(cut, data.len - cut)])

  parts(7).expect(j2Ok, data.len, "between the packets")
  for cut in 8 .. 13:
    parts(cut).expect(j2CutData, 7, "inside a packet, at " & $cut)

proc testPrefixes() =
  let
    data = fixture("grey53sopeph.j2k")
    tile = opened(data)
    start = int(tile.span.offset)
    past = start + int(tile.span.len)
    whole = data.decode
  var ends = @[start]
  for at in start + 1 ..< past - 1:
    if data[at .. at + 1] == @Sop:
      ends.add at
        # The end of the packet before. No other pair of bytes there is above FF8F.
  doAssert whole.r.ok and ends.len == 6, $ends.len
  var decoder: J2kDecoder
  for length in 0 ..< data.len - 2:
    let got = decoder.decode(data.toOpenArray(0, length - 1))
    doAssert got.r.status == j2CutData, $length & ": " & got.r.describe
    if length >= start:
      var cut = tile
      cut.span.len = length - start
      cut.expect(j2CutData, ends.filterIt(it <= length)[^1], "prefix " & $length)
  doAssert decoder.decode(data) == whole

func without(packets: string): string =
  ## The packets without their markers. No other bytes there are above FF8F.
  var i = 0
  while i < packets.len:
    let next = packets[i ..< min(i + 2, packets.len)]
    if next == "\xFF\x91":
      i += SopBytes
    elif next == "\xFF\x92":
      i += 2
    else:
      result.add packets[i]
      inc i

proc testScodOfATile() =
  # A COD of its own gives one tile markers, or takes them from it. A COC changes nothing.
  let
    picture = tiled("grey53sopephtiles.j2k")
    whole = picture.toBytes.decode
    at = picture.lead.find("\xFF\x52")
    cod = picture.lead[at ..< at + Coding.len]
  doAssert whole.r.ok and ord(cod[4]) == 6 and picture.parts.len == 8
  var none = cod
  none[4] = '\x00'
  for tile in 0 .. 3:
    for marked in [false, true]:
      # `marked` is the tile with the COD, and the others are not as it is.
      var mixed = picture
      if marked:
        mixed.lead[at + 4] = '\x00'
      for part in mixed.parts.mitems:
        if part.tile == tile and part.number == 0:
          part.header = if marked: cod else: none
        if (part.tile == tile) != marked:
          part.packets = part.packets.without
      doAssert mixed.toBytes.decode.pixels == whole.pixels, $tile & ", " & $marked
  var own = picture
  own.lead.insert("\xFF\x53\x00\x09\x00\x00" & cod[9 .. 13], at + cod.len)
  doAssert own.toBytes.decode.pixels == whole.pixels, "beside a COC"

proc testDamagedPicture() =
  # What came before the packet with the wrong counter is shown.
  var data = fixture("grey53sop.j2k")
  let
    whole = data.decode
    tile = opened(data)
  var at = int(tile.span.offset + tile.span.len) - SopBytes
  while data[at .. at + 1] != @Sop:
    dec at
  inc data[at + 5]
  let got = data.decode
  doAssert got.r.status == j2BadPacket and got.r.written == whole.r.written
  doAssert got.pixels != whole.pixels and not got.pixels.isBlack

proc testCost() =
  # The markers take no work and no memory: the least limits are those of the plain packets.
  let
    plain = opened(fixture("grey53prectiny.j2k"))
    tile = plain.marked(plain.bounds, all, true)
  var work, memory: array[2, int64]
  for i, stream in [plain, tile]:
    for (least, ofWork) in [(addr work[i], true), (addr memory[i], false)]:
      var past = 1'i64 shl 30
      while least[] < past:
        let half = (least[] + past) div 2
        var budget =
          if ofWork:
            budgetOf(work = half)
          else:
            budgetOf(memory = half)
        if stream.read(budget).status == j2Ok:
          past = half
        else:
          least[] = half + 1
  doAssert work[0] == work[1] and memory[0] == memory[1], $work & " " & $memory

testEveryOrder()
testDamagedSop()
testCounterStartsAgain()
testMissingEph()
testHeadersWithFF()
testNotSignalled()
testCutBetweenMarkerAndHeader()
testPrefixes()
testScodOfATile()
testDamagedPicture()
testCost()
