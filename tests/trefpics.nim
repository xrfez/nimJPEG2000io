## The reference pictures in tests/fixtures and the helper that reads and compares them.
##
## Seen failing with each of these removed or broken in refpics.nim: the length check, the exact
## rule, the lossy limit on the largest difference, the one on the mean squared error, the
## KeyError of the lookup, and 16-bit samples read with their bytes swapped; signed samples of 8
## and of 16 bits read as unsigned; subsampled channels read as interleaved; the manifest's last
## field ignored; the lossy limits scaled by the depth; each of the four lossy limits one step
## wider or narrower; the deep limits used from 14 or from 16 bits up, and those of the first
## channel for all; `>=` for `>` where the channel with the largest difference is chosen.
## Seen failing with another file in the place of one with tile-parts, precincts, changes of
## order or mixed depths, also one that differs in the order of its packets or in its components
## alone, and with another sign in the manifest for a channel of mixed53.j2k. So too with another
## file in the place of one with a style of its blocks or with resync markers, with one style file
## copied over another and only its style byte set right, and with one Nsop changed; with another
## file in the place of one with packed headers or a region of interest, with packed headers cut
## inside a header or behind the last one, a PPM cut between two runs, with another shift or
## component in RGN, and without the RGN of the tile that has its own; with another file in the
## place of the one with two tile-parts a tile or with SOP beside its packed headers.
## Seen failing with each file of a palette, of channel definitions or of JPX copied over each
## other one, and with the manifest's field of meanings ignored in refpics.nim; with a feature
## left out of the rreq of jpx53opacity.jpf, with one too many there, and with no rreq at all.
## Seen failing with the JPX pictures as they were before 'jpxb' was in their brands, and with
## C, UnkC or IPR of ihdr, or METH or PREC of colr, changed alone in rgb53alpha.jp2.

import std/[assertions, os, sequtils, sets, strutils]
import refpics

