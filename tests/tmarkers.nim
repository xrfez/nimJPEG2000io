## Reads whole main headers, every prefix of one, and headers changed one field at a time.
## Seen to fail without markers.nim, and with each check of markers.nim taken out alone, but for
## one: that a refused name is in the exported set shows only once a name is taken out of it.
## Also seen to fail with the refusal of the markers of Part 2 taken out, and with it made to
## depend on Rsiz, and with a limit reached after a refusal allowed to take its place. Then with a
## marker of Part 2 that replaces the refusal by Rsiz only when its annex is not A, that replaces
## any refusal, and with every marker replacing the refusal by Rsiz.
## `regions` was seen to fail with RGN refused, and with a CAP behind an RGN called bad,
## `orderChanges` with POC refused, with a second one read, and with its volumes kept when the
## other lists are dropped.
## `highThroughput` was seen to fail with COD read without the extensions that CAP signals.
## `threeDimensions` was seen to fail with the Part 10 bit of CAP refused without the bit of Rsiz.
## `reusedRecords` was seen to fail without the refusal of styles that hold a charge.
## `componentSettings`, `manySettings` and `mixedPictures` were seen to fail with COC and QCC
## refused, and without `finish`.
## The JP3D check fails with the CAP or NSI refusal taken out, or with JP3D removed from
## the exported set of refusals.

import std/[algorithm, assertions, sequtils]
import nimJPEG2000io/[budget, coding, grid, markers, source, types]
import refpics

