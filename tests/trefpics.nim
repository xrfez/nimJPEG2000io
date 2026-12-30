## The reference pictures in tests/fixtures and the helper that reads and compares them.
##
## Seen failing with each of these broken in refpics.nim: the KeyError of the lookup removed,
## 16-bit samples read with their bytes swapped, signed samples of 8 or of 16 bits read as
## unsigned, subsampled channels read as interleaved, and the manifest's channel layout ignored.
## Seen failing with another file in the place of one with tile-parts, precincts, changes of
## order or mixed depths, also one that differs in the order of its packets or in its components
## alone, and with another sign in the manifest for a channel of mixed53.j2k. So too with another
## file in the place of one with a style of its blocks or with resync markers, with one style file
## copied over another and only its style byte set right, and with one Nsop changed; with another
## file in the place of one with packed headers or a region of interest, with packed headers cut
## inside a header or behind the last one, a PPM cut between two runs, with another shift or
## component in RGN, and without the RGN of the tile that has its own; with another file in the
## place of the one with two tile-parts a tile or with SOP beside its packed headers.
## Seen failing with the tile width of rgb53sub2x2tiles.j2k one more in a copy, which moves the
## origin of the second tile by one, and with the wavelet in the COC of wave539753.j2k changed.

import std/[assertions, os, sequtils, sets, strutils]
import codestreams
import refpics

