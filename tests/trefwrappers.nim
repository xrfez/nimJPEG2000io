## What the boxes of the reference pictures in tests/fixtures hold: palettes, channel definitions
## and JPX.
##
## Seen failing with 16-bit samples read with their bytes swapped, and with the manifest's channel
## layout ignored, in refpics.nim.
## Seen failing with each file of a palette, of channel definitions or of JPX copied over each
## other one, and with the manifest's field of meanings ignored in refpics.nim; with a feature
## left out of the rreq of jpx53opacity.jpf, with one too many there, and with no rreq at all.
## Seen failing with the JPX pictures as they were before 'jpxb' was in their brands, and with
## C, UnkC or IPR of ihdr, or METH or PREC of colr, changed alone in rgb53alpha.jp2.

import std/[assertions, sequtils, strutils]
import codestreams
import refpics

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
