## Reads the changes of the packet order, POC, from single segments, from the main header and from
## the parts of tiles, and follows each to the tile whose packets it orders. tpacketchanges.nim
## reads the packets.
## Without changes.nim the import fails. Each of these was taken out alone, and a test here failed.
## In changes.nim: every check of a field and of the length, the 256 that a zero stands for, the
## refusal of a second POC and of a budget without the memory, the main header's volumes for a
## tile that has none, and the check that settings are those of the tile. In parts.nim: the refusal
## of a POC that only a later part has, and the exception for a damaged tile; that the volumes of
## an unusable part and of those behind it are dropped; the charge of the volumes a later part adds
## and the release of its own; and the settings of a tile that has nothing but a POC. In coding.nim:
## that `resolve` tells the changes, and that `reserve` gives back the room it had, not only that of
## its entries. In tile.nim: the work for the volumes of each tile.

import std/[assertions, sequtils]
import nimJPEG2000io
import nimJPEG2000io/[budget, changes, grid, layout, markers, order, parts, types]
import nimJPEG2000io/coding except Cod # The bytes of one are meant here.
import partstreams, refpics

const MostVolumes = 9361 ## As many as a segment holds, with numbers of one byte.

type Fields = tuple[rs, cs, lye, re, ce, order: int] ## In the order of T.800 Table A.32.

const Plain: Fields = (rs: 0, cs: 0, lye: 1, re: 1, ce: 1, order: 0)

func number(component, components: int): seq[byte] =
  if components < 257:
    @[byte(component)]
  else:
    u16(component)

func bytesOf(volumes: openArray[Fields], components: int): seq[byte] =
  for v in volumes:
    result.add byte(v.rs) & number(v.cs, components) & u16(v.lye)
    result.add byte(v.re) & number(v.ce, components) & byte(v.order)

func poc(volumes: varargs[Fields]): seq[byte] =
  ## For less than 257 components.
  segment(0xFF5F, bytesOf(volumes, 1))

func layersTo(past: int): Fields =
  ## A volume told from others by its layers.
  result = Plain
  result.lye = past

func change(v: Fields, part = 0): OrderChange =
  OrderChange(
    progression: ProgressionOrder(v.order),
    part: uint8(part),
    firstResolution: uint8(v.rs),
    pastResolution: uint8(v.re),
    firstComponent: uint16(v.cs),
    pastComponent: uint16(v.ce),
    pastLayer: uint16(v.lye),
  )

proc one(body: seq[byte], components: int, header: var CodingHeader): J2kStatus =
  ## Reads the parameters of a segment into an empty header.
  let data = segment(0xFF5F, body)
  var budget: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  header = CodingHeader()
  let span = Span(offset: 2, len: data.len - 2)
  result = readPoc(data, span, components, 3, budget, header)
  if result != j2Ok:
    doAssert header == CodingHeader(), "a refused segment changed the header"
  doAssert header.release(budget) == j2Ok
  doAssert budget.left(costMemory, Ample) == Ample, "memory stays charged"

proc volumes(body: seq[byte], components: int): seq[OrderChange] =
  ## The volumes of a sound segment.
  let data = segment(0xFF5F, body)
  var budget: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  var header: CodingHeader
  let span = Span(offset: 2, len: data.len - 2)
  doAssert readPoc(data, span, components, 3, budget, header) == j2Ok
  doAssert header.overrideBytes == int64(header.changes.len) * sizeof(OrderChange)
  header.changes

func layers(changes: openArray[OrderChange]): seq[int] =
  changes.mapIt(int(it.pastLayer))

block numbersOfVolumes:
  for components in [1, 256, 257, 16384]:
    for count in [1, 2, 3, 100]:
      var wanted: seq[Fields]
      for i in 0 ..< count:
        # Every field has a value of its own.
        wanted.add (i mod 32, i, 300 + i, 1 + i mod 32, 101 + i, i mod 5)
      let got = volumes(bytesOf(wanted, components), components)
      doAssert got == wanted.mapIt(change(it, 3)), $components & " components"
  # The most that a segment holds: 65535 is its largest length.
  for (components, count) in [(256, MostVolumes), (257, 7281)]:
    let body = bytesOf(repeat(Plain, count), components)
    doAssert body.len + 2 <= 65535 and body.len + 2 + body.len div count > 65535
    doAssert volumes(body, components).len == count

