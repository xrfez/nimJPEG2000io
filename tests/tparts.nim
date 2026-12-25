## Walks the worked example of T.800 J.10, every prefix of it, streams of parts made by hand and the
## reference pictures.
## Seen to fail without parts.nim, and with each check of parts.nim taken out alone, but for two:
## that a refused name is in the exported set shows only once a name is taken out of it, and that
## data shorter than two bytes is not looked at for an EOC changes no result, as the bytes before
## it are those of SOD.
## `packetLengths` and `referencePictures` were seen to fail with PLT refused by name.
## `missing` was seen to fail without the check for tiles without a part and, apart from that,
## without the one for tiles with fewer parts than announced.
## `reusedRecords` was seen to fail without the refusal of a charged index, `alternatingTiles`
## with `partsOf` stopping after the first part.
## `referencePictures` was also seen to fail, with the name of the file, with a readable picture
## refused by hand in markers.nim or parts.nim, by a name of the set, by another or by none
## (j2fUnspecified); with POC or PPT let through in parts.nim, RGN or PPM in markers.nim; with a
## picture that is read put into the table; and with a walk that ends at a refused part. A
## picture taken from the manifest is missed by the count, or by its name when the table has it.
## `ownSettings`, `ownSettingsInMemory` and `secondSetting` were seen to fail with COC and QCC
## refused, with the settings of a dropped header left charged, with those of a kept one not
## counted, and without `finish`.
## `ownRegions` and `regionPictures` were seen to fail with RGN refused in either header, with the
## main header's put over the tile's, with a tile that has only an RGN left without styles, and
## with a shift that layout.nim does not refuse.
## `oneOwner` was seen to fail with the charge of a tile's lists left in the tile's header too,
## `sortedWithinWork` with the sorting of the tiles not charged.
## What a damaged tile-part costs is tested in tdamage.nim.

import std/[assertions, bitops, sequtils, sets]
import nimJPEG2000io/[budget, grid, jp2, layout, markers, parts, types]
import nimJPEG2000io/coding except Cod # The bytes of one are meant here.
import partstreams, refpics

const
  PicturesRead = 108
    ## Among them are those of several layers, of SOP and EPH and of the styles of code-blocks:
    ## no marker segment here refuses these, the packets and the coding passes do.
  RefusedPictures = {
    "rgb53poc2.j2k": j2fPoc,
    "rgb53poc3.j2k": j2fPoc,
    "rgb53pocmain.j2k": j2fPoc,
    "grey53ppt.j2k": j2fPpt,
    "grey53pptsplit.j2k": j2fPpt,
    "grey53pptparts.j2k": j2fPpt,
    "grey53pptsop.j2k": j2fPpt,
    "grey53ppm.j2k": j2fPpm,
  } ## The pictures that are not read yet, each with the feature that refuses it.

  # T.800 J.10.
  Example = @[
    0xFF'u8, 0x4F, 0xFF, 0x51, 0, 0x29, 0, 0, 0, 0, 0, 1, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 1, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 7, 1, 1, 0xFF, 0x5C, 0,
    7, 0x40, 0x40, 0x48, 0x48, 0x50, 0xFF, 0x52, 0, 12, 0, 0, 0, 1, 0, 1, 4, 4, 0, 1,
    0xFF, 0x90, 0, 10, 0, 0, 0, 0, 0, 0x1E, 0, 1, 0xFF, 0x93, 0xC7, 0xD4, 0x0C, 1, 0x8F,
    0x0D, 0xC8, 0x75, 0x5D, 0xC0, 0x7C, 0x21, 0x80, 0x0F, 0xB1, 0x76, 0xFF, 0xD9,
  ]
  SotAt = 0o104
  DataAt = SotAt + 14
  EocAt = SotAt + 30
  PsotAt = SotAt + 6

