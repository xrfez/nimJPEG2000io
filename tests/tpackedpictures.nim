## Decodes pictures whose packet headers stand in PPM segments of the main header or in PPT segments
## of tile-parts (T.800 A.7.4 and A.7.5). They are reference pictures whose headers are moved here,
## so that each has to come out as the picture it was. tdecode.nim holds the pictures that come with
## such segments to their samples, tpackedprefixes.nim the prefixes of one.
## While layout.nim refused both, every test here failed with j2UnsupportedFeature. Each of these
## was changed alone, and a test here failed. In packed.nim: a span left out of `joinHeaders`, and a
## tile with two spans taken for one without joining. In decode.nim: only the first span read,
## the memory of the joined headers kept, and a tile whose headers stand apart told as shortened.
## In tile.nim: the joined headers left out of the count.

import std/[assertions, sequtils, strutils]
import nimJPEG2000io
import decoding
from packetstreams import bounds, tilesOf

const
  SotBytes = 14 ## SOT and SOD.
  Sop = 2
  Eph = 4 ## The bits of Scod (T.800 Table A.13).

type Taken = object ## A picture with the packet headers taken out.
  bodies: Tiled ## Its tile-parts hold what is left.
  headers: seq[string] ## Of each of these parts.

func text(data: openArray[byte]): string =
  data.mapIt(char(it)).join

proc taken(name: string, marked = false): Taken =
  ## With `marked` an SOP is put before each body and an EPH behind each header.
  let data = fixture(name)
  result.bodies = tiled(name)
  result.headers.setLen(result.bodies.parts.len)
  if marked:
    let scod = result.bodies.lead.find("\xFF\x52") + 4
    result.bodies.lead[scod] = char(ord(result.bodies.lead[scod]) or Sop or Eph)
  for part in result.bodies.parts.mitems:
    part.packets = ""
  for t, tile in tilesOf(data).tiles:
    for i, packet in tile.bounds:
      for p, part in result.bodies.parts.mpairs:
        if part.tile == t and part.number == packet.span:
          result.headers[p].add data[int(packet.first) ..< int(packet.body)].text
          if marked:
            result.headers[p].add "\xFF\x92"
            part.packets.add "\xFF\x91\x00\x04" & be(i, 2)
          part.packets.add data[int(packet.body) ..< int(packet.past)].text

func segments(marker, bytes: string, seams: openArray[int] = []): string =
  ## PPM or PPT segments, a new one from each of `seams` on.
  var first = 0
  for number, past in @seams & @[bytes.len]:
    result.add marker & be(3 + past - first, 2) & be(number, 1) & bytes[first ..< past]
    first = past

func inParts(taken: Taken, seams: openArray[int] = []): Tiled =
  ## The headers in the PPT segments of their own tile-parts, with `seams` in the first.
  result = taken.bodies
  for p, part in result.parts.mpairs:
    if taken.headers[p].len > 0:
      part.header = segments(
        "\xFF\x61",
        taken.headers[p],
        if p == 0:
          @seams
        else:
          @[],
      )

func shares(taken: Taken): string =
  for headers in taken.headers:
    result.add be(headers.len, 4) & headers

func inMain(taken: Taken, seams: openArray[int] = []): Tiled =
  ## The headers of all parts in the PPM segments of the main header.
  result = taken.bodies
  result.lead.add segments("\xFF\x60", taken.shares, seams)

proc everyPicture() =
  ## The five orders, a change of them, several layers, the lengths of TERMALL, and tiles whose parts
  ## take turns, whole and in part.
  var decoder: J2kDecoder
  for name in [
    "rgb53lrcp.jp2", "rgb53rlcp.jp2", "rgb53rpcl.jp2", "rgb53pcrl.jp2", "rgb53cprl.jp2",
    "rgb53pocmain.j2k", "rgb53tpturns.j2k", "grey53termallparts.j2k",
    "rgb53sub2x2tiles.j2k",
  ]:
    let
      plain = fixture(name)
      bare = taken(name)
      marked = taken(name, marked = true)
      crop = J2kRect(x: 9, y: 5, width: 17, height: 20)
    for options in [
      J2kOptions(),
      J2kOptions(reduce: 1),
      J2kOptions(region: crop),
      J2kOptions(reduce: 1, region: crop),
    ]:
      let want = decoder.decode(plain, options)
      doAssert want.r.ok and want.pixels.len > 0, name
      for i, picture in [bare.inParts, bare.inMain, marked.inParts, marked.inMain]:
        let got = decoder.decode(picture.toBytes, options)
        doAssert got.r.ok and got.pixels == want.pixels,
          name & ", form " & $i & ": " & got.r.describe
        doAssert not got.r.info.incomplete, name