const
  Jp2Start = [0x00'u8, 0, 0, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A]
  J2kStart = [0xFF'u8, 0x4F, 0xFF, 0x51]
  # markers of T.800 Table A.2
  Cod = 0xFF52
  Coc = 0xFF53
  Qcd = 0xFF5C
  Rgn = 0xFF5E
  Poc = 0xFF5F
  Ppm = 0xFF60
  Ppt = 0xFF61
  Sop = 0xFF91
  Eph = 0xFF92
  Sod = 0xFF93

type TilePart = object
  tile, part, parts: int ## Isot, TPsot and TNsot of T.800 A.4.2
  header: seq[Segment]
  data: seq[byte] ## what follows SOD

proc mainHeader(r: Reference): seq[Segment] =
  r.fileBytes.segments(AfterSoc, Sot)

proc tileParts(r: Reference): seq[TilePart] =
  ## The tile-parts of a codestream, in the order of the file.
  result = @[]
  let data = r.fileBytes
  var at = AfterSoc
  for s in r.mainHeader:
    at += s.body.len + 4
  while data.number(at, 2) == Sot:
    let
      header = data.segments(at, Sod)
      next = at + data.number(at + 6, 4)
    var start = at + 2 # after SOD, which is a marker alone
    for s in header:
      start += s.body.len + 4
    result.add TilePart(
      tile: data.number(at + 4, 2),
      part: data[at + 10].int,
      parts: data[at + 11].int,
      header: header,
      data: data[start ..< next],
    )
    at = next

proc places(data: seq[byte], marker: int): seq[int] =
  ## Where a marker from 0xFF90 up stands in the data of a tile-part. Neither a packet header nor
  ## a packet body holds such a pair of bytes (T.800 B.10.1, Annex C).
  result = @[]
  for i in 0 .. data.len - 2:
    if data.number(i, 2) == marker:
      result.add i

block samples_files_have_the_size_the_manifest_gives:
  for r in references():
    doAssert r.bits in [8, 16], r.samples
    doAssert r.layout.len == r.channels, r.file
    doAssert r.sampleBytes.len == r.byteLen, r.samples

block every_sample_is_inside_its_depth:
  for r in references():
    let got = planes(r.sampleBytes, r)
    for c, channel in r.layout:
      let
        lowest =
          if channel.signed:
            -(1 shl (channel.depth - 1))
          else:
            0
        highest = lowest + (1 shl channel.depth) - 1
      doAssert channel.depth in 1 .. r.bits, r.file
      doAssert min(got[c]) >= lowest and max(got[c]) <= highest, r.file
      # an exact picture of one depth holds both ends of it
      if r.reduction == 0 and r.file.startsWith("grey53") and r.file.endsWith(".j2k"):
        doAssert min(got[c]) == lowest and max(got[c]) == highest, r.file

block depth_sign_and_spacing_of_each_channel:
  doAssert reference("rgb53.jp2", 0).layout ==
    @[
      ChannelInfo(depth: 8, dx: 1, dy: 1),
      ChannelInfo(depth: 8, dx: 1, dy: 1),
      ChannelInfo(depth: 8, dx: 1, dy: 1),
    ]
  doAssert reference("grey16bit53.jp2", 0).layout ==
    @[ChannelInfo(depth: 16, dx: 1, dy: 1)]
  for depth in [1, 2, 4, 7, 10, 12, 16]:
    for wavelet in ["53", "97"]:
      for signed in [false, true]:
        let
          sign = if signed: "s" else: "u"
          r = reference("grey" & wavelet & sign & $depth & ".j2k", 0)
        doAssert r.layout == @[ChannelInfo(depth: depth, signed: signed, dx: 1, dy: 1)],
          r.file
        doAssert r.bits == (if depth <= 8: 8 else: 16), r.file
        doAssert (r.width, r.height) == (31, 23 - depth mod 2), r.file
  for (name, dx, dy, width, height) in [
    ("rgb53sub2x2", 2, 2, 16, 12),
    ("rgb53sub2x1", 2, 1, 16, 23),
    ("rgb53sub1x2", 1, 2, 31, 12),
  ]:
    let r = reference(name & ".j2k", 0)
    doAssert r.channelSize(0) == (31, 23), name
    for c in [1, 2]:
      doAssert (r.layout[c].dx, r.layout[c].dy) == (dx, dy), name
      doAssert r.channelSize(c) == (width, height), name
  let spaced = reference("rgb53all2x2.j2k", 0)
  for c in 0 .. 2:
    doAssert (spaced.layout[c].dx, spaced.layout[c].dy) == (2, 2)
    doAssert spaced.channelSize(c) == (16, 12)

block codestream_headers_say_what_the_manifest_says:
  # T.800 Table A.9: Xsiz, Ysiz, XOsiz and YOsiz from byte 2, Csiz in byte 34, then for each
  # component Ssiz (the depth less 1, the sign in the high bit), XRsiz and YRsiz
  for r in references():
    if r.file.endsWith(".j2k"):
      let siz = r.mainHeader.bodies(Siz)[0]
      if r.reduction == 0:
        doAssert siz.number(2, 4) - siz.number(10, 4) == r.width, r.file
        doAssert siz.number(6, 4) - siz.number(14, 4) == r.height, r.file
        if (r.x, r.y) != (0, 0):
          doAssert (siz.number(10, 4), siz.number(14, 4)) == (r.x, r.y), r.file
        else:
          # Without a place the number of samples has to be that of a picture at 0.
          doAssert r.layout.allIt(it.dx == 1 and it.dy == 1) or
            siz.number(10, 4) + siz.number(14, 4) == 0, r.file
      doAssert siz.number(34, 2) == r.channels, r.file
      doAssert siz.len == 36 + 3 * r.channels, r.file
      for c, channel in r.layout:
        let at = 36 + 3 * c
        doAssert (siz[at] and 0x7F).int + 1 == channel.depth, r.file
        doAssert (siz[at] >= 0x80) == channel.signed, r.file
        doAssert (siz[at + 1].int, siz[at + 2].int) == (channel.dx, channel.dy), r.file

block tiles_of_spaced_channels:
  # Nine tiles of 17 by 13 from 2, 1 on. Their seams lie at 19 and 36, and at 14 and 27, so between
  # two samples at a spacing of 2, or on one.
  for wavelet in ["53", "97"]:
    for (kind, spacings) in {
      "sub2x2": [(1, 1), (2, 2), (2, 2)],
      "sub2x1": [(1, 1), (2, 1), (2, 1)],
      "all2x2": [(2, 2), (2, 2), (2, 2)],
    }:
      let name = "rgb" & wavelet & kind & "tiles.j2k"
      for (reduction, x, y, width, height) in [
        (0, 5, 3, 41, 31), (1, 3, 2, 20, 15), (2, 2, 1, 10, 8)
      ]:
        let r = reference(name, reduction)
        doAssert (r.x, r.y, r.width, r.height) == (x, y, width, height), name
        doAssert r.layout.mapIt((it.dx, it.dy)) == @spacings, name
        doAssert r.kind == (if wavelet == "53": kExact else: kLossy), name
      let
        r = reference(name, 0)
        header = r.mainHeader
        siz = header.bodies(Siz)[0]
      doAssert (siz.number(18, 4), siz.number(22, 4)) == (17, 13), name
      doAssert (siz.number(26, 4), siz.number(30, 4)) == (2, 1), name
      # T.800 Table A.20: 1 is the 5/3 wavelet, 0 the 9/7.
      doAssert header.bodies(Cod)[0][9].int == ord(wavelet == "53"), name
      doAssert r.tileParts.mapIt(it.tile) == toSeq(0 .. 8), name

block position_orders_with_offset_tiles:
  for (name, order, parts) in [
    ("rgb53pcrlsubtiles.j2k", 3, 1), ("rgb53cprlsubparts.j2k", 4, 3)
  ]:
    let
      r = reference(name, 0)
      header = r.mainHeader
      siz = header.bodies(Siz)[0]
      cod = header.bodies(Cod)[0]
      found = r.tileParts
    doAssert (r.x, r.y) == (5, 3), name
    doAssert (siz.number(18, 4), siz.number(22, 4)) == (47, 39), name
    doAssert (siz.number(26, 4), siz.number(30, 4)) == (2, 1), name
    doAssert r.layout.mapIt((it.dx, it.dy)) == @[(1, 1), (2, 2), (2, 1)], name
    doAssert (cod[0].int, cod[1].int, cod.number(2, 2), cod[9].int) == (1, order, 2, 1),
      name
    doAssert cod[10 .. ^1] == @[0x22'u8, 0x43, 0x45], name
    doAssert found.len == 4 * parts, name
    for i, part in found:
      doAssert (part.tile, part.part, part.parts) == (i div parts, i mod parts, parts),
        name

block wavelets_of_single_components:
  # T.800 A.6.1, A.6.2 and Table A.20: the levels and the wavelet, 1 for 5/3 and 0 for 9/7, stand
  # in bytes 5 and 9 of COD and in bytes 2 and 6 of COC, behind the component and its style.
  func settings(header: seq[Segment], components: int): seq[(int, int)] =
    let cod = header.bodies(Cod)[0]
    result = newSeqWith(components, (cod[5].int, cod[9].int))
    for coc in header.bodies(Coc):
      result[coc[0].int] = (coc[2].int, coc[6].int)

  for (name, transform, want) in [
    ("wave539753.j2k", 0, @[(2, 1), (3, 0), (2, 1)]),
    ("wave975397sub.j2k", 0, @[(2, 0), (3, 1), (2, 0)]),
    ("wave53mct97.j2k", 1, @[(2, 1), (2, 1), (2, 1), (3, 0)]),
  ]:
    let header = reference(name, 0).mainHeader
    doAssert header.settings(want.len) == want, name
    doAssert header.bodies(Cod)[0][4].int == transform, name
  let
    r = reference("wave53tilecoc.j2k", 0)
    found = r.tileParts
  doAssert r.mainHeader.settings(3) == @[(2, 1), (2, 1), (2, 1)]
  doAssert found.mapIt(it.tile) == @[0, 1, 2, 3]
  doAssert (r.mainHeader & found[0].header).settings(3) == @[(2, 1), (2, 0), (2, 1)]
  doAssert found[1].header.len == 1 and found[3].header.len == 1, "only SOT"
  doAssert found[2].header.settings(3) == @[(2, 0), (2, 0), (2, 0)]

block mixed_depths_and_signs:
  for (name, spacings) in [
    ("mixed53", [(1, 1), (1, 1), (1, 1)]), ("mixed53sub", [(1, 1), (2, 1), (2, 2)])
  ]:
    let
      r = reference(name & ".j2k", 0)
      got = planes(r.sampleBytes, r)
    doAssert r.kind == kExact and r.bits == 16, name
    for c, (depth, signed, lowest) in [(8, false, 0), (12, true, -2048), (5, false, 0)]:
      let (dx, dy) = spacings[c]
      doAssert r.layout[c] == ChannelInfo(depth: depth, signed: signed, dx: dx, dy: dy),
        name
      doAssert min(got[c]) == lowest and max(got[c]) == lowest + (1 shl depth) - 1, name

block tile_parts:
  # a tile's parts follow one another; in the last file the tiles take turns. The order (T.800
  # Table A.16) is the one whose first index the parts are cut at: RLCP, LRCP, CPRL
  for (name, parts, order) in [
    ("rgb53tpr", 3, 1), ("rgb53tpl", 2, 0), ("rgb53tpc", 3, 4)
  ]:
    let
      r = reference(name & ".j2k", 0)
      found = r.tileParts
    doAssert r.mainHeader.bodies(Cod)[0][1].int == order, name
    doAssert found.len == 4 * parts, name
    for i, p in found:
      doAssert (p.tile, p.part, p.parts) == (i div parts, i mod parts, parts), name
  # of one tile: a part for each of the two layers, and for each of the three resolutions in them
  for (name, parts) in [("rgb53onetpl", 2), ("rgb53onetpr", 6)]:
    let
      r = reference(name & ".j2k", 0)
      found = r.tileParts
      cod = r.mainHeader.bodies(Cod)[0]
    doAssert (cod[1].int, cod.number(2, 2)) == (0, 2), name
    doAssert found.len == parts, name
    for i, p in found:
      doAssert (p.tile, p.part, p.parts) == (0, i, parts), name
  let
    last = reference("rgb53tpturns.j2k", 0)
    turns = last.tileParts
  doAssert last.mainHeader.bodies(Cod)[0][1] == 1
  doAssert turns.len == 12
  for i, p in turns:
    doAssert (p.tile, p.part, p.parts) == (i mod 4, i div 4, 3)

block precincts_of_each_resolution:
  # the lowest resolution first; PPy in the high four bits, PPx in the low ones
  for (name, sizes) in [
    ("grey53prec", [0x32'u8, 0x43, 0x56]), ("grey53prectiny", [0x11'u8, 0x33, 0x44])
  ]:
    let cod = reference(name & ".j2k", 0).mainHeader.bodies(Cod)[0]
    doAssert (cod[0] and 1) == 1, name
    doAssert cod[6 .. 7] == [2'u8, 2], name # code-blocks of 16x16
    doAssert cod[10 .. ^1] == sizes, name

block changes_of_order:
  # a volume: RSpoc, CSpoc, LYEpoc (2 bytes), REpoc, CEpoc, Ppoc
  let
    two = reference("rgb53poc2.j2k", 0)
    three = reference("rgb53poc3.j2k", 0)
    inMain = reference("rgb53pocmain.j2k", 0)
  for r in [two, three, inMain]:
    # COD's own order is LRCP, with two layers (T.800 Table A.14)
    doAssert r.mainHeader.bodies(Cod)[0][1 .. 3] == [0'u8, 0, 2], r.file
  for r in [two, three]:
    doAssert r.mainHeader.bodies(Poc).len == 0, r.file
  # only the first tile of four changes its order
  for p in two.tileParts:
    let volumes = p.header.bodies(Poc)
    if p.tile == 0 and p.part == 0:
      doAssert volumes == @[@[0'u8, 0, 0, 2, 2, 3, 1, 2, 0, 0, 2, 3, 3, 4]]
    else:
      doAssert volumes.len == 0
  doAssert two.tileParts[^1].tile == 3
  let volumes = @[@[0'u8, 0, 0, 2, 2, 3, 1, 2, 0, 0, 2, 3, 1, 0, 2, 1, 0, 2, 3, 3, 4]]
  doAssert three.tileParts[0].header.bodies(Poc) == volumes
  # the same volumes, told in the main header alone
  doAssert inMain.mainHeader.bodies(Poc) == volumes
  for p in inMain.tileParts:
    doAssert p.header.bodies(Poc).len == 0

block styles_of_the_code_blocks:
  # the style byte (T.800 Table A.19), the exponent of the block's sides less 2, and the layers
  var seen: seq[seq[byte]] = @[]
  for (name, style, side, layers) in [
    ("grey53bypass", 1, 2, 1),
    ("grey53reset", 2, 2, 1),
    ("grey53termall", 4, 2, 1),
    ("grey53causal", 8, 2, 1),
    ("grey53pterm", 16, 2, 1),
    ("grey53segsym", 32, 2, 1),
    ("grey53bypasstermall", 1 + 4, 2, 1),
    ("grey53resettermall", 2 + 4, 2, 1),
    ("grey53termallcausal", 4 + 8, 2, 1),
    ("grey53termallpterm", 4 + 16, 2, 1),
    ("grey53allstyles", 63, 2, 1),
    ("grey53bypass64", 1, 4, 1),
    ("grey53causal64", 8, 4, 1),
    ("grey53allstyles64", 63, 4, 1),
    ("grey53bypasslayers", 1, 4, 2),
    ("grey53termalllayers", 4, 4, 2),
  ]:
    let
      r = reference(name & ".j2k", 0)
      cod = r.mainHeader.bodies(Cod)[0]
      siz = r.mainHeader.bodies(Siz)[0]
      parts = r.tileParts
    doAssert r.kind == kExact and r.layout == @[ChannelInfo(depth: 12, dx: 1, dy: 1)],
      name
    doAssert cod.number(2, 2) == layers, name
    doAssert (cod[6].int, cod[7].int, cod[8].int) == (side, side, style), name
    if name == "grey53allstyles64":
      # no wavelet level: the picture is one block of the largest size
      doAssert (r.width, r.height, cod[5].int) == (64, 64, 0), name
    else:
      # rows 29 to 68: with blocks of 16 rows the bands of the first level, from rows 15 and 14,
      # end in blocks of 3 and 2 rows and begin with blocks of 1 and 2
      doAssert (siz.number(14, 4), siz.number(6, 4), cod[5].int) == (29, 69, 2), name
    doAssert parts.len == 1, name
    doAssert parts[0].data notin seen, name
    seen.add parts[0].data

block styles_of_the_code_blocks_in_tiles:
  # the style byte, the layers, and the tile-parts of each of the four tiles
  for (name, style, layers, partsOfTile) in [
    ("grey53bypasstiles", 1, 1, 1), ("grey53termallparts", 4, 2, 2)
  ]:
    let
      r = reference(name & ".j2k", 0)
      cod = r.mainHeader.bodies(Cod)[0]
    doAssert (cod.number(2, 2), cod[8].int) == (layers, style), name
    doAssert r.tileParts.mapIt(it.tile).deduplicate == @[0, 1, 2, 3], name
    doAssert r.tileParts.len == 4 * partsOfTile, name

block resync_markers:
  for (name, sop, eph, layers, tiles, partsOfTile) in [
    ("grey53sop", true, false, 1, 1, 1),
    ("grey53eph", false, true, 1, 1, 1),
    ("grey53sopeph", true, true, 2, 1, 1),
    ("grey53sopephtiles", true, true, 2, 4, 2),
  ]:
    let
      r = reference(name & ".j2k", 0)
      cod = r.mainHeader.bodies(Cod)[0]
      parts = r.tileParts
      packets = 3 * layers div partsOfTile # one a resolution and layer
    # bits 1 and 2 of Scod (T.800 Table A.13)
    doAssert ((cod[0] and 2) != 0, (cod[0] and 4) != 0) == (sop, eph), name
    doAssert cod.number(2, 2) == layers, name
    doAssert parts.len == tiles * partsOfTile, name
    for p in parts:
      let
        starts = p.data.places(Sop)
        ends = p.data.places(Eph)
      doAssert starts.len == (if sop: packets else: 0), name
      doAssert ends.len == (if eph: packets else: 0), name
      for i, at in starts:
        # Lsop, and Nsop, which goes on from one part of a tile to the next (T.800 A.8.1)
        doAssert p.data.number(at + 2, 2) == 4, name
        doAssert p.data.number(at + 4, 2) == p.part * packets + i, name
      if sop:
        doAssert starts[0] == 0, name

block packed_headers_of_each_tile_part:
  # with EPH a header ends in FF92, which stands nowhere inside one
  for (name, tiles, partsOfTile, layers, segments, eph, sop) in [
    ("grey53ppt", 4, 1, 2, 1, false, false),
    ("grey53pptsplit", 1, 1, 2, 2, true, false),
    ("grey53pptparts", 4, 2, 2, 1, false, false),
    ("grey53pptsop", 4, 1, 2, 1, false, true),
  ]:
    let
      r = reference(name & ".j2k", 0)
      parts = r.tileParts
      cod = r.mainHeader.bodies(Cod)[0]
      packets = 3 * layers div partsOfTile # one a resolution and layer
    # bits 1 and 2 of Scod (T.800 Table A.13)
    doAssert ((cod[0] and 2) != 0, (cod[0] and 4) != 0) == (sop, eph), name
    doAssert cod.number(2, 2) == layers, name
    doAssert r.mainHeader.bodies(Ppm).len == 0, name
    doAssert parts.len == tiles * partsOfTile, name
    for p in parts:
      let packed = p.header.bodies(Ppt)
      doAssert p.parts == partsOfTile, name
      # in grey53pptparts the first part of a tile holds the headers of both (T.800 A.7.5)
      let early = name == "grey53pptparts"
      doAssert packed.len == (if early and p.part > 0: 0 else: segments), name
      var headers: seq[byte] = @[]
      for i, body in packed:
        doAssert body[0].int == i and body.len > 1, name # Zppt
        headers.add body[1 .. ^1]
      doAssert p.data.places(Eph).len == 0, name
      doAssert headers.places(Eph).len == (if eph: packets else: 0), name
      doAssert (headers.len > 0) == (packed.len > 0), name
      # SOP stays before the packet bodies (T.800 A.8.1)
      doAssert p.data.places(Sop).len == (if sop: packets else: 0), name
      doAssert headers.places(Sop).len == 0, name
      if segments == 2:
        # each segment ends with a whole header (T.800 A.7.5), so with its EPH; the last one
        # ends the headers, so the first ends before that
        let cut = packed[0].len - 1
        doAssert cut - 2 in headers.places(Eph) and cut < headers.len, name

block packed_headers_of_the_whole_file:
  let
    r = reference("grey53ppm.j2k", 0)
    parts = r.tileParts
    packed = r.mainHeader.bodies(Ppm)
  doAssert (r.mainHeader.bodies(Cod)[0][0] and 4) == 0
  doAssert parts.len == 8 # four tiles, a part for each of two layers
  for p in parts:
    doAssert p.header.bodies(Ppt).len == 0
  doAssert packed.len == 2
  doAssert (packed[0][0], packed[1][0]) == (0'u8, 1'u8) # Zppm
  let
    runs = packed[0][1 .. ^1] & packed[1][1 .. ^1]
    cut = packed[0].len - 1
  var
    at = 0
    count = 0
    inside = false
  while at < runs.len:
    # Nppm, the length of one tile-part's headers (T.800 A.7.4)
    let next = at + 4 + runs.number(at, 4)
    inside = inside or (cut > at + 4 and cut < next)
    at = next
    inc count
  doAssert at == runs.len and count == parts.len
  doAssert inside, "the first PPM segment ends inside a run"
  # Each segment ends with a whole header (T.800 A.7.4). Without EPH only a packet reader finds
  # where one ends: byte 15 of the runs is where the second header of the first one does.
  doAssert cut == 15

block regions_of_interest:
  # the component with a region, its shift, and the shift that the second tile has of its own
  for (name, component, shift, tiles, own) in [
    ("grey53roiwholecomponent", 0, 12, 1, 0),
    ("grey53roi", 0, 11, 1, 0),
    ("grey53roitile", 0, 11, 4, 14),
    ("rgb53roi", 1, 11, 1, 0),
    ("grey97roi", 0, 12, 1, 0),
  ]:
    let
      r = reference(name & ".j2k", 0)
      header = r.mainHeader
      parts = r.tileParts
      qcd = header.bodies(Qcd)[0]
    # Crgn, Srgn (Maxshift) and SPrgn, the shift (T.800 A.6.3)
    doAssert header.bodies(Rgn) == @[@[byte(component), 0, byte(shift)]], name
    # Sqcd, then a step for each of the seven bands: with 9/7 the exponent is in the first of two
    # bytes (T.800 Table A.28)
    let size = if name.startsWith("grey97"): 2 else: 1
    doAssert qcd.len == 1 + 7 * size, name
    var most = 0
    for i in countup(1, qcd.high, size):
      # Mb of T.800 equation E-2: guard bits and exponent less 1
      most = max(most, (qcd[0] shr 5).int + (qcd[i] shr 3).int - 1)
    # beside a background the shift is at least every Mb (T.800 H.2), here just that
    doAssert (if name.endsWith("component"): shift > most
    else: shift == most), name
    doAssert parts.len == tiles, name
    for p in parts:
      let expected =
        if own > 0 and p.tile == 1:
          @[@[byte(component), 0, byte(own)]]
        else:
          @[]
      doAssert p.header.bodies(Rgn) == expected, name

block manifest_and_folder_name_the_same_files:
  var named = ["manifest.txt"].toHashSet
  for r in references():
    named.incl r.file
    named.incl r.samples
  var present: HashSet[string]
  for kind, path in walkDir(currentSourcePath().parentDir / "fixtures"):
    present.incl path.extractFilename
  doAssert named == present,
    "only in the manifest: " & $(named - present) & ", only in the folder: " &
      $(present - named)

block pictures_start_as_their_extension_says:
  for r in references():
    let data = r.fileBytes
    if r.file.endsWith(".jp2") or r.file.endsWith(".jpf"):
      doAssert data.len >= Jp2Start.len and data[0 ..< Jp2Start.len] == Jp2Start, r.file
    else:
      doAssert r.file.endsWith(".j2k"), r.file
      doAssert data.len >= J2kStart.len and data[0 ..< J2kStart.len] == J2kStart, r.file

block lookup:
  let r = reference("grey53.jp2", 2)
  doAssert r.samples == "grey53.r2.raw"
  doAssert (r.width, r.height, r.channels, r.bits) == (16, 11, 1, 8)
  doAssert r.kind == kExact
  doAssert reference("rgb97.jp2", 0).kind == kLossy
  doAssertRaises KeyError:
    discard reference("grey53.jp2", 3)