let TwoTiles = segment(
  0xFF51,
  u16(0) & u32(2) & u32(1) & u32(0) & u32(0) & u32(1) & u32(1) & u32(0) & u32(0) & u16(
    3
  ) & @[7'u8, 1, 1, 7, 1, 1, 7, 1, 1],
) ## A SIZ of two tiles of one sample, with three components.

proc readWhole(data: openArray[byte], span: Span): Outcome =
  ## Reads the main header as well.
  var budget: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  var canvas: Canvas
  var styles: CodingSet
  var header: MainHeader
  let status = readMainHeader(data, span, budget, canvas, styles, header)
  doAssert status == j2Ok, "main header: " & $status
  read(data, span, canvas, header)

func withLength(length: int64): seq[byte] =
  ## The worked example with another Psot.
  result = Example
  for i, value in u32(length):
    result[PsotAt + i] = value

block workedExample:
  for length in [30'i64, 0]:
    let data = withLength(length)
    let r = readWhole(data, Span(len: data.len))
    r.expect(j2Ok, 1, 0xFFD9, "J.10")
    doAssert r.index.parts[0] ==
      Part(header: Span(offset: SotAt, len: 14), data: Span(offset: DataAt, len: 16))
    doAssert r.index.tiles.len == 1 and r.index.find(0) == 0 and r.index.find(1) == -1
    doAssert r.index.tiles[0].count == 1 and r.index.tiles[0].announced == 1
    doAssert r.index.tiles[0].usable == 1 and not r.index.tiles[0].stylesLost
    doAssert r.styles.tiles.len == 0

block everyPrefix:
  for length in [30'i64, 0]:
    let data = withLength(length)
    for n in SotAt + 2 .. data.len:
      let r = readWhole(data.toOpenArray(0, n - 1), Span(len: n))
      let message = "Psot " & $length & ", prefix " & $n
      if n < DataAt:
        doAssert r.status == j2CutData and r.index.parts.len == 0, message
        doAssert r.memory == 0, message & ": memory for a part without its 14 bytes"
      else:
        let cut = length != 0 and n < EocAt
        doAssert r.status == (if cut: j2CutData else: j2Ok), message & ": " & $r.status
        doAssert r.index.parts.len == 1 and (partCut in r.index.parts[0].flags) == cut,
          message
        # Without a length the first half of EOC cannot be told from data.
        let there =
          if length == 0 and n == EocAt + 1:
            17
          else:
            min(n - DataAt, 16)
        doAssert r.index.parts[0].data == Span(offset: DataAt, len: there), message
        let marker =
          if cut:
            0xFF93
          elif n == data.len:
            0xFFD9
          else:
            0
        doAssert r.index.marker == uint16(marker), message & ": wrong marker"

block insideLargerBuffer:
  let data = @[1'u8, 2, 3] & Example & Example
  for (length, status) in {
    Example.len: j2Ok, Example.len - 2: j2Ok, Example.len - 3: j2CutData
  }:
    let r = readWhole(data, Span(offset: 3, len: length))
    doAssert r.status == status, "read past the codestream's span"
    doAssert r.index.parts[0].data.offset == 3 + DataAt
  # What stands behind EOC is nobody's.
  doAssert readWhole(data, Span(offset: 3, len: data.len - 3)).index.parts.len == 1

block lengths:
  for length in 1'i64 .. 13:
    let data = withLength(length)
    readWhole(data, Span(len: data.len)).expect(
      j2BadHeader, 0, 0xFF90, "Psot " & $length
    )
  # Length, status, marker and bytes of data. 31 leaves half of EOC, 32 takes all of it.
  for (length, status, marker, there) in [
    (14'i64, j2BadHeader, 0, 0'i64),
    (29'i64, j2BadHeader, 0, 15'i64),
    (31'i64, j2BadHeader, 0, 17'i64),
    (32'i64, j2Ok, 0, 18'i64),
    (33'i64, j2CutData, 0xFF93, 18'i64),
    (0x7FFF_FFFF'i64, j2CutData, 0xFF93, 18'i64),
    (0xFFFF_FFFF'i64, j2CutData, 0xFF93, 18'i64),
  ]:
    let data = withLength(length)
    let r = readWhole(data, Span(len: data.len))
    r.expect(status, 1, marker, "Psot " & $length)
    doAssert r.index.parts[0].data == Span(offset: DataAt, len: there)
    doAssert (partCut in r.index.parts[0].flags) == (status == j2CutData)

block noLength:
  # Only the last part can go without a length: it takes all that follows.
  let last = sot(1, 0, 0, 1) & Sod & @[1'u8, 2, 3]
  for (tail, data) in {Eoc: 3'i64, @[]: 3'i64, part(2, 0, 1): 17'i64}:
    let r = read(part(0, 0, 1) & last & tail, 2)
    r.expect(j2Ok, 2, (if tail == Eoc: 0xFFD9 else: 0), "Psot 0")
    doAssert r.index.parts[1].data.len == data and partCut notin r.index.parts[1].flags
  read(sot(0, 0, 0, 1) & Eoc).expect(j2BadHeader, 0, 0xFFD9, "EOC instead of SOD")
  read(sot(0, 0, 0, 1) & Sod & Eoc, 1).expect(j2Ok, 1, 0xFFD9, "no data")
  read(sot(0, 0, 0, 1) & Com).expect(j2CutData, 0, 0, "no SOD")

block sotSegment:
  for bytes in [0, 2, 7, 9, 20]:
    let bad = segment(0xFF90, newSeq[byte](bytes))
    read(bad & Sod & Eoc).expect(j2BadHeader, 0, 0xFF90, "Lsot " & $(bytes + 2))
    let second = read(part(0, 0, 1) & bad & Sod & Eoc)
    second.expect(j2BadHeader, 1, 0xFF90, "the part before is lost")

block tileNumbers:
  for (tile, count, status) in [
    (0, 1'i64, j2Ok),
    (1, 1'i64, j2BadHeader),
    (3, 4'i64, j2CutData), # Taken, though the other tiles have no part.
    (4, 4'i64, j2BadHeader),
    (65535, 4'i64, j2BadHeader),
    (65534, 65535'i64, j2CutData),
    (65535, 65535'i64, j2BadHeader),
  ]:
    let r = read(part(tile, 0, 1) & Eoc, count)
    let taken = status != j2BadHeader
    let marker = if taken: 0xFFD9 else: 0xFF90
    r.expect(status, int(taken), marker, "tile " & $tile & " of " & $count)
  let data = Lead & part(0, 0, 1)
  let noTiles = read(data, Span(len: data.len), Canvas(), MainHeader(sot: 2))
  noTiles.expect(j2BadHeader, 0, 0, "walked for a canvas without tiles")

block partNumbers:
  type Numbers = seq[(int, int)] # TPsot and TNsot of the parts of one tile.
  proc walk(numbers: Numbers): Outcome =
    var data: seq[byte]
    for (number, count) in numbers:
      data.add part(0, number, count)
    read(data & Eoc, 1)

  for (numbers, good) in {
    @[(0, 1)]: 1,
    @[(0, 0)]: 1,
    @[(0, 3), (1, 3), (2, 3)]: 3,
    @[(0, 0), (1, 0), (2, 3)]: 3,
    @[(0, 3), (1, 0), (2, 0)]: 3,
    @[(1, 2)]: 0, # The first is missing.
    @[(1, 2), (0, 2)]: 0,
    @[(0, 3), (2, 3), (1, 3)]: 1, # Out of order.
    @[(0, 2), (0, 2)]: 1, # Repeated.
    @[(0, 0), (1, 0), (1, 0)]: 2,
    @[(0, 1), (1, 1)]: 1, # More than announced.
    @[(0, 1), (1, 0)]: 1,
    @[(0, 2), (1, 0), (2, 0)]: 2,
    @[(0, 0), (1, 1)]: 1,
    @[(0, 2), (1, 3)]: 1, # Two different numbers of parts.
    @[(0, 3), (1, 2)]: 1,
    @[(255, 0)]: 0,
  }:
    let r = walk(numbers)
    let ok = good == numbers.len
    r.expect(
      if ok: j2Ok else: j2BadHeader,
      good,
      if ok: 0xFFD9 else: 0xFF90,
      "part numbers " & $numbers,
    )
    if good > 0:
      doAssert int(r.index.tiles[0].count) == good
  doAssert walk(@[(0, 3), (1, 3)]).index.tiles[0].announced == 3
  doAssert walk(@[(0, 0), (1, 2)]).index.tiles[0].announced == 2
  doAssert walk(@[(0, 0), (1, 0)]).index.tiles[0].announced == 0

  # T.800 Table A.5: the last number is 254.
  var most: Numbers
  for number in 0 .. 254:
    most.add (number, 255)
  walk(most).expect(j2Ok, 255, 0xFFD9, "255 parts")
  most.add (255, 0)
  walk(most).expect(j2BadHeader, 255, 0xFF90, "256 parts")
  for entry in most.mitems:
    entry[1] = 0
  walk(most).expect(j2BadHeader, 255, 0xFF90, "256 parts, none announced")

block missing:
  # T.800 B.11 and A.4.2: bytes that should be there and are not.
  proc lacks(data: seq[byte], tileCount: int64, parts: int, message: string) =
    read(data & Eoc, tileCount).expect(j2CutData, parts, 0xFFD9, message)
    read(data, tileCount).expect(j2CutData, parts, 0, message & ", no EOC")

  lacks(part(0, 0, 1), 4, 1, "only tile 0 of 4")
  lacks(part(0, 0, 1) & part(1, 0, 1) & part(3, 0, 1), 4, 3, "tile 2 of 4 missing")
  lacks(part(0, 0, 3), 1, 1, "part 0 of 3")
  lacks(part(0, 0, 0) & part(0, 1, 3), 1, 2, "2 parts of 3, told late")
  lacks(part(1, 0, 1) & part(0, 0, 2), 2, 2, "the last tile found lacks a part")
  # Without a length the first part swallows the other two.
  let swallowing = sot(0, 0, 0, 3) & Sod & part(0, 1, 3) & part(0, 2, 3)
  lacks(swallowing, 1, 1, "Psot 0 in the first of 3")
  read(Eoc, 1).expect(j2CutData, 0, 0xFFD9, "no part at all")
  # A refusal, a bad value and a limit keep their own status.
  let refusal = part(0, 0, 2, header = Poc)
  read(refusal & Eoc).expect(j2UnsupportedFeature, 1, 0xFF5F, "refused and lacking")
  read(part(0, 0, 2) & part(0, 0, 2)).expect(j2BadHeader, 1, 0xFF90, "bad and lacking")
  read(part(0, 0, 2) & Eoc, work = 1).expect(j2LimitReached, 0, 0, "limit and lacking")

block alternatingTiles:
  let r = read(
    part(3, 0, 2, @[1'u8]) & part(1, 0, 0, @[2'u8, 2]) & part(3, 1, 2) &
      part(1, 1, 0, @[3'u8]) & part(1, 2, 3) & Eoc
  )
  r.expect(j2CutData, 5, 0xFFD9, "two tiles of four")
  let parts = r.index.parts
  doAssert toSeq(r.index.partsOf(3)) == @[parts[0], parts[2]]
  doAssert toSeq(r.index.partsOf(1)) == @[parts[1], parts[3], parts[4]]
  for tile in [0'u16, 2]:
    doAssert toSeq(r.index.partsOf(tile)).len == 0, "parts of a tile without one"
  doAssert r.index.find(2) == -1
  var offset = int64(Lead.len)
  for i, (tile, number, bytes) in [
    (3, 0, 1), (1, 0, 2), (3, 1, 0), (1, 1, 1), (1, 2, 0)
  ]:
    let p = r.index.parts[i]
    doAssert (int(p.tile), int(p.number)) == (tile, number), "order of the file"
    doAssert p.header == Span(offset: offset, len: 14)
    doAssert p.data == Span(offset: offset + 14, len: bytes)
    offset += 14 + bytes

block betweenParts:
  for junk in [
    @[0'u8],
    @[0xD9'u8],
    @[0'u8, 0],
    @[0xFF'u8, 0xFF],
    @[0xFF'u8, 0],
    Sod,
    Com,
    @[0xFF'u8, 0x64],
    @[0xFF'u8, 0x64, 0xFF, 0xFF],
    Cod,
  ]:
    for tail in [part(1, 0, 1) & Eoc, @[]]:
      let r = read(part(0, 0, 1) & junk & tail)
      doAssert r.status == j2BadHeader, $junk & " between parts: " & $r.status
      doAssert r.index.parts.len == 1, "a part behind junk was taken"
  read(part(0, 0, 1) & @[0xFF'u8], 1).expect(j2Ok, 1, 0, "cut within EOC")
  read(part(0, 0, 1) & @[0xFF'u8, 0x90, 0]).expect(j2CutData, 1, 0xFF90, "cut SOT")
  read(part(0, 0, 1) & Eoc & Com, 1).expect(j2Ok, 1, 0xFFD9, "bytes behind EOC")
  # Data that looks like a part and like the end.
  let odd = part(1, 0, 1) & Eoc
  read(part(0, 0, 1, odd) & part(1, 0, 1) & Eoc, 2).expect(j2Ok, 2, 0xFFD9, "in data")

block manyParts:
  const Count = 65535
  type Order = enum
    ascending
    descending
    reversedBits ## Tiles that agree in their low bits come first.

  for order in Order:
    var data = newSeqOfCap[byte](14 * Count + 2)
    for i in 0 ..< Count:
      let tile =
        case order
        of ascending:
          i
        of descending:
          Count - 1 - i
        of reversedBits:
          int(reverseBits(uint16(i)))
      # Bits reversed, one of the numbers below 65535 is 65535 itself: use the one left out.
      data.add part(if tile == 65535: 32767 else: tile, 0, 1)
    if order == reversedBits:
      # 32767 is the reverse of 65534, which came last.
      data.setLen(data.len - 14)
    data.add Eoc
    let count = data.len div 14
    let r = read(data, Count, memory = 160 * Count, work = 2 * count + 1)
    let status = if count == Count: j2Ok else: j2CutData
    r.expect(status, count, 0xFFD9, $order)
    doAssert r.index.tiles.len == count
    doAssert r.work == 2 * count + 1
    for i in 0 ..< count:
      doAssert r.index.find(r.index.parts[i].tile) == i, "a tile was lost"
    let short = read(data, Count, work = 2 * count)
    short.expect(j2LimitReached, count, 0, "work not charged")

block memory:
  doAssert sizeof(Part) == 40, "a part takes " & $sizeof(Part) & " bytes"
  const One = int64(sizeof(Part) + sizeof(TileParts))
  # Neither the tiles of the picture nor the number of parts announced take memory.
  let one = part(65534, 0, 255) & Eoc
  let r = read(one, 65535, memory = One)
  r.expect(j2CutData, 1, 0xFFD9, "one part")
  doAssert r.memory == One
  for memory in [0'i64, int64(sizeof(Part)), One - 1]:
    let short = read(one, 65535, memory = memory)
    short.expect(j2LimitReached, 0, 0xFF93, "memory not charged")
  # A second part of the tile needs both the old and the new room for a moment.
  let two = part(0, 0, 2) & part(0, 1, 2) & Eoc
  doAssert read(two, 1).memory == One + sizeof(Part), "a tile charged twice"
  doAssert read(two, 1, memory = One + 2 * sizeof(Part)).status == j2Ok
  read(two, memory = One + 2 * sizeof(Part) - 1).expect(
    j2LimitReached, 1, 0xFF93, "growth not charged"
  )
  # The styles of a tile are charged too.
  let own = part(0, 0, 1, header = Cod) & Eoc
  let styled = read(own, 1, memory = One + sizeof(TileCoding))
  doAssert styled.status == j2Ok and styled.memory == One + sizeof(TileCoding)
  let bare = read(own, memory = One + sizeof(TileCoding) - 1)
  doAssert bare.status == j2LimitReached and bare.styles.tiles.len == 0

block headerLongerThanPart:
  let long = Com & Cod
  for length in 14 .. 14 + long.len - 1:
    let r = read(sot(0, length, 0, 1) & long & Sod & Eoc)
    doAssert r.status == j2BadHeader and r.index.parts.len == 0,
      "header past Psot " & $length & ": " & $r.status
  let whole = part(0, 0, 1, @[7'u8, 7], long)
  read(whole & Eoc, 1).expect(j2Ok, 1, 0xFFD9, "header of its length")
  for n in 12 ..< whole.len:
    let r = read(whole[0 ..< n])
    let there = n >= whole.len - 2
    doAssert r.status == j2CutData, "prefix " & $n & ": " & $r.status
    doAssert r.index.parts.len == int(there), "prefix " & $n
    doAssert r.styles.tiles.len == int(there), "styles of a part that is not there"

block headerSegments:
  # T.800 Table A.2: none of these belongs in the header of a tile-part.
  for code in [0xFF4F, 0xFFD9, 0xFF92]:
    read(part(0, 0, 1) & part(1, 0, 1, header = u16(code)) & Eoc).expect(
      j2BadHeader, 2, code, "misplaced marker"
    )
  for code in [0xFF50, 0xFF51, 0xFF55, 0xFF56, 0xFF57, 0xFF60, 0xFF63, 0xFF90, 0xFF91]:
    read(part(0, 0, 1) & part(1, 0, 1, header = segment(code, newSeq[byte](8))) & Eoc)
      .expect(j2BadHeader, 2, code, "misplaced segment")
  read(part(0, 0, 1, header = @[1'u8, 2, 3, 4])).expect(j2BadHeader, 0, 0, "no marker")
  read(part(0, 0, 1, header = u16(0xFF64) & u16(1))).expect(
    j2BadHeader, 0, 0xFF64, "length 1"
  )
  # COM, markers without a segment and reserved ones, one with a false SOD inside.
  var extra = Com
  for code in 0xFF30 .. 0xFF3F:
    extra.add u16(code)
  for code in [0xFF01, 0xFF40, 0xFF6F, 0xFF7A, 0xFFD8, 0xFFFE]:
    extra.add segment(code, Sod)
  let r = read(part(0, 0, 1, @[9'u8], extra) & part(1, 0, 1) & Eoc, 2)
  r.expect(j2Ok, 2, 0xFFD9, "passed over")
  doAssert r.index.parts[0].header.len == 14 + extra.len
  doAssert r.index.parts[0].data.len == 1

proc refused(r: Outcome, feature: J2kFeature, marker, parts: int, message: string) =
  r.expect(j2UnsupportedFeature, parts, marker, message)
  doAssert r.index.feature == feature, message & ": " & $r.index.feature
  doAssert feature in PartsUnsupportedFeatures, message & ": not in the exported set"

block notBuiltYet:
  var named: set[J2kFeature]
  for (code, feature) in {
    0xFF5F: j2fPoc,
    0xFF61: j2fPpt,
    0xFF5A: j2fPart2AnnexA,
    0xFF5B: j2fPart2AnnexA,
    0xFF70: j2fPart2AnnexB,
    0xFF71: j2fPart2AnnexE,
    0xFF72: j2fPart2AnnexF,
    0xFF73: j2fPart2AnnexF,
    0xFF74: j2fPart2AnnexJ,
    0xFF75: j2fPart2AnnexJ,
    0xFF76: j2fPart2AnnexK,
    0xFF77: j2fPart2AnnexJ,
    0xFF78: j2fPart2AnnexJ,
    0xFF79: j2fPart2AnnexH,
  }:
    named.incl feature
    let extra = segment(code, @[0'u8, 0, 0])
    let start = part(0, 0, 1) & part(1, 0, 1, header = extra)
    # The walk goes on, so that the index still tells of every part.
    refused(read(start & part(2, 0, 1) & Eoc), feature, code, 3, "refusal")
    refused(read(start & @[0'u8, 0]), feature, code, 2, "refusal, then damage")
    refused(read(start & part(2, 0, 1)[0 .. 12]), feature, code, 2, "refusal, then cut")
    refused(read(start & part(2, 0, 1), work = 5), feature, code, 2, "then a limit")
    # The first one names the stream.
    let more = part(2, 0, 1, header = Poc & segment(0xFF76, @[]))
    refused(read(start & more & Eoc), feature, code, 3, "two refusals")
  doAssert named == PartsUnsupportedFeatures, "a name nothing refuses"
  # What may come in a later part of a tile.
  for (code, feature) in {0xFF5F: j2fPoc, 0xFF61: j2fPpt}:
    let later = part(0, 0, 2) & part(0, 1, 2, header = segment(code, @[0'u8, 0]))
    refused(read(later & Eoc), feature, code, 2, "in the second part")

block packetLengths:
  # T.800 A.7.3: PLT may stand in every part, several times. The first one here holds bytes that
  # look like an SOD.
  let plt = segment(0xFF58, @[0'u8] & Sod) & segment(0xFF58, @[1'u8, 0x81, 0])
  let r = read(
    part(0, 0, 2, @[7'u8], plt) & part(1, 0, 1, header = Com & plt) &
      part(0, 1, 2, @[8'u8, 8], plt) & Eoc,
    2,
  )
  r.expect(j2Ok, 3, 0xFFD9, "packet lengths")
  doAssert r.index.feature == default(J2kFeature) and r.styles.tiles.len == 0
  for i, (header, data) in [(plt.len, 1), (Com.len + plt.len, 0), (plt.len, 2)]:
    doAssert r.index.parts[i].header.len == 14 + header
    doAssert r.index.parts[i].data.len == data
  # Packet headers that are moved are still refused, also behind the lengths.
  let moved = part(0, 0, 1, header = plt & segment(0xFF61, @[0'u8, 0]))
  refused(read(moved & Eoc), j2fPpt, 0xFF61, 1, "PPT behind PLT")

  for length in [0, 1]:
    let bad = part(1, 0, 1, header = u16(0xFF58) & u16(length))
    read(part(0, 0, 1) & bad & Eoc).expect(j2BadHeader, 2, 0xFF58, "Lplt " & $length)
  # Longer than the part, whose bytes and more are there.
  let long = part(1, 0, 1, header = u16(0xFF58) & u16(9) & @[0'u8, 1])
  read(part(0, 0, 1) & long & part(2, 0, 1) & Eoc).expect(
    j2BadHeader, 3, 0xFF58, "PLT past its part"
  )
  let whole = part(0, 0, 1, header = plt)
  for n in 12 ..< whole.len:
    let cut = read(whole[0 ..< n])
    let there = int(n == whole.len)
    doAssert cut.status == j2CutData and cut.index.parts.len == there,
      "cut PLT, prefix " & $n & ": " & $cut.status

block ownStyles:
  var cod = Cod
  cod[7] = 9 # Layers
  var qcd = Qcd
  qcd[4] = 0x60 # Three guard bits
  # Tiles 3, 1 and 0 have styles of their own; 2 has none.
  let r = read(
    part(3, 0, 1, header = cod & qcd) & part(2, 0, 1) & part(1, 0, 1, header = qcd) &
      part(0, 0, 1, header = Com & cod) & Eoc
  )
  r.expect(j2Ok, 4, 0xFFD9, "own styles")
  doAssert r.styles.tiles.len == 3 and not r.styles.main.hasCod
  for i, (tile, hasCod, hasQuant) in [
    (0, true, false), (1, false, true), (3, true, true)
  ]:
    let own = r.styles.tiles[i]
    doAssert int(own.id) == tile, "not in ascending order"
    doAssert (own.header.hasCod, own.header.hasQuant) == (hasCod, hasQuant)
    doAssert own.header.cod.packets.layers == (if hasCod: 9 else: 0)
    doAssert own.header.quant.guardBits == (if hasQuant: 3 else: 0)

  # T.800 A.6.1 to A.6.5: only in the first part, and COD and QCD once.
  for code in [0xFF52, 0xFF53, 0xFF5C, 0xFF5D, 0xFF5E]:
    let late =
      if code == 0xFF52:
        Cod
      elif code == 0xFF5C:
        Qcd
      elif code == 0xFF53:
        coc(0, 4)
      elif code == 0xFF5D:
        qcc(0, 4)
      else:
        rgn(0, 7)
    read(part(0, 0, 2) & part(0, 1, 2, header = late) & Eoc).expect(
      j2BadHeader, 2, code, "in the second part"
    )
  read(part(0, 0, 1, header = Cod & Cod)).expect(j2BadHeader, 0, 0xFF52, "COD twice")
  read(part(0, 0, 1, header = Qcd & Qcd)).expect(j2BadHeader, 0, 0xFF5C, "QCD twice")
  read(part(0, 0, 1, header = segment(0xFF52, @[0'u8]))).expect(
    j2BadHeader, 0, 0xFF52, "short COD"
  )
  read(part(0, 0, 1, header = segment(0xFF5C, @[]))).expect(
    j2BadHeader, 0, 0xFF5C, "short QCD"
  )

  # They are read with the extensions of the main header.
  var ht = Cod
  ht[12] = 0x40
  let fast = read(part(0, 0, 1, header = ht) & Eoc, 1, extensions = {extHt})
  doAssert fast.styles.tiles[0].header.cod.coding.blockCoder == blockHt

block ownSettings:
  # The settings of component 1 of 3 on four levels, all combinations of them, in a tile that
  # has settings of its own and in one that has none.
  func cod(level: int): seq[byte] =
    segment(0xFF52, @[0'u8, 0, 0, byte(level), 0, 0, byte(level), 0, 0, 1])

  func qcd(level: int): seq[byte] =
    segment(0xFF5C, @[0'u8, byte(level shl 3)])

  for present in 0 .. 63:
    func settings(first, second, level: int): seq[byte] =
      ## The COC and QCC whose bits are set, each before that of a component of a lower number.
      if (present and first) != 0:
        result.add coc(2, 9) & coc(1, 2 + level)
      if (present and second) != 0:
        result.add qcc(1, level) & qcc(0, 9)

    var own = settings(1, 2, 4)
    if (present and 4) != 0:
      own.add cod(3)
    if (present and 8) != 0:
      own = qcd(3) & own
    let main = settings(16, 32, 2) & qcd(1) & cod(1)
    let data =
      u16(0xFF4F) & TwoTiles & main & part(1, 0, 1, header = own) & part(0, 0, 1) & Eoc
    var budget: Budget
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    var
      canvas: Canvas
      styles: CodingSet
      header: MainHeader
      index: PartIndex
    let message = "levels " & $present
    let span = Span(len: data.len)
    doAssert readMainHeader(data, span, budget, canvas, styles, header) == j2Ok, message
    doAssert readParts(data, span, canvas, header, budget, styles, index) == j2Ok,
      message
    for tile in [0'u16, 1]:
      func level(coc, cod, mainCoc: int): int =
        ## T.800 A.6.2 and A.6.5: tile COC, tile COD, main COC, main COD.
        if tile == 1 and (present and coc) != 0:
          4
        elif tile == 1 and (present and cod) != 0:
          3
        elif (present and mainCoc) != 0:
          2
        else:
          1

      var style: Style
      doAssert resolve(styles, tile, 1, budget, style) == j2Ok, message
      doAssert int(style.coding.blockWidth) == 2 + level(1, 4, 16), message
      doAssert int(style.quant.steps[0].exponent) == level(2, 8, 32), message
      doAssert int(style.packets.layers) ==
        (if tile == 1 and (present and 4) != 0: 3 else: 1), message
    doAssert release(index, styles, budget) == j2Ok
    doAssert release(styles.main, budget) == j2Ok
    doAssert budget.left(costMemory, Ample) == Ample - 3 * sizeof(Component), message

block ownRegions:
  # T.800 A.6.3: the RGN of a tile beats the main header's for its component, also with no shift.
  # Every mix of the two for component 1, each beside those of other components.
  const None = -1
  for inMain in [None, 0, 1, 37, 255]:
    for inTile in [None, 0, 1, 14, 255]:
      for beside in [false, true]:
        func regions(shift, other: int): seq[byte] =
          if beside:
            result.add rgn(2, other)
          if shift != None:
            result.add rgn(1, shift)

        let
          own = regions(inTile, 99)
          data =
            u16(0xFF4F) & TwoTiles & regions(inMain, 88) & Qcd & Cod &
            part(1, 0, 1, header = own) & part(0, 0, 1) & Eoc
          span = Span(len: data.len)
          message = "main " & $inMain & ", tile " & $inTile
        var budget: Budget
        doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
        var
          canvas: Canvas
          styles: CodingSet
          header: MainHeader
          index: PartIndex
        doAssert readMainHeader(data, span, budget, canvas, styles, header) == j2Ok,
          message
        doAssert readParts(data, span, canvas, header, budget, styles, index) == j2Ok,
          message
        doAssert styles.tiles.len == ord(own.len > 0), message & ": the tile's RGN lost"
        for tile in [0, 1]:
          for component in 0 .. 2:
            let shift =
              case component
              of 0:
                0
              of 1:
                if tile == 1 and inTile != None:
                  inTile
                else:
                  max(inMain, 0)
              else:
                if not beside:
                  0
                elif tile == 1:
                  99
                else:
                  88
            var style: Style
            doAssert resolve(styles, uint16(tile), uint16(component), budget, style) ==
              j2Ok
            doAssert style.region == Region(shift: uint8(shift)),
              message & ": " & $style.region & " in component " & $component
        doAssert release(index, styles, budget) == j2Ok
        doAssert release(styles.main, budget) == j2Ok
        doAssert budget.left(costMemory, Ample) == Ample - 3 * sizeof(Component)

block ownSettingsInMemory:
  const Bare = int64(sizeof(Part) + sizeof(TileParts))
  let settings = coc(2, 4) & coc(0, 5) & qcc(1, 6) & rgn(2, 7) & rgn(1, 0)
  let own = part(0, 0, 1, header = settings) & Eoc
  let held =
    Bare + sizeof(TileCoding) + 2 * sizeof(ComponentCoding) + sizeof(ComponentQuant) +
    2 * sizeof(ComponentRegion)
  let r = read(own, 1, components = 3)
  r.expect(j2Ok, 1, 0xFFD9, "settings alone")
  doAssert r.memory == held, "the settings take " & $r.memory
  let header = r.styles.tiles[0].header
  doAssert header.codings.mapIt(int(it.id)) == @[0, 2]
  doAssert header.quants.mapIt(int(it.id)) == @[1] and not header.hasCod
  doAssert header.regions.mapIt((int(it.id), int(it.region.shift))) == @[(1, 0), (2, 7)]
  doAssert read(own, 1, memory = held, components = 3).status == j2Ok
  for memory in 0 ..< held:
    let short = read(own, 1, memory = memory, components = 3)
    doAssert short.status == j2LimitReached, "with " & $memory & " bytes"
    doAssert short.index.parts.len == 0 and short.styles.tiles.len == 0
  # Of a header that is dropped, whether or not the walk goes on, nothing stays charged.
  for (tail, parts) in {part(1, 0, 1) & Eoc: 2, @[]: 0}:
    let bad = read(part(0, 0, 1, header = settings & BadCod) & tail, 2, components = 3)
    bad.expect(j2BadHeader, parts, 0xFF52, "settings, then damage")
    let expected =
      if parts == 0:
        0'i64
      else:
        2 * Bare
    doAssert bad.styles.tiles.len == 0 and bad.memory == expected,
      "memory " & $bad.memory
  let cut = read(own[0 ..< 12 + settings.len], 1, components = 3)
  doAssert cut.status == j2CutData and cut.memory == 0
  # Nor when the tiles cannot be sorted: the settings of all go.
  var data: seq[byte]
  for tile in countdown(7, 0):
    data.add part(tile, 0, 1, header = settings)
  let all = read(data, 8, components = 3)
  let each = held - Bare
  doAssert all.status == j2Ok and all.memory == 8 * held, "memory " & $all.memory
  # The last part is read with 4 records of tiles and more to spare, so that only sorting them
  # can lack memory.
  let short =
    read(data, 8, memory = 8 * held + 4 * sizeof(TileCoding) - 1, components = 3)
  doAssert short.status == j2LimitReached and short.memory == 8 * Bare
  doAssert each > 0 and short.index.tiles.allIt(it.stylesLost)

block oneOwner:
  # The index alone gives back what the lists of a tile take, also after their own `release`.
  const Others = 100_000'i64 # What the rest of a decode holds.
  let data =
    Lead & part(1, 0, 1, header = coc(2, 4) & qcc(1, 6)) &
    part(0, 0, 1, header = coc(1, 3)) & Eoc
  var budget: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  doAssert budget.charge(costMemory, Others) == j2Ok
  var styles: CodingSet
  var index: PartIndex
  doAssert readParts(
    data,
    Span(len: data.len),
    tiles(2, 3),
    MainHeader(sot: Lead.len),
    budget,
    styles,
    index,
  ) == j2Ok
  let held = Ample - budget.left(costMemory, Ample)
  doAssert held ==
    Others + 2 * (sizeof(Part) + sizeof(TileParts) + sizeof(TileCoding)) +
    2 * sizeof(ComponentCoding) + sizeof(ComponentQuant)
  for own in styles.tiles.mitems:
    doAssert own.header.release(budget) == j2Ok and own.header.codings.len == 0
  doAssert budget.left(costMemory, Ample) == Ample - held, "two owners"
  doAssert release(index, styles, budget) == j2Ok
  doAssert budget.left(costMemory, Ample) == Ample - Others, "given back twice"

block secondSetting:
  # T.800 A.6.2, A.6.3 and A.6.5: one COC, RGN and QCC a component. A second one is found at SOD.
  for twice in [
    coc(1, 4) & coc(0, 4) & coc(1, 4),
    qcc(1, 4) & Com & qcc(1, 5),
    rgn(1, 4) & rgn(0, 4) & rgn(1, 0),
  ]:
    let r = read(
      part(0, 0, 1, header = twice) & part(1, 0, 1, header = coc(1, 5)) & Eoc,
      2,
      components = 2,
    )
    r.expect(j2BadHeader, 2, 0xFF93, "two for one component")
    doAssert r.decodable(2) == @[1] and r.styles.tiles.mapIt(int(it.id)) == @[1]
  # In two headers they are two levels, not a second one.
  let apart = part(0, 0, 1, header = coc(1, 4)) & part(1, 0, 1, header = coc(1, 4))
  read(apart & Eoc, 2, components = 2).expect(j2Ok, 2, 0xFFD9, "one in each tile")
  for (header, marker) in {coc(1, 4): 0xFF53, qcc(1, 4): 0xFF5D, rgn(1, 4): 0xFF5E}:
    let r = read(part(0, 0, 1, header = header) & Eoc, 1)
    r.expect(j2BadHeader, 1, marker, "a component that is not there")

block sortedWithinMemory:
  # Styles of eight tiles in descending order, which takes room for four more to sort, and a
  # ninth tile without any, so that no growth before needed as much.
  var data: seq[byte]
  for tile in countdown(7, 0):
    data.add part(tile, 0, 1, header = Qcd)
  data.add part(8, 0, 1)
  let held = 16'i64 * (sizeof(Part) + sizeof(TileParts)) + 8 * sizeof(TileCoding)
  doAssert read(data, 9).memory == held
  let enough = held + 4 * sizeof(TileCoding)
  let r = read(data, 9, memory = enough)
  doAssert r.status == j2Ok and r.styles.tiles.len == 8 and r.memory == held
  for tile in 0 .. 7:
    doAssert int(r.styles.tiles[tile].id) == tile
  # The status is that of the first fault, which bytes behind the last part are.
  for (tail, status) in {
    @[]: j2LimitReached, Eoc: j2LimitReached, @[0'u8, 0]: j2BadHeader
  }:
    let short = read(data & tail, 9, memory = enough - 1)
    doAssert short.status == status, "not the first fault: " & $short.status
    doAssert short.styles.tiles.len == 0, "styles in disorder"
    doAssert short.index.parts.len == 9
    doAssert short.memory == held - 8 * sizeof(TileCoding),
      "dropped styles stay charged"
    doAssert short.decodable(9) == @[8], "a tile without its own styles"
    for tile in short.index.tiles:
      doAssert tile.usable == 1 and tile.stylesLost == (tile.tile != 8), "lost unsaid"
  # A fault in the last tile keeps its status, and the tiles are marked all the same.
  let rest = data[0 .. ^(part(8, 0, 1).len + 1)]
  for (header, status) in {Poc: j2UnsupportedFeature, BadCod: j2BadHeader}:
    let faulty = rest & part(8, 0, 1, header = header) & Eoc
    let short = read(faulty, 9, memory = enough - 1)
    doAssert short.status == status and short.styles.tiles.len == 0
    doAssert short.index.marker == uint16(header[1]) + 0xFF00, "not the fault's marker"
    doAssert short.decodable(9).len == 0, "a tile without its own styles"
    doAssert read(faulty, 9, memory = enough).decodable(9) == toSeq(0 .. 7)

block sortedWithinWork:
  # Eight tiles take 8 * (floor(log2 8) + 1) units to sort, and none when they are in order.
  proc eight(order: seq[int]): seq[byte] =
    for tile in order:
      result.add part(tile, 0, 1, header = Qcd)
    result.add Eoc

  let ascending = read(eight(toSeq(0 .. 7)), 8)
  let backwards = eight(toSeq(countdown(7, 0)))
  let descending = read(backwards, 8)
  doAssert ascending.status == j2Ok and descending.status == j2Ok
  doAssert ascending.work == 8 * (3 + 7) + 1, "work " & $ascending.work
  doAssert descending.work == ascending.work + 8 * 4, "sorting is free"
  doAssert read(backwards, 8, work = descending.work).styles == descending.styles
  let short = read(backwards, 8, work = descending.work - 1)
  doAssert short.status == j2LimitReached and short.styles.tiles.len == 0
  doAssert short.index.tiles.allIt(it.stylesLost) and short.decodable(8).len == 0

block requests:
  let data = Lead & part(0, 0, 1) & Eoc
  let whole = Span(len: data.len)
  proc ask(span: Span, first: int64): J2kStatus =
    read(data, span, tiles(1), MainHeader(sot: first)).status

  doAssert ask(whole, 2) == j2Ok
  for first in [low(int64), -1, 0, int64(data.len), high(int64)]:
    doAssert ask(whole, first) == j2InvalidRequest, "first SOT at " & $first
  doAssert ask(Span(offset: 2, len: 16), 2) == j2InvalidRequest, "SOT before the span"
  doAssert ask(Span(offset: -1, len: 9), 2) == j2InvalidRequest
  doAssert ask(Span(len: -1), 2) == j2InvalidRequest
  doAssert ask(Span(len: data.len + 1), 2) == j2CutData
  doAssert ask(Span(offset: high(int64), len: 9), 2) == j2CutData

block reusedRecords:
  var budget: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  let data = Lead & part(0, 0, 1, header = Cod & Poc) & Eoc
  let header = MainHeader(sot: Lead.len)
  var styles: CodingSet
  var index: PartIndex
  proc walk(span: Span): J2kStatus =
    readParts(data, span, tiles(1), header, budget, styles, index)

  let whole = Span(len: data.len)
  doAssert walk(whole) == j2UnsupportedFeature
  doAssert index.feature == j2fPoc and styles.tiles.len == 1
  styles.main.hasQuant = true
  let
    before = index
    own = styles
    free = budget.left(costMemory, Ample)
  # A second call would lose the charge of the first.
  doAssert walk(whole) == j2InvalidRequest, "read into a charged index"
  doAssert index == before and styles.tiles == own.tiles, "records changed"
  doAssert budget.left(costMemory, Ample) == free, "budget changed"
  doAssert release(index, styles, budget) == j2Ok
  doAssert walk(whole) == j2UnsupportedFeature, "refused after release"
  doAssert release(index, styles, budget) == j2Ok
  doAssert budget.left(costMemory, Ample) == Ample, "memory stays charged"
  # What an index or styles hold without a charge goes.
  index.feature = j2fPoc
  styles.tiles = own.tiles
  doAssert walk(Span(len: 2)) == j2InvalidRequest
  doAssert index == PartIndex(), "an old index stayed"
  doAssert styles.tiles.len == 0 and styles.main.hasQuant

block releasedHeader:
  # A released header is empty, not a header without a region: the picture whose shift it held is
  # not planned from what is left. Seen to fail with `release` emptying the lists alone, and with
  # `resolve` passing over a tile's released header.
  let oneTile = segment(
    0xFF51,
    u16(0) & u32(2) & u32(1) & u32(0) & u32(0) & u32(2) & u32(1) & u32(0) & u32(0) &
      u16(3) & @[7'u8, 1, 1, 7, 1, 1, 7, 1, 1],
  )
  for inTile in [false, true]:
    var inMain, own: seq[byte]
    if inTile:
      own = rgn(1, 7)
    else:
      inMain = rgn(1, 7)
    let
      data =
        u16(0xFF4F) & oneTile & inMain & Qcd & Cod & part(0, 0, 1, header = own) & Eoc
      span = Span(len: data.len)
      message = if inTile: "a tile's header" else: "the main header"
    var budget: Budget
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    var
      canvas: Canvas
      styles: CodingSet
      header: MainHeader
      index: PartIndex
      wanted: Plan
      feature: J2kFeature
    doAssert readMainHeader(data, span, budget, canvas, styles, header) == j2Ok, message
    doAssert readParts(data, span, canvas, header, budget, styles, index) == j2Ok,
      message
    doAssert plan(canvas, styles, J2kOptions(), budget, wanted, feature) ==
      j2UnsupportedFeature and feature == j2fRgn, message
    if inTile:
      doAssert release(styles.tiles[0].header, budget) == j2Ok
    else:
      doAssert release(styles.main, budget) == j2Ok
    let planned = plan(canvas, styles, J2kOptions(), budget, wanted, feature)
    doAssert planned == j2BadHeader, message & ": " & $planned

block regionPictures:
  # The shifts of the four pictures with a region of interest, by tile and component, and their
  # refusal on the way to a decode.
  for (name, shifts) in {
    "grey53roi": @[@[11]],
    "grey53roiwholecomponent": @[@[12]],
    "grey53roitile": @[@[11], @[14], @[11], @[11]],
    "rgb53roi": @[@[0, 11, 0]],
  }:
    let data = reference(name & ".j2k", 0).fileBytes
    let span = Span(len: data.len)
    var budget: Budget
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    var
      canvas: Canvas
      styles: CodingSet
      header: MainHeader
      index: PartIndex
    doAssert readMainHeader(data, span, budget, canvas, styles, header) == j2Ok, name
    doAssert readParts(data, span, canvas, header, budget, styles, index) == j2Ok, name
    doAssert index.tiles.len == shifts.len and canvas.components.len == shifts[0].len
    var wanted: Plan
    var feature: J2kFeature
    let planned = plan(canvas, styles, J2kOptions(), budget, wanted, feature)
    doAssert planned == j2UnsupportedFeature, name
    doAssert feature == (if shifts.len == 1: j2fRgn else: j2fMultipleTiles), name
    for tile, own in shifts:
      for component, shift in own:
        let message = name & ", tile " & $tile & ", component " & $component
        var style: Style
        doAssert resolve(styles, uint16(tile), uint16(component), budget, style) == j2Ok
        doAssert int(style.region.shift) == shift, message & ": " & $style.region
        var tc: TileComponent
        feature = default(J2kFeature)
        let status =
          wanted.tileComponent(canvas, styles, tile, component, budget, tc, feature)
        if shift == 0:
          doAssert status == j2Ok, message
        else:
          doAssert status == j2UnsupportedFeature and feature == j2fRgn, message

block referencePictures:
  # A picture that needs a feature not built yet is refused by the name of that feature. Its
  # parts are found all the same.
  var seen: HashSet[string]
  var whole = 0
  for r in references():
    if not seen.containsOrIncl(r.file):
      let data = r.fileBytes
      var budget: Budget
      doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
      var wrapper: Wrapper
      doAssert unwrap(data, budget, wrapper) == j2Ok, r.file
      let stream = wrapper.codestream
      var canvas: Canvas
      var styles: CodingSet
      var header: MainHeader
      var features: set[J2kFeature]
      let main = readMainHeader(data, stream, budget, canvas, styles, header)
      if main == j2UnsupportedFeature:
        doAssert header.feature in MarkersUnsupportedFeatures - {j2fUnspecified},
          r.file & ": " & $header.feature
        features.incl header.feature
      else:
        doAssert main == j2Ok, r.file & ": " & $main
      let found = read(data, stream, canvas, header)
      if found.status == j2UnsupportedFeature:
        doAssert found.index.feature in PartsUnsupportedFeatures,
          r.file & ": " & $found.index.feature
        features.incl found.index.feature
      else:
        let expected = if wrapper.cut: j2CutData else: j2Ok
        doAssert found.status == expected, r.file & ": " & $found.status
      var offset = header.sot
      for p in found.index.parts:
        doAssert p.header.offset == offset, r.file & ": a gap before a part"
        doAssert p.data.offset == offset + p.header.len, r.file & ": a gap in a part"
        offset = p.data.offset + p.data.len
      if not wrapper.cut:
        offset += 2 # EOC
      doAssert offset == stream.offset + stream.len, r.file & ": bytes left over"
      var known: set[J2kFeature]
      for (file, feature) in RefusedPictures:
        if file == r.file:
          known.incl feature
      doAssert features == known,
        r.file & ": refused for " & $features & ", in the table for " & $known
      if features == {}:
        inc whole
  for (file, _) in RefusedPictures:
    doAssert file in seen, file & " is not in the manifest"
  doAssert whole == PicturesRead, $whole & " pictures read, not " & $PicturesRead
