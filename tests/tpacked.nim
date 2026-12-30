## Packet headers that stand apart from their packets, in PPM segments (T.800 A.7.4) and in PPT
## segments (A.7.5): which bytes of the file each tile gets, which faults are bad and which cut,
## and what lists of them cost.
## Seen to fail without packed.nim, and with each of these alone taken out. In packed.nim: the
## checks for a number twice, for a segment without a byte, for a count that is not all there or
## lies outside the data; the sorting; the dropping of a list that is not sorted; either way in
## which a series falls short, and what is left over. In parts.nim: the refusals of a PPT beside
## a PPM and behind packets, and the two exceptions to the second; the share of an unusable part
## taken but not kept; the spans of a part that finds no memory dropped; the tiles marked whose
## spans are lost; each release. In coding.nim and markers.nim: where the headers stand, and the
## held charge. `joining` was seen to fail with a tile of two spans taken for one that needs
## no joining, and with the charge left out. `limits` was seen to fail with `stylesLost` not asked
## for in tile.nim.
## Seen to fail with the check that called a gap bad in `finish`, which read as `j2BadHeader`:
## PPM numbers 0 and 2 and 1 and 3 (`sparseNumbers`), PPT numbers 1 and 3 in one part
## (`partNumbers`), and PPT numbers that run on over two parts of a tile (`partNumbers`).

import std/[assertions, sequtils, strutils]
import nimJPEG2000io/[budget, grid, layout, markers, packed, parts, types]
import nimJPEG2000io/coding except Cod # The bytes of one are meant here.
import partstreams, refpics
from nimJPEG2000io/tile import usableParts
from packetstreams import limitsOf