block fields:
  # Each field at its bounds and past them, by T.800 Table A.32.
  proc read(v: Fields, components: int): J2kStatus =
    var header: CodingHeader
    one(bytesOf([v], components), components, header)

  type Case = (int, Fields, bool)
  var cases: seq[Case]
  for components in [1, 256, 257]:
    for (rs, re, good) in [
      (0, 1, true),
      (0, 33, true),
      (32, 33, true),
      (31, 32, true),
      (0, 0, false),
      (1, 1, false),
      (2, 1, false),
      (32, 32, false),
      (0, 34, false),
      (33, 34, false),
      (0, 255, false),
      (254, 255, false),
      (255, 0, false),
    ]:
      cases.add (components, (rs, 0, 1, re, 1, 0), good)
    for (layers, good) in [(0, false), (1, true), (256, true), (65535, true)]:
      cases.add (components, (0, 0, layers, 1, 1, 0), good)
    for order in 0 .. 255:
      cases.add (components, (0, 0, 1, 1, 1, order), order <= 4)
    for (cs, ce, good) in [
      (0, 1, true),
      (0, 255, true),
      (254, 255, true),
      (0, 0, true), # Zero stands for 256.
      (255, 0, true),
      (1, 1, false),
      (2, 1, false),
      (255, 255, false),
    ]:
      cases.add (components, (0, cs, 1, 1, ce, 0), good)
  for (cs, ce, good) in [
    (255, 256, true),
    (256, 257, true),
    (0, 16384, true),
    (16383, 16384, true),
    (256, 0, false), # Zero stands for 256 here too.
    (300, 0, false),
    (0, 16385, false),
    (16384, 16385, false),
    (0, 65535, false),
    (16384, 16384, false),
  ]:
    cases.add (257, (0, cs, 1, 1, ce, 0), good)
  for (components, v, good) in cases:
    doAssert read(v, components) == (if good: j2Ok else: j2BadHeader),
      $v & " with " & $components & " components"
  for components in [1, 256, 257]:
    let body = bytesOf([(0, 255, 1, 1, 0, 0)], components)
    doAssert volumes(body, components)[0].pastComponent == 256
  # One bad volume among good ones, wherever it stands.
  for at in 0 .. 2:
    var some = @[layersTo(1), layersTo(2), layersTo(3)]
    some[at].re = 0
    var header: CodingHeader
    doAssert one(bytesOf(some, 1), 1, header) == j2BadHeader, "bad volume " & $at

block lengths:
  var header: CodingHeader
  for components in [1, 256, 257]:
    let size = if components < 257: 7 else: 9
    let body = bytesOf(repeat(Plain, 3), components)
    for n in 0 .. body.len:
      let good = n > 0 and n mod size == 0
      doAssert one(body[0 ..< n], components, header) ==
        (if good: j2Ok else: j2BadHeader), $n & " bytes for " & $components
    # Bytes that are not there, and a length that is not that of the segment.
    let data = segment(0xFF5F, body)
    for n in 2 ..< data.len:
      var budget: Budget
      doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
      header = CodingHeader()
      let cut = readPoc(
        data[0 ..< n], Span(offset: 2, len: n - 2), components, 0, budget, header
      )
      doAssert cut == j2CutData and header == CodingHeader(), "prefix " & $n
  # The numbers of the other width.
  doAssert one(bytesOf([Plain], 257), 256, header) == j2BadHeader
  doAssert one(bytesOf([Plain], 256), 257, header) == j2BadHeader

block limits:
  let data = poc(layersTo(1), layersTo(2), layersTo(3))
  let span = Span(offset: 2, len: data.len - 2)
  let memory = 3 * sizeof(OrderChange)
  for (lessMemory, lessWork) in [(0, 0), (1, 0), (0, 1)]:
    var budget: Budget
    doAssert initBudget(memory - lessMemory, span.len - lessWork, 0, budget) == j2Ok
    var header: CodingHeader
    let status = readPoc(data, span, 1, 0, budget, header)
    if lessMemory + lessWork == 0:
      doAssert status == j2Ok and header.changes.len == 3
    else:
      doAssert status == j2LimitReached and header == CodingHeader()

