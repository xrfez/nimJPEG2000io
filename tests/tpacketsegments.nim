## Checks the packets of styles that end a codeword segment inside a block, TERMALL and BYPASS:
## a length for each piece (T.800 B.10.7.2), from the header to the spans of the block. The
## packets are written here, with the parts of packetwriter.nim, and the pieces are cut by a rule
## of its own. Whole files of these styles are decoded at the end; tdecode.nim holds all of them
## to their samples, and tsegmentprefixes.nim checks every prefix of two.
## While packetcounts.nim refused these styles, the first test failed with j2UnsupportedFeature.
## Each of these was taken out of packets.nim alone, and a test here failed: the return behind
## the piece that the data end in or that has no room, the bytes there of that piece, or the care
## for one without any; the lengths of a block that is not wanted stepped over; the passes before
## given to the cuts of the body; the start of the lengths with each packet; the charge of the
## lengths, their release, and their part in the check for another budget; the lengths kept only
## for a style that can have several; and the pieces counted for the question in a body.

import std/[assertions, sequtils, strutils]
import nimJPEG2000io
import nimJPEG2000io/[budget, coding, grid, layout, packets, segments, tables, types]
import decoding except stream
import packetstreams
import packetwriter except Packet, Part
from peeking import least

const
  Ample = 1'i64 shl 40
  Styles = [{flagTerminateAll}, {flagBypass}, {flagBypass, flagTerminateAll}]
  Side = 4 ## Samples of a block.

type
  Share = object ## What one layer brings of a block. Without pieces it brings nothing.
    passes: seq[int] ## Of each piece.
    lengths: seq[int64]

  Story = object ## A block through all layers.
    zeroPlanes: int
    shares: seq[Share]

  Bytes = object ## One piece in the data.
    header: int64 ## Where the header of its packet ends.
    leaf, passes: int
    span: Span

  Written = object
    columns: int
    data: seq[byte]
    stories: seq[Story]
    pieces: seq[Bytes]

func endsWith(flags: set[BlockFlag], pass: int): bool =
  ## Whether a segment ends with a block's pass number `pass`, from zero (T.800 Tables D.8 and
  ## D.9). With the bypass a cleanup pass from the fourth plane on, and a refinement pass from
  ## the fifth.
  if flagTerminateAll in flags:
    result = true
  elif flagBypass in flags:
    let (plane, kind) = ((pass + 2) div 3, (pass + 2) mod 3) # Kind 2 is the cleanup.
    result = kind == 2 and plane >= 3 or kind == 1 and plane >= 4
  else:
    result = false

func cutPasses(flags: set[BlockFlag], first, count: int): seq[int] =
  result = @[0]
  for pass in first ..< first + count:
    inc result[^1]
    if flags.endsWith(pass) and pass < first + count - 1:
      result.add 0

func lengthCodes(share: Share, lengthBits: var int): string =
  ## One Lblock for all lengths of the block, then each of them (T.800 B-19).
  func log2(passes: int): int =
    while passes shr (result + 1) > 0:
      inc result

  func bitsOf(length: int64): int =
    while length shr result > 0:
      inc result

  let before = lengthBits
  for i, passes in share.passes:
    lengthBits = max(lengthBits, bitsOf(share.lengths[i]) - log2(passes))
  result = repeat('1', lengthBits - before) & "0"
  for i, passes in share.passes:
    result.add toBin(share.lengths[i], lengthBits + log2(passes))

proc write(stories: seq[Story], columns: int, bodies = true): Written =
  ## The packets of a tile of one band and one precinct, a layer after the other. The body bytes
  ## are all FF, which no header may take for its own. Without `bodies` only the headers.
  let layers = stories[0].shares.len
  func firstLayer(story: Story): int =
    while result < layers and story.shares[result].passes.len == 0:
      inc result

  var
    inclusion = tagTree(columns, stories.mapIt(it.firstLayer))
    zeroPlanes = tagTree(columns, stories.mapIt(it.zeroPlanes))
    lengthBits = newSeqWith(stories.len, FirstLengthBits)
  result = Written(columns: columns, stories: stories)
  for layer in 0 ..< layers:
    var bits = "1"
    for i, story in stories:
      let
        share = story.shares[layer]
        brings = share.passes.len > 0
      if story.firstLayer < layer:
        bits.add (if brings: "1" else: "0")
      else:
        bits.add inclusion.code(i, layer + 1)
        if brings:
          bits.add zeroPlanes.code(i, story.zeroPlanes + 1)
      if brings:
        bits.add passCode(share.passes.foldl(a + b)) & share.lengthCodes(lengthBits[i])
    result.data.add packed(bits)
    let header = result.data.len
    for i, story in stories:
      for p, passes in story.shares[layer].passes:
        let length = story.shares[layer].lengths[p]
        result.pieces.add Bytes(
          header: header, leaf: i, passes: passes, span: span(result.data.len, length)
        )
        if bodies:
          result.data.add newSeqWith(int(length), 0xFF'u8)

proc tile(
    written: Written, flags: set[BlockFlag], options = J2kOptions(), components = 1
): Tile =
  let
    width = int64(Side * written.columns)
    height = int64(Side * (written.stories.len div written.columns))
  var
    canvas =
      Canvas(image: rect(0, 0, width, height), tileWidth: width, tileHeight: height)
    params =
      CodingParams(blockWidth: 2, blockHeight: 2, wavelet: wave53, blockFlags: flags)
    quant = Quantisation(kind: quantNone, guardBits: 7, count: 1)
    refused: set[J2kFeature]
  for _ in 1 .. components:
    canvas.components.add Component(dx: 1, dy: 1, precision: 8)
  params.precincts[0] = Precinct(x: 15, y: 15)
  quant.steps[0].exponent = Planes - 6 # T.800 E-2.
  let packets = PacketStyle(layers: uint16(written.stories[0].shares.len))
  let styles = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(packets: packets, coding: params),
      hasQuant: true,
      quant: quant,
    )
  )
  result = inOnePart(planned(canvas, styles, refused, options), written.data)
  doAssert refused == {}, $refused

