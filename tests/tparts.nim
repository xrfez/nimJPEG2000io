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
## `referencePictures` was also seen to fail with readable pictures refused by hand in markers.nim
## or parts.nim: by a name of the set it misses the count, by another, or by none
## (j2fUnspecified), the name.
## `damagedTiles`, `wrongLengths`, `twoFaults` and `allDamaged` were seen to fail while a bad
## header ended the walk, and each with the checks alone taken out that it is about.

import std/[assertions, bitops, sequtils, sets]
import nimJPEG2000io/[budget, coding, grid, jp2, markers, parts, types]
import refpics

const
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
  Eoc = @[0xFF'u8, 0xD9]
  Sod = @[0xFF'u8, 0x93]
  Cod = @[0xFF'u8, 0x52, 0, 12, 0, 0, 0, 1, 0, 1, 4, 4, 0, 1]
  Qcd = @[0xFF'u8, 0x5C, 0, 7, 0x40, 0x40, 0x48, 0x48, 0x50]
  Com = @[0xFF'u8, 0x64, 0, 5, 0, 1, 0x41]
  Lead = @[0xFF'u8, 0x4F] # Stands for the main header of the streams made here.
  Ample = 100_000_000'i64

type Outcome = object
  status: J2kStatus
  index: PartIndex
  styles: CodingSet
  memory, work: int64 ## What the walk left charged.

func tiles(count: int64): Canvas =
  ## A picture of `count` tiles in a row, each of one sample.
  Canvas(
    image: Rect(x1: count, y1: 1),
    tileWidth: 1,
    tileHeight: 1,
    components: @[Component(dx: 1, dy: 1, precision: 8)],
  )

proc left(budget: Budget, kind: Cost, limit: int64): int64 =
  ## The most that can still be charged.
  var probe = budget
  var step = limit
  while step > 0:
    while probe.charge(kind, step) == j2Ok:
      result += step
    step = step div 2

proc read(
    data: openArray[byte],
    span: Span,
    canvas: Canvas,
    header: MainHeader,
    memory: int64 = Ample,
    work: int64 = Ample,
): Outcome =
  var budget: Budget
  doAssert initBudget(memory, work, 0, budget) == j2Ok
  result = Outcome()
  result.status =
    readParts(data, span, canvas, header, budget, result.styles, result.index)
  result.memory = memory - budget.left(costMemory, memory)
  result.work = work - budget.left(costWork, work)
  var index = result.index
  var styles = result.styles
  doAssert release(index, styles, budget) == j2Ok
  doAssert index == PartIndex() and styles.tiles.len == 0
  doAssert budget.left(costMemory, memory) == memory, "memory stays charged"

proc read(
    parts: seq[byte],
    tileCount: int64 = 4,
    extensions: set[CodingExtension] = {},
    memory: int64 = Ample,
    work: int64 = Ample,
): Outcome =
  ## Reads parts made by hand behind two bytes of main header.
  let data = Lead & parts
  let header = MainHeader(sot: Lead.len, extensions: extensions)
  read(data, Span(len: data.len), tiles(tileCount), header, memory, work)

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

func u16(value: int): seq[byte] =
  @[byte(value shr 8), byte(value and 255)]

func u32(value: int64): seq[byte] =
  u16(int(value shr 16)) & u16(int(value and 0xFFFF))

func segment(code: int, body: seq[byte]): seq[byte] =
  u16(code) & u16(body.len + 2) & body

func sot(tile: int, length: int64, number, count: int): seq[byte] =
  segment(0xFF90, u16(tile) & u32(length) & @[byte(number), byte(count)])

func part(
    tile, number, count: int, data: seq[byte] = @[], header: seq[byte] = @[]
): seq[byte] =
  ## A whole part. `header` stands between SOT and SOD.
  sot(tile, 14 + header.len + data.len, number, count) & header & Sod & data

proc expect(r: Outcome, status: J2kStatus, parts, marker: int, message: string) =
  doAssert r.status == status, message & ": " & $r.status
  doAssert r.index.parts.len == parts, message & ": " & $r.index.parts.len & " parts"
  doAssert r.index.marker == uint16(marker), message & ": marker " & $r.index.marker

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
        doAssert r.index.parts.len == 1 and r.index.parts[0].cut == cut, message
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
    doAssert r.index.parts[0].cut == (status == j2CutData)

block noLength:
  # Only the last part can go without a length: it takes all that follows.
  let last = sot(1, 0, 0, 1) & Sod & @[1'u8, 2, 3]
  for (tail, data) in {Eoc: 3'i64, @[]: 3'i64, part(2, 0, 1): 17'i64}:
    let r = read(part(0, 0, 1) & last & tail, 2)
    r.expect(j2Ok, 2, (if tail == Eoc: 0xFFD9 else: 0), "Psot 0")
    doAssert r.index.parts[1].data.len == data and not r.index.parts[1].cut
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
  let refusal = part(0, 0, 2, header = segment(0xFF53, @[0'u8]))
  read(refusal & Eoc).expect(j2UnsupportedFeature, 1, 0xFF53, "refused and lacking")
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
    0xFF53: j2fCoc,
    0xFF5D: j2fQcc,
    0xFF5E: j2fRgn,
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
    let more = part(2, 0, 1, header = segment(0xFF53, @[0'u8]) & segment(0xFF76, @[]))
    refused(read(start & more & Eoc), feature, code, 3, "two refusals")
  doAssert named == PartsUnsupportedFeatures, "a name nothing refuses"
  # What may come in a later part of a tile.
  for (code, feature) in {0xFF5F: j2fPoc, 0xFF61: j2fPpt}:
    let later = part(0, 0, 2) & part(0, 1, 2, header = segment(code, @[0'u8, 0]))
    refused(read(later & Eoc), feature, code, 2, "in the second part")

proc decodable(r: Outcome, tileCount: int): seq[int] =
  for tile in 0 ..< tileCount:
    if r.index.decodable(uint16(tile)):
      result.add tile

proc unusable(r: Outcome): seq[int] =
  ## The places of the marked parts.
  for i, part in r.index.parts:
    if part.unusable:
      result.add i

const
  BadCod = @[0xFF'u8, 0x52, 0, 12, 0, 5, 0, 1, 0, 1, 4, 4, 0, 1] # No such progression.
  Coc = @[0xFF'u8, 0x53, 0, 3, 0]

block damagedTiles:
  type Fault = tuple[header: seq[byte], status: J2kStatus, marker: int]
  const Faults: seq[Fault] = @[
    (BadCod, j2BadHeader, 0xFF52),
    (Qcd & BadCod, j2BadHeader, 0xFF52),
    (@[0xFF'u8, 0x91, 0, 4, 0, 0], j2BadHeader, 0xFF91), # SOP has no place there.
    (@[0xFF'u8, 0xD9], j2BadHeader, 0xFFD9),
    (@[0xFF'u8, 0x64, 0, 99], j2BadHeader, 0xFF64), # Longer than the part.
    (@[1'u8, 2], j2BadHeader, 0),
    (Coc, j2UnsupportedFeature, 0xFF53),
    (Coc & BadCod, j2UnsupportedFeature, 0xFF53),
  ]
  # One tile of four, wherever it stands.
  for fault in Faults:
    for bad in [0, 2, 3]:
      var data: seq[byte]
      for tile in 0 .. 3:
        let header = if tile == bad: fault.header else: Qcd
        data.add part(tile, 0, 1, @[7'u8, 7, 7], header)
      let message = $fault.header & " in tile " & $bad
      let r = read(data & Eoc)
      r.expect(fault.status, 4, fault.marker, message)
      doAssert r.decodable(4) == toSeq(0 .. 3).filterIt(it != bad), message
      doAssert r.unusable == @[bad], message
      doAssert r.index.find(uint16(bad)) == bad, message & ": called missing"
      doAssert r.index.tiles.allIt(it.count == 1 and it.announced == 1), message
      if fault.status == j2UnsupportedFeature:
        doAssert r.index.feature == j2fCoc, message
      else:
        doAssert r.index.feature == default(J2kFeature), message
        # Nothing is kept of a header that was not read to its end.
        doAssert r.styles.tiles.mapIt(int(it.id)) == r.decodable(4), message
      var offset = int64(Lead.len)
      for p in r.index.parts:
        doAssert p.header.offset == offset and p.data.offset == offset + p.header.len
        offset = p.data.offset + p.data.len
      doAssert offset == Lead.len + data.len, message & ": bytes left over"
  let whole = part(0, 0, 1, @[7'u8, 7], BadCod)
  doAssert read(whole & Eoc, 1).index.parts[0] ==
    Part(
      unusable: true,
      header: Span(offset: Lead.len, len: whole.len),
      data: Span(offset: Lead.len + whole.len),
    )

  # The second part of three, with tiles that take turns.
  for (header, status, marker) in [
    (BadCod, j2BadHeader, 0xFF52),
    (Cod, j2BadHeader, 0xFF52), # Sound, but not in a second part.
    (segment(0xFF5F, @[0'u8]), j2UnsupportedFeature, 0xFF5F),
  ]:
    let r = read(
      part(0, 0, 3) & part(1, 0, 2) & part(0, 1, 3, header = header) & part(1, 1, 2) &
        part(0, 2, 3) & Eoc,
      2,
    )
    r.expect(status, 5, marker, "second part of three")
    doAssert r.decodable(2) == @[1], "a tile with a damaged part"
    # The part before the damage is sound, the one behind it has lost what it follows.
    doAssert r.unusable == @[2, 4], "marks " & $r.unusable
    doAssert toSeq(r.index.partsOf(0)).mapIt(int(it.number)) == @[0, 1, 2]
    doAssert r.index.tiles[0].count == 3 and r.index.tiles[0].announced == 3

  # What is only missing or cut costs no tile what is there.
  let cut = read(part(0, 0, 2) & part(1, 0, 1, @[1'u8, 2])[0 .. 14], 3)
  cut.expect(j2CutData, 2, 0xFF93, "cut")
  doAssert cut.decodable(3) == @[0, 1] and cut.unusable.len == 0
  # The numbers of the parts go on behind a damaged one, and are still checked.
  let wrong = part(0, 0, 3, header = BadCod) & part(0, 2, 3) & Eoc
  read(wrong, 1).expect(j2BadHeader, 1, 0xFF52, "a part number left out")

block wrongLengths:
  # A bad header whose part has a wrong Psot itself. The next part is never searched for.
  proc walk(length: int64, data: seq[byte], tail = part(2, 0, 1) & Eoc): Outcome =
    let bad = sot(1, length, 0, 1) & BadCod & Sod & data
    result = read(part(0, 0, 1) & bad & tail)
    let message = "Psot " & $length
    doAssert result.status == j2BadHeader, message & ": " & $result.status
    doAssert result.index.marker == 0xFF52, message & ": " & $result.index.marker
    doAssert result.index.parts.len >= 1 and result.index.decodable(0), message
    doAssert not result.index.decodable(1), message

  const Data = @[1'u8, 2, 3, 4, 5, 6]
  const Right = 14 + BadCod.len + Data.len
  doAssert walk(Right, Data).decodable(4) == @[0, 2]
  for length in [
    0'i64, # All that is left, so that nothing follows.
    14, # Into the header.
    Right - 6,
    Right - 3, # Into the data.
    Right - 1,
    Right + 1, # Behind the first byte of the next SOT.
    Right + 14, # The next part passed over: EOC stands there.
    Right + 15, # Half of EOC.
    Right + 16, # The end.
    Right + 17,
    0xFFFF_FFFF'i64,
  ]:
    let r = walk(length, Data)
    let there = if length == Right + 14: 2 else: 1
    doAssert r.index.parts.len == there, "Psot " & $length & ": " & $r.index.parts.len
    doAssert r.decodable(4) == @[0], "Psot " & $length
  # Data that looks like an SOT, but is none of the picture's.
  for fake in [
    @[0xFF'u8, 0x90],
    @[0xFF'u8, 0x90, 0, 9, 1, 2, 3, 4, 5, 6, 7, 8],
    sot(4, 14, 0, 1) & Sod, # No such tile.
    sot(0, 14, 0, 1) & Sod, # Found before.
    sot(3, 13, 0, 1) & Sod,
  ]:
    let r = walk(Right, Data & fake & @[0'u8, 0])
    doAssert r.index.parts.len == 2 and r.decodable(4) == @[0], "taken: " & $fake
  # The end of the data is no marker, nor is half of one.
  for tail in [@[], @[0xFF'u8]]:
    doAssert walk(Right, Data, tail).index.parts.len == 1
  # An EOC behind the span is not the codestream's.
  let data = Lead & part(0, 0, 1, header = BadCod) & Eoc
  for (left, parts) in {0: 1, 1: 0, 2: 0}:
    let span = Span(len: data.len - left)
    let r = read(data, span, tiles(1), MainHeader(sot: Lead.len))
    r.expect(j2BadHeader, parts, 0xFF52, "read past the codestream's span")

block twoFaults:
  # The first one names the stream, whatever comes behind it.
  let refused = part(0, 0, 1, header = Coc)
  let damaged = part(1, 0, 1, header = BadCod)
  let misplaced = part(2, 0, 1, header = segment(0xFF55, @[0'u8]))
  for (data, status, marker) in {
    refused & damaged & misplaced: (j2UnsupportedFeature, 0xFF53),
    damaged & refused & misplaced: (j2BadHeader, 0xFF52),
    misplaced & damaged & refused: (j2BadHeader, 0xFF55),
  }.mapIt((it[0], it[1][0], it[1][1])):
    let feature =
      if status == j2BadHeader:
        default(J2kFeature)
      else:
        j2fCoc
    for (tail, parts) in {
      part(3, 0, 1) & Eoc: 4, # Sound.
      part(3, 0, 1): 4, # No EOC.
      Eoc: 3, # A tile missing.
      part(3, 0, 1) & @[0'u8, 0]: 4, # Bytes that belong to nothing.
      part(3, 0, 1)[0 .. 8]: 3, # Cut.
      part(3, 0, 1, @[1'u8, 2])[0 .. 14]: 4,
      part(4, 0, 1) & Eoc: 3, # No such tile.
    }:
      let r = read(data & tail)
      r.expect(status, parts, marker, "two faults")
      doAssert r.index.feature == feature, "feature " & $r.index.feature
      doAssert r.decodable(4) == (if parts == 4: @[3] else: @[])

  # A limit ends the walk. Nothing behind it is read, and the first fault stays.
  let r = read(damaged & part(2, 0, 1) & part(3, 0, 1) & Eoc, work = 1 + 1 + 12 + 2)
  r.expect(j2BadHeader, 2, 0xFF52, "a fault, then a limit")
  doAssert r.decodable(4) == @[2]
  # In a header it is no damage, though the next part stands where it should.
  let short = read(part(0, 0, 1, header = Cod) & part(1, 0, 1) & Eoc, work = 2 + 11)
  short.expect(j2LimitReached, 0, 0xFF52, "a limit taken for damage")

block allDamaged:
  const Count = 65535
  let bad = [
    segment(0xFF55, @[]), # Refused at the marker.
    Coc
  ]
  for i, header in bad:
    var data = newSeqOfCap[byte](20 * Count)
    for tile in 0 ..< Count:
      data.add part(tile, 0, 1, header = header)
    data.add Eoc
    # SOT and the marker that is refused, and SOD where the header is read on.
    let work = int64(Count) * (2 + i) + 1
    let r = read(data, Count, memory = 160 * Count, work = work)
    r.expect(
      if i == 0: j2BadHeader else: j2UnsupportedFeature,
      Count,
      if i == 0: 0xFF55 else: 0xFF53,
      "every tile damaged",
    )
    doAssert r.work == work, "work " & $r.work
    doAssert r.index.tiles.len == Count and r.index.parts.allIt(it.unusable)
    for tile in 0 ..< Count:
      doAssert not r.index.decodable(uint16(tile)), "tile " & $tile
  # As many parts as a tile can have.
  var parts: seq[byte]
  for number in 0 .. 254:
    parts.add part(0, number, 255, header = BadCod)
  let r = read(parts & part(1, 0, 1) & Eoc, 2)
  r.expect(j2BadHeader, 256, 0xFF52, "every part damaged")
  doAssert r.decodable(2) == @[1] and r.unusable.len == 255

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
      else:
        segment(code, @[0'u8, 0, 0])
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
  for tail in [@[], @[0'u8, 0]]:
    let short = read(data & tail, 9, memory = enough - 1)
    doAssert short.status == j2LimitReached, "a limit hidden: " & $short.status
    doAssert short.styles.tiles.len == 0, "styles in disorder"
    doAssert short.index.parts.len == 9
    doAssert short.memory == held - 8 * sizeof(TileCoding),
      "dropped styles stay charged"
    doAssert short.decodable(9) == @[8], "a tile without its own styles"
  # A refusal in the last tile keeps its status, and the tiles are marked all the same.
  let last = part(8, 0, 1)
  let coc = data[0 .. ^(last.len + 1)] & part(8, 0, 1, header = Coc)
  let short = read(coc, 9, memory = enough - 1)
  doAssert short.status == j2UnsupportedFeature and short.styles.tiles.len == 0
  doAssert short.decodable(9).len == 0, "a tile without its own styles"
  doAssert read(coc, 9, memory = enough).decodable(9) == toSeq(0 .. 7)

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
  let data = Lead & part(0, 0, 1, header = Cod & segment(0xFF53, @[0'u8])) & Eoc
  let header = MainHeader(sot: Lead.len)
  var styles: CodingSet
  var index: PartIndex
  proc walk(span: Span): J2kStatus =
    readParts(data, span, tiles(1), header, budget, styles, index)

  let whole = Span(len: data.len)
  doAssert walk(whole) == j2UnsupportedFeature
  doAssert index.feature == j2fCoc and styles.tiles.len == 1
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
  index.feature = j2fCoc
  styles.tiles = own.tiles
  doAssert walk(Span(len: 2)) == j2InvalidRequest
  doAssert index == PartIndex(), "an old index stayed"
  doAssert styles.tiles.len == 0 and styles.main.hasQuant

block referencePictures:
  var seen: HashSet[string]
  var whole, refused = 0
  for r in references():
    if not seen.containsOrIncl(r.file):
      let data = r.fileBytes
      var budget: Budget
      doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
      var wrapper: Wrapper
      doAssert unwrap(data, budget, wrapper) == j2Ok
      let stream = wrapper.codestream
      var canvas: Canvas
      var styles: CodingSet
      var header: MainHeader
      let main = readMainHeader(data, stream, budget, canvas, styles, header)
      # A picture that needs a feature not built yet is refused by the name of that feature.
      if main == j2UnsupportedFeature:
        doAssert header.feature in MarkersUnsupportedFeatures - {j2fUnspecified},
          r.file & ": " & $header.feature
        inc refused
      else:
        doAssert main == j2Ok, r.file & ": " & $main
        let found = read(data, stream, canvas, header)
        if found.status == j2UnsupportedFeature:
          doAssert found.index.feature in PartsUnsupportedFeatures,
            r.file & ": " & $found.index.feature
          inc refused
        else:
          let expected = if wrapper.cut: j2CutData else: j2Ok
          doAssert found.status == expected, r.file & ": " & $found.status
          var offset = header.sot
          for p in found.index.parts:
            doAssert p.header.offset == offset, r.file & ": a gap before a part"
            doAssert p.data.offset == offset + p.header.len,
              r.file & ": a gap in a part"
            offset = p.data.offset + p.data.len
          if not wrapper.cut:
            offset += 2 # EOC
          doAssert offset == stream.offset + stream.len, r.file & ": bytes left over"
          inc whole
  doAssert whole >= 82, $whole & " pictures read, " & $refused & " refused"