const
  # T.800 J.10 up to the first tile-part's SOT segment.
  Soc = @[0xFF'u8, 0x4F]
  Siz = @[
    0xFF'u8, 0x51, 0, 0x29, 0, 0, 0, 0, 0, 1, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 1, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 7, 1, 1,
  ]
  Qcd = @[0xFF'u8, 0x5C, 0, 7, 0x40, 0x40, 0x48, 0x48, 0x50]
  Cod = @[0xFF'u8, 0x52, 0, 12, 0, 0, 0, 1, 0, 1, 4, 4, 0, 1]
  Sot = @[0xFF'u8, 0x90, 0, 10, 0, 0, 0, 0, 0, 0x1E, 0, 1]
  Example = Soc & Siz & Qcd & Cod & Sot
  SotAt = 0o104
  Com = @[0xFF'u8, 0x64, 0, 5, 0, 1, 0x41]
  Dco = @[0xFF'u8, 0x70, 0, 5, 0, 0, 0] ## A marker of Part 2, which is refused by name.
  AmpleWork = 1_000_000'i64
  AmpleMemory = 1_000_000'i64
  Ample = 100_000_000'i64

type Outcome = object
  status: J2kStatus
  canvas: Canvas
  styles: CodingSet
  header: MainHeader

proc read(
    data: openArray[byte],
    span: Span,
    memory: int64 = AmpleMemory,
    work: int64 = AmpleWork,
): Outcome =
  var budget: Budget
  doAssert initBudget(memory, work, 0, budget) == j2Ok
  result = Outcome()
  result.status =
    readMainHeader(data, span, budget, result.canvas, result.styles, result.header)

proc read(
    data: openArray[byte], memory: int64 = AmpleMemory, work: int64 = AmpleWork
): Outcome =
  read(data, Span(len: data.len), memory, work)

func u16(value: int): seq[byte] =
  @[byte(value shr 8), byte(value and 255)]

func segment(code: int, body: seq[byte]): seq[byte] =
  u16(code) & u16(body.len + 2) & body

func sizWith(at: int, bytes: openArray[byte]): seq[byte] =
  ## The example's SIZ with `bytes` written at an offset counted from its marker.
  result = Siz
  for i, value in bytes:
    result[at + i] = value

func rsiz(value: int): seq[byte] =
  sizWith(4, u16(value))

func capabilities(pcap: uint32, ccaps: int): seq[byte] =
  var body = u16(int(pcap shr 16)) & u16(int(pcap and 0xFFFF))
  for i in 1 .. ccaps:
    body.add u16(0)
  segment(0xFF50, body)

func manyComponents(count: int): seq[byte] =
  ## The example's SIZ with `count` components and the length that goes with them.
  result = Siz[0 ..< 38] & u16(count)
  for i in 1 .. count:
    result.add [7'u8, 1, 1]
  let length = u16(38 + 3 * count)
  result[2] = length[0]
  result[3] = length[1]

func number(component, components: int): seq[byte] =
  if components < 257:
    @[byte(component)]
  else:
    u16(component)

func coc(component: int, components = 1, style = 0): seq[byte] =
  ## No levels, the 5/3 wavelet, blocks of 16 by 16.
  segment(0xFF53, number(component, components) & @[0'u8, 0, 2, 2, byte(style), 1])

func qcc(component, exponent: int, components = 1): seq[byte] =
  ## One reversible step.
  segment(0xFF5D, number(component, components) & @[0'u8, byte(exponent shl 3)])

func rgn(component, shift: int, components = 1, style = 0): seq[byte] =
  segment(0xFF5E, number(component, components) & @[byte(style), byte(shift)])

proc expect(data: openArray[byte], status: J2kStatus, marker: int, message: string) =
  let r = read(data)
  doAssert r.status == status, message & ": " & $r.status
  doAssert r.header.marker == uint16(marker), message & ": wrong marker"

proc refused(
    data: openArray[byte], feature: J2kFeature, marker: int, message: string
): Outcome =
  result = read(data)
  doAssert result.status == j2UnsupportedFeature, message & ": " & $result.status
  doAssert result.header.feature == feature, message & ": " & $result.header.feature
  doAssert result.header.marker == uint16(marker), message & ": wrong marker"
  doAssert feature in MarkersUnsupportedFeatures, message & ": not in the exported set"
  doAssert result.canvas.components.len == 1, message & ": canvas lost"

block workedExample:
  let r = read(Example)
  doAssert r.status == j2Ok
  doAssert r.header.sot == SotAt and r.header.marker == 0xFF90
  doAssert r.header.rsiz == 0 and r.header.pcap == 0 and r.header.extensions == {}
  doAssert r.canvas.image == Rect(x1: 1, y1: 9)
  doAssert (r.canvas.tileX, r.canvas.tileY) == (0'i64, 0'i64)
  doAssert (r.canvas.tileWidth, r.canvas.tileHeight) == (1'i64, 9'i64)
  doAssert r.canvas.components == @[Component(dx: 1, dy: 1, precision: 8)]
  doAssert r.styles.main.cod.coding.levels == 1
  doAssert r.styles.main.cod.coding.wavelet == wave53
  doAssert r.styles.main.quant.count == 4 and r.styles.main.quant.guardBits == 2

  let swapped = read(Soc & Siz & Cod & Qcd & Sot)
  doAssert swapped.status == j2Ok and swapped.header.sot == SotAt
  doAssert swapped.canvas == r.canvas and swapped.styles == r.styles

block offsetExample:
  # T.800 B.4: 1432 x 954 with the image at (152, 234), tiles of 396 x 297, two components.
  let siz = segment(
    0xFF51,
    @[
      0'u8, 0, 0, 0, 5, 0x98, 0, 0, 3, 0xBA, 0, 0, 0, 0x98, 0, 0, 0, 0xEA, 0, 0, 1,
      0x8C, 0, 0, 1, 0x29, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 7, 1, 1, 0x8B, 2, 3,
    ],
  )
  let r = read(Soc & siz & Cod & Qcd & Sot)
  doAssert r.status == j2Ok
  doAssert r.canvas.image == Rect(x0: 152, y0: 234, x1: 1432, y1: 954)
  doAssert (r.canvas.tileWidth, r.canvas.tileHeight) == (396'i64, 297'i64)
  # The second component differs from B.4 in its row spacing, depth and sign.
  doAssert r.canvas.components ==
    @[
      Component(dx: 1, dy: 1, precision: 8),
      Component(dx: 2, dy: 3, precision: 12, signed: true),
    ]
  var tiles: int64
  doAssert tileCount(r.canvas, tiles) == j2Ok and tiles == 16

block tileOrigin:
  var siz = sizWith(18, [0'u8, 0, 0, 8]) # YOsiz
  siz[37] = 7 # YTOsiz
  let r = read(Soc & siz & Cod & Qcd & Sot)
  doAssert r.status == j2Ok
  doAssert r.canvas.image == Rect(y0: 8, x1: 1, y1: 9)
  doAssert (r.canvas.tileX, r.canvas.tileY) == (0'i64, 7'i64)

block everyPrefix:
  for n in 0 .. Example.len:
    let r = read(Example.toOpenArray(0, n - 1))
    # Once the SOT code is there the main header is whole; the rest is the tile-part's.
    doAssert r.status == (if n < SotAt + 2: j2CutData else: j2Ok), "prefix " & $n
    doAssert (r.canvas.components.len == 1) == (n >= 45), "canvas of prefix " & $n
    doAssert r.styles.main.hasQuant == (n >= 54), "QCD of prefix " & $n
    doAssert r.styles.main.hasCod == (n >= SotAt), "COD of prefix " & $n

block insideLargerBuffer:
  let data = @[1'u8, 2, 3] & Example & @[0xFF'u8, 0x90]
  let r = read(data, Span(offset: 3, len: Example.len))
  doAssert r.status == j2Ok and r.header.sot == 3 + SotAt
  doAssert read(data, Span(offset: 3, len: 60)).status == j2CutData,
    "read past the codestream's span"
  doAssert read(data, Span(offset: 3)).status == j2CutData, "empty codestream accepted"
  doAssert read(data, Span(offset: high(int64), len: 9)).status == j2CutData
  doAssert read(data, Span(offset: -1, len: 9)).status == j2InvalidRequest

block reusedRecords:
  var budget: Budget
  doAssert initBudget(AmpleMemory, AmpleWork, 0, budget) == j2Ok
  var r = read(Soc & rsiz(0x8000) & Cod & Qcd & Sot)
  r.styles.tiles.add TileCoding(id: 3)
  doAssert readMainHeader(Soc, Span(len: 2), budget, r.canvas, r.styles, r.header) ==
    j2CutData
  doAssert r.canvas == Canvas() and r.styles == CodingSet(), "an old picture stayed"
  doAssert r.header == MainHeader(), "an old outcome stayed"

  # Lists that still hold a charge would take it with them.
  let data = Soc & manyComponents(3) & coc(1, 3) & qcc(2, 9, 3) & Cod & Qcd & Sot
  proc again(): J2kStatus =
    readMainHeader(data, Span(len: data.len), budget, r.canvas, r.styles, r.header)

  doAssert again() == j2Ok and r.styles.main.overrideBytes > 0
  let before = r
  let after = budget
  doAssert again() == j2InvalidRequest, "read into charged styles"
  doAssert r == before, "records changed"
  doAssert budget == after, "budget changed"
  doAssert release(r.styles.main, budget) == j2Ok
  doAssert again() == j2Ok, "refused after release"
  doAssert r == before
  doAssert release(r.styles.main, budget) == j2Ok
  let components = 2 * 3 * sizeof(Component)
  doAssert budget.charge(costMemory, AmpleMemory - components) == j2Ok,
    "settings stay charged"

block delimiters:
  expect(@[0xFF'u8, 0xD8] & Siz, j2BadHeader, 0xFFD8, "a JPEG file called cut")
  expect(@[0'u8, 0, 0, 0], j2BadHeader, 0, "no marker accepted")
  expect(Siz & Cod & Qcd & Sot, j2BadHeader, 0xFF51, "missing SOC accepted")
  expect(Soc & Cod & Qcd & Sot, j2BadHeader, 0xFF52, "missing SIZ accepted")
  expect(Soc & Cod & Siz & Qcd & Sot, j2BadHeader, 0xFF52, "SIZ after COD accepted")
  # T.800 Table A.2: none of these belongs in a main header.
  for code in [0xFF4F, 0xFF93, 0xFFD9, 0xFF92]:
    expect(
      Soc & Siz & u16(code) & Cod & Qcd & Sot, j2BadHeader, code, "misplaced marker"
    )
  for code in [0xFF58, 0xFF61, 0xFF91]:
    expect(
      Soc & Siz & segment(code, @[0'u8, 0]) & Cod & Qcd & Sot,
      j2BadHeader,
      code,
      "misplaced segment",
    )
  # T.800 A.1: a marker is FF and a byte from 01 to FE.
  for code in [0xFF00, 0xFFFF, 0xFE64, 0x0064]:
    expect(
      Soc & Siz & segment(code, @[0'u8]) & Cod & Qcd & Sot,
      j2BadHeader,
      0,
      "not a marker",
    )

block sizFields:
  proc siz(at: int, bytes: openArray[byte], status: J2kStatus, message: string) =
    let r = read(Soc & sizWith(at, bytes) & Cod & Qcd & Sot)
    doAssert r.status == status, message & ": " & $r.status
    doAssert (r.canvas.components.len == 1) == (status == j2Ok), message & ": canvas"

  const Max = [0xFF'u8, 0xFF, 0xFF, 0xFF]
  for at in [6, 10, 22, 26]: # Xsiz, Ysiz, XTsiz, YTsiz
    siz(at, [0'u8, 0, 0, 0], j2BadHeader, "zero size at " & $at)
  for at in [22, 26]:
    siz(at, Max, j2Ok, "largest tile at " & $at)
  for at in [6, 10]:
    var data = sizWith(at, Max)
    for i in 0 .. 3:
      data[at + 16 + i] = 0xFF
    doAssert read(Soc & data & Cod & Qcd & Sot).status == j2Ok, "largest image refused"
    # An image offset of 2^32 - 2 is the last that leaves a column; the tile starts at 1.
    for i in 0 .. 3:
      data[at + 8 + i] = Max[i]
    data[at + 11] = 0xFE
    doAssert read(Soc & data & Cod & Qcd & Sot).status == j2Ok, "largest offset refused"
    for i in 0 .. 3:
      data[at + 24 + i] = Max[i]
    data[at + 27] = 0xFE
    doAssert read(Soc & data & Cod & Qcd & Sot).status == j2Ok, "largest origin refused"
    data[at + 27] = 0xFF
    doAssert read(Soc & data & Cod & Qcd & Sot).status == j2BadHeader,
      "origin past image"
    data[at + 27] = 0xFE
    data[at + 11] = 0xFF
    doAssert read(Soc & data & Cod & Qcd & Sot).status == j2BadHeader, "offset past end"
  for depth in 0 .. 127:
    let status = if depth <= 37: j2Ok else: j2BadHeader
    for sign in [0, 128]:
      siz(40, [byte(depth + sign)], status, "depth " & $(depth + 1))
  for at in [41, 42]: # XRsiz, YRsiz
    siz(at, [0'u8], j2BadHeader, "zero sampling")
    siz(at, [255'u8], j2Ok, "sampling of 255")
  let deep = read(Soc & sizWith(40, [0xA5'u8, 255, 254]) & Cod & Qcd & Sot)
  doAssert deep.canvas.components ==
    @[Component(dx: 255, dy: 254, precision: 38, signed: true)]

block sizLength:
  for (length, count) in [(41, 0), (41, 2), (44, 1), (38, 0), (38, 1), (40, 1)]:
    var data = Siz & @[7'u8, 1, 1]
    data[3] = byte(length)
    data[39] = byte(count)
    let r = read(Soc & data[0 ..< length + 2] & Cod & Qcd & Sot)
    doAssert r.status == j2BadHeader, $length & " bytes for " & $count & " components"
  for length in 2 .. 37:
    let body = Siz[4 ..< length + 2]
    expect(Soc & segment(0xFF51, body) & Cod, j2BadHeader, 0xFF51, "short SIZ accepted")

block componentCounts:
  for (count, status) in [(16384, j2Ok), (16385, j2BadHeader), (21832, j2BadHeader)]:
    let r = read(Soc & manyComponents(count) & Cod & Qcd & Sot)
    doAssert r.status == status, $count & " components"

  # Claims without the bytes: refused before any memory is asked for.
  var claim = manyComponents(16384)[0 ..< 48]
  doAssert read(Soc & claim, memory = 0).status == j2CutData
  claim[2] = 0
  claim[3] = 46
  doAssert read(Soc & claim, memory = 0).status == j2BadHeader

  let needed = 3'i64 * sizeof(Component)
  let three = Soc & manyComponents(3) & Cod & Qcd & Sot
  doAssert read(three, memory = needed).status == j2Ok
  let short = read(three, memory = needed - 1)
  doAssert short.status == j2LimitReached and short.canvas == Canvas()

block refusedSizGivesMemoryBack:
  let needed = int64(sizeof(Component))
  var budget: Budget
  doAssert initBudget(needed, AmpleWork, 0, budget) == j2Ok
  var r = Outcome()
  let bad = Soc & sizWith(41, [0'u8])
  doAssert readMainHeader(bad, Span(len: bad.len), budget, r.canvas, r.styles, r.header) ==
    j2BadHeader
  doAssert budget.charge(costMemory, needed) == j2Ok, "refused components stay charged"

block segmentLengths:
  for code in [0xFF64, 0xFF52, 0xFF5C, 0xFF50, 0xFF53, 0xFF7E]:
    for length in 0 .. 1:
      expect(
        Soc & Siz & u16(code) & u16(length) & Cod & Qcd & Sot,
        j2BadHeader,
        code,
        "length " & $length,
      )
    let past = Soc & Siz & u16(code) & u16(0xFFFF) & Cod & Qcd & Sot
    expect(past, j2CutData, code, "length past the end")

block missingAndTwice:
  expect(Soc & Siz & Qcd & Sot, j2BadHeader, 0xFF90, "missing COD accepted")
  expect(Soc & Siz & Cod & Sot, j2BadHeader, 0xFF90, "missing QCD accepted")
  expect(Soc & Siz & Siz & Cod & Qcd & Sot, j2BadHeader, 0xFF51, "SIZ twice accepted")
  expect(Soc & Siz & Cod & Qcd & Cod & Sot, j2BadHeader, 0xFF52, "COD twice accepted")
  expect(Soc & Siz & Cod & Qcd & Qcd & Sot, j2BadHeader, 0xFF5C, "QCD twice accepted")
  let r = read(Soc & Siz & Qcd & Sot)
  doAssert r.canvas.components.len == 1 and r.styles.main.hasQuant, "records lost"
  let bad = Soc & Siz & Qcd & segment(0xFF52, @[0'u8]) & Sot
  expect(bad, j2BadHeader, 0xFF52, "short COD accepted")

block passedOver:
  var extra: seq[byte]
  # COM, CRG, TLM, PLM, PRF, then codes T.800 reserves, among them one of T.81.
  for code in [
    0xFF64, 0xFF63, 0xFF55, 0xFF57, 0xFF56, 0xFF01, 0xFF2F, 0xFF40, 0xFF6F, 0xFF7A,
    0xFFD8, 0xFFFE,
  ]:
    extra.add segment(code, @[0'u8, 0xFF, 0x90])
    extra.add segment(code, @[])
  for code in 0xFF30 .. 0xFF3F:
    extra.add u16(code)
  let r = read(Soc & Siz & extra & Qcd & extra & Cod & extra & Sot)
  doAssert r.status == j2Ok
  doAssert r.header.sot == SotAt + 3 * extra.len
  doAssert r.styles == read(Example).styles

block onlyComments:
  var data = Soc & Siz
  for i in 1 .. 1000:
    data.add Com
  expect(data, j2CutData, 0, "comments without an end")
  expect(data & Sot, j2BadHeader, 0xFF90, "comments instead of COD and QCD")
  # SOC, SIZ and its 41 bytes, a thousand comments and SOT.
  let work = 1003'i64 + 41
  doAssert read(data & Sot, work = work).status == j2BadHeader
  doAssert read(data & Sot, work = work - 1).status == j2LimitReached,
    "a walked segment was not charged"
  doAssert read(Soc & Siz, work = 42).status == j2LimitReached, "SIZ was not charged"

block notBuiltYet:
  let r = refused(Soc & Siz & Dco & Cod & Qcd & Sot, j2fPart2AnnexB, 0xFF70, "refusal")
  # The walk goes on, so that a peek can still tell the coding styles.
  doAssert r.styles == read(Example).styles, "styles after a refusal were not read"
  doAssert r.header.sot == SotAt + Dco.len
  discard refused(Soc & Siz & Dco, j2fPart2AnnexB, 0xFF70, "refusal, then cut")
  discard refused(Soc & Siz & Dco & Sot, j2fPart2AnnexB, 0xFF70, "refusal, then no COD")
  var long = Soc & Siz & Dco
  for i in 1 .. 1000:
    long.add Com
  let limited = read(long, work = 60)
  doAssert limited.status == j2UnsupportedFeature and
    limited.header.feature == j2fPart2AnnexB,
    "a limit took the place of a refusal: " & $limited.status
  let first = Soc & Siz & Dco & segment(0xFF76, @[0'u8])
  discard
    refused(first & Cod & Qcd & Sot, j2fPart2AnnexB, 0xFF70, "the first refusal counts")

block highThroughput:
  const Part15 = 0x0002_0000'u32
  var htCod = Cod
  htCod[12] = 0x40
  for value in [0, 0x4000]: # T.800 A.5.2: CAP counts whether or not Rsiz announces it.
    let data = Soc & rsiz(value) & capabilities(Part15, 1) & htCod & Qcd & Sot
    let r = refused(data, j2fHighThroughput, 0xFF50, "Part 15")
    doAssert r.header.extensions == {extHt} and r.header.pcap == Part15
    doAssert r.styles.main.cod.coding.blockCoder == blockHt, "COD read without CAP"

  # Upper bits of 10 mean nothing to T.814, and nothing at all without a CAP (Table A.19).
  htCod[12] = 0x80
  let behind = read(Soc & rsiz(0x4000) & capabilities(Part15, 1) & htCod & Qcd & Sot)
  doAssert behind.status == j2UnsupportedFeature and
    behind.header.feature == j2fHighThroughput
  doAssert not behind.styles.main.hasCod, "a COD behind CAP read without the extension"
  let alone = read(Soc & Siz & htCod & Qcd & Sot)
  doAssert alone.status == j2Ok and alone.styles.main.cod.coding.blockCoder == blockMq

  # Capabilities of other parts matter only when Rsiz says the picture needs them.
  let other = capabilities(0x8000_0001'u32, 2)
  doAssert read(Soc & Siz & other & Cod & Qcd & Sot).status == j2Ok
  discard refused(
    Soc & rsiz(0x4000) & other & Cod & Qcd & Sot, j2fUnspecified, 0xFF50, "other part"
  )
  let both = Soc & rsiz(0x4000) & capabilities(Part15 or 1, 2) & Cod & Qcd & Sot
  let r = refused(both, j2fUnspecified, 0xFF50, "Part 15 with another part")
  doAssert r.header.extensions == {extHt}

block threeDimensions:
  const Part10 = 0x0040_0000'u32
  let cap = capabilities(Part10, 1)
  let nsi = segment(
    0xFF54,
    u16(3) & u16(0) & u16(2) & u16(0) & u16(0) & u16(0) & u16(2) & u16(0) & u16(0) &
      @[1'u8],
  )
  let tail = Cod & Qcd & Sot
  # T.800 A.5.2: without the bit of Rsiz the writer only asks readers to try the CAP.
  doAssert read(Soc & Siz & cap & tail).status == j2Ok, "Part 10 CAP without Rsiz"
  discard refused(Soc & rsiz(0x4000) & cap & tail, j2fJp3d, 0xFF50, "Part 10 CAP")
  discard refused(Soc & Siz & nsi & tail, j2fJp3d, 0xFF54, "NSI")
  discard
    refused(Soc & rsiz(0x4000) & cap & nsi & tail, j2fJp3d, 0xFF50, "CAP before NSI")
  for (marker, code) in [(cap, 0xFF50), (nsi, 0xFF54)]:
    discard refused(
      Soc & Siz & Dco & marker & tail, j2fPart2AnnexB, 0xFF70, "DCO before " & $code
    )
    discard refused(
      Soc & rsiz(0x8000) & marker & tail, j2fPart2AnnexA, 0xFF51, "SIZ before " & $code
    )
  expect(Soc & Siz & nsi[0 ..< nsi.high], j2CutData, 0xFF54, "cut NSI")

block capabilityFaults:
  let ht = capabilities(0x0002_0000, 1)
  for (pcap, ccaps) in [(0x0002_0000'u32, 0), (0x0002_0000'u32, 2), (0'u32, 0)]:
    let data = Soc & Siz & capabilities(pcap, ccaps) & Cod & Qcd & Sot
    expect(data, j2BadHeader, 0xFF50, "wrong Lcap accepted")
  expect(Soc & Siz & segment(0xFF50, @[0'u8, 2]), j2BadHeader, 0xFF50, "short CAP")
  expect(Soc & Siz & Cod & ht & Qcd & Sot, j2BadHeader, 0xFF50, "CAP after COD")
  expect(Soc & Siz & Qcd & ht & Cod & Sot, j2BadHeader, 0xFF50, "CAP after QCD")
  for own in [coc(0), qcc(0, 9)]:
    expect(
      Soc & Siz & own & ht & Cod & Qcd & Sot, j2BadHeader, 0xFF50, "CAP after " & $own
    )
  let other = capabilities(1, 1)
  expect(Soc & Siz & other & other & Cod & Qcd & Sot, j2BadHeader, 0xFF50, "CAP twice")
  expect(Soc & rsiz(0x4000) & Cod & Qcd & Sot, j2BadHeader, 0xFF90, "missing CAP")

block partTwo:
  let part2 = Soc & rsiz(0x8000)
  let r = refused(part2 & Cod & Qcd & Sot, j2fPart2AnnexA, 0xFF51, "Rsiz alone")
  doAssert r.header.extensions == {extPart2} and r.header.rsiz == 0x8000
  doAssert r.styles.main.hasCod and r.header.sot == SotAt
  # Rsiz may leave Part 2 unsaid: the marker alone changes what the samples mean. Where Rsiz says
  # it, the marker tells more than SIZ and takes its place, those of Annex A too.
  for (code, feature) in {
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
    let extra = segment(code, @[0'u8, 0])
    for value in [0, 0x8000]:
      let start = Soc & rsiz(value)
      let message = "Part 2 marker, Rsiz " & $value
      discard refused(start & Cod & extra & Qcd & Sot, feature, code, message)
      let more = extra & segment(0xFF70, @[0'u8]) & Dco
      discard
        refused(start & more & Cod & Qcd & Sot, feature, code, message & ", first")
    discard refused(
      Soc & Siz & Dco & extra & Cod & Qcd & Sot,
      j2fPart2AnnexB,
      0xFF70,
      "DCO before another",
    )
    var named = j2fUnspecified
    doAssert part2Feature(uint16(code), named) and named == feature, "lookup"
  var untouched = j2fJpx
  doAssert not part2Feature(MarkerCom, untouched) and untouched == j2fJpx,
    "COM looked up"
  # A wavelet of its own is legal there, and nothing after the refusal is called damaged.
  var kernel = Cod
  kernel[13] = 2
  let own = refused(part2 & kernel & Qcd & Sot, j2fPart2AnnexA, 0xFF51, "own wavelet")
  doAssert own.styles.main.cod.coding.wavelet == wavePart2
  let odd = segment(0xFF52, @[0'u8])
  discard refused(part2 & odd & Qcd & Sot, j2fPart2AnnexA, 0xFF51, "odd COD")
  let both = Soc & rsiz(0xC000) & capabilities(0x0002_0000, 1) & Cod & Qcd & Sot
  let ht = refused(both, j2fPart2AnnexA, 0xFF51, "Part 2 with Part 15")
  doAssert ht.header.extensions == {extPart2, extHt}

  # SIZ is the same in Part 2, so what is wrong there is damage.
  var bad = rsiz(0x8000)
  bad[41] = 0
  expect(Soc & bad & Cod & Qcd & Sot, j2BadHeader, 0xFF51, "bad SIZ of Part 2")

block oneSegment:
  # As a tile-part header is read: SOT, COM, a marker without a segment, SOD.
  let data = Sot & Com & @[0xFF'u8, 0x30, 0xFF, 0x93, 0xFF]
  var budget: Budget
  doAssert initBudget(0, 100, 0, budget) == j2Ok
  var cursor: Cursor
  doAssert initCursor(data, 0, data.len, cursor) == j2Ok
  var s: Segment
  for (marker, content) in {
    0xFF90: Span(offset: 2, len: 10),
    0xFF64: Span(offset: 14, len: 5),
    0xFF30: Span(offset: 21),
    0xFF93: Span(offset: 23),
  }:
    doAssert cursor.readSegment(data, budget, s) == j2Ok
    doAssert s == Segment(marker: uint16(marker), content: content), $s
  let before = cursor
  doAssert cursor.readSegment(data, budget, s) == j2CutData
  doAssert s == Segment() and cursor == before, "half a marker was taken"

  let cut = @[0xFF'u8, 0x64, 0, 9, 0]
  doAssert initCursor(cut, 0, cut.len, cursor) == j2Ok
  doAssert cursor.readSegment(cut, budget, s) == j2CutData
  doAssert s.marker == 0xFF64 and cursor.position == 0, "a cut segment was taken"

block componentSettings:
  let siz = manyComponents(3)
  let own = @[qcc(2, 5, 3), coc(2, 3), coc(0, 3), qcc(0, 6, 3)]
  # Before, between and behind COD and QCD, in either order.
  for segments in [
    own & @[Cod, Qcd],
    @[Qcd] & own & @[Cod],
    @[Cod, Qcd] & own.reversed,
    @[own[0], Cod, own[1], own[2], Qcd, own[3]],
  ]:
    let r = read(Soc & siz & segments.concat & Sot)
    doAssert r.status == j2Ok and r.header.marker == 0xFF90, $r.status
    doAssert r.styles.main.codings.mapIt(int(it.id)) == @[0, 2]
    doAssert r.styles.main.quants.mapIt((int(it.id), int(it.quant.steps[0].exponent))) ==
      @[(0, 6), (2, 5)]
    doAssert r.styles.main.cod.coding.levels == 1 and r.styles.main.quant.count == 4

  # What is wrong with a segment is told at its marker, a second one at the header's end.
  for (bad, marker) in {
    coc(3, 3): 0xFF53,
    qcc(3, 9, 3): 0xFF5D,
    segment(0xFF53, @[0'u8]): 0xFF53,
    segment(0xFF53, @[0'u8, 2, 0, 2, 2, 0, 1]): 0xFF53, # Scoc
    segment(0xFF5D, @[0'u8]): 0xFF5D,
    coc(1, 3) & coc(1, 3): 0xFF90,
    qcc(1, 9, 3) & Com & qcc(1, 9, 3): 0xFF90,
    rgn(3, 5, 3): 0xFF5E,
    rgn(0, 5, 3, style = 1): 0xFF5E, # Srgn
    segment(0xFF5E, @[0'u8, 0]): 0xFF5E,
    segment(0xFF5E, @[0'u8, 0, 5, 0]): 0xFF5E,
    rgn(1, 5, 3) & rgn(0, 5, 3) & rgn(1, 0, 3): 0xFF90,
  }:
    expect(Soc & siz & bad & Cod & Qcd & Sot, j2BadHeader, marker, "accepted: " & $bad)
  # They take the place of no COD or QCD.
  expect(Soc & Siz & coc(0) & Qcd & Sot, j2BadHeader, 0xFF90, "COC for COD")
  expect(Soc & Siz & Cod & qcc(0, 9) & Sot, j2BadHeader, 0xFF90, "QCC for QCD")
  let cut = Soc & Siz & Cod & Qcd & coc(0)
  expect(cut[0 ..< cut.len - 1], j2CutData, 0xFF53, "cut COC")

  # Behind a refusal they are read on, and a header that stops early leaves them in order.
  for tail in [Sot, @[], @[0'u8, 0]]:
    let r = read(Soc & siz & coc(2, 3) & Dco & coc(0, 3) & Cod & Qcd & tail)
    doAssert r.status == j2UnsupportedFeature and r.header.feature == j2fPart2AnnexB
    doAssert r.styles.main.codings.mapIt(int(it.id)) == @[0, 2]
  # What CAP and Rsiz signal changes how a COC is read.
  let ht = read(
    Soc & Siz & capabilities(0x0002_0000, 1) & coc(0, style = 0x40) & Cod & Qcd & Sot
  )
  doAssert ht.styles.main.codings[0].coding.blockCoder == blockHt
  let kernel = segment(0xFF53, @[0'u8, 0, 0, 2, 2, 0, 2])
  let part2 = read(Soc & rsiz(0x8000) & kernel & Cod & Qcd & Sot)
  doAssert part2.status == j2UnsupportedFeature and part2.header.marker == 0xFF51
  doAssert part2.styles.main.codings[0].coding.wavelet == wavePart2
  expect(Soc & Siz & kernel & Cod & Qcd & Sot, j2BadHeader, 0xFF53, "Part 2 unsaid")

block regions:
  # RGN beside the others, in any order, with every width of the component's number.
  for components in [1, 3, 256, 257, 16384]:
    let last = components - 1
    let head = Soc & manyComponents(components)
    for shift in [0, 1, 37, 255]:
      let own = rgn(last, shift, components)
      for data in [own & Cod & Qcd, Cod & Qcd & own]:
        let r = read(head & data & Sot, memory = Ample)
        doAssert r.status == j2Ok and r.header.marker == 0xFF90, $r.status
        doAssert r.styles.main.regions ==
          @[ComponentRegion(id: uint16(last), region: Region(shift: uint8(shift)))]
        doAssert r.styles.main.codings.len == 0 and r.styles.main.quants.len == 0
  # What CAP signals changes nothing of an RGN, so that it may stand before it.
  let early = Soc & Siz & rgn(0, 5) & capabilities(1, 1) & Cod & Qcd & Sot
  doAssert read(early).status == j2Ok, "CAP after RGN"
  # A style of Part 2 is kept under its number when Rsiz says so.
  let other = read(Soc & rsiz(0x8000) & rgn(0, 5, style = 1) & Cod & Qcd & Sot)
  doAssert other.status == j2UnsupportedFeature and
    other.header.feature == j2fPart2AnnexA and other.header.marker == 0xFF51
  doAssert other.styles.main.regions[0].region.kind == regionPart2
  # It takes the place of no COD or QCD.
  expect(Soc & Siz & rgn(0, 5) & Sot, j2BadHeader, 0xFF90, "RGN alone")

block orderChanges:
  # A POC may stand anywhere behind SIZ, once, and takes the place of no COD or QCD.
  let poc = segment(0xFF5F, @[0'u8, 0, 0, 1, 2, 1, 4, 1, 0, 0, 2, 2, 0, 1])
  for data in [poc & Cod & Qcd, Cod & poc & Qcd, Cod & Qcd & poc]:
    let r = read(Soc & Siz & data & Sot)
    doAssert r.status == j2Ok and r.header.marker == 0xFF90, $r.status
    doAssert r.styles.main.changes ==
      @[
        OrderChange(
          progression: progCprl, pastResolution: 2, pastComponent: 1, pastLayer: 1
        ),
        OrderChange(
          progression: progRlcp,
          firstResolution: 1,
          pastResolution: 2,
          pastComponent: 256,
          pastLayer: 2,
        ),
      ]
  doAssert read(Soc & Siz & poc & capabilities(1, 1) & Cod & Qcd & Sot).status == j2Ok,
    "CAP after POC"
  expect(Soc & Siz & poc & Sot, j2BadHeader, 0xFF90, "POC alone")
  expect(Soc & Siz & poc & Cod & Qcd & poc & Sot, j2BadHeader, 0xFF5F, "POC twice")
  let short = segment(0xFF5F, @[0'u8, 0, 0])
  expect(Soc & Siz & short & Cod & Qcd & Sot, j2BadHeader, 0xFF5F, "short POC")
  expect((Soc & Siz & poc)[0 .. ^2], j2CutData, 0xFF5F, "cut POC")
  # A header whose settings cannot be put in order keeps none of its lists.
  let twice = read(Soc & Siz & poc & coc(0) & coc(0) & Cod & Qcd & Sot)
  doAssert twice.status == j2BadHeader and twice.styles.main.overrideBytes == 0
  doAssert twice.styles.main.changes.len == 0, "volumes that no budget sees"

block manySettings:
  # The number of a component takes a second byte from 257 components on.
  for components in [256, 257, 16384]:
    let last = components - 1
    let head = Soc & manyComponents(components)
    let r = read(
      head & qcc(last, 9, components) & coc(last, components) & Cod & Qcd & Sot,
      memory = Ample,
    )
    doAssert r.status == j2Ok, $components & " components: " & $r.status
    doAssert int(r.styles.main.codings[0].id) == last
    doAssert int(r.styles.main.quants[0].id) == last
    let other = if components < 257: 257 else: 256
    doAssert read(head & coc(0, other) & Cod & Qcd & Sot, memory = Ample).status ==
      j2BadHeader

  # One for every component, last one first: the work and the memory are bounded.
  const Count = 16384
  var data = Soc & manyComponents(Count) & Cod & Qcd
  let sizBytes = 38 + 3 * Count
  for i in countdown(Count - 1, 0):
    data.add qcc(i, 9, Count)
  data.add Sot
  let work = int64(2 + sizBytes + 2 + 12 + 7 + Count * (1 + 6) + 1 + Count * 15)
  let memory =
    int64(Count) * sizeof(Component) +
    int64(Count + Count div 2) * sizeof(ComponentQuant)
  # A list that cannot be sorted is dropped, one that cannot grow is kept in order.
  for (lessWork, lessMemory, kept) in [(0, 0, Count), (1, 0, 0), (0, 1, Count div 2)]:
    var budget: Budget
    doAssert initBudget(memory - lessMemory, work - lessWork, 0, budget) == j2Ok
    var r: Outcome
    r.status =
      readMainHeader(data, Span(len: data.len), budget, r.canvas, r.styles, r.header)
    let enough = lessWork + lessMemory == 0
    doAssert r.status == (if enough: j2Ok else: j2LimitReached), $r.status
    doAssert r.styles.main.quants.len == kept and
      r.styles.main.quants.isSorted(byId[ComponentQuant])
    doAssert release(r.styles.main, budget) == j2Ok
    let rest = memory - lessMemory - Count * sizeof(Component)
    doAssert budget.charge(costMemory, rest) == j2Ok, "settings stay charged"

block mixedPictures:
  # Three components of 8, 12 and 5 bits, two of them with a QCC.
  for file in ["mixed53.j2k", "mixed53sub.j2k"]:
    let data = reference(file, 0).fileBytes
    let r = read(data)
    doAssert r.status == j2Ok, file & ": " & $r.status
    doAssert r.canvas.components.mapIt(int(it.precision)) == @[8, 12, 5]
    doAssert r.styles.main.quants.len == 2 and r.styles.main.codings.len == 0
    for i, component in r.canvas.components:
      var budget: Budget
      doAssert initBudget(0, 100, 0, budget) == j2Ok
      var style: Style
      doAssert resolve(r.styles, 0, uint16(i), budget, style) == j2Ok
      doAssert style.quant.count == 7 and style.quant.guardBits == 2
      # T.800 E-4 and Table E.1: the depth and the gain of the band.
      for band, gain in [0, 1, 1, 2, 1, 1, 2]:
        doAssert int(style.quant.steps[band].exponent) == int(component.precision) + gain,
          file & ": component " & $i & ", band " & $band