proc filled(flags: set[BlockFlag], columns, rows, layers: int, seed: int): seq[Story] =
  ## Blocks that come in at any layer or never, with layers that bring them nothing, passes that
  ## leave a segment open for the next layer, and pieces without bytes.
  var n = seed
  proc next(below: int): int =
    n = (n * 1103 + 12345) mod 1000003
    n div 7 mod below

  for _ in 0 ..< columns * rows:
    var
      story = Story(zeroPlanes: next(4))
      passes = 0
    let first = next(layers + 1)
    for layer in 0 ..< layers:
      var share = Share()
      if layer >= first and next(4) > 0:
        let more = min(1 + next(30), maxPasses(Planes - story.zeroPlanes) - passes)
        if more > 0:
          share.passes = flags.cutPasses(passes, more)
          for _ in share.passes:
            share.lengths.add [0, next(6), next(20), 0, 1][next(5)]
          passes += more
      story.shares.add share
    result.add story

func expected(written: Written, past: int64, wanted: Slice[int]): seq[Piece] =
  ## The blocks whose number is in `wanted`, of the first `past` bytes of the data. A header
  ## counts whole or not at all. The piece that the data end in is the last, and a block of whose
  ## share nothing is there is left out.
  var
    places = newSeqWith(written.stories.len, -1)
    lastOf = (header: -1'i64, leaf: -1) # The share at hand.
    start = 0'i64
    total = 0'i64
  for i, piece in written.pieces:
    if piece.header > past:
      return
    if (piece.header, piece.leaf) != lastOf:
      lastOf = (piece.header, piece.leaf)
      start = piece.span.offset
      total = 0
      for other in written.pieces:
        if (other.header, other.leaf) == lastOf:
          total += other.span.len
    let
      whole = piece.span.offset + piece.span.len <= past
      there = min(piece.span.len, past - piece.span.offset)
    if piece.leaf in wanted and (whole or there > 0) and (total == 0 or past > start):
      if places[piece.leaf] < 0:
        places[piece.leaf] = result.len
        let (x, y) = (
          int64(piece.leaf mod written.columns * Side),
          int64(piece.leaf div written.columns * Side),
        )
        result.add Piece(
          planes: Planes,
          zeroPlanes: written.stories[piece.leaf].zeroPlanes,
          band: LL,
          bounds: rect(x, y, x + Side, y + Side),
        )
      let at = places[piece.leaf]
      result[at].passes += piece.passes
      if there > 0:
        result[at].spans.add span(piece.span.offset, there)
    if not whole:
      return

proc testMadePackets() =
  # The spans and passes of every block, of a region, and of every prefix.
  var open, closed = 0
  for flags in Styles:
    for layers in 1 .. 4:
      for seed in 0 .. 5:
        let
          name = $flags & ", " & $layers & " layers, seed " & $seed
          written = filled(flags, 3, 2, layers, 97 * seed).write(3)
          whole = written.tile(flags)
          got = whole.read()
        doAssert got.status == j2Ok and got.past == written.data.len, name
        doAssert got.blocks.pieces == written.expected(got.past, 0 .. 5), name
        for story in written.stories:
          var passes = 0
          for share in story.shares:
            for count in share.passes:
              passes += count
            if passes > 0:
              if flags.endsWith(passes - 1):
                inc closed
              else:
                inc open
        # The one block of the region lies behind four that are not wanted.
        let region = J2kOptions(region: J2kRect(x: 5, y: 5, width: 1, height: 1))
        doAssert written.tile(flags, region).read().blocks.pieces ==
          written.expected(got.past, 4 .. 4), name & ", a region"
        if seed < 2:
          var cut = whole
          for length in 0 ..< written.data.len:
            cut.span.len = length
            let part = cut.read()
            doAssert part.status == j2CutData, name & " at " & $length
            doAssert part.blocks.pieces == written.expected(length, 0 .. 5),
              name & " at " & $length
  doAssert open > 20 and closed > 20, "Shares that leave a segment open, or do not"

proc testCutInsideAPiece() =
  # Ten pieces of three bytes, but the fifth without any: a cut in the third keeps two and a
  # part, and one at the end of the fourth keeps the fifth, which needs no byte.
  let
    share =
      Share(passes: newSeqWith(10, 1), lengths: @[3'i64, 3, 3, 3, 0, 3, 3, 3, 3, 3])
    written = @[Story(shares: @[share])].write(1)
    header = written.pieces[0].header
  for (length, passes, spans) in [
    (0'i64, 0, 0), (1, 1, 1), (3, 1, 1), (7, 3, 3), (9, 3, 3), (12, 5, 4), (13, 6, 5)
  ]:
    var stream = written.tile({flagTerminateAll})
    stream.span.len = header + length
    let got = stream.read()
    doAssert got.status == j2CutData, $length
    if passes == 0:
      doAssert got.blocks.list.len == 0
    else:
      let kept = got.blocks.pieces[0]
      doAssert (kept.passes, kept.spans.len) == (passes, spans), $length & ": " & $kept
      doAssert kept.size == length, $length

proc testLengthsPastTheData() =
  # The most lengths a block has, each the longest that is read: together 2^54, which no sum
  # may lose. The first piece gets what there is. A long one behind an empty one gets nothing.
  let most = 1'i64 shl 48 - 1
  for first in [most, 0]:
    var share = Share(passes: newSeqWith(109, 1), lengths: newSeqWith(109, most))
    share.lengths[0] = first
    var written = @[Story(shares: @[share])].write(1, bodies = false)
    written.data.add newSeq[byte](5)
    let
      got = written.tile({flagTerminateAll}).read()
      header = written.pieces[0].header
    doAssert got.status == j2CutData and got.past == 0
    doAssert got.blocks.pieces[0].passes == (if first == 0: 2 else: 1)
    doAssert got.blocks.pieces[0].spans == @[span(header, 5)]

type Reader = object ## Storage that is used again, and the budget it is charged to.
  budget: Budget
  scratch: PacketScratch
  blocks: TileBlocks
  past: PacketPlace

proc read(reader: var Reader, tile: Tile, stop: StopAsked = nil): J2kStatus =
  var feature: J2kFeature
  readPackets(
    tile.data, tile.spans, tile.components, stop, reader.budget, reader.scratch,
    reader.blocks, reader.past, feature,
  )

func free(budget: Budget): int64 =
  ## The largest charge of memory the budget still takes.
  for shift in countdown(40, 0):
    var probe = budget
    if probe.charge(costMemory, result + (1'i64 shl shift)) == j2Ok:
      result += 1'i64 shl shift

proc manyPieces(count: int): Written =
  ## Blocks side by side, each with the most passes there are, all without bytes.
  let share = Share(passes: newSeqWith(109, 1), lengths: newSeq[int64](109))
  newSeqWith(count, Story(shares: @[share])).write(count)

proc testMemory() =
  # What the lengths cost: 8 bytes each in a storage that doubles, with the old one beside it
  # while it moves. Nothing for a style of one length.
  const Blocks = 100
  let
    written = manyPieces(Blocks)
    stream = written.tile({flagTerminateAll})
    lengths = 109 * Blocks
  var
    counted: int64
    feature: J2kFeature
    held, peak = 0 # Entries, as `grow` makes them, a block after the other.
  doAssert packetMemory(stream.components, counted, feature) == j2Ok
  for i in 1 .. Blocks:
    if 109 * i > held:
      let size = max(109 * i, max(2 * held, 64))
      peak = held + size
      held = size
  # The count holds the table of the order, which is given back at the end.
  let table = int64(sizeof(int64))
  var reader = Reader(budget: budgetOf())
  doAssert reader.read(stream) == j2Ok
  doAssert reader.budget.free == Ample - (counted - table) - 8 * held
  # In step with the header, of three bits for each length.
  doAssert 8 * held <= 43 * written.data.len, $written.data.len & " bytes"
  doAssert 8 * peak <= 64 * written.data.len
  doAssert held >= lengths
  # The least limit that reads.
  var tight = budgetOf(memory = counted + 8 * peak)
  doAssert stream.read(tight).status == j2Ok
  tight = budgetOf(memory = counted + 8 * peak - 1)
  doAssert stream.read(tight).status == j2LimitReached
  # The same tile again takes no more.
  doAssert reader.read(stream) == j2Ok
  doAssert reader.budget.free == Ample - (counted - table) - 8 * held
  # Another budget, with less charged, gets nothing back.
  var other = budgetOf(memory = Ample)
  doAssert other.charge(costMemory, 8 * held) == j2Ok
  doAssert reader.scratch.release(other) == j2InvalidRequest
  doAssert other.free == Ample - 8 * held
  doAssert reader.scratch.release(reader.budget) == j2Ok
  doAssert reader.blocks.release(reader.budget) == j2Ok
  doAssert reader.budget.free == Ample, "All memory is given back"
  # One length a block: only what is counted.
  let plain = @[Story(shares: @[Share(passes: @[109], lengths: @[0'i64])])].write(1)
  doAssert packetMemory(plain.tile({}).components, counted, feature) == j2Ok
  tight = budgetOf(memory = counted)
  doAssert plain.tile({}).read(tight).status == j2Ok,
    "Nothing for a style of one length"

proc testMemoryThatEnds() =
  # Room for the 109 lengths and for 64 spans. The refusal of the next span stands, although
  # the last pieces need no room, and the block is not listed.
  var share = Share(passes: newSeqWith(109, 1), lengths: newSeqWith(109, 1'i64))
  for length in share.lengths.toOpenArray(100, 108).mitems:
    length = 0
  let stream = @[Story(shares: @[share])].write(1).tile({flagTerminateAll})
  var
    counted: int64
    feature: J2kFeature
  doAssert packetMemory(stream.components, counted, feature) == j2Ok
  var tight = budgetOf(memory = counted + 8 * 109 + 24 * 64)
  let got = stream.read(tight)
  doAssert got.status == j2LimitReached and got.blocks.list.len == 0, $got.status

proc testStopInABody() =
  # Fewer than 65,536 blocks and more pieces: the body asks after the block that completes them.
  const
    Blocks = 700
    Before = (1 shl 16 + 108) div 109
  let stream = manyPieces(Blocks).tile({flagTerminateAll})
  var
    asked = 0
    reader = Reader(budget: budgetOf())
  let stop = proc(): bool {.gcsafe, raises: [].} =
    inc asked
    true
  doAssert reader.read(stream, stop) == j2Stopped and asked == 1
  doAssert reader.blocks.list.len == Before, $reader.blocks.list.len

const
  Files = ["grey53termall.j2k", "grey53bypass.j2k"]
  CodStart = "\xFF\x52\x00\x0C" ## Marker and length; the style and the order follow.

proc testOrders() =
  # A picture of one component and one precinct in each resolution has its packets in the same
  # place in every order, so each value of the progression byte (T.800 Table A.16) is right.
  for file in Files:
    var data = fixture(file)
    let
      at = data.mapIt(char(it)).join.find(CodStart) + CodStart.len + 1
      whole = data.decode
    doAssert whole.r.ok and data[at] == 0, file
    for order in 1'u8 .. 4:
      data[at] = order
      doAssert data.decode == whole, file & " in order " & $order

proc testDamagedHeaders() =
  # Any other value of a byte in the first two packets gives a status and never more, and the
  # decoder reads the sound file afterwards. A length that changed moves the packets behind it.
  var decoder: J2kDecoder
  for file in Files:
    let
      data = fixture(file)
      whole = data.decode
      start = int(tilesOf(data).tiles[0].spans[0].offset)
    var noticed = 0
    for at in start ..< start + 40:
      for flip in [0x01'u8, 0x10, 0x80]:
        var damaged = data
        damaged[at] = damaged[at] xor flip
        let got = decoder.decode(damaged)
        doAssert got.r.status in {j2Ok, j2CutData, j2BadPacket}, $got.r.status
        if not got.r.ok:
          inc noticed
    doAssert noticed > 0, file
    doAssert decoder.decode(data) == whole, file

proc testMemoryOfAPicture() =
  # A peek counts neither the lengths nor the spans, so the decode needs more, to the byte.
  for file in Files:
    let data = fixture(file)
    let
      peeked = least(
        proc(memory: int64): bool =
          peekJ2k(data, J2kOptions(maxBytes: memory)).ok
      )
      enough = least(
        proc(memory: int64): bool =
          decode(data, J2kOptions(maxBytes: memory)).r.ok
      )
    doAssert enough > peeked, file
    let got = data.decode(J2kOptions(maxBytes: enough - 1))
    doAssert got.r.status == j2LimitReached and got.r.written == 0, file
    doAssert data.decode(J2kOptions(maxBytes: enough)).pixels == data.decode.pixels,
      file

testMadePackets()
testCutInsideAPiece()
testLengthsPastTheData()
testMemory()
testMemoryThatEnds()
testStopInABody()
testOrders()
testDamagedHeaders()
testMemoryOfAPicture()
