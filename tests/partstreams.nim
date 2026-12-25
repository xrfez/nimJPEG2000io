## Codestreams of tile-parts made by hand, and a walk over them within limits.

import std/assertions
import nimJPEG2000io/[budget, coding, grid, markers, parts, types]

const
  Eoc* = @[0xFF'u8, 0xD9]
  Sod* = @[0xFF'u8, 0x93]
  Cod* = @[0xFF'u8, 0x52, 0, 12, 0, 0, 0, 1, 0, 1, 4, 4, 0, 1]
  Qcd* = @[0xFF'u8, 0x5C, 0, 7, 0x40, 0x40, 0x48, 0x48, 0x50]
  BadCod* = @[0xFF'u8, 0x52, 0, 12, 0, 5, 0, 1, 0, 1, 4, 4, 0, 1]
    ## Has a progression that does not exist.
  Com* = @[0xFF'u8, 0x64, 0, 5, 0, 1, 0x41]
  Dco* = @[0xFF'u8, 0x70, 0, 3, 0] ## A marker of Part 2, which is refused by name.
  Lead* = @[0xFF'u8, 0x4F] ## Stands for the main header.
  Ample* = 100_000_000'i64 ## A limit that nothing here reaches.

type Outcome* = object ## What a walk over the tile-parts gave.
  status*: J2kStatus
  index*: PartIndex
  styles*: CodingSet
  memory*, work*: int64 ## What the walk left charged.

func tiles*(count: int64, components = 1): Canvas =
  ## A picture of `count` tiles in a row, each of one sample a component.
  result = Canvas(image: Rect(x1: count, y1: 1), tileWidth: 1, tileHeight: 1)
  for i in 1 .. components:
    result.components.add Component(dx: 1, dy: 1, precision: 8)

proc left*(budget: Budget, kind: Cost, limit: int64): int64 =
  ## The most that can still be charged.
  var probe = budget
  var step = limit
  while step > 0:
    while probe.charge(kind, step) == j2Ok:
      result += step
    step = step div 2

proc read*(
    data: openArray[byte],
    span: Span,
    canvas: Canvas,
    header: MainHeader,
    memory: int64 = Ample,
    work: int64 = Ample,
): Outcome =
  ## Walks the parts within limits, and checks that all the memory can be given back.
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

proc read*(
    parts: seq[byte],
    tileCount: int64 = 4,
    extensions: set[CodingExtension] = {},
    memory: int64 = Ample,
    work: int64 = Ample,
    components = 1,
): Outcome =
  ## Reads parts made by hand behind two bytes of main header.
  let data = Lead & parts
  let header = MainHeader(sot: Lead.len, extensions: extensions)
  read(data, Span(len: data.len), tiles(tileCount, components), header, memory, work)

func u16*(value: int): seq[byte] =
  @[byte(value shr 8), byte(value and 255)]

func u32*(value: int64): seq[byte] =
  u16(int(value shr 16)) & u16(int(value and 0xFFFF))

func segment*(code: int, body: seq[byte]): seq[byte] =
  u16(code) & u16(body.len + 2) & body

func coc*(component, width: int): seq[byte] =
  ## No levels, the 5/3 wavelet and blocks 2 ^ `width` wide, for less than 257 components.
  segment(0xFF53, @[byte(component), 0, 0, byte(width - 2), 0, 0, 1])

func qcc*(component, exponent: int): seq[byte] =
  ## One reversible step, for less than 257 components.
  segment(0xFF5D, @[byte(component), 0, byte(exponent shl 3)])

func rgn*(component, shift: int): seq[byte] =
  ## A region of interest, for less than 257 components.
  segment(0xFF5E, @[byte(component), 0, byte(shift)])

func sot*(tile: int, length: int64, number, count: int): seq[byte] =
  segment(0xFF90, u16(tile) & u32(length) & @[byte(number), byte(count)])

func part*(
    tile, number, count: int, data: seq[byte] = @[], header: seq[byte] = @[]
): seq[byte] =
  ## A whole part. `header` stands between SOT and SOD.
  sot(tile, 14 + header.len + data.len, number, count) & header & Sod & data

let TwoTiles* = segment(
  0xFF51,
  u16(0) & u32(2) & u32(1) & u32(0) & u32(0) & u32(1) & u32(1) & u32(0) & u32(0) & u16(
    3
  ) & @[7'u8, 1, 1, 7, 1, 1, 7, 1, 1],
) ## A SIZ of two tiles of one sample, with three components.

proc expect*(r: Outcome, status: J2kStatus, parts, marker: int, message: string) =
  ## Checks the status, the number of parts in the index and the marker told.
  doAssert r.status == status, message & ": " & $r.status
  doAssert r.index.parts.len == parts, message & ": " & $r.index.parts.len & " parts"
  doAssert r.index.marker == uint16(marker), message & ": marker " & $r.index.marker

proc decodable*(r: Outcome, tileCount: int): seq[int] =
  ## The tiles that can be decoded whole.
  for tile in 0 ..< tileCount:
    if r.index.decodable(uint16(tile)):
      result.add tile

proc unusable*(r: Outcome): seq[int] =
  ## The places of the marked parts.
  for i, part in r.index.parts:
    if partUnusable in part.flags:
      result.add i