const Soc = @[0xFF'u8, 0x4F]

type Opened = object ## The headers of a codestream, read within limits.
  main, walk: J2kStatus
  data: seq[byte]
  canvas: Canvas
  header: MainHeader
  styles: CodingSet
  index: PartIndex
  memory, work: int64 ## What was left charged.

func siz(tiles: int): seq[byte] =
  ## Tiles of one sample in a row, with one component.
  segment(
    0xFF51,
    u16(0) & u32(tiles) & u32(1) & u32(0) & u32(0) & u32(1) & u32(1) & u32(0) & u32(0) &
      u16(1) & @[7'u8, 1, 1],
  )

func ppm(number: int, bytes: seq[byte]): seq[byte] =
  segment(0xFF60, @[byte(number)] & bytes)

func ppt(number: int, bytes: seq[byte]): seq[byte] =
  segment(0xFF61, @[byte(number)] & bytes)

func share(bytes: seq[byte]): seq[byte] =
  ## What a PPM holds for one tile-part.
  u32(bytes.len) & bytes

func inOne(shares: varargs[seq[byte]]): seq[byte] =
  ppm(0, shares.toSeq.concat)

proc open(
    data: seq[byte], codestream: Span, memory: int64 = Ample, work: int64 = Ample
): Opened =
  ## Reads both headers, and checks that all the memory can be given back.
  var budget: Budget
  doAssert initBudget(memory, work, 0, budget) == j2Ok
  result = Opened(data: data)
  result.main = readMainHeader(
    data, codestream, budget, result.canvas, result.styles, result.header
  )
  result.walk = result.main
  if result.main == j2Ok:
    result.walk = readParts(
      data, codestream, result.canvas, result.header, budget, result.styles,
      result.index,
    )
  result.memory = memory - budget.left(costMemory, memory)
  result.work = work - budget.left(costWork, work)
  var
    index = result.index
    styles = result.styles
  doAssert release(index, styles, budget) == j2Ok
  doAssert styles.packed.len == 0
  doAssert release(styles.ppm, budget) == j2Ok and styles.ppm.segments.len == 0
  doAssert release(styles.main, budget) == j2Ok
  let components = result.canvas.components.len * sizeof(Component)
  doAssert budget.left(costMemory, memory) == memory - components,
    "memory stays charged"

proc open(
    tiles: int,
    packed: seq[byte],
    parts: seq[byte],
    memory: int64 = Ample,
    work: int64 = Ample,
): Opened =
  ## Reads a codestream made by hand, with `packed` in its main header.
  let data = Soc & siz(tiles) & Cod & packed & Qcd & parts
  open(data, Span(len: data.len), memory, work)

func joined(r: Opened, tile: int): seq[byte] =
  ## The bytes of a tile's source, one span after the other.
  result = @[]
  for own in r.styles.packed[r.styles.headersOf(uint16(tile))]:
    doAssert int(own.id) == tile and own.span.len > 0
    result.add r.data.toOpenArray(
      int(own.span.offset), int(own.span.offset + own.span.len) - 1
    )

proc sources(r: Opened, tiles: int): seq[seq[byte]] =
  for tile in 0 ..< tiles:
    result.add r.joined(tile)

proc place(r: Opened, tile: int): HeaderPlace =
  ## Where the packet headers of a tile stand, as its plan tells the reader of its packets.
  var
    budget: Budget
    plan: Plan
    tc: TileComponent
    feature: J2kFeature
  doAssert initBudget(Ample, Ample, Ample, budget) == j2Ok
  doAssert plan(r.canvas, J2kOptions(), limitsOf(), plan) == j2Ok
  let status =
    plan.tileComponent(r.canvas, r.styles, int64(tile), 0, budget, tc, feature)
  doAssert status == j2Ok, $status
  result = tc.style.headers

proc expect(r: Opened, main, walk: J2kStatus, marker: int, message: string) =
  doAssert r.main == main, message & ": main header " & $r.main
  doAssert r.walk == walk, message & ": " & $r.walk
  let told = if main == j2Ok: r.index.marker else: r.header.marker
  doAssert told == uint16(marker), message & ": marker " & toHex(told)

let
  # Two tiles that take turns, in three parts and one.
  Turns =
    part(1, 0, 3) & part(0, 0, 1, @[9'u8, 9]) & part(1, 1, 3) & part(1, 2, 3) & Eoc
  TurnShares = @[@[1'u8, 2, 3], @[4'u8], @[], @[5'u8, 6]]
  TurnSources = @[@[4'u8], @[1'u8, 2, 3, 5, 6]]
  Run = TurnShares.map(share).concat

block numberOrder:
  # The numbers count, not the places in the file.
  let pieces = @[Run[0 ..< 5], Run[5 ..< 9], Run[9 .. ^1]]
  for order in [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]:
    let r = open(2, order.mapIt(ppm(it, pieces[it]) & Com).concat, Turns)
    r.expect(j2Ok, j2Ok, 0xFFD9, $order)
    doAssert r.sources(2) == TurnSources, $order & ": " & $r.sources(2)
    doAssert r.styles.ppm.segments.mapIt(int(it.id)) == @[0, 1, 2]
    for tile in 0 .. 1:
      doAssert r.place(tile) == headersInMain and r.index.decodable(uint16(tile))

block sparseNumbers:
  # The numbers of PPM segments may leave some out, and start past zero. Each tile-part takes the
  # bytes its count tells, in the order of the numbers, whichever order the file has them in.
  let pieces = [Run[0 ..< 5], Run[5 .. ^1]]
  for numbers in [[0, 2], [1, 3]]:
    for order in [[0, 1], [1, 0]]:
      let packed = order.mapIt(ppm(numbers[it], pieces[it]) & Com).concat
      let r = open(2, packed, Turns)
      let message = $numbers & " in the order " & $order
      r.expect(j2Ok, j2Ok, 0xFFD9, message)
      doAssert r.sources(2) == TurnSources, message & ": " & $r.sources(2)
      doAssert r.styles.ppm.segments.mapIt(int(it.id)) == @numbers, message
      for tile in 0 .. 1:
        doAssert r.place(tile) == headersInMain and r.index.decodable(uint16(tile)),
          message

block seams:
  # One seam and two at every byte of the series: in each count, behind it, inside the bytes of
  # a part, between two parts and round a count of zero.
  for first in 1 ..< Run.len:
    let two = ppm(0, Run[0 ..< first]) & ppm(1, Run[first .. ^1])
    doAssert open(2, two, Turns).sources(2) == TurnSources, "a seam at " & $first
    for second in first + 1 ..< Run.len:
      let three =
        ppm(0, Run[0 ..< first]) & ppm(1, Run[first ..< second]) &
        ppm(2, Run[second .. ^1])
      let r = open(2, three, Turns)
      let message = "seams at " & $first & " and " & $second
      r.expect(j2Ok, j2Ok, 0xFFD9, message)
      doAssert r.sources(2) == TurnSources, message & ": " & $r.sources(2)
  var single: seq[byte]
  for i, value in Run:
    single.add ppm(i, @[value])
  let r = open(2, single, Turns)
  r.expect(j2Ok, j2Ok, 0xFFD9, "a segment for each byte")
  doAssert r.sources(2) == TurnSources and r.styles.packed.len == 6

block spansOfTheFile:
  # Nothing is copied, and what lies in one segment is one span.
  let r = open(2, inOne(TurnShares.map(share)), Turns)
  let at = Soc.len + siz(2).len + Cod.len + 5
  doAssert r.styles.packed ==
    @[
      PackedSpan(id: 0, span: Span(offset: at + 11, len: 1)),
      PackedSpan(id: 1, span: Span(offset: at + 4, len: 3)),
      PackedSpan(id: 1, span: Span(offset: at + 20, len: 2)),
    ], $r.styles.packed

block badNumbers:
  # What cannot be is bad, and told in the main header.
  let whole = share(@[1'u8, 2])
  for packed in [
    ppm(0, whole) & ppm(0, @[3'u8]), # Twice.
    ppm(1, whole) & ppm(0, @[3'u8]) & ppm(1, whole),
    segment(0xFF60, @[]), # No number.
    segment(0xFF60, @[0'u8]), # Nothing behind it.
  ]:
    let r = open(1, packed, part(0, 0, 1) & Eoc)
    r.expect(j2BadHeader, j2BadHeader, 0xFF60, $packed)
    # A header that had a number never passes for one without a PPM.
    let first = packed.len > 5
    doAssert (r.styles.ppm.numbers != {}) == first, $packed

block unsortedSeries:
  # Work for reading two segments but not for sorting them: a list out of order is no list, but
  # the header still has a PPM.
  let packed = ppm(1, @[3'u8]) & ppm(0, share(@[1'u8, 2])[0 .. 4])
  var
    work = 0'i64
    emptied = 0
    r = open(1, packed, part(0, 0, 1) & Eoc, work = work)
  while r.main != j2Ok:
    let ids = r.styles.ppm.segments.mapIt(int(it.id))
    doAssert r.main == j2LimitReached and ids in [@[], @[1], @[0, 1]],
      $work & ": " & $ids
    if r.header.marker == 0xFF90:
      doAssert r.styles.ppm.segments.len == 0 and r.styles.ppm.numbers == {0'u8, 1}
      inc emptied
    inc work
    r = open(1, packed, part(0, 0, 1) & Eoc, work = work)
  doAssert emptied > 0 and r.styles.ppm.segments.mapIt(int(it.id)) == @[0, 1], $emptied

block shortSeries:
  # What a count says and is not there is cut, and so is a count that a part does not find. The
  # parts before it have their bytes, and it has those that are there.
  for length in 1 ..< Run.len:
    for seam in [0, length div 2]:
      let packed =
        if seam == 0:
          ppm(0, Run[0 ..< length])
        else:
          ppm(0, Run[0 ..< seam]) & ppm(1, Run[seam ..< length])
      let r = open(2, packed, Turns)
      let message = "the first " & $length & " bytes"
      r.expect(j2Ok, j2CutData, 0xFFD9, message)
      var wanted = @[newSeq[byte](), @[]]
      var at = 0
      for i, bytes in TurnShares:
        at += 4 # The count.
        for value in bytes:
          if at < length:
            wanted[if i == 1: 0 else: 1].add value
          inc at
      doAssert r.sources(2) == wanted, message & ": " & $r.sources(2)
      doAssert r.place(0) == headersInMain and r.place(1) == headersInMain, message
      doAssert r.index.parts.len == 4 and r.index.parts.allIt(it.flags == {}), message

  # What is lacking of a count is no zero, whatever stands at the start of the file.
  let codestream = Soc & siz(1) & Cod & ppm(0, @[0'u8, 0]) & Qcd & part(0, 0, 1) & Eoc
  let r = open(@[0'u8, 0] & codestream, Span(offset: 2, len: codestream.len))
  r.expect(j2Ok, j2CutData, 0xFFD9, "half a count behind zeros")

block longSeries:
  # A count for a part that is not there: the file has lost that part.
  for more in [@[0'u8], u32(0), share(@[7'u8])]:
    let r = open(2, ppm(0, Run) & ppm(1, more), Turns)
    r.expect(j2Ok, j2CutData, 0xFFD9, "left over: " & $more)
    doAssert r.sources(2) == TurnSources
  # A file that is cut before its last part has not lost what stands in its main header.
  let cut = open(2, ppm(0, Run), Turns[0 ..< Turns.len - 20])
  doAssert cut.walk == j2CutData and cut.sources(2) == @[@[4'u8], @[1'u8, 2, 3]]

block claimedBytes:
  # A count of 4 GB behind which three bytes stand costs what three bytes do.
  let honest = open(1, inOne(share(@[1'u8, 2, 3])), part(0, 0, 1) & Eoc)
  let claimed = open(1, inOne(u32(0xFFFF_FFFF) & @[1'u8, 2, 3]), part(0, 0, 1) & Eoc)
  claimed.expect(j2Ok, j2CutData, 0xFFD9, "a claim of 4 GB")
  doAssert claimed.joined(0) == @[1'u8, 2, 3]
  doAssert (claimed.memory, claimed.work) == (honest.memory, honest.work)

block damagedParts:
  # A damaged part, or one that is refused, has its share like any other: those behind it find
  # their own. It is not kept, and neither are those that follow it in its tile.
  for (header, status, marker) in [
    (BadCod, j2BadHeader, 0xFF52), (Dco, j2UnsupportedFeature, 0xFF70)
  ]:
    for bad in 0 .. 4:
      var
        parts, series: seq[byte]
        wanted = newSeq[seq[byte]](3)
        lost = -1
      for i, (tile, number, count) in [
        (0, 0, 2), (1, 0, 1), (0, 1, 2), (2, 0, 2), (2, 1, 2)
      ]:
        let own = @[byte(10 * i), byte(i)]
        parts.add part(
          tile,
          number,
          count,
          header =
            if i == bad:
              header
            else:
              @[],
        )
        series.add share(own)
        if i == bad:
          lost = tile
        if tile != lost:
          wanted[tile].add own
      let r = open(3, ppm(0, series), parts & Eoc)
      let message = $header & " in part " & $bad
      r.expect(j2Ok, status, marker, message)
      doAssert r.sources(3) == wanted, message & ": " & $r.sources(3)
      for tile in 0 .. 2:
        doAssert r.index.decodable(uint16(tile)) == (tile != lost), message
        doAssert r.place(tile) == headersInMain, message

block bothPlaces:
  # T.800 A.7.4: with a PPM there is no PPT, wherever it stands. The other tiles pay nothing.
  for (first, second) in [(ppt(0, @[7'u8]), newSeq[byte]()), (@[], ppt(0, @[7'u8]))]:
    let parts =
      part(0, 0, 1, header = first) & part(1, 0, 1, header = second) & part(2, 0, 1)
    let r = open(3, inOne(share(@[1'u8]), share(@[2'u8]), share(@[3'u8])), parts & Eoc)
    r.expect(j2Ok, j2BadHeader, 0xFF61, "PPM and PPT")
    let bad = ord(first.len == 0)
    doAssert r.joined(bad).len == 0 and not r.index.decodable(uint16(bad))
    doAssert r.joined(1 - bad) == @[byte(2 - bad)] and r.joined(2) == @[3'u8]

block partHeaders:
  # The numbers order the segments of each header alone. The parts follow in their order.
  let r = open(
    3,
    @[],
    part(2, 0, 2, @[1'u8], ppt(1, @[3'u8, 4]) & Com & ppt(0, @[1'u8, 2])) &
      part(1, 0, 1, @[9'u8, 9]) & part(0, 0, 1, header = ppt(0, @[8'u8])) &
      part(2, 1, 2, @[1'u8], ppt(2, @[7'u8]) & ppt(0, @[5'u8]) & ppt(1, @[6'u8])) & Eoc,
  )
  r.expect(j2Ok, j2Ok, 0xFFD9, "PPT")
  doAssert r.sources(3) == @[@[8'u8], @[], @[1'u8, 2, 3, 4, 5, 6, 7]], $r.sources(3)
  # Only the tiles that have one look there.
  doAssert (0 .. 2).mapIt(r.place(it)) ==
    @[headersInParts, headersInPackets, headersInParts]
  doAssert r.styles.tiles.len == 0, "a PPT taken for a setting"
  # The most numbers there are, the last one first.
  var many: seq[byte]
  for number in countdown(255, 0):
    many.add ppt(number, @[byte(number)])
  let all = open(1, @[], part(0, 0, 1, header = many) & Eoc)
  doAssert all.walk == j2Ok and all.joined(0) == toSeq(0'u8 .. 255'u8)

block partNumbers:
  # The numbers of PPT segments order those of one header. Numbers that run on over the parts of
  # a tile are read, and so are numbers that leave some out, in one header and in both orders.
  let runOn = open(
    1,
    @[],
    part(0, 0, 2, @[1'u8], ppt(0, @[7'u8])) & part(0, 1, 2, @[2'u8], ppt(1, @[8'u8])) &
      Eoc,
  )
  runOn.expect(j2Ok, j2Ok, 0xFFD9, "PPT numbers that run on")
  doAssert runOn.joined(0) == @[7'u8, 8], $runOn.sources(1)
  for numbers in [[1, 3], [0, 2]]:
    for order in [[0, 1], [1, 0]]:
      let header = order.mapIt(ppt(numbers[it], @[byte(10 + numbers[it])])).concat
      let r = open(1, @[], part(0, 0, 1, header = header) & Eoc)
      let message = $numbers & " in the order " & $order
      r.expect(j2Ok, j2Ok, 0xFFD9, message)
      doAssert r.joined(0) == @[byte(10 + numbers[0]), byte(10 + numbers[1])], message
      doAssert r.place(0) == headersInParts, message

block badPartHeaders:
  for (header, marker) in {
    ppt(0, @[1'u8]) & ppt(0, @[2'u8]): 0xFF61, # Twice.
    segment(0xFF61, @[]): 0xFF61,
    segment(0xFF61, @[0'u8]): 0xFF61, # T.800 Table A.39 wants a byte.
    ppm(0, @[1'u8]): 0xFF60, # Not in the header of a part.
    ppt(0, @[1'u8]) & BadCod: 0xFF52,
  }:
    let parts =
      part(0, 0, 2, header = ppt(0, @[5'u8])) & part(0, 1, 2, header = header) &
      part(1, 0, 1, header = ppt(0, @[6'u8]))
    let r = open(2, @[], parts & Eoc)
    r.expect(j2Ok, j2BadHeader, marker, $header)
    # What the sound part before it brought stays.
    doAssert r.sources(2) == @[@[5'u8], @[6'u8]], $header & ": " & $r.sources(2)
    doAssert not r.index.decodable(0) and r.index.decodable(1), $header
    doAssert r.index.tiles[0].usable == 1, $header

block beforeThePackets:
  # T.800 A.7.5: the headers of a tile are not in both places, and stand before their packets.
  let own = ppt(0, @[5'u8])
  let late = open(1, @[], part(0, 0, 2, @[1'u8]) & part(0, 1, 2, header = own) & Eoc)
  late.expect(j2Ok, j2BadHeader, 0xFF61, "a PPT behind packets")
  # What is there of the tile has its headers in the packets.
  doAssert late.index.tiles[0].usable == 1 and late.place(0) == headersInPackets
  # A part without packets says nothing, and one can bring the headers of those behind it.
  for (first, second, third) in [
    (part(0, 0, 3), part(0, 1, 3, @[1'u8], own), part(0, 2, 3, @[1'u8])),
    (part(0, 0, 3, header = own), part(0, 1, 3, @[1'u8]), part(0, 2, 3, @[1'u8])),
  ]:
    let r = open(1, @[], first & second & third & Eoc)
    r.expect(j2Ok, j2Ok, 0xFFD9, "headers before the packets")
    doAssert r.joined(0) == @[5'u8] and r.place(0) == headersInParts
  let again =
    part(0, 0, 3, @[1'u8], own) & part(0, 1, 3, @[1'u8]) & part(0, 2, 3, @[1'u8], own)
  let r = open(1, @[], again & Eoc)
  r.expect(j2Ok, j2Ok, 0xFFD9, "a part between that has none")
  doAssert r.joined(0) == @[5'u8, 5]
  # Behind a damaged part, which may have had one, a PPT is no fault: the part is read whole.
  let damaged =
    part(0, 0, 3, @[1'u8]) & part(0, 1, 3, header = BadCod) & part(
      0, 2, 3, @[1'u8], own
    )
  let lost = open(1, @[], damaged & Eoc)
  lost.expect(j2Ok, j2BadHeader, 0xFF52, "a PPT behind a damaged part")
  doAssert lost.index.parts[2].data.len == 1 and lost.styles.packed.len == 0

block largestSeries:
  # 256 segments of 65,535 bytes for one tile-part.
  var packed = newSeqOfCap[byte](256 * 65_537)
  let filler = newSeq[byte](65_532)
  let count = 256 * 65_532 - 4
  for number in 0 .. 255:
    packed.add ppm(
      number,
      if number == 0:
        u32(count) & filler[4 .. ^1]
      else:
        filler,
    )
  let r = open(1, packed, part(0, 0, 1) & Eoc)
  r.expect(j2Ok, j2Ok, 0xFFD9, "the largest series")
  doAssert r.styles.packed.len == 256
  doAssert r.styles.packed.foldl(a + b.span.len, 0'i64) == count
  let plain = open(1, @[], part(0, 0, 1) & Eoc)
  # One unit a marker, and the room for two lists of 256.
  doAssert r.work == plain.work + 256, $(r.work - plain.work)
  let lists = 256 * (sizeof(PackedSegment) + sizeof(PackedSpan))
  doAssert r.memory == plain.memory + lists, $(r.memory - plain.memory)
  # One more has no number left.
  open(1, packed & ppm(255, @[1'u8]), part(0, 0, 1) & Eoc).expect(
    j2BadHeader, j2BadHeader, 0xFF60, "257 segments"
  )

block manyParts:
  # 65,535 tile-parts with a count of zero or one each. Then in descending order, to be sorted.
  const Count = 65_535
  proc series(size: int): seq[byte] =
    let run = share(newSeqWith(size, 7'u8)).cycle(Count)
    for number, piece in run.distribute((run.len + 65_531) div 65_532, spread = false):
      result.add ppm(number, piece)

  var ascending, descending = newSeqOfCap[byte](14 * Count + 2)
  for tile in 0 ..< Count:
    ascending.add part(tile, 0, 1)
    descending.add part(Count - 1 - tile, 0, 1)
  let bare = open(Count, @[], ascending & Eoc)
  for (parts, size) in [(ascending, 0), (ascending, 1), (descending, 1)]:
    let packed = series(size)
    let segments = (packed.len + 65_536) div 65_537
    let r = open(Count, packed, parts & Eoc)
    r.expect(j2Ok, j2Ok, 0xFFD9, "many parts")
    doAssert r.styles.packed.len >= size * Count and
      r.styles.packed.len <= size * (Count + segments)
    for tile in [0, 1, Count div 2, Count - 1]:
      doAssert r.joined(tile).len == size and r.place(tile) == headersInMain
    # The room for the spans at least doubles, so that it is less than twice what they take.
    let memory = r.memory - bare.memory
    let least =
      segments * sizeof(PackedSegment) + r.styles.packed.len * sizeof(PackedSpan)
    doAssert memory in least .. 2 * least, $memory & " bytes"
    let sorting =
      if parts == descending:
        r.styles.packed.len * 16
      else:
        0
    doAssert r.work == bare.work + segments + sorting, $(r.work - bare.work)

block limits:
  # Every limit up to what is needed: no tile whose headers are lost passes for one that is
  # whole, and what is there of the others is right.
  let own = @[@[9'u8, 9], @[1'u8, 2, 3], @[4'u8]]
  let
    apart = open(
      3,
      @[],
      part(2, 0, 1, header = ppt(1, @[4'u8]) & ppt(0, @[8'u8])) &
        part(1, 0, 2, header = ppt(0, @[1'u8, 2])) &
        part(0, 0, 1, header = ppt(0, own[0])) & part(1, 1, 2, header = ppt(0, @[3'u8])) &
        Eoc,
    )
    whole = open(
      3,
      ppm(1, @[3'u8]) &
        ppm(0, @[share(own[2]), share(@[1'u8, 2]), share(own[0]), u32(1)].concat),
      part(2, 0, 1) & part(1, 0, 2) & part(0, 0, 1) & part(1, 1, 2) & Eoc,
    )
  for (full, place) in [(apart, headersInParts), (whole, headersInMain)]:
    doAssert full.walk == j2Ok, $full.walk
    let sources = full.sources(3)
    var stylesLost = 0
    proc check(r: Opened, message: string) =
      doAssert r.walk in {j2Ok, j2LimitReached}, message & ": " & $r.walk
      doAssert r.walk == j2LimitReached or r.sources(3) == sources, message
      for own in r.styles.packed:
        doAssert r.index.find(own.id) >= 0,
          message & ": headers of a tile without a part"
      for tile in r.index.tiles:
        stylesLost += ord(tile.stylesLost)
        doAssert not tile.stylesLost or r.index.usableParts(int64(tile.tile)) == 0,
          message & ": decoded without its headers"
        if r.index.decodable(tile.tile):
          let got = r.joined(int(tile.tile))
          let all = sources[int(tile.tile)]
          let parts = if tile.tile == 1: 2 else: 1
          doAssert got.len > 0 and got == all[0 ..< got.len], message
          doAssert int(tile.count) < parts or got == all, message
          doAssert r.place(int(tile.tile)) == place, message

    for work in 0 ..< full.work:
      let r = open(full.data, Span(len: full.data.len), work = work)
      check(r, "work " & $work)
      doAssert r.walk == j2LimitReached, "work is free from " & $work
    doAssert open(full.data, Span(len: full.data.len), work = full.work).walk == j2Ok
    # Growing and sorting take more for a while than what stays.
    var enough = 0'i64
    while open(full.data, Span(len: full.data.len), memory = enough).walk != j2Ok:
      check(
        open(full.data, Span(len: full.data.len), memory = enough), "memory " & $enough
      )
      enough += 8
    doAssert enough in full.memory .. 2 * full.memory
    doAssert stylesLost > 0, "sorting always had its room"

block joining:
  # The headers of a tile in one piece, charged by their size. One span is left where it is.
  let r = open(
    4,
    @[],
    part(3, 0, 1, header = ppt(0, @[6'u8]) & ppt(1, @[7'u8])) &
      part(0, 0, 2, @[1'u8], ppt(1, @[3'u8]) & ppt(0, @[1'u8, 2])) &
      part(1, 0, 1, header = ppt(0, @[9'u8, 9])) & part(2, 0, 1, @[1'u8]) &
      part(0, 1, 2, @[1'u8], ppt(0, @[4'u8, 5])) & Eoc,
  )
  for tile, wanted in [@[1'u8, 2, 3, 4, 5], @[], @[], @[6'u8, 7]]:
    var
      budget: Budget
      headers = @[7'u8]
    doAssert r.styles.joinedBytes(uint16(tile)) == wanted.len
    doAssert initBudget(wanted.len, 0, 0, budget) == j2Ok
    doAssert joinHeaders(r.data, r.styles, uint16(tile), budget, headers) == j2Ok
    doAssert headers == wanted and budget.left(costMemory, 100) == 0, $headers
    if wanted.len > 0:
      doAssert initBudget(wanted.len - 1, 0, 0, budget) == j2Ok
      headers = @[7'u8]
      doAssert joinHeaders(r.data, r.styles, uint16(tile), budget, headers) ==
        j2LimitReached
      doAssert headers == @[7'u8], "changed without the memory"

block heldCharge:
  # A series that was not given back is not written over.
  let data = Soc & siz(1) & Cod & inOne(share(@[1'u8])) & Qcd & part(0, 0, 1) & Eoc
  var
    budget, other: Budget
    canvas: Canvas
    styles: CodingSet
    header: MainHeader
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  doAssert initBudget(0, 0, 0, other) == j2Ok
  proc read(): J2kStatus =
    readMainHeader(data, Span(len: data.len), budget, canvas, styles, header)

  doAssert read() == j2Ok
  let before = styles
  doAssert read() == j2InvalidRequest and styles == before, "a charge lost"
  doAssert release(styles.ppm, other) == j2InvalidRequest and styles == before
  doAssert release(styles.ppm, budget) == j2Ok
  var style: Style
  doAssert resolve(styles, 0, 0, budget, style) == j2Ok
  doAssert style.headers == headersInMain, "a released PPM taken for none"
  doAssert read() == j2Ok and styles == before

block otherBytes:
  # `readParts` with other bytes than the main header was read from.
  let packed = inOne(share(@[1'u8]))
  let r = open(1, packed, part(0, 0, 1) & Eoc)
  var styles = CodingSet(main: r.styles.main, ppm: r.styles.ppm)
  var index: PartIndex
  var budget: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  let short = Lead & part(0, 0, 1) & Eoc
  let got = readParts(
    short,
    Span(len: short.len),
    r.canvas,
    MainHeader(sot: Lead.len),
    budget,
    styles,
    index,
  )
  doAssert got == j2CutData and styles.packed.len == 0, $got

block unchanged:
  # A file without them pays nothing: the records of a tile and a component have the size they
  # had, and the lists are empty.
  let r = open(2, @[], part(0, 0, 1, header = Qcd) & part(1, 0, 1, @[1'u8]) & Eoc)
  r.expect(j2Ok, j2Ok, 0xFFD9, "nothing apart")
  doAssert r.memory ==
    sizeof(Component) + 2 * (sizeof(Part) + sizeof(TileParts)) + sizeof(TileCoding)
  doAssert (sizeof(Part), sizeof(TileParts), sizeof(TileCoding)) == (40, 24, 608)
  doAssert sizeof(TileComponent) == 5664
  doAssert r.styles.headersOf(0).len == 0 and r.place(0) == headersInPackets

block pictures:
  # The packet headers of each tile, cut out of the same pictures without PPM and PPT: those that
  # opj_compress gives tools/fixtures_opj.py, before `packed_headers` there moves the headers. It
  # finds the packets by PLT and the end of each header by EPH.
  const
    Rates = [
      "DF4B80CFA13CFA5447CC74CF9E9B3E7A947C8B80" & "FC2900FC477E157E4500FC7487C7477CDB18",
      "DF59A8C7C6427CE723E526CF9574F99ACF9910" & "F8F0FC86BE33BF29E0FCBA07E4D07F3E9C",
      "DF0120C7071100CC4A20" & "FD4140FD41DF60343ED090FDC4FF48AA3F02E0",
      "DF08C0C451C1009118" & "FD22C0FD811F502C1F5030C7DA391F68FF6F1F",
    ] # The first layer of each tile, then the second one.
    Pictures = {
      "grey53ppm.j2k": @Rates,
      "grey53pptparts.j2k": @Rates,
      "grey53ppt.j2k": @[
        "DF4B80CFA13CFA5447CE88CF9E9B3E7A947C8B80FC2900FC477E157E3460FC7487C7477CDB18",
        "DF59A8C7C6427CE723E526CF9574F9E8D3E644F8F0FC86BE33BF29E0FCBA07E372F9F4E0",
        "DF10A0C7071100CC4BE01CFD0240FD41DF60343ED090FDC4FF34963F02E0",
        "DF08C0C451C1009118FD22C0FD811F502C1F5030C7DA391F68FF6F1F",
      ],
      "grey53pptsop.j2k": @[
        "DF4B80CFA13CFA1247CC74CF99E4F9EA51F22EFC2900FC477E233F2280FC9A87E3A3BE6D8C",
        "DF59A8C7C6427CE723E526CF9574F99ACF9910F8F0FC86BE33BF29E0FCBA07E4D07F3E9C",
        "DF012080A880FD4140C7DA231F68443ED090CFC0AFF22A8FC0B8",
        "D1008080FDE1E0C7DA151F683C1F5030C7DA391F68FC7E0440",
      ],
      "grey53pptsplit.j2k": @[
        "DF19B0FF92C624F887C749FF92CF213C84F80FFF92FCE680FF92FD647F41DFB090FF92" &
          "FD6F7F5BA7DAE4FF92"
      ], # This one keeps its EPH.
    }
  for (file, wanted) in Pictures:
    let data = reference(file, 0).fileBytes
    let r = open(data, Span(len: data.len))
    r.expect(j2Ok, j2Ok, 0xFFD9, file)
    doAssert r.index.tiles.len == wanted.len, file
    for tile, headers in wanted:
      let message = file & ", tile " & $tile
      doAssert r.joined(tile).mapIt(toHex(it)).join == headers, message
      let place = if file == "grey53ppm.j2k": headersInMain else: headersInParts
      doAssert r.place(tile) == place, message & ": " & $r.place(tile)
