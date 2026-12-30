## Checks the packets of a tile whose headers stand apart from their bodies (T.800 A.7.4 and A.7.5):
## the packets of reference pictures of every order are taken apart here, and what `readPackets`
## then reads is held to what it reads of them in one piece. Some are made by hand.
## tpackedpictures.nim has the same as whole codestreams.
## Each of these was changed alone, and a test here failed. In packetsource.nim: the SOP looked for
## before the header; one that is not the packet's own refused before an empty body, or passed over
## before another; a span-cut SOP before an empty body turned into `j2Ok`; EPH not stepped over; the
## headers not asked for in `isUsedUp`. In packets.nim:
## the SOP not looked for before the body, or also within the packets; either half of what tells a
## body, and `hasBody` left from the packet before.
## `hugeLengths` ended in an
## OverflowDefect with the lengths of a packet added up to tell whether it has a body.

import std/[assertions, sequtils]
import nimJPEG2000io
import nimJPEG2000io/[budget, coding, grid, tables, types]
import decoding except stream
import packetstreams
from packetwriter import
  FirstLengthBits, code, lengthCode, packed, passCode, rect, tagTree

type Rule = enum ## Before which bodies an SOP is put.
  none
  everySecond ## Also of the packets without a body.
  withBody
  all

func sop(number: int): seq[byte] =
  @[0xFF'u8, 0x91, 0, 4, uint8(number shr 8 and 0xFF), uint8(number and 0xFF)]

func apart(tile: Tile, packets: seq[Bounds], rule = none, eph = false): Tile =
  ## The same packets with the headers taken out, each with its EPH, and SOP between the bodies.
  result = Tile(components: tile.components, changes: tile.changes)
  for tc in result.components.mitems:
    tc.style.headers = headersInParts
    tc.style.packets.sop = rule != none
    tc.style.packets.eph = eph
  for i, packet in packets:
    while result.spans.len <= packet.span:
      result.spans.add span(result.data.len, 0)
    result.headers.add tile.data[int(packet.first) ..< int(packet.body)]
    if eph:
      result.headers.add [0xFF'u8, 0x92]
    let marked =
      case rule
      of none:
        false
      of everySecond:
        i mod 2 == 1
      of withBody:
        packet.body < packet.past
      of all:
        true
    if marked:
      result.data.add sop(i)
    result.data.add tile.data[int(packet.body) ..< int(packet.past)]
    result.spans[^1].len = result.data.len - result.spans[^1].offset

proc everyOrder(file: string) =
  ## Layers, precincts, changes of the order, lengths of segments and tile-parts, whole and as a
  ## smaller size of a region.
  let
    data = fixture(file)
    packets = opened(data).bounds
  doAssert packets.len > 5, file
  for options in [ # Clang takes no constant that holds a nil closure.
    J2kOptions(),
    J2kOptions(reduce: 1),
    J2kOptions(reduce: 1, region: J2kRect(x: 3, y: 2, width: 9, height: 20)),
  ]:
    let
      plain = opened(data, options)
      want = plain.read()
    doAssert want.status == j2Ok and want.blocks.list.len > 0, file
    for rule in Rule:
      for eph in [false, true]:
        let
          tile = plain.apart(packets, rule, eph)
          got = tile.read()
          name = file & ", SOP " & $rule & ", EPH " & $eph
        doAssert got.status == j2Ok, name & ": " & $got.status
        doAssert tile.contents(got) == plain.contents(want), name
        if options == J2kOptions():
          doAssert got.past == tile.data.len and got.inSpan == tile.spans.high, name

let
  Plain = opened(fixture("mixed53sub.j2k")) # Two of its packets are empty.
  Packets = Plain.bounds
doAssert Packets.anyIt(it.body == it.past) and Plain.spans.len == 1

proc cutTo(tile: Tile, past: int64): seq[(Piece, seq[byte])] =
  ## What `tile`, in one part, brings when its data end at `past`.
  var cut = tile
  cut.span.len = past - tile.span.offset
  cut.contents(cut.read())

proc cutHeaders() =
  ## Headers that end anywhere leave the packets before, whatever data follow.
  let whole = Plain.apart(Packets, eph = true)
  var
    first, body = 0
      # Of the packet that the cut lies in: its header, and its body in the data.
    number = 0
    before = Plain.cutTo(Packets[0].first)
  for length in 0 ..< whole.headers.len:
    let header = int(Packets[number].body - Packets[number].first) + 2
    if length == first + header:
      first = length
      body += int(Packets[number].past - Packets[number].body)
      before = Plain.cutTo(Packets[number].past)
      inc number
    var cut = whole
    cut.headers.setLen(length)
    let
      got = cut.read()
      name = "headers cut at " & $length
    doAssert got.status == j2CutData, name & ": " & $got.status
    doAssert got.past == body, name & ": " & $got.past
    doAssert cut.contents(got) == before, name
  doAssert number == Packets.high
  # Headers that no packet takes are left, as data are.
  var longer = whole
  longer.headers.add 0x80
  doAssert longer.read().status == j2Ok

proc cutData() =
  ## Data that end inside a body leave what the packet as a whole leaves when it is cut there.
  let whole = Plain.apart(Packets)
  var body = 0
  for packet in Packets:
    let size = int(packet.past - packet.body)
    for there in 0 ..< size:
      var cut = whole
      cut.spans[0].len = body + there
      let
        got = cut.read()
        name = "data cut at " & $(body + there)
      doAssert got.status == j2CutData, name
      doAssert cut.contents(got) == Plain.cutTo(packet.body + there), name
    body += size

proc partsWithoutData() =
  ## A body lies in the next part that has bytes, wherever others without any stand.
  let
    whole = Plain.apart(Packets)
    want = whole.contents(whole.read())
  var spread = whole
  spread.spans = @[span(0, 0)]
  var at = 0'i64
  for packet in Packets:
    let size = packet.past - packet.body
    spread.spans.add [span(at, size), span(0, 0), span(at + size, 0)]
    at += size
  let got = spread.read()
  doAssert got.status == j2Ok and spread.contents(got) == want

proc made(
    headers, data: seq[byte],
    layers: int,
    sop = false,
    changes: seq[OrderChange] = @[],
    side = 8,
    blockSize = 6'u8,
): Tile =
  ## A tile of `side` by `side` samples, whose headers stand apart. `blockSize` is the exponent of
  ## the width and height of its blocks.
  let canvas = Canvas(
    image: rect(0, 0, side, side),
    tileWidth: side,
    tileHeight: side,
    components: @[Component(dx: 1, dy: 1, precision: 8)],
  )
  var
    params =
      CodingParams(blockWidth: blockSize, blockHeight: blockSize, wavelet: wave53)
    quant = Quantisation(kind: quantNone, guardBits: 7, count: 1)
    refused: set[J2kFeature]
  params.precincts[0] = Precinct(x: 15, y: 15)
  quant.steps[0].exponent = 31
  let packets = PacketStyle(layers: uint16(layers), sop: sop)
  let main = CodingHeader(
    hasCod: true,
    cod: Cod(packets: packets, coding: params),
    hasQuant: true,
    quant: quant,
    changes: changes,
  )
  result = inOnePart(planned(canvas, CodingSet(main: main), refused), data)
  result.components[0].style.headers = headersInMain
  result.changes = changes
  result.headers = headers

const
  Empty = @[0'u8] ## The header of an empty packet (T.800 B.10.3).
  Two = @[0b1110_0010'u8] ## Of the first layer, with one pass in two bytes.
  One = @[0b1110_0001'u8] ## The same with one pass in one byte.
  Nothing = @[0b1110_0000'u8] ## The same with one pass in no byte.
  Later = @[0b1011_0001'u8, 0] ## `Two` behind an empty layer.
  Again = @[0b1100_0000'u8] ## Behind `Two`: one more pass, in no byte.
  Body = @[5'u8, 6]

proc cutMarkers() =
  ## A span that ends inside an SOP before an empty body is cut data, in one part and between two,
  ## with an empty packet and a filled one behind it. Before a filled body so is an FF alone, and
  ## no block gets it.
  ## An empty packet with no marker at the end of the data is whole.
  ## Seen to fail: `startBody` turned `skipSop`'s `j2CutData` into `j2Ok` before an empty body; its
  ## check for a lone FF left out, or made only before an empty body or only before a filled one.
  let marker = sop(0)
  for item in [(2, Empty & Empty), (3, Empty & Empty & Two)]:
    let
      layers = item[0]
      headers = item[1]
    for kept in 1 .. 5:
      let one = made(headers, marker[0 ..< kept], layers, sop = true).read()
      doAssert one.status == j2CutData and one.past == 0,
        "one part, " & $kept & " of " & $layers & ": " & $one.status
      var split = made(headers, marker, layers, sop = true)
      split.spans = @[span(0, kept), span(kept, marker.len - kept)]
      let two = split.read()
      doAssert two.status == j2CutData and two.past == 0,
        "between two, " & $kept & " of " & $layers & ": " & $two.status
  # The first byte of the marker would fill this body.
  var filled = made(One, sop(0) & @[5'u8], 1, sop = true)
  filled.spans = @[span(0, 1), span(1, 6)]
  for tile in [made(One, @[0xFF'u8], 1, sop = true), filled]:
    let got = tile.read()
    doAssert got.status == j2CutData and got.past == 0 and got.blocks.list.len == 0,
      "before a body: " & $got.status
  let bare = made(Empty, @[], 1, sop = true).read()
  doAssert bare.status == j2Ok and bare.past == 0, $bare.status

proc markersOfOthers() =
  ## T.800 A.8.1: a packet can lack its SOP. When it has no body either, the next marker is that of
  ## a packet behind it. Seen to fail: `startBody` took any single byte for a cut marker.
  for (name, headers, data, status, past) in [
    ("of the second", Empty & Later, sop(1) & Body, j2Ok, 8),
    ("of both", Empty & Later, sop(0) & sop(1) & Body, j2Ok, 14),
    ("of the first", Empty & Later, sop(0) & Body, j2Ok, 8),
    ("of none", Empty & Later, Body, j2Ok, 2),
    ("of none, one byte", One & Empty, @[5'u8], j2Ok, 1),
    ("wrong before a body", Empty & Later, sop(2) & Body, j2BadPacket, 0),
    ("cut before a body", Empty & Later, sop(1)[0 .. 3], j2CutData, 0),
    ("behind the last body", Two & Empty, Body & sop(7), j2Ok, 2),
    ("before a pass without bytes", Nothing & Empty, sop(7), j2Ok, 0),
    ("behind it, one pass without", Two & Again, Body & sop(7), j2Ok, 2),
  ]:
    let got = made(headers, data, 2, sop = true).read()
    doAssert (got.status, got.past) == (status, int64(past)),
      name & ": " & $got.status & " at " & $got.past
    doAssert (got.blocks.list.len == 1) == (status == j2Ok), name
  # Within the packets the SOP stands before the header, so nothing is looked for before a body.
  var within = made(@[], sop(0) & Two & @[0xFF'u8, 0x91], 1, sop = true)
  within.components[0].style.headers = headersInPackets
  doAssert within.read().status == j2Ok

proc hugeLengths() =
  ## The lengths of one packet can add up past int64. None of them has a byte here.
  const
    Across = 32
    Passes = 109 # The most of 37 bit-planes.
    Longest = 1'i64 shl 54 - 1
      # In the 48 bits of the largest Lblock and 6 for the passes.
  var
    inclusion = tagTree(Across, newSeq[int](Across * Across))
    planes = inclusion
    bits = "1"
  for leaf in 0 ..< Across * Across:
    var lengthBits = FirstLengthBits
    bits.add inclusion.code(leaf, 1) & planes.code(leaf, 1) & passCode(Passes) &
      lengthCode(Passes, Longest, lengthBits)
  let got =
    made(packed(bits), sop(1), 1, sop = true, side = 4 * Across, blockSize = 2).read()
  doAssert got.status == j2BadPacket, $got.status # The SOP is not that of the body.

proc packetsOfNoVolume() =
  ## A change that takes the first of two layers tells no order for the second.
  let changes = @[
    OrderChange(
      progression: progLrcp, pastResolution: 1, pastComponent: 1, pastLayer: 1
    )
  ]
  doAssert made(Two, Body, 2, changes = changes).read().status == j2Ok
  doAssert made(Two & Empty, Body, 2, changes = changes).read().status == j2BadPacket
  doAssert made(Two, Body & Body, 2, changes = changes).read().status == j2BadPacket

proc cost() =
  ## The same packets cost the same, and a header that is not there costs nothing.
  const Layers = 65_535
  let headers = newSeq[byte](Layers)
  var
    within = made(@[], headers, Layers)
    beside = made(headers, @[], Layers)
    lacking = made(@[], headers, Layers)
  within.components[0].style.headers = headersInPackets
  var budgets: array[2, Budget]
  for i, tile in [within, beside]:
    budgets[i] = budgetOf()
    doAssert tile.read(budgets[i]).status == j2Ok
  doAssert budgets[0] == budgets[1]
  var few = budgetOf(work = 100)
  doAssert lacking.read(few).status == j2CutData

for file in [
  "rgb53lrcp.jp2", "rgb53rlcp.jp2", "rgb53rpcl.jp2", "rgb53pcrl.jp2", "rgb53cprl.jp2",
  "rgb53poc2.j2k", "rgb53tpr.j2k", "rgb53rpclparts.j2k", "grey53prectiny.j2k",
  "grey53termallparts.j2k",
]:
  everyOrder(file)
cutHeaders()
cutData()
partsWithoutData()
cutMarkers()
markersOfOthers()
hugeLengths()
packetsOfNoVolume()
cost()