block withinTheTile:
  # What `order.nim` walks of a volume that reaches beyond a tile of two resolutions, three
  # components and two layers.
  proc walked(v: Fields): seq[(int, int, int)] =
    var budget: Budget
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    var
      progression: Progression
      key: PacketKey
      done = false
    doAssert prepareCounts(progLrcp, 6, 1, budget) == j2Ok
    doAssert startCounted(progLrcp, newSeqWith(6, 1'i64), 2, 2, progression) == j2Ok
    progression.startWithin(change(v).bounds)
    while not done:
      doAssert progression.next(budget, key, done) == j2Ok
      if not done:
        result.add (int(key.layer), int(key.resolution), int(key.component))

  doAssert walked((1, 1, 1, 2, 2, 0)) == @[(0, 1, 1)]
  doAssert walked((1, 1, 65535, 33, 256, 0)) ==
    @[(0, 1, 1), (0, 1, 2), (1, 1, 1), (1, 1, 2)]
  doAssert walked((0, 0, 65535, 33, 16384, 0)).len == 12
  doAssert walked((2, 0, 1, 33, 256, 0)).len == 0, "resolutions the tile does not have"
  doAssert walked((0, 3, 1, 33, 256, 0)).len == 0, "components the tile does not have"

const SmallCod = segment(0xFF52, @[0'u8, 1, 0, 1, 0, 1, 4, 4, 0, 1]) ## RLCP.

type Headers = object ## The records of a picture's headers.
  main, parts: J2kStatus
  canvas: Canvas
  styles: CodingSet
  header: MainHeader
  index: PartIndex
  budget: Budget

proc open(data: seq[byte], memory: int64 = Ample, work: int64 = Ample): Headers =
  doAssert initBudget(memory, work, 0, result.budget) == j2Ok
  let span = Span(len: data.len)
  result.main = readMainHeader(
    data, span, result.budget, result.canvas, result.styles, result.header
  )
  if result.header.sot > 0:
    result.parts = readParts(
      data, span, result.canvas, result.header, result.budget, result.styles,
      result.index,
    )

proc close(h: var Headers, memory: int64 = Ample) =
  ## Gives all memory back.
  doAssert release(h.index, h.styles, h.budget) == j2Ok
  doAssert release(h.styles.main, h.budget) == j2Ok
  let rest = memory - h.canvas.components.len * sizeof(Component)
  doAssert h.budget.left(costMemory, memory) == rest, "memory stays charged"

func picture(
    tileCount: int, main: seq[byte], parts: seq[byte], components = 1
): seq[byte] =
  ## Tiles of one sample in a row.
  var siz =
    u16(0) & u32(tileCount) & u32(1) & u32(0) & u32(0) & u32(1) & u32(1) & u32(0) &
    u32(0) & u16(components)
  for _ in 1 .. components:
    siz.add @[7'u8, 1, 1]
  u16(0xFF4F) & segment(0xFF51, siz) & Qcd & main & parts & Eoc

proc hasChanges(h: var Headers, tile: int): bool =
  var style: Style
  doAssert resolve(h.styles, uint16(tile), 0, h.budget, style) == j2Ok
  style.hasChanges

block mainAndTile:
  # T.800 A.6.6: the POC of a tile beats that of the main header, and either beats any COD.
  for present in 0 .. 7:
    let
      inMain = (present and 1) != 0
      inTile = (present and 2) != 0
    var main = SmallCod
    var own: seq[byte]
    if inMain:
      main = poc(layersTo(7), layersTo(8)) & main
    if inTile:
      own.add poc(layersTo(5))
    if (present and 4) != 0:
      own.add SmallCod
    # Tile 0 has nothing of its own, and comes last.
    var h = open(picture(2, main, part(1, 0, 1, header = own) & part(0, 0, 1)))
    let message = "levels " & $present
    doAssert (h.main, h.parts) == (j2Ok, j2Ok), message
    let ofMain =
      if inMain:
        @[7, 8]
      else:
        @[]
    let ofTile =
      if inTile:
        @[5]
      else:
        ofMain
    for (tile, wanted) in {0: ofMain, 1: ofTile}:
      doAssert h.styles.changesOf(uint16(tile)).layers == wanted, message
      doAssert h.hasChanges(tile) == (wanted.len > 0), message
    h.close()

block widths:
  # The number of components says how a POC is read, in both headers.
  for components in [1, 256, 257]:
    let own = segment(0xFF5F, bytesOf([(0, 0, 2, 1, 1, 0)], components))
    let other = segment(0xFF5F, bytesOf([Plain], if components < 257: 257 else: 1))
    for (header, good) in {own: true, other: false}:
      let inMain = open(picture(1, header & SmallCod, part(0, 0, 1), components))
      let inTile =
        open(picture(1, SmallCod, part(0, 0, 1, header = header), components))
      doAssert inMain.main == (if good: j2Ok else: j2BadHeader)
      doAssert inTile.parts == (if good: j2Ok else: j2BadHeader)
      if good:
        doAssert inMain.styles.changesOf(0).layers == @[2]
        doAssert inTile.styles.changesOf(0).layers == @[2]
      else:
        doAssert inMain.header.marker == 0xFF5F and inTile.index.marker == 0xFF5F

block twoInOneHeader:
  let twice = poc(layersTo(1)) & Com & poc(layersTo(2))
  let inMain = open(picture(1, twice & SmallCod, part(0, 0, 1)))
  doAssert inMain.main == j2BadHeader and inMain.header.marker == 0xFF5F
  read(part(0, 0, 1, header = twice) & part(1, 0, 1) & Eoc, 2).expect(
    j2BadHeader, 2, 0xFF5F, "two in the first part"
  )
  let later = part(0, 0, 2, header = poc(layersTo(1))) & part(0, 1, 2, header = twice)
  let r = read(later & Eoc, 1)
  r.expect(j2BadHeader, 2, 0xFF5F, "two in a later part")
  doAssert r.styles.changesOf(0).layers == @[1] and r.unusable == @[1]

block laterParts:
  # Two tiles that take turns, with volumes in some of their parts, and one that has no POC. The
  # tiles stand in descending order, so that their settings are sorted at the end.
  let r = read(
    part(2, 0, 3, header = poc(layersTo(1), layersTo(2))) & part(1, 0, 1, header = Qcd) &
      part(0, 0, 0, header = Cod & poc(layersTo(11))) & part(2, 1, 3) &
      part(0, 1, 0, header = poc(layersTo(12), layersTo(13), layersTo(14))) &
      part(2, 2, 3, header = poc(layersTo(3))) &
      part(0, 2, 3, header = Com & poc(layersTo(15))) & Eoc,
    3,
  )
  r.expect(j2Ok, 7, 0xFFD9, "later parts")
  doAssert r.decodable(3) == @[0, 1, 2]
  for (tile, layers, parts) in [
    (0, @[11, 12, 13, 14, 15], @[0, 1, 1, 1, 2]),
    (1, @[], @[]),
    (2, @[1, 2, 3], @[0, 0, 2]),
  ]:
    let got = r.styles.changesOf(uint16(tile))
    doAssert got.layers == layers, "tile " & $tile & ": " & $got.layers
    doAssert got.mapIt(int(it.part)) == parts, "the parts that bring them"
  doAssert r.styles.tiles.mapIt(int(it.id)) == @[0, 1, 2]

  # Many tiles, some without settings, each with a second part in another order.
  const Count = 40
  var data: seq[byte]
  for i in 0 ..< Count:
    let tile = i * 7 mod Count
    if tile mod 3 == 0:
      data.add part(tile, 0, 2)
    else:
      data.add part(tile, 0, 2, header = poc(layersTo(1 + tile)))
  for tile in countdown(Count - 1, 0):
    if tile mod 3 == 0:
      data.add part(tile, 1, 2)
    else:
      data.add part(tile, 1, 2, header = poc(layersTo(101 + tile)))
  let many = read(data & Eoc, Count)
  many.expect(j2Ok, 2 * Count, 0xFFD9, "many tiles")
  for tile in 0 ..< Count:
    let wanted =
      if tile mod 3 == 0:
        @[]
      else:
        @[1 + tile, 101 + tile]
    doAssert many.styles.changesOf(uint16(tile)).layers == wanted, "tile " & $tile

block firstPartWithout:
  # T.800 A.6.6: a tile that has a POC of its own has one in its first part, also when the main
  # header has one.
  for first in [@[], Cod & Qcd]:
    let r = read(
      part(0, 0, 2, header = first) & part(1, 0, 1) &
        part(0, 1, 2, header = poc(layersTo(1))) & Eoc,
      2,
    )
    r.expect(j2BadHeader, 3, 0xFF5F, "only in a later part")
    doAssert r.decodable(2) == @[1] and r.unusable == @[2]
    doAssert r.styles.changesOf(0).len == 0
  # When the first part is damaged nobody knows, and the walk goes on by the part's length.
  let lost = read(
    part(0, 0, 2, header = BadCod) & sot(0, 0, 1, 2) & poc(layersTo(1)) & Sod & Eoc, 1
  )
  lost.expect(j2BadHeader, 2, 0xFF52, "behind a damaged part")
  doAssert lost.styles.tiles.len == 0

block damagedParts:
  # The volumes of the parts before the damage stay, those of the damaged part and of the ones
  # behind it go with their packets.
  let first = part(0, 0, 3, header = poc(layersTo(1), layersTo(2)))
  let last = part(0, 2, 3, header = poc(layersTo(9)))
  var odd = poc(layersTo(3))
  odd[^1] = 5
  for (header, status, marker) in [
    (poc(layersTo(3)) & Cod, j2BadHeader, 0xFF52),
    (odd, j2BadHeader, 0xFF5F),
    (segment(0xFF5F, @[]), j2BadHeader, 0xFF5F),
    (segment(0xFF5F, newSeq[byte](8)), j2BadHeader, 0xFF5F),
    (Dco & poc(layersTo(3)), j2UnsupportedFeature, 0xFF70),
    (poc(layersTo(3)) & Dco, j2UnsupportedFeature, 0xFF70),
  ]:
    let r = read(first & part(0, 1, 3, header = header) & last & Eoc, 1)
    r.expect(status, 3, marker, "damaged second part")
    doAssert r.styles.changesOf(0).layers == @[1, 2], $r.styles.changesOf(0).layers
    doAssert r.unusable == @[1, 2] and r.index.tiles[0].usable == 1

block cutParts:
  # Cut within its header a part brings nothing, cut in its data it brings all.
  let first = part(0, 0, 2, header = poc(layersTo(1)))
  let second = part(0, 1, 2, @[7'u8, 7], poc(layersTo(2), layersTo(3)))
  for n in 0 .. second.len:
    let r = read(first & second[0 ..< n], 1)
    doAssert r.status == (if n == second.len: j2Ok else: j2CutData), "prefix " & $n
    let whole = n >= second.len - 2
    doAssert r.styles.changesOf(0).layers == (if whole: @[1, 2, 3] else: @[1]),
      "prefix " & $n
    doAssert r.index.decodable(0), "prefix " & $n

block memoryOfTheHeaders:
  # The records that every file or every tile with settings pays for have not grown.
  doAssert sizeof(TileParts) == 24 and sizeof(TileCoding) == 608
  doAssert sizeof(TileComponent) == 5664
  const Bare = int64(sizeof(Part) + sizeof(TileParts))
  let one = part(0, 0, 1, header = poc(layersTo(1), layersTo(2), layersTo(3))) & Eoc
  let held = Bare + sizeof(TileCoding) + 3 * sizeof(OrderChange)
  doAssert read(one, 1).memory == held
  for memory in 0 ..< held:
    let short = read(one, 1, memory = memory)
    doAssert short.status == j2LimitReached and short.styles.tiles.len == 0
  # The volumes of a second part move behind the first ones. Whatever is short, all is given back,
  # which `read` checks, and the first part keeps what it had.
  let two =
    part(0, 0, 2, header = poc(layersTo(1), layersTo(2), layersTo(3))) &
    part(0, 1, 2, header = poc(layersTo(4))) & Eoc
  let both = read(two, 1)
  doAssert both.memory == held + sizeof(Part) + 3 * sizeof(OrderChange)
  doAssert both.styles.changesOf(0).layers == @[1, 2, 3, 4]
  # Room for six volumes stands beside that of the first three and the one just read.
  let needed = held + sizeof(Part) + 7 * sizeof(OrderChange)
  for memory in held .. needed:
    let r = read(two, 1, memory = memory)
    if memory == needed:
      doAssert r.status == j2Ok and r.styles.changesOf(0).layers == @[1, 2, 3, 4]
    else:
      doAssert r.status == j2LimitReached, "enough with " & $memory
      doAssert r.styles.changesOf(0).layers == @[1, 2, 3] and r.index.parts.len == 1
  # Parts that bring 1, 1, 1 and 2 volumes: the room for four is not full when it grows to six.
  var parts: seq[byte]
  for number, header in [
    poc(layersTo(1)), poc(layersTo(2)), poc(layersTo(3)), poc(layersTo(4), layersTo(5))
  ]:
    parts.add part(0, number, 4, header = header)
  let uneven = read(parts & Eoc, 1)
  doAssert uneven.styles.changesOf(0).layers == @[1, 2, 3, 4, 5]
  let room = uneven.styles.changesOf(0).capacity
  doAssert room == 6, "room for " & $room
  doAssert uneven.memory ==
    4 * sizeof(Part) + sizeof(TileParts) + sizeof(TileCoding) +
    room * sizeof(OrderChange), "charged " & $uneven.memory
  # Tiles whose settings cannot be sorted have lost their volumes, and say so.
  let turned = part(1, 0, 1, header = poc(layersTo(1))) & part(0, 0, 1, header = Qcd)
  let sorted = read(turned & Eoc, 2)
  let short = read(turned & Eoc, 2, work = sorted.work - 1)
  doAssert sorted.status == j2Ok and short.status == j2LimitReached
  doAssert short.styles.tiles.len == 0 and short.index.tiles.allIt(it.stylesLost)

block hostileHeaders:
  # As many volumes as a segment holds in each of many parts, of one tile and of a tile each.
  const Parts = 64
  let most = poc(repeat(Plain, MostVolumes))
  for oneTile in [true, false]:
    var data: seq[byte]
    for i in 0 ..< Parts:
      if oneTile:
        data.add part(0, i, Parts, header = most)
      else:
        data.add part(i, 0, 1, header = most)
    data.add Eoc
    let count = if oneTile: 1 else: Parts
    let r = read(data, count, memory = 5 * data.len, work = data.len)
    r.expect(j2Ok, Parts, 0xFFD9, "hostile, one tile: " & $oneTile)
    doAssert r.memory <= 3 * data.len
    var volumes = 0
    for tile in 0 ..< count:
      volumes += r.styles.changesOf(uint16(tile)).len
    doAssert volumes == Parts * MostVolumes

func volumesIn(data: seq[byte]): seq[(int, seq[OrderChange])] =
  ## The volumes in the headers of a file of less than 257 components, by a walk of its own: the
  ## tile, or -1 for the main header, and what each POC there gives.
  func at(place, width: int): int =
    for i in 0 ..< width:
      result = result * 256 + int(data[place + i])

  var place = 2 # Behind SOC.
  var (tile, part, stop) = (-1, 0, 0)
  while at(place, 2) != 0xFFD9:
    let marker = at(place, 2)
    if marker == 0xFF93:
      place = stop
    else:
      if marker == 0xFF90:
        tile = at(place + 4, 2)
        stop = place + at(place + 6, 4)
        part = at(place + 10, 1)
      elif marker == 0xFF5F:
        var own: seq[OrderChange]
        for i in 0 ..< (at(place + 2, 2) - 2) div 7:
          let v = place + 4 + 7 * i
          own.add change(
            (
              at(v, 1),
              at(v + 1, 1),
              at(v + 2, 2),
              at(v + 4, 1),
              at(v + 5, 1),
              at(v + 6, 1),
            ),
            part,
          )
        result.add (tile, own)
      place += 2 + at(place + 2, 2)

block pictures:
  for (name, tile, orders) in [
    ("rgb53poc2", 0, @[progRlcp, progCprl]),
    ("rgb53poc3", 0, @[progRlcp, progLrcp, progCprl]),
    ("rgb53pocmain", -1, @[progRlcp, progLrcp, progCprl]),
  ]:
    let data = reference(name & ".j2k", 0).fileBytes
    let wanted = volumesIn(data)
    doAssert wanted.len == 1 and wanted[0][0] == tile, name
    var h = open(data)
    doAssert (h.main, h.parts) == (j2Ok, j2Ok), name
    let got = h.styles.changesOf(0)
    doAssert got == wanted[0][1], name & ": " & $got
    doAssert got.mapIt(it.progression) == orders, name
    doAssert h.hasChanges(0), name
    for other in 1 ..< h.index.tiles.len:
      # Only the first tile of rgb53poc2 changes its order.
      doAssert h.styles.changesOf(uint16(other)).len == 0, name
      doAssert not h.hasChanges(other), name
    h.close()

block peeks:
  # A peek takes a POC wherever it stands, and tells the damage and the cuts beside it.
  let own = poc(layersTo(1))
  let tile = part(0, 0, 1, @[0'u8], own)
  let turns = part(0, 0, 2, header = own) & part(0, 1, 2, header = own)
  let plain = part(0, 0, 1, @[0'u8])
  doAssert peekJ2k(picture(1, SmallCod, plain)).ok
  let rpcl = segment(0xFF52, @[0'u8, 2, 0, 1, 0, 1, 4, 4, 0, 1])
  let pcrl = segment(0xFF52, @[0'u8, 3, 0, 1, 0, 1, 4, 4, 0, 1])
  doAssert peekJ2k(picture(1, rpcl, plain)).ok
  let cprl = segment(0xFF52, @[0'u8, 4, 0, 1, 0, 1, 4, 4, 0, 1])
  doAssert peekJ2k(picture(1, pcrl, plain)).ok
  doAssert peekJ2k(picture(1, cprl, plain)).ok
  let unknown = segment(0xFF52, @[0'u8, 5, 0, 1, 0, 1, 4, 4, 0, 1])
  doAssert peekJ2k(picture(1, unknown, plain)).status == j2BadHeader
  for cod in [rpcl, cprl]:
    doAssert peekJ2k(picture(1, own & cod, plain)).ok
  for (data, status) in {
    picture(1, own & SmallCod, plain): j2Ok,
    picture(1, SmallCod & own, plain): j2Ok,
    picture(1, own & SmallCod, tile): j2Ok,
    picture(1, SmallCod, tile): j2Ok,
    picture(1, SmallCod, turns): j2Ok,
    picture(1, own & SmallCod, plain)[0 .. ^4]: j2CutData,
    picture(1, SmallCod, part(0, 0, 2, header = own) & part(0, 1, 2, header = BadCod)):
      j2BadHeader,
    picture(1, own & SmallCod, part(0, 0, 1, header = BadCod)): j2BadHeader,
    picture(1, own & SmallCod, part(0, 0, 1, header = Cod)): j2Ok,
    picture(1, SmallCod, part(0, 0, 1, header = Cod & own)): j2Ok,
  }:
    for options in [J2kOptions(), J2kOptions(reduce: 1)]:
      let peek = peekJ2k(data, options)
      doAssert peek.status == status, peek.describe
    doAssert not peekJ2k(data, J2kOptions(reduce: 9)).ok
  # The first part of the tile has none.
  let late = part(0, 0, 2) & part(0, 1, 2, header = own)
  let peek = peekJ2k(picture(1, Cod, late))
  doAssert peek.status != j2Ok
  # Without the memory or the work for the volumes no picture is called sound.
  proc least(data: seq[byte], ofWork: bool): int64 =
    result = 1
    while true:
      let options =
        if ofWork:
          J2kOptions(maxWork: result)
        else:
          J2kOptions(maxBytes: result)
      let status = peekJ2k(data, options).status
      if status == j2Ok:
        break
      doAssert status == j2LimitReached
      inc result

  for ofWork in [false, true]:
    let without = least(picture(1, SmallCod, plain), ofWork)
    for data in [picture(1, own & SmallCod, plain), picture(1, SmallCod, tile)]:
      doAssert least(data, ofWork) > without

block volumesOfManyTiles:
  # Each tile has the volumes of the main header looked through.
  const Tiles = 300
  let main = poc(newSeqWith(MostVolumes, layersTo(1))) & SmallCod
  var parts: seq[byte]
  for tile in 0 ..< Tiles:
    parts.add part(tile, 0, 1, @[0'u8])
  let data = picture(Tiles, main, parts)
  doAssert peekJ2k(data).ok
  doAssert peekJ2k(data, J2kOptions(maxWork: Tiles * MostVolumes)).status ==
    j2LimitReached