const
  Jp2Start = [0x00'u8, 0, 0, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A]
  J2kStart = [0xFF'u8, 0x4F, 0xFF, 0x51]
  AfterSoc = 2
    # SOC is a marker alone: the first marker segment, SIZ, follows its two bytes
  # markers of T.800 Table A.2
  Siz = 0xFF51
  Cod = 0xFF52
  Qcd = 0xFF5C
  Rgn = 0xFF5E
  Poc = 0xFF5F
  Ppm = 0xFF60
  Ppt = 0xFF61
  Sot = 0xFF90
  Sop = 0xFF91
  Eph = 0xFF92
  Sod = 0xFF93

type
  BoxFound = object
    path: string ## the types from the top level down, as `jp2h/colr`
    body: seq[byte]

  Wrapped = object ## What the boxes of one picture hold.
    name: string
    brands: seq[string] ## BR and the compatibility list of ftyp; empty for a plain JP2
    opacity: seq[byte] ## the content of opct; empty without the box
    boxes: seq[string] ## the paths, in the order of the file
    components, depth: int ## of the codestream
    columns: seq[int] ## the depth of each column of the palette
    entries: int ## of the palette
    mapping: seq[array[3, int]] ## CMP, MTYP and PCOL of each channel
    definitions: seq[array[3, int]] ## Cn, Typ and Asoc, as cdef has them
    colourSpace: int ## EnumCS of the only colr, wherever it is
    layout: seq[int] ## the depth of each channel
    meaning: string ## as the manifest writes it

  Segment = object ## A marker segment of a header.
    marker: int
    body: seq[byte] ## what follows the length

  TilePart = object
    tile, part, parts: int ## Isot, TPsot and TNsot of T.800 A.4.2
    header: seq[Segment]
    data: seq[byte] ## what follows SOD

proc off(data: seq[byte], i, by: int): seq[byte] =
  ## A copy of `data` in which byte `i` differs by exactly `by`.
  result = data
  let v = data[i].int
  result[i] = byte(
    if v + by <= 255:
      v + by
    else:
      v - by
  )

proc replaced(data: seq[byte], i, bits, value: int): seq[byte] =
  ## A copy of `data` in which sample `i`, stored in `bits` bits, is `value`.
  result = data
  let at = i * (bits div 8)
  for k in 0 ..< bits div 8:
    result[at + k] = byte((value shr (8 * k)) and 0xFF)

proc nudged(r: Reference, count, by: int): seq[byte] =
  ## The samples of `r`, a picture of one channel, with the first `count` of them off by exactly
  ## `by`, away from the ends of the stored width.
  result = r.sampleBytes
  let
    samples = planes(result, r)[0]
    middle =
      if r.layout[0].signed:
        0
      else:
        1 shl (r.bits - 1)
  for i in 0 ..< count:
    let value =
      if samples[i] < middle:
        samples[i] + by
      else:
        samples[i] - by
    result = result.replaced(i, r.bits, value)

proc number(data: openArray[byte], at, count: int): int =
  ## The big-endian number in the `count` bytes from `at`.
  result = 0
  for i in at ..< at + count:
    result = result shl 8 or data[i].int

proc segments(data: openArray[byte], start, last: int): seq[Segment] =
  ## The marker segments from `start` to the marker `last`.
  result = @[]
  var at = start
  while data.number(at, 2) != last:
    let next = at + 2 + data.number(at + 2, 2)
    result.add Segment(marker: data.number(at, 2), body: data[at + 4 ..< next])
    at = next

proc bodies(header: seq[Segment], marker: int): seq[seq[byte]] =
  ## The segments of one kind in a header.
  result = @[]
  for s in header:
    if s.marker == marker:
      result.add s.body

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

proc text(data: openArray[byte]): string =
  result = ""
  for b in data:
    result.add char(b)

proc boxes(data: openArray[byte], under = ""): seq[BoxFound] =
  ## The boxes in `data`, those of a superbox after it.
  result = @[]
  var at = 0
  while at < data.len:
    let len = data.number(at, 4)
    doAssert len >= 8 and at + len <= data.len, under
    let kind = text(data.toOpenArray(at + 4, at + 7))
    let found = BoxFound(path: under & kind, body: @(data[at + 8 ..< at + len]))
    result.add found
    if kind in ["jp2h", "jpch", "jplh", "cgrp"]:
      result.add boxes(found.body, found.path & "/")
    at += len

proc body(found: seq[BoxFound], kind: string): seq[byte] =
  ## The content of the only box whose type is `kind`, wherever it is; empty without one.
  result = @[]
  var count = 0
  for box in found:
    if box.path.endsWith(kind):
      result = box.body
      inc count
  doAssert count <= 1, kind

proc meaningText(meaning: seq[Meaning]): string =
  meaning.mapIt($it.kind & $it.association).join(":")

proc checkPalette(found: seq[BoxFound], want: Wrapped, r: Reference) =
  ## The palette and the mapping, and that each sample a palette made is a value of its column.
  let
    palette = found.body("pclr")
    mapping = found.body("cmap")
  if want.entries == 0:
    doAssert palette.len == 0 and mapping.len == 0, want.name
  else:
    doAssert palette.number(0, 2) == want.entries, want.name
    doAssert palette[2].int == want.columns.len, want.name
    var values = newSeq[seq[int]](want.columns.len)
    var at = 3 + want.columns.len
    for i, depth in want.columns:
      doAssert palette[3 + i].int == depth - 1, want.name
    for _ in 0 ..< want.entries:
      for i, depth in want.columns:
        let size = (depth + 7) div 8
        values[i].add palette.number(at, size)
        at += size
    doAssert at == palette.len, want.name
    doAssert mapping.len == 4 * want.mapping.len, want.name
    let got = planes(r.sampleBytes, r)
    for c, row in want.mapping:
      doAssert [
        mapping.number(4 * c, 2), mapping[4 * c + 2].int, mapping[4 * c + 3].int
      ] == row, want.name
      if row[1] == 1:
        for sample in got[c]:
          doAssert sample in values[row[2]], want.name
    # the channels of one component name the same entry in every pixel
    for i in 0 ..< r.width * r.height:
      var possible = toSeq(0 ..< want.entries)
      for c, row in want.mapping:
        if row[1] == 1:
          possible.keepItIf(values[row[2]][it] == got[c][i])
      doAssert possible.len > 0, want.name

proc checkWrapped(want: Wrapped) =
  ## Stops unless the file holds what its name says, and its manifest line says the same.
  let
    r = reference(want.name, 0)
    found = boxes(r.fileBytes)
  doAssert found.mapIt(it.path) == want.boxes, want.name & ": " & $found.mapIt(it.path)
  doAssert (r.kind, r.reduction) == (kExact, 0), want.name
  doAssert r.layout.mapIt(it.depth) == want.layout, want.name
  doAssert r.meaning.meaningText == want.meaning,
    want.name & ": " & r.meaning.meaningText
  let
    fileType = found.body("ftyp")
    brands =
      if want.brands.len == 0:
        @["jp2 ", "jp2 "]
      else:
        want.brands
    jpx = brands[0] == "jpx "
  var listed = @[text(fileType[0 ..< 4])]
  for at in countup(8, fileType.len - 4, 4): # after BR and MinV
    listed.add text(fileType[at ..< at + 4])
  doAssert listed == brands, want.name & ": " & $listed
  # MinV is 1 in a JPX file (T.801 M.8), and APPROX may not be 0 there (M.11.7.2)
  doAssert fileType.number(4, 4) == ord(jpx), want.name
  doAssert found.body("colr")[2].int == ord(jpx), want.name
  doAssert found.body("opct") == want.opacity, want.name
  let header = found.body("ihdr")
  doAssert (header.number(0, 4), header.number(4, 4)) == (r.height, r.width), want.name
  doAssert (header.number(8, 2), header[10].int + 1) == (want.components, want.depth),
    want.name
  # T.800 I.5.3.1: C is 7, UnkC is 0 (no unknown colour space) and IPR is 0 (no IPR box)
  doAssert header.number(11, 1) == 7, want.name
  doAssert header.number(12, 1) == 0, want.name
  doAssert header.number(13, 1) == 0, want.name
  # T.800 I.5.3.3: METH 1 (an enumerated colour space) and PREC 0
  doAssert found.body("colr").number(0, 1) == 1, want.name
  doAssert found.body("colr").number(1, 1) == 0, want.name
  doAssert found.body("colr").number(3, 4) == want.colourSpace, want.name
  # SIZ, the first segment of the codestream: Csiz, and Ssiz of each component
  let siz = found.body("jp2c").segments(AfterSoc, Sot).bodies(Siz)[0]
  doAssert siz.number(34, 2) == want.components, want.name
  for c in 0 ..< want.components:
    doAssert siz[36 + 3 * c].int + 1 == want.depth, want.name
  checkPalette(found, want, r)
  let definitions = found.body("cdef")
  if want.definitions.len == 0:
    doAssert definitions.len == 0, want.name
  else:
    doAssert definitions.number(0, 2) == want.definitions.len, want.name
    doAssert definitions.len == 2 + 6 * want.definitions.len, want.name
    for i, row in want.definitions:
      let at = 2 + 6 * i
      doAssert [
        definitions.number(at, 2),
        definitions.number(at + 2, 2),
        definitions.number(at + 4, 2),
      ] == row, want.name

proc featuresHeld(found: seq[BoxFound]): set[0 .. 127] =
  ## The standard features of T.801 Table M.14 that the codestream and the boxes of a file
  ## hold. Stops at what no picture here holds: a profile, several compositing layers, a
  ## channel definition or another kind of opacity would each change the features.
  let rsiz = found.body("jp2c").segments(AfterSoc, Sot).bodies(Siz)[0].number(0, 2)
  doAssert rsiz == 0, $rsiz # Part 1 alone, and no profile claimed (T.800 Table A.10)
  doAssert found.countIt(it.path == "jplh") <= 1
  doAssert found.body("cdef").len == 0
  result = {1, 5} # no extensions; unrestricted Part 1 codestream
  let opacity = found.body("opct")
  if opacity.len > 0:
    doAssert opacity == @[0'u8]
    result.incl 9 # non-premultiplied opacity channel

proc checkRequirements(file: string, found: seq[BoxFound]) =
  ## Stops unless rreq follows ftyp, names the features the file holds, each once, and asks
  ## for all of them, both to understand the file and to show it (T.801 M.11.1).
  doAssert found[1].path == "ftyp" and found[2].path == "rreq", file
  let data = found.body("rreq")
  doAssert data.len >= 5 and data[0] == 1, file # ML: masks of one byte
  let count = data.number(3, 2)
  # ML, FUAM, DCM, NSF, a feature and its mask each, NVF
  doAssert data.len == 7 + 3 * count, file
  doAssert data.number(data.len - 2, 2) == 0, file # no vendor features
  var
    listed: set[0 .. 127] = {}
    all = 0
  for i in 0 ..< count:
    let
      feature = data.number(5 + 3 * i, 2)
      mask = data[7 + 3 * i].int
    doAssert feature notin listed, file
    listed.incl feature
    # a bit of its own: no feature stands in for another
    doAssert mask in [1, 2, 4, 8, 16, 32, 64, 128] and (all and mask) == 0, file
    all = all or mask
  doAssert data[1].int == all and data[2].int == all, file # FUAM, DCM
  doAssert listed == featuresHeld(found), file & ": " & $listed

block every_jpx_file_but_one_says_what_a_reader_needs:
  var seen = 0
  for r in references():
    if r.file.endsWith(".jpf"):
      let found = boxes(r.fileBytes)
      inc seen
      if r.file == "jpx53bare.jpf":
        doAssert found.countIt(it.path == "rreq") == 0, r.file
      else:
        checkRequirements(r.file, found)
  doAssert seen == 6, $seen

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
      if r.file.startsWith("grey53") and r.file.endsWith(".j2k"):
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
  ]:
    let
      r = reference(name & ".j2k", 0)
      header = r.mainHeader
      parts = r.tileParts
      qcd = header.bodies(Qcd)[0]
    # Crgn, Srgn (Maxshift) and SPrgn, the shift (T.800 A.6.3)
    doAssert header.bodies(Rgn) == @[@[byte(component), 0, byte(shift)]], name
    doAssert qcd.len == 8, name # Sqcd, then an exponent for each of the seven bands
    var most = 0
    for value in qcd[1 .. ^1]:
      # Mb of T.800 equation E-2: guard bits and exponent less 1
      most = max(most, (qcd[0] shr 5).int + (value shr 3).int - 1)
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

const
  Jp2Boxes = @["jP  ", "ftyp", "jp2h", "jp2h/ihdr", "jp2h/colr"]
  Indexed = Jp2Boxes & @["jp2h/pclr", "jp2h/cmap"]
  Rgb = @[8, 8, 8]
  RgbMeaning = "c1:c2:c3"
  FromOne = @[[0, 1, 0], [0, 1, 1], [0, 1, 2]] # three columns of component 0

block palettes:
  for want in [
    Wrapped(
      name: "pal53rgb.jp2",
      boxes: Indexed & @["jp2c"],
      components: 1,
      depth: 8,
      columns: Rgb,
      entries: 200,
      mapping: FromOne,
      colourSpace: 16,
      layout: Rgb,
      meaning: RgbMeaning,
    ),
    Wrapped(
      name: "pal53grey.jp2",
      boxes: Indexed & @["jp2c"],
      components: 1,
      depth: 8,
      columns: @[8],
      entries: 64,
      mapping: @[[0, 1, 0]],
      colourSpace: 17,
      layout: @[8],
      meaning: "c1",
    ),
    Wrapped(
      name: "pal53depths.jp2",
      boxes: Indexed & @["jp2c"],
      components: 1,
      depth: 8,
      columns: @[8, 12, 8],
      entries: 32,
      mapping: FromOne,
      colourSpace: 16,
      layout: @[8, 12, 8],
      meaning: RgbMeaning,
    ),
    Wrapped(
      name: "pal53index4.jp2",
      boxes: Indexed & @["jp2c"],
      components: 1,
      depth: 4,
      columns: Rgb,
      entries: 10,
      mapping: FromOne,
      colourSpace: 16,
      layout: Rgb,
      meaning: RgbMeaning,
    ),
    Wrapped(
      name: "pal53direct.jp2",
      boxes: Indexed & @["jp2c"],
      components: 2,
      depth: 8,
      columns: @[8, 8],
      entries: 16,
      mapping: @[[0, 1, 0], [0, 1, 1], [1, 0, 0]],
      colourSpace: 16,
      layout: Rgb,
      meaning: RgbMeaning,
    ),
  ]:
    checkWrapped(want)

block channel_definitions:
  for want in [
    Wrapped(
      name: "rgb53bgr.jp2",
      boxes: Jp2Boxes & @["jp2h/cdef", "jp2c"],
      components: 3,
      depth: 8,
      definitions: @[[0, 0, 3], [1, 0, 2], [2, 0, 1]],
      colourSpace: 16,
      layout: Rgb,
      meaning: "c3:c2:c1",
    ),
    Wrapped(
      name: "rgb53alpha.jp2",
      boxes: Jp2Boxes & @["jp2h/cdef", "jp2c"],
      components: 4,
      depth: 8,
      definitions: @[[0, 0, 1], [1, 0, 2], [2, 0, 3], [3, 1, 0]],
      colourSpace: 16,
      layout: @[8, 8, 8, 8],
      meaning: RgbMeaning & ":o0",
    ),
    Wrapped(
      name: "rgb53premultiplied.jp2",
      boxes: Jp2Boxes & @["jp2h/cdef", "jp2c"],
      components: 4,
      depth: 8,
      definitions: @[[0, 0, 1], [1, 0, 2], [2, 0, 3], [3, 2, 0]],
      colourSpace: 16,
      layout: @[8, 8, 8, 8],
      meaning: RgbMeaning & ":p0",
    ),
    Wrapped(
      name: "rgb53unspecified.jp2",
      boxes: Jp2Boxes & @["jp2h/cdef", "jp2c"],
      components: 4,
      depth: 8,
      definitions: @[[0, 0, 1], [1, 0, 2], [2, 0, 3], [3, 65535, 65535]],
      colourSpace: 16,
      layout: @[8, 8, 8, 8],
      meaning: RgbMeaning & ":u65535",
    ),
    Wrapped(
      name: "pal53bgr.jp2",
      boxes: Indexed & @["jp2h/cdef", "jp2c"],
      components: 1,
      depth: 8,
      columns: Rgb,
      entries: 8,
      mapping: FromOne,
      definitions: @[[0, 0, 3], [1, 0, 2], [2, 0, 1]],
      colourSpace: 16,
      layout: Rgb,
      meaning: "c3:c2:c1",
    ),
  ]:
    checkWrapped(want)
  # a premultiplied colour is never above its opacity
  let
    r = reference("rgb53premultiplied.jp2", 0)
    got = planes(r.sampleBytes, r)
  for c in 0 .. 2:
    for i, sample in got[c]:
      doAssert sample <= got[3][i], r.file

block jpx_files:
  const
    Start = @["jP  ", "ftyp"]
    Header = @["rreq", "jp2h", "jp2h/ihdr", "jp2h/colr"]
    # BR, then the compatibility list: 'jpxb' is in every JPX baseline file (T.801 M.9.2)
    Plain = @["jpx ", "jpx ", "jpxb"]
  for want in [
    Wrapped(
      name: "jpx53colour.jpf",
      brands: Plain,
      boxes: Start & Header & @["jp2c"],
      components: 3,
      depth: 8,
      colourSpace: 16,
      layout: Rgb,
      meaning: RgbMeaning,
    ),
    Wrapped(
      name: "jpx53bare.jpf",
      brands: Plain,
      boxes: Start & @["jp2h", "jp2h/ihdr", "jp2h/colr", "jp2c"],
      components: 3,
      depth: 8,
      colourSpace: 16,
      layout: Rgb,
      meaning: RgbMeaning,
    ),
    Wrapped(
      name: "jpx53group.jpf",
      brands: Plain,
      boxes:
        Start &
        @["rreq", "jp2h", "jp2h/ihdr", "jplh", "jplh/cgrp", "jplh/cgrp/colr", "jp2c"],
      components: 3,
      depth: 8,
      colourSpace: 16,
      layout: Rgb,
      meaning: RgbMeaning,
    ),
    Wrapped(
      name: "jpx53palette.jpf",
      brands: Plain,
      boxes: Start & Header & @["jpch", "jpch/pclr", "jpch/cmap", "jp2c"],
      components: 1,
      depth: 8,
      columns: Rgb,
      entries: 48,
      mapping: FromOne,
      colourSpace: 16,
      layout: Rgb,
      meaning: RgbMeaning,
    ),
    Wrapped(
      name: "jpx53opacity.jpf",
      brands: Plain,
      boxes: Start & Header & @["jplh", "jplh/opct", "jp2c"],
      opacity: @[0'u8], # Otyp 0: the last channel is opacity (T.801 M.11.7.6)
      components: 4,
      depth: 8,
      colourSpace: 16,
      layout: @[8, 8, 8, 8],
      meaning: RgbMeaning & ":o0",
    ),
    Wrapped(
      name: "jpx53reader.jpf",
      brands: @["jpx ", "jpx ", "jpxb", "jp2 "],
      boxes: Start & Header & @["jp2c"],
      components: 3,
      depth: 8,
      colourSpace: 16,
      layout: Rgb,
      meaning: RgbMeaning,
    ),
  ]:
    checkWrapped(want)

block signed_samples_compare_as_signed:
  for (file, lowest) in [("grey53s7.j2k", -64), ("grey53s12.j2k", -2048)]:
    let
      r = reference(file, 0)
      c = compare(r.sampleBytes.replaced(0, r.bits, 1), r)
    doAssert c.channels[0].largest == 1 - lowest, file

block subsampled_channels_follow_one_another:
  let
    r = reference("rgb53sub2x1.j2k", 0)
    at = 31 * 23 + 16 * 23 + 3 * 16 + 5 # channel 2, x 5, y 3
    want = r.sampleBytes
    c = compare(want.off(at, 9), r)
  doAssert c.channel == 2
  let worst = c.channels[2]
  doAssert (worst.largest, worst.x, worst.y) == (9, 5, 3)
  doAssert worst.mse == 81 / (16 * 23)
  doAssert c.channels[0].largest == 0 and c.channels[1].largest == 0

block lossy_limits_do_not_grow_with_the_depth:
  # what a decoder that drops the 8 lowest bit-planes gives at 16 bits
  for file in ["grey97u16.j2k", "grey97s16.j2k"]:
    let r = reference(file, 0)
    doAssert not sameSamples(r.nudged(3, 267), r).same, file

block lossy_limits_leave_a_unit_at_low_depths:
  # where a sound decoder may round one sample the other way
  for file in ["grey97u2.j2k", "grey97s2.j2k"]:
    let
      r = reference(file, 0)
      verdict = sameSamples(r.nudged(1, 1), r)
    doAssert verdict.same, verdict.why

block lossy_limits_at_every_depth:
  var depths: set[1 .. 16]
  for r in references():
    let samples = r.width * r.height
    # in a picture of fewer than 34 samples one sample off by 1 alone exceeds the limit on the
    # mean squared error
    if r.kind == kLossy and r.channels == 1 and samples >= 34:
      let
        depth = r.layout[0].depth
        # the most samples off by 1 that keep the mean squared error inside 0.03 or 0.30
        (largest, most) =
          if depth < 15:
            (1, samples * 3 div 100)
          else:
            (2, samples * 3 div 10)
      depths.incl depth
      doAssert sameSamples(r.nudged(1, largest), r).same, r.file
      doAssert not sameSamples(r.nudged(1, largest + 1), r).same, r.file
      doAssert sameSamples(r.nudged(most, 1), r).same, r.file
      let tooNoisy = sameSamples(r.nudged(most + 1, 1), r)
      doAssert not tooNoisy.same, r.file
      doAssert "largest difference 1 " in tooNoisy.why, tooNoisy.why
  doAssert depths == {1, 2, 4, 7, 8, 10, 12, 16}, $depths

block lossy_limits_widen_at_15_bits:
  var r = reference("rgb97.jp2", 0)
  let got = r.sampleBytes.off(2, 2)
  r.layout[2].depth = 14
  doAssert not sameSamples(got, r).same
  r.layout[2].depth = 15
  doAssert sameSamples(got, r).same

block lossy_tolerance_is_each_channels_own:
  var r = reference("rgb97.jp2", 0)
  r.layout[2].depth = 16
  doAssert sameSamples(r.sampleBytes.off(2, 2), r).same
  doAssert not sameSamples(r.sampleBytes.off(0, 2), r).same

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

block compare_finds_one_changed_sample:
  let
    r = reference("rgb53.jp2", 0)
    got = r.sampleBytes.off((7 * r.width + 5) * 3 + 2, 100)
    c = compare(got, r)
  doAssert c.problem == ""
  doAssert c.channel == 2
  let worst = c.channels[2]
  doAssert (worst.largest, worst.x, worst.y) == (100, 5, 7)
  doAssert worst.mse == 10_000 / (61 * 43)
  for other in [0, 1]:
    doAssert c.channels[other].largest == 0
    doAssert c.channels[other].mse == 0

block compare_names_the_lower_of_two_equal_channels:
  let
    r = reference("rgb53.jp2", 0)
    pixel = (7 * r.width + 5) * 3
    c = compare(r.sampleBytes.off(pixel + 1, 100).off(pixel + 2, 100), r)
  doAssert c.channels[1].largest == 100 and c.channels[2].largest == 100
  doAssert c.channel == 1, $c.channel

block compare_reads_16_bit_samples_little_endian:
  let r = reference("grey16bit53.jp2", 0)
  var got = r.sampleBytes
  let high = (3 * r.width + 4) * 2 + 1
  got[high] = got[high] xor 1
  let c = compare(got, r)
  doAssert c.channels.len == 1
  let worst = c.channels[0]
  doAssert (worst.largest, worst.x, worst.y) == (256, 4, 3)
  doAssert worst.mse == 65_536 / (61 * 43)

block lossy_tolerance:
  let
    r = reference("rgb97.jp2", 0)
    want = r.sampleBytes
    at = (7 * r.width + 5) * 3 + 2
  doAssert sameSamples(want, r).same
  doAssert sameSamples(want.off(at, 1), r).same

  let tooFar = sameSamples(want.off(at, 2), r)
  doAssert not tooFar.same
  for part in [
    "rgb97.jp2", "reduction 0", "channel 2", "x 5, y 7", "largest difference 2"
  ]:
    doAssert part in tooFar.why, tooFar.why

  var everywhere = want
  for i in 0 ..< want.len:
    everywhere = everywhere.off(i, 1)
  let tooNoisy = sameSamples(everywhere, r)
  doAssert not tooNoisy.same
  doAssert "mean squared error 1.0000" in tooNoisy.why, tooNoisy.why

block exact_allows_no_difference:
  # in the 2x2 picture one unit in one sample is inside the lossy tolerance: only the label
  # tells it apart
  for r in [reference("rgb53.jp2", 0), reference("grey97size2x2.jp2", 0)]:
    doAssert sameSamples(r.sampleBytes, r).same, r.file
    doAssert not sameSamples(r.sampleBytes.off(0, 1), r).same, r.file

block wrong_length_is_reported:
  for r in [reference("rgb53.jp2", 0), reference("rgb97.jp2", 0)]:
    var short = r.sampleBytes
    short.setLen short.len - 1
    for got in [short, r.sampleBytes & @[0'u8]]:
      let c = compare(got, r)
      doAssert c.channels.len == 0
      doAssert $got.len & " bytes" in c.problem, c.problem
      let verdict = sameSamples(got, r)
      doAssert not verdict.same
      doAssert r.file in verdict.why and c.problem in verdict.why, verdict.why
