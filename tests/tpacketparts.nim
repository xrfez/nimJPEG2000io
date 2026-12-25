## Checks the packets of a tile in several tile-parts (T.800 B.11): `readPackets` takes a span for
## each part, and what it reads is held to what it reads of the same packets in one span.
## With one span for a tile it does not compile. Each of these was changed alone in packets.nim,
## and a test here failed:
## - the walk not going on in the next span, or over one empty span only: `splits`;
## - a packet that is cut in its span passed over: `cutInside`;
## - `past` moved on with the span before a packet of it was read: `cutInside`;
## - `past` not moved on when a question ends the walk: `stopInTheSecondSpan`;
## - only the first span checked before the first packet, or the first of none: `badSpans`.

import std/assertions
import nimJPEG2000io/[budget, coding, grid, layout, packets, types]
import packetstreams, refpics

type Reading = object ## All that a reading gives, and what it left of the budget.
  status: J2kStatus
  past: PacketPlace
  pieces: seq[Piece]
  charged: Budget

proc read(tile: Tile, spans: openArray[Span], stop: StopAsked = nil): Reading =
  var
    scratch: PacketScratch
    blocks: TileBlocks
    feature: J2kFeature
  result = Reading(past: PacketPlace(span: -1, offset: -1), charged: budgetOf())
  result.status = readPackets(
    tile.data, spans, tile.components, stop, result.charged, scratch, blocks,
    result.past, feature,
  )
  result.pieces = blocks.pieces

proc firstTile(): Tile =
  ## The first tile of a picture in LRCP order: two layers, three components and three
  ## resolutions, with several precincts in some.
  result = tilesOf(reference("rgb53lrcp.jp2", 0).fileBytes).tiles[0]
  let style = result.components[0].style
  doAssert style.packets.progression == progLrcp and style.packets.layers == 2

proc boundaries(tile: Tile): seq[int64] =
  ## The offsets before the first packet, between two and after the last one: where a reading of
  ## one span that ends too early says that the last whole packet ended.
  for length in 0'i64 .. tile.span.len:
    let past = tile.read([span(tile.span.offset, length)]).past.offset
    if result.len == 0 or past > result[^1]:
      result.add past

let
  Stream = firstTile()
  Ends = Stream.boundaries
  Whole = Stream.read([Stream.span])

doAssert Whole.status == j2Ok and Ends.len > 2 * 3 * 3 + 1, $Ends.len
doAssert Ends[0] == Stream.span.offset
doAssert Ends[^1] == Stream.span.offset + Stream.span.len

func between(first, past: int64): Span =
  span(first, past - first)

func splitAt(places: openArray[int64]): seq[Span] =
  ## A span from each place to the next one.
  for i in 1 .. places.high:
    result.add between(places[i - 1], places[i])

proc checkWhole(spans: openArray[Span], last: int, name: string) =
  ## The blocks, their bytes, the end and the charges are those of the tile in one span. The
  ## last packet lies in the span `last`.
  let got = Stream.read(spans)
  doAssert got.status == j2Ok, name & ": " & $got.status
  doAssert got.pieces == Whole.pieces, name
  doAssert got.past == PacketPlace(span: last, offset: Ends[^1]),
    name & ": " & $got.past
  doAssert got.charged == Whole.charged, name & ": other charges"

proc splits() =
  let every = splitAt(Ends)
  checkWhole(every, every.high, "a span for each packet")
  for i in 1 ..< Ends.high:
    checkWhole(splitAt([Ends[0], Ends[i], Ends[^1]]), 1, "split at " & $i)
  for step in 2 .. 7:
    var places: seq[int64]
    for i in countup(0, Ends.high - 1, step):
      places.add Ends[i]
    places.add Ends[^1]
    checkWhole(splitAt(places), places.high - 1, "each of " & $step & " packets")
  # Empty ones, wherever they lie in the data: before, one and three between, and behind.
  let
    halves = splitAt([Ends[0], Ends[Ends.len div 2], Ends[^1]])
    nothing = [Span(), span(Ends[1], 0), span(Stream.data.len, 0)]
  checkWhole(@nothing & halves, 4, "empty ones first")
  checkWhole(@[halves[0], nothing[1], halves[1]], 2, "an empty one between")
  checkWhole(@[halves[0]] & @nothing & @[halves[1]], 4, "three between")
  checkWhole(halves & @nothing, 1, "empty ones last")
  var spread: seq[Span]
  for part in every:
    spread.add part
    spread.add nothing[0]
  checkWhole(spread, spread.high - 1, "an empty one behind each packet")