const Small = "grey53u16.j2k" ## Three packets, with a stuffed byte in the header of one.

proc seams() =
  ## A header runs on from one segment into the next at any byte, also behind an FF.
  let
    want = fixture(Small).decode
    small = taken(Small)
    headers = small.headers[0]
  doAssert '\xFF' in headers[0 ..< ^1] and small.headers.len == 1
  for at in 1 ..< headers.len:
    doAssert small.inParts([at]).toBytes.decode.pixels == want.pixels, "PPT at " & $at
  for at in 1 ..< small.shares.len:
    doAssert small.inMain([at]).toBytes.decode.pixels == want.pixels, "PPM at " & $at
  doAssert small.inParts(toSeq(1 ..< headers.len)).toBytes.decode.pixels == want.pixels
  # Several tiles, so that a segment holds the end of one tile's and the start of another's.
  let
    tiles = taken("rgb53tpturns.j2k")
    whole = fixture("rgb53tpturns.j2k").decode
    length = tiles.shares.len
  for at in countup(1, length - 8, 5):
    let got = tiles.inMain([at, at + 7]).toBytes.decode
    doAssert got.r.ok and got.pixels == whole.pixels, "tiles, PPM at " & $at

proc partsWithoutData() =
  ## A tile-part may hold headers and no data, and one data whose headers came before.
  let
    want = fixture(Small).decode
    small = taken(Small)
    own = small.bodies.parts[0]
    all = small.inParts.parts[0].header
    half = own.packets.len div 2
  func parts(contents: openArray[(string, string)]): seq[byte] =
    var picture = Tiled(lead: small.bodies.lead)
    for i, (header, packets) in contents:
      picture.parts.add TilePart(
        number: i, count: contents.len, header: header, packets: packets
      )
    picture.toBytes
  for (name, data) in {
    "headers alone first": parts([(all, ""), ("", own.packets)]),
    "nothing last": parts([(all, own.packets), ("", "")]),
    "nothing between": parts([(all, ""), ("", ""), ("", own.packets), ("", "")]),
  }:
    let got = data.decode
    doAssert got.r.ok and got.pixels == want.pixels, name & ": " & got.r.describe
    doAssert not got.r.info.incomplete, name
  # A packet lies in one part, so this one is cut in the first.
  let split = parts([(all, own.packets[0 ..< half]), ("", own.packets[half .. ^1])])
  doAssert split.decode.r.status == j2CutData

proc shortened() =
  ## A tile whose packet headers stand apart is never shortened: data that end before the last
  ## wanted packet are `j2CutData` with `incomplete` false, whatever the headers still hold, and
  ## the pixels are those of the same packet bytes. In decode.nim: `isShortened` not asking where
  ## the headers stand, so a cut in a body was told as shortened.
  let
    small = taken(Small)
    bounds = tilesOf(fixture(Small)).tiles[0].bounds
    firstHeader = int(bounds[0].body - bounds[0].first)
    firstBody = int(bounds[0].past - bounds[0].body)
    secondBody = int(bounds[1].past - bounds[1].body)
  doAssert bounds.len == 3 and firstHeader > 1 and firstBody > 2
  let
    between = @[firstBody, firstBody + secondBody]
    inBody = @[1, firstBody div 2, firstBody - 1]
    inLast = firstBody + secondBody + int(bounds[2].past - bounds[2].body) div 2
    headerCuts = [small.headers[0].len, firstHeader, firstHeader div 2]
  func sameBodies(left: int): int =
    var seen = 0
    for packet in bounds:
      let
        header = int(packet.body - packet.first)
        size = int(packet.past - packet.body)
      if seen >= left:
        break
      elif seen + size <= left:
        result += header + size
        seen += size
      else:
        result += header + left - seen
        seen = left
  for form in 0 .. 1:
    for headers in headerCuts:
      for left in between & inBody & @[inLast]:
        var short = small
        short.headers[0].setLen(headers)
        short.bodies.parts[0].packets.setLen(left)
        let data = (if form == 0: short.inParts else: short.inMain).toBytes
        let
          got = data.decode
          same = data[0 ..< data.len - 2].decode
          name = $form & " headers " & $headers & " data " & $left
        doAssert got.r.status == j2CutData and not got.r.info.incomplete,
          name & ": " & got.r.describe
        doAssert got.pixels.len > 0 and got.pixels == same.pixels, name
        if headers == small.headers[0].len:
          var within = tiled(Small)
          within.parts[0].packets.setLen(sameBodies(left))
          let plain = within.toBytes.decode
          doAssert plain.r.ok and plain.r.info.incomplete and plain.pixels == got.pixels,
            name

proc shortenedBesideCut() =
  ## Each tile is judged by where its own headers stand: one with its headers in its packets that
  ## ends early makes the picture `incomplete`, and one with them apart makes it cut, whichever
  ## comes first. In decode.nim: `isShortened` not asking where the headers stand left the
  ## picture uncut, and `incomplete` set anew by each tile lost what the first one had told.
  const Name = "rgb53sub2x2tiles.j2k"
  let
    plain = tiled(Name)
    apart = taken(Name).inParts
  func halved(part: TilePart): TilePart =
    result = part
    result.packets.setLen(part.packets.len div 2)

  for (short, cut) in [(0, 1), (1, 0)]:
    var picture = plain
    doAssert picture.parts[short].tile == short and picture.parts[cut].tile == cut
    picture.parts[short] = plain.parts[short].halved
    picture.parts[cut] = apart.parts[cut].halved
    let
      got = picture.toBytes.decode
      name = "shortened " & $short & ", cut " & $cut
    doAssert got.r.status == j2CutData, name & ": " & got.r.describe
    doAssert got.r.info.incomplete and got.pixels.len > 0, name

proc withoutHeaders() =
  ## A tile for which the PPM counts no byte is cut, and the others are whole.
  var tiles = taken("rgb53sub2x2tiles.j2k")
  tiles.headers[1] = ""
  let
    want = fixture("rgb53sub2x2tiles.j2k").decode
    got = tiles.inMain.toBytes.decode
  doAssert got.r.status == j2CutData and not got.r.info.incomplete
  for tile in 0 ..< want.tileCount:
    doAssert (got.ofTile(tile) == want.ofTile(tile)) == (tile != 1), $tile

proc memory() =
  ## A peek counts the joined headers, a decode gives them back, and one segment is not copied.
  const PackedSpanBytes = 24 # One more place in the list of them.
  proc least(data: seq[byte], decodes: bool): int64 =
    var short = 0'i64
    result = 1'i64 shl 28
    while result - short > 1:
      let
        middle = (short + result) div 2
        options = J2kOptions(maxBytes: middle)
        status =
          if decodes:
            var dst = newSeq[byte](1 shl 16)
            decodeJ2k(data, dst, options).status
          else:
            peekJ2k(data, options).status
      if status == j2LimitReached:
        short = middle
      else:
        result = middle

  let
    small = taken(Small)
    # Both have two segments. The first seam lies in the count, so that the headers are in one.
    single = small.inMain([2]).toBytes
    joined = small.inMain([4 + 5]).toBytes
  doAssert joined.least(false) - single.least(false) ==
    small.headers[0].len + PackedSpanBytes
  # A decode needs most when the packets are read, and the joined headers are gone.
  doAssert joined.least(true) - single.least(true) == PackedSpanBytes

everyPicture()
seams()
partsWithoutData()
shortened()
shortenedBesideCut()
withoutHeaders()
memory()