proc spansApart() =
  ## The spans need not lie in the order of the data: nothing is taken for joined.
  var
    moved = Stream
    spans: seq[Span]
  moved.data = @[]
  let every = splitAt(Ends)
  for i in countdown(every.high, 0):
    let first = int(every[i].offset)
    moved.data.add 0xFF'u8
    spans.insert(span(moved.data.len, every[i].len), 0)
    moved.data.add Stream.data[first ..< first + int(every[i].len)]
  let got = moved.read(spans)
  doAssert got.status == j2Ok and got.past.span == spans.high
  doAssert got.pieces.len == Whole.pieces.len
  for i, piece in got.pieces:
    let want = Whole.pieces[i]
    doAssert piece.spans.len == want.spans.len and piece.bounds == want.bounds
    for s, bytes in piece.spans:
      let
        a = moved.data[int(bytes.offset) ..< int(bytes.offset + bytes.len)]
        b = Stream.data[
          int(want.spans[s].offset) ..< int(want.spans[s].offset + want.spans[s].len)
        ]
      doAssert a == b, "Block " & $i

proc cutInside() =
  ## Wherever a packet is cut, the tile ends there with what the packets before it and its own
  ## bytes bring, though more spans follow: with the rest of the packet, and with the packets
  ## behind it.
  var part = 0
  for past in Ends[0] + 1 ..< Ends[^1]:
    if past == Ends[part + 1]:
      inc part
    else:
      let
        cut = Stream.read([between(Ends[0], past)])
        later = splitAt(Ends[part + 1 .. ^1])
        name = "cut at " & $past
      doAssert cut.status == j2CutData
      for following in [@[between(past, Ends[part + 1])] & later, later]:
        let got = Stream.read(
          splitAt(Ends[0 .. part]) & @[between(Ends[part], past)] & following
        )
        doAssert got.status == j2CutData, name & ": " & $got.status
        doAssert got.pieces == cut.pieces, name
        doAssert got.past == PacketPlace(span: max(part - 1, 0), offset: Ends[part]),
          name & ": " & $got.past
  doAssert part == Ends.len - 2
  # Spans that end between two packets, and none for the rest.
  let half = Stream.read(splitAt(Ends[0 .. 5]))
  doAssert half.status == j2CutData
  doAssert half.past == PacketPlace(span: 4, offset: Ends[5])
  doAssert half.pieces == Stream.read([between(Ends[0], Ends[5])]).pieces

proc emptyPackets(components, layers: int): Tile =
  ## Components of 8 by 8 samples, with a byte for each packet: zero, which says that it brings
  ## nothing (T.800 B.10.3).
  let count = components * layers
  var
    coding = CodingParams(blockWidth: 6, blockHeight: 6, wavelet: wave53)
    quant = Quantisation(kind: quantNone, guardBits: 2, count: 1)
    canvas = Canvas(image: Rect(x1: 8, y1: 8), tileWidth: 8, tileHeight: 8)
    refused: set[J2kFeature]
  quant.steps[0].exponent = 8
  for _ in 0 ..< components:
    canvas.components.add Component(dx: 1, dy: 1, precision: 8)
  coding.precincts[0] = Precinct(x: 15, y: 15)
  let styles = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(packets: PacketStyle(layers: uint16(layers)), coding: coding),
      hasQuant: true,
      quant: quant,
    )
  )
  result = inOnePart(planned(canvas, styles, refused), newSeq[byte](count))
  doAssert refused == {}, $refused

proc stopInTheSecondSpan() =
  ## A question comes after each 65,536 packets, however the spans divide them.
  const
    Question = 65_536'i64
    First = 70_000'i64
  let
    tile = emptyPackets(16_384, 9)
    count = tile.span.len
    split = [span(0, First), span(First, count - First)]
  var asked, last = 0
  let stop = proc(): bool {.gcsafe, raises: [].} =
    inc asked
    asked == last
  for (question, place) in [
    (1, PacketPlace(span: 0, offset: Question)),
    (2, PacketPlace(span: 1, offset: 2 * Question)),
  ]:
    asked = 0
    last = question
    let got = tile.read(split, stop)
    doAssert got.status == j2Stopped and asked == question, $asked
    doAssert got.past == place, $got.past
  asked = 0
  last = 0
  let whole = tile.read(split, stop)
  doAssert whole.status == j2Ok and asked == 2, $asked
  doAssert whole.past == PacketPlace(span: 1, offset: count)

proc badSpans() =
  ## A span that cannot be is refused before a packet is read, wherever it stands in the list.
  let
    halves = splitAt([Ends[0], Ends[3], Ends[^1]])
    untouched = PacketPlace(span: -1, offset: -1)
  for (bad, status) in [
    (span(-1, 4), j2InvalidRequest),
    (span(4, -1), j2InvalidRequest),
    (span(Stream.data.len, 1), j2CutData),
    (span(1, high(int64)), j2CutData),
  ]:
    for spans in [@[bad] & halves, @[halves[0], bad, halves[1]], halves & @[bad]]:
      let got = Stream.read(spans)
      doAssert got.status == status, $bad & ": " & $got.status
      doAssert got.past == untouched and got.pieces.len == 0, $bad
  # No span at all is a tile without a byte.
  let none = Stream.read([])
  doAssert none.status == j2CutData and none.pieces.len == 0
  doAssert none.past == PacketPlace()

splits()
spansApart()
cutInside()
stopInTheSecondSpan()
badSpans()
