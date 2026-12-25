## Checks the packets of pictures with several quality layers: T.800 B.8 to B.10.
## The packets are written by a coder of its own, with the parts of packetwriter.nim, and the
## samples of the pictures are made by tiledecoder.nim.
## While packetcounts.nim refused several layers, the first test failed with
## j2UnsupportedFeature. Each of these was taken out or changed alone, and a test here failed.
## In packetcounts.nim: either check of the number of layers; the bound on the states, either
## checked step of their sum and the bound on the list; the record of a precinct left out of the
## count; the last precincts of a row or column left out, or those in the middle counted once.
## In packets.nim: the states of the tile before kept for one with several layers, or for one
## with a single layer after it; the work, the memory and the release of the states, and their
## part in the check for another budget; what a root said before it had a tree not kept, not
## given to the tree or asked for one layer alone; the one bit of a block that is in; the passes
## before not added up or not held to the planes, those of a packet not forgotten after it; an
## entry in the list for each layer, or one made before its bytes had room; what is known of a
## precinct lost with the next layer; the last layer read whole, not at all, or the others cut
## at the wanted resolution; and one state for all precincts of a resolution. That `split` is
## given the passes before has no test: it matters only to the styles of several lengths, which
## are refused.

import std/[assertions, math, sequtils, strutils]
import nimJPEG2000io/[budget, coding, grid, layout, packets, segments, types]
import packetstreams, packetwriter, refpics, tiledecoder

# Packets written here. What a block brings is laid down first, and the headers follow from it.

type
  Share = object ## What one layer brings of a block. Without passes it brings nothing.
    passes: int
    length: int64

  Story = object ## A block through all layers.
    zeroPlanes: int
    shares: seq[Share]

  LayeredPrecinct = object ## A precinct of a component, with what the layers bring it.
    component: int
    shape: Packet
    stories: seq[seq[Story]] ## For each band of `shape` its blocks.

  Coder = object ## What a band's headers have said so far.
    inclusion, zeroPlanes: TagTree
    lengthBits: seq[int]
    included: seq[bool]

  Event = object ## One share in the bytes.
    header: int64 ## Where the header of its packet ends.
    piece: Piece ## Without its passes and spans.
    passes: int
    bytes: Span

  PacketEnd = object
    layer, resolution: int
    past: int64

  Written = object
    data: seq[byte]
    events: seq[Event]
    ends: seq[PacketEnd]

func firstLayer(story: Story): int =
  ## The layer that brings the block in, or their number when none does.
  result = 0
  while result < story.shares.len and story.shares[result].passes == 0:
    inc result

func coderOf(part: Part, stories: seq[Story]): Coder =
  if stories.len > 0:
    result = Coder(
      inclusion: tagTree(part.columns, stories.mapIt(it.firstLayer)),
      zeroPlanes: tagTree(part.columns, stories.mapIt(it.zeroPlanes)),
      lengthBits: newSeqWith(stories.len, FirstLengthBits),
      included: newSeq[bool](stories.len),
    )

func bandBits(coder: var Coder, stories: seq[Story], layer: int): string =
  ## T.800 B.10.8 for the blocks of a band.
  for i, story in stories:
    let share = story.shares[layer]
    if coder.included[i]:
      result.add (if share.passes > 0: "1" else: "0")
    else:
      result.add coder.inclusion.code(i, layer + 1)
      if share.passes > 0:
        result.add coder.zeroPlanes.code(i, story.zeroPlanes + 1)
        coder.included[i] = true
    if share.passes > 0:
      result.add passCode(share.passes)
      result.add lengthCode(share.passes, share.length, coder.lengthBits[i])

proc write(precincts: seq[LayeredPrecinct], layers: int): Written =
  ## The packets in LRCP order (T.800 B.12.1.1). One that brings nothing is empty in every other
  ## case, and else says so of each band. The body bytes are all FF, which no header may take
  ## for its own.
  var coders: seq[seq[Coder]]
  for precinct in precincts:
    var bands: seq[Coder]
    for i, part in precinct.shape.parts:
      bands.add coderOf(part, precinct.stories[i])
    coders.add bands
  for layer in 0 ..< layers:
    for p, precinct in precincts:
      var
        bits = "1"
        shares = 0
      for stories in precinct.stories:
        shares += stories.countIt(it.shares[layer].passes > 0)
      if shares == 0 and (p + layer) mod 2 == 0:
        bits = "0"
      else:
        for i, stories in precinct.stories:
          bits.add coders[p][i].bandBits(stories, layer)
      result.data.add packed(bits)
      let header = result.data.len
      for i, part in precinct.shape.parts:
        for leaf, story in precinct.stories[i]:
          let share = story.shares[layer]
          if share.passes > 0:
            result.events.add Event(
              header: header,
              piece: Piece(
                component: precinct.component,
                resolution: precinct.shape.resolution,
                planes: Planes,
                zeroPlanes: story.zeroPlanes,
                band: part.band,
                bounds: part.blocks[leaf],
              ),
              passes: share.passes,
              bytes: span(result.data.len, share.length),
            )
            result.data.add newSeqWith(int(share.length), 0xFF'u8)
      result.ends.add PacketEnd(
        layer: layer, resolution: precinct.shape.resolution, past: result.data.len
      )

proc precinctsOf(layout: Layout, components: int): seq[LayeredPrecinct] =
  ## Those of a tile, by resolution, component and place. Its blocks have no story yet.
  let shapes = packetsOf(layout)
  for r in 0 .. layout.levels:
    for c in 0 ..< components:
      for shape in shapes:
        if shape.resolution == r:
          result.add LayeredPrecinct(
            component: c,
            shape: shape,
            stories: shape.parts.mapIt(newSeq[Story](it.blocks.len)),
          )

proc filled(layout: Layout, components, layers: int, seed = 0): seq[LayeredPrecinct] =
  ## Blocks of many kinds: first in at any layer or never, with layers that bring them nothing,
  ## passes without bytes and lengths that rise and fall; and precincts without any block.
  result = precinctsOf(layout, components)
  var n = seed
  proc next(below: int): int =
    n = (n * 1103 + 12345) mod 1000003
    n mod below

  for precinct in result.mitems:
    let none = next(6) == 0
    for stories in precinct.stories.mitems:
      for story in stories.mitems:
        # Two of three blocks come in at the first, the second or the last layer.
        let first = [0, 1, layers - 1, next(layers), layers, 0][next(6)]
        var left = 109 # The most passes of 37 planes (T.800 B.10.6).
        story = Story(zeroPlanes: next(4))
        left -= 3 * story.zeroPlanes
        for layer in 0 ..< layers:
          var share = Share()
          if not none and layer >= first and (layer == first or next(3) > 0):
            share.passes = min(1 + next(if layers > 3: 5 else: 40), left)
            if share.passes > 0:
              share.length = [0, next(8), next(40), next(200)][next(4)]
            left -= share.passes
          story.shares.add share

proc styled(
    image: Rect, params: CodingParams, components, layers: int, options: J2kOptions
): seq[TileComponent] =
  var
    canvas = Canvas(image: image, tileWidth: image.x1, tileHeight: image.y1)
    quant = Quantisation(kind: quantNone, guardBits: 7, count: 1 + 3 * params.levels)
    refused: set[J2kFeature]
  for _ in 0 ..< components:
    canvas.components.add Component(dx: 1, dy: 1, precision: 8)
  for i in 0 ..< int(quant.count):
    quant.steps[i].exponent = Planes - 6 # T.800 E-2.
  let styles = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(packets: PacketStyle(layers: uint16(layers)), coding: params),
      hasQuant: true,
      quant: quant,
    )
  )
  result = planned(canvas, styles, refused, options)
  doAssert refused == {}, $refused

proc tile(
    layout: Layout, data: seq[byte], components, layers: int, options = J2kOptions()
): Tile =
  var params = CodingParams(
    levels: layout.levels,
    blockWidth: uint8(layout.blockSize),
    blockHeight: uint8(layout.blockSize),
    wavelet: wave53,
  )
  for r, (x, y) in layout.precincts:
    params.precincts[r] = Precinct(x: uint8(x), y: uint8(y))
  inOnePart(styled(layout.image, params, components, layers, options), data)

func overlaps(a, b: Rect): bool =
  max(a.x0, b.x0) < min(a.x1, b.x1) and max(a.y0, b.y0) < min(a.y1, b.y1)

proc expected(written: Written, tile: Tile): seq[Piece] =
  ## The blocks that the request needs, with what the packets up to the end of the tile's span
  ## bring of them. A header counts whole or not at all.
  let past = tile.span.len
  var cut = false
  for event in written.events:
    if event.header > past:
      cut = true
    if not cut:
      let window = tile.components[event.piece.component].windowOf(
        event.piece.resolution, event.piece.band
      )
      var bytes = event.bytes
      if bytes.offset + bytes.len > past:
        cut = true
        bytes.len = past - bytes.offset
      if event.piece.bounds.overlaps(window) and (not cut or bytes.len > 0):
        var at = -1
        for i, piece in result:
          if (piece.component, piece.resolution, piece.band, piece.bounds) == (
            event.piece.component, event.piece.resolution, event.piece.band,
            event.piece.bounds,
          ):
            at = i
        if at < 0:
          at = result.len
          result.add event.piece
        result[at].passes += event.passes
        if bytes.len > 0:
          result[at].spans.add bytes

proc check(written: Written, tile: Tile, layers, highest: int, name: string) =
  ## Reads the tile, and holds every block, the end and the status to what was written. The
  ## packets behind the last one that the request needs are not read.
  var needed, past = 0'i64
  for packet in written.ends:
    if packet.layer < layers - 1 or packet.resolution <= highest:
      needed = packet.past
      if packet.past <= tile.span.len:
        past = packet.past
  let got = tile.read()
  doAssert got.status == (if tile.span.len < needed: j2CutData else: j2Ok),
    name & ": " & $got.status
  doAssert got.past == past, name & ": ends at " & $got.past & ", not " & $past
  var want = written.expected(tile)
  doAssert got.blocks.pieces == want, name

func layoutOf(image: Rect, precincts: openArray[(int, int)], blockSize = 2): Layout =
  packetwriter.layoutOf(image, precincts, blockSize)

let
  OneBlock = layoutOf(rect(0, 0, 8, 8), [(15, 15)], 6)
  Several = layoutOf(rect(5, 3, 36, 27), [(2, 3), (3, 4), (6, 5)], 3)
  Small = layoutOf(rect(3, 2, 20, 17), [(2, 2), (3, 3)])
  Layouts = [
    Several,
    Small,
    # One precinct a resolution, with trees of several levels.
    layoutOf(rect(0, 0, 40, 24), [(15, 15), (15, 15)]),
    # Precincts and bands without blocks, and a resolution without a sample.
    layoutOf(rect(7, 7, 17, 17), [(2, 2), (3, 3)]),
    layoutOf(rect(1, 0, 2, 9), [(0, 0), (1, 1), (2, 2)]),
  ]

proc testWorkedExample() =
  # T.800 Table B.5, the two packets of a precinct of 3 by 2 blocks, with one band.
  let
    first = packed("1 111 000111 1100 0 0100 1 01 10 10 00100 0 0 0")
    second = packed("1 1 1100 0 1010 0 10 0 1 1 0 0 001 1 00011 0 0 010")
    data = first & newSeq[byte](8) & second & newSeq[byte](13)
    body = first.len + 8 + second.len
    layout = layoutOf(rect(0, 0, 192, 128), [(15, 15)], 6)
    got = layout.tile(data, 1, 2).read()
  doAssert got.status == j2Ok and got.past == data.len
  proc piece(bounds: Rect, zeroPlanes, passes: int, spans: seq[Span]): Piece =
    Piece(
      planes: Planes,
      zeroPlanes: zeroPlanes,
      passes: passes,
      bounds: bounds,
      spans: spans,
    )

  doAssert got.blocks.pieces ==
    @[
      piece(rect(0, 0, 64, 64), 3, 6, @[span(first.len, 4), span(body, 10)]),
      piece(rect(64, 0, 128, 64), 4, 2, @[span(first.len + 4, 4)]),
      piece(rect(64, 64, 128, 128), 3, 1, @[span(body + 10, 1)]),
      piece(rect(128, 64, 192, 128), 6, 1, @[span(body + 11, 2)]),
    ]

proc testLateFirstLayers() =
  # One block of one band, so that the root of the tree is its leaf. What a header has said of
  # the layers before is not said again, also when no tree was needed for it; what it has not
  # said, because the packet was empty, comes with the next one.
  const Block = "1 0 0 001" # No zero plane, a pass and a byte.
  for (name, headers) in {
    "at once": @["1 1" & Block, "0", "0"],
    "after an empty packet": @["0", "1 01" & Block, "0"],
    "after a header that leaves it out": @["1 0", "1 1" & Block, "0"],
    "last, after both": @["1 0", "0", "1 01" & Block],
    "last, after the other two": @["0", "1 00", "1 1" & Block],
    "last, after two empty packets": @["0", "0", "1 001" & Block],
    "never": @["1 0", "1 0", "1 0"],
  }:
    var
      data: seq[byte]
      spans: seq[Span]
    for header in headers:
      data.add packed(header)
      if header.endsWith(Block):
        spans.add span(data.len, 1)
        data.add 0xFF
    let got = OneBlock.tile(data, 1, 3).read()
    doAssert got.status == j2Ok and got.past == data.len, name
    doAssert got.blocks.pieces.mapIt(it.spans) == (
      if spans.len == 0: @[] else: @[spans]
    ), name

proc testBlockThatIsIn() =
  # One bit says whether a block that is in comes again. Lblock keeps what was added to it:
  # 3 and then 5 and then 6 bits for a pass, and 7 for two (T.800 B-19).
  let
    headers = [
      "1 1 01 0 0 111", "1 1 0 110 10000", "1 0", "0", "1 1 0 10 100000",
      "1 1 10 0 0000011",
    ]
    lengths = [7, 16, 0, 0, 32, 3]
  var
    data: seq[byte]
    spans: seq[Span]
  for i, header in headers:
    data.add packed(header)
    if lengths[i] > 0:
      spans.add span(data.len, lengths[i])
      data.add newSeq[byte](lengths[i])
  let got = OneBlock.tile(data, 1, headers.len).read()
  doAssert got.status == j2Ok and got.past == data.len
  let piece = got.blocks.pieces[0]
  doAssert got.blocks.list.len == 1 and piece.spans == spans
  doAssert piece.passes == 5 and piece.zeroPlanes == 1

proc testTooManyPasses() =
  # The passes of all layers together are held to the planes, also of a block that the request
  # leaves out. 37 planes have 109 passes.
  let layout = layoutOf(rect(0, 0, 128, 64), [(15, 15)], 6)
  for (last, status) in [(9, j2Ok), (10, j2BadPacket)]:
    var data: seq[byte]
    for (tree, passes) in [("11 11", 60), ("1", 40), ("1", last)]:
      var lengthBits = FirstLengthBits
      # The second block is in none of the three layers.
      data.add packed(
        "1" & tree & passCode(passes) & lengthCode(passes, 0, lengthBits) & "0"
      )
    for x in [0, 64]:
      let
        options = J2kOptions(region: J2kRect(x: x, width: 1, height: 1))
        got = layout.tile(data, 1, 3, options).read()
      doAssert got.status == status, $last & " passes more: " & $got.status
      if status == j2BadPacket:
        doAssert got.past < data.len
        # The layers before stay.
        doAssert got.blocks.pieces.mapIt(it.passes) == (if x == 0: @[100] else: @[])

proc testMadePictures() =
  var kinds: set[uint8]
  for l, layout in Layouts:
    for layers in [1, 2, 3, 20]:
      for components in [1, 3]:
        let
          precincts = layout.filled(components, layers, seed = l + 7 * layers)
          written = precincts.write(layers)
          name = "Layout " & $l & ", " & $layers & " layers, " & $components
        written.check(
          layout.tile(written.data, components, layers), layers, layout.levels, name
        )
        for precinct in precincts:
          for story in precinct.stories.concat:
            let first = story.firstLayer
            var raised, lengthBits = 0
            for share in story.shares:
              if share.length >= 1'i64 shl (lengthBits + 3) and share.passes == 1:
                inc raised
                while share.length >= 1'i64 shl (lengthBits + 3):
                  inc lengthBits
            for i, met in [
              first == 0,
              first == 1 and layers > 2,
              first == layers - 1 and layers > 2,
              first == layers and layers > 1,
              first > 0 and first < layers and story.zeroPlanes > 0,
              raised > 1,
            ]:
              if met:
                kinds.incl uint8(i)
  doAssert kinds == {0'u8 .. 5'u8}, "Kinds of blocks met: " & $kinds

proc testPartsOfMadePictures() =
  # A smaller size still takes the packets of every resolution, for they lie between those it
  # needs, but no more of the last layer than its own.
  for layout in [Several, Small]:
    for layers in [1, 2, 5]:
      let written = layout.filled(2, layers).write(layers)
      for reduce in 0 .. layout.levels:
        for region in [J2kRect(), J2kRect(x: 6, y: 4, width: 5, height: 9)]:
          let options = J2kOptions(reduce: reduce, region: region)
          written.check(
            layout.tile(written.data, 2, layers, options),
            layers,
            layout.levels - reduce,
            $layers & " layers, " & $options.reduce & " " & $region,
          )

proc testPrefixes() =
  # Whole layers and the part of the last one, to the byte.
  let written = Small.filled(2, 3).write(3)
  var cut = Small.tile(written.data, 2, 3)
  for length in 0 ..< written.data.len:
    cut.span.len = length
    written.check(cut, 3, Small.levels, "The first " & $length & " bytes")

proc testDamage() =
  # Zero planes beyond the band's in the second layer: the first one stays.
  let
    first = packed("1 11 11 0 0 001 0") & @[0xFF'u8]
    layout = layoutOf(rect(0, 0, 128, 64), [(15, 15)], 6)
    data = first & packed("1 0 1" & repeat('0', 40))
    got = layout.tile(data, 1, 2).read()
  doAssert got.status == j2BadPacket and got.past == first.len
  doAssert got.blocks.pieces.mapIt(it.spans) == @[@[span(first.len - 1, 1)]]

# What the layers cost.

proc countedMemory(tile: Tile): int64 =
  var feature: J2kFeature
  doAssert packetMemory(tile.components, result, feature) == j2Ok

type Reader = object ## Storage that is used again, and the budget it is charged to.
  budget: Budget
  scratch: PacketScratch
  blocks: TileBlocks

proc freeMemory(budget: Budget): int64 =
  ## The largest charge the budget still takes.
  for shift in countdown(40, 0):
    var probe = budget
    if probe.charge(costMemory, result + (1'i64 shl shift)) == j2Ok:
      result += 1'i64 shl shift

proc read(reader: var Reader, tile: Tile): tuple[status: J2kStatus, past: int64] =
  var
    past = PacketPlace(offset: -1)
    feature: J2kFeature
  result.status = readPackets(
    tile.data, tile.spans, tile.components, nil, reader.budget, reader.scratch,
    reader.blocks, past, feature,
  )
  result.past = past.offset

func withoutBytes(precincts: seq[LayeredPrecinct]): seq[LayeredPrecinct] =
  ## Spans of no bytes take no memory, and only the headers are left.
  result = precincts
  for precinct in result.mitems:
    for stories in precinct.stories.mitems:
      for story in stories.mitems:
        for share in story.shares.mitems:
          share.length = 0

proc testCountIsEnough() =
  # What a peek counts is what the reader takes when each band brings some block, and no less
  # than what it takes when some do not.
  for layout in Layouts:
    for layers in [1, 2, 4]:
      let some = layout.filled(2, layers).withoutBytes.write(layers)
      var every = layout.precinctsOf(2)
      for precinct in every.mitems:
        for stories in precinct.stories.mitems:
          for story in stories.mitems:
            story.shares = newSeqWith(layers, Share(passes: 1))
      let all = every.write(layers)
      for reduce in 0 .. layout.levels:
        for region in [J2kRect(), J2kRect(x: 1, y: 4, width: 1, height: 3)]:
          let options = J2kOptions(reduce: reduce, region: region)
          # The place of a region is told from the picture's corner.
          if region.x < layout.image.x1 - layout.image.x0 and
              region.y < layout.image.y1 - layout.image.y0:
            let
              whole = layout.tile(all.data, 2, layers, options)
              counted = whole.countedMemory
            for (tile, memory, want) in [
              (whole, counted, j2Ok),
              (whole, counted - 1, j2LimitReached),
              (layout.tile(some.data, 2, layers, options), counted, j2Ok),
            ]:
              var budget = budgetOf(memory = memory)
              let status = tile.read(budget).status
              doAssert status == want, $layers & " layers, " & $options & ": " & $status

func layers(tile: Tile): int =
  int(tile.components[0].style.packets.layers)

proc testUsedAgain() =
  # Whatever was read before, whole or cut, of one layer or several: the next tile gives what it
  # gives alone, and holds as much when either has several layers.
  let
    several = Several.filled(2, 3).write(3)
    small = Small.filled(1, 4).write(4)
    single = Small.filled(2, 1).write(1)
    tiles = [
      Several.tile(several.data, 2, 3),
      Several.tile(Several.filled(2, 3, seed = 9).write(3).data, 2, 3),
      Small.tile(small.data, 1, 4),
      Small.tile(single.data, 2, 1),
      Small.tile(@[], 1, 4),
      # One precinct in two layers, and then a much larger one that no packet builds.
      OneBlock.tile(@[0x00'u8, 0x00], 1, 2),
      layoutOf(rect(0, 0, 256, 256), [(15, 15)]).tile(@[0x00'u8], 1, 1),
    ]
  for first in tiles:
    for part in 0 .. 4:
      for next in tiles:
        var
          used = Reader(budget: budgetOf())
          fresh = Reader(budget: budgetOf())
          cut = first
        cut.span.len = first.span.len * part div 4
        discard used.read(cut)
        doAssert used.read(next) == fresh.read(next)
        doAssert used.blocks.pieces == fresh.blocks.pieces
        # The spans keep the storage they have grown to. With one layer in both tiles so does
        # a precinct that is no larger than the next tile's count.
        if first.layers > 1 or next.layers > 1:
          doAssert used.budget.freeMemory + used.blocks.spans.charged ==
            fresh.budget.freeMemory + fresh.blocks.spans.charged
        doAssert used.scratch.release(used.budget) == j2Ok
        doAssert used.blocks.release(used.budget) == j2Ok
        doAssert used.budget.freeMemory == budgetOf().freeMemory

proc testReleaseAllOrNothing() =
  # A budget that has less charged than all precincts hold keeps what it has, and so do they.
  let tile = Several.tile(Several.filled(1, 2).write(2).data, 1, 2)
  var reader = Reader(budget: budgetOf())
  doAssert reader.read(tile).status == j2Ok
  doAssert reader.blocks.release(reader.budget) == j2Ok
  let held = budgetOf().freeMemory - reader.budget.freeMemory
  var other = budgetOf()
  doAssert other.charge(costMemory, held - 1) == j2Ok
  let free = other.freeMemory
  doAssert reader.scratch.release(other) == j2InvalidRequest and other.freeMemory == free
  doAssert reader.scratch.release(reader.budget) == j2Ok
  doAssert reader.budget.freeMemory == budgetOf().freeMemory

proc testMemoryThatEnds() =
  # Whatever step the memory ends at, the storage can be released afterwards, and no block is
  # listed whose bytes had no room.
  let
    tile = Small.tile(Small.filled(1, 2).write(2).data, 1, 2)
    enough = 2 * tile.countedMemory
  var refused = 0
  for memory in countup(0'i64, enough, 56):
    var reader = Reader(budget: budgetOf(memory = memory))
    let status = reader.read(tile).status
    doAssert status in {j2Ok, j2LimitReached}
    refused += int(status == j2LimitReached)
    doAssert reader.blocks.pieces.allIt(it.passes > 0), "A block without a pass"
    doAssert reader.scratch.release(reader.budget) == j2Ok
    doAssert reader.blocks.release(reader.budget) == j2Ok
    doAssert reader.budget.freeMemory == memory
  doAssert refused > 10 and refused * 56 < enough

proc testManyEmptyLayers() =
  # The least that a packet costs is its byte, a unit of work for that and one for its place in
  # the order. So the bytes bound the walk, whatever number of layers the header claims.
  const Layers = 65_535
  let
    layout = layoutOf(rect(0, 0, 16, 16), [(15, 15), (15, 15)])
    packets = 2 * Layers
  for there in [0, 1, 1000, packets - 1, packets]:
    let tile = layout.tile(newSeq[byte](there), 1, Layers)
    var budget = budgetOf(work = 2 * there + 10, memory = tile.countedMemory)
    let got = tile.read(budget)
    doAssert got.status == (if there == packets: j2Ok else: j2CutData), $there
    doAssert got.past == there and got.blocks.list.len == 0
  # The last of them brings a block: its header tells of all the layers before.
  let
    layout1 = layoutOf(rect(0, 0, 8, 8), [(15, 15)], 6)
    late =
      newSeq[byte](Layers - 1) & packed("1" & repeat('0', Layers - 1) & "1 1 0 0 001") &
      @[0xFF'u8]
    got = layout1.tile(late, 1, Layers).read()
  doAssert got.status == j2Ok and got.past == late.len
  doAssert got.blocks.pieces.mapIt(it.spans) == @[@[span(late.len - 1, 1)]]

proc testClaims() =
  # A few bytes that claim many precincts end at the caller's limits before anything is made.
  let one = J2kOptions(region: J2kRect(width: 1, height: 1))
  for (side, precinct) in [
    (1'i64 shl 14, 1), (1'i64 shl 32 - 2, 1), (1'i64 shl 32 - 2, 15)
  ]:
    let
      layout =
        layoutOf(rect(0, 0, side, side), [(precinct, precinct), (precinct, precinct)])
      tile = layout.tile(@[0x00'u8, 0x00], 1, 2, one)
      single = layout.tile(@[0x00'u8, 0x00], 1, 1, one)
    var
      bytes = 0'i64
      feature: J2kFeature
      budget = budgetOf(memory = DefaultMaxBytes, work = 1000)
    let status = packetMemory(tile.components, bytes, feature)
    doAssert status == j2LimitReached or bytes > DefaultMaxBytes, $side & ": " & $bytes
    doAssert tile.read(budget).status == j2LimitReached
    if precinct == 1:
      doAssert single.countedMemory < 4096, "One layer takes one precinct"
      budget = budgetOf(memory = 4096, work = 1000)
      doAssert single.read(budget).status == j2CutData

proc testCountsBeyondInt64() =
  # Counts that no memory can hold are a matter of the limits, however they come about.
  let one = J2kOptions(region: J2kRect(width: 1, height: 1))
  for (side, layers, options) in [
    (1'i64 shl 32 - 2, 2, one), # The states of one resolution pass an int64.
    (250_000_000'i64, 2, one), # Those of two together do.
    (1'i64 shl 27, 2, one), # They fit, but leave no room for the other counts.
    (1'i64 shl 18, 1, J2kOptions()), # 2^32 blocks, one more than an entry can name.
  ]:
    let
      layout =
        if layers == 1:
          layoutOf(rect(0, 0, side, side), [(15, 15)])
        else:
          layoutOf(rect(0, 0, side, side), [(1, 1), (1, 1)])
      tile = layout.tile(@[0x00'u8], 1, layers, options)
    var
      bytes = -1'i64
      feature: J2kFeature
      budget = budgetOf(memory = high(int64), work = high(int64))
    doAssert packetMemory(tile.components, bytes, feature) == j2LimitReached, $side
    doAssert bytes == -1 and tile.read(budget).status == j2LimitReached, $side
  let most = layoutOf(rect(0, 0, 1 shl 17, 1 shl 17), [(15, 15)])
  doAssert most.tile(@[], 1, 1).countedMemory > 1'i64 shl 36

proc testWorkOfPrecincts() =
  # The states of a tile's precincts are paid for although no packet comes.
  let layout = layoutOf(rect(0, 0, 64, 64), [(1, 1)])
  for (work, status) in [(1023, j2LimitReached), (1100, j2CutData)]:
    var budget = budgetOf(work = work)
    doAssert layout.tile(@[], 1, 2).read(budget).status == status, $work

proc testUnevenLayers() =
  # Every component has the layers of the tile (T.800 A.6.1), at least one.
  for (first, last) in [(1, 2), (2, 1), (3, 2), (0, 0)]:
    var tile = Small.tile(@[0x00'u8], 2, 1)
    tile.components[0].style.packets.layers = uint16(first)
    tile.components[1].style.packets.layers = uint16(last)
    doAssert tile.read().status == j2InvalidRequest, $first & " and " & $last

# The reference pictures.

const Pictures = [
  ("rgb53layers.jp2", 0),
  ("rgb53layers.jp2", 1),
  ("rgb53lrcp.jp2", 0),
  ("rgb97layers.jp2", 0),
  ("rgb97layers.jp2", 1),
  ("rgb97lrcp.jp2", 0),
  ("mixed53.j2k", 0),
  ("mixed53sub.j2k", 0),
  ("rgb53tpl.j2k", 0),
  ("rgb53onetpl.j2k", 0),
  ("rgb53onetpr.j2k", 0),
] ## Those of several layers and nothing else that is not built, at each reduction.

proc testPicturesFound() =
  # No picture of several layers that can be read is missing above. tpacketpictures.nim holds
  # each of them to the end of its tiles.
  var seen: seq[string]
  for r in references():
    if r.file notin seen:
      seen.add r.file
      let tiles = tilesOf(r.fileBytes, name = r.file).tiles
      if tiles.len > 0 and tiles[0].components[0].style.packets.layers > 1 and
          tiles[0].read().status == j2Ok:
        doAssert Pictures.anyIt(it[0] == r.file), r.file

proc testSamples() =
  for (file, reduction) in Pictures:
    let
      r = reference(file, reduction)
      tiles = tilesOf(r.fileBytes, J2kOptions(reduce: reduction)).tiles
    doAssert tiles[0].components[0].style.packets.layers > 1
    let verdict = sameSamples(r.pictureOf(tiles), r)
    doAssert verdict.same, verdict.why

proc testPrefixesOfAPicture() =
  # Every span that starts before the end is there, with the bytes that are.
  let
    whole = opened(reference("rgb53layers.jp2", 0).fileBytes)
    all = whole.read().blocks.pieces
  doAssert whole.components[0].style.packets.layers == 3
  var cut = whole
  for length in 0'i64 ..< whole.span.len:
    cut.span.len = length
    let
      got = cut.read()
      past = whole.span.offset + length
      kept = got.blocks.pieces
    doAssert got.status == j2CutData and kept.len <= all.len
    for i, piece in all:
      var want = piece
      want.spans = @[]
      for part in piece.spans:
        if part.offset < past:
          want.spans.add span(part.offset, min(part.len, past - part.offset))
      if i < kept.len:
        doAssert kept[i].passes <= piece.passes
        want.passes = kept[i].passes
        doAssert kept[i] == want, "Block " & $i & " of the first " & $length & " bytes"
      else:
        doAssert want.spans.len == 0,
          "Block " & $i & " lacks from " & $length & " bytes"

func distance(a, b: seq[byte]): int =
  ## The sum of the squares.
  for i in 0 ..< a.len:
    result += (int(a[i]) - int(b[i])) ^ 2

proc testNearerWithEveryResolution() =
  # Whatever whole packets bring takes the picture nearer to the whole one, or no further from
  # it than a rounding: a unit of one sample in four. That is looked at when all three
  # components have a resolution, for colours mix them. A cut inside a block is left out: the
  # block decoder then makes up the bytes that its passes lack.
  for file in ["rgb53layers.jp2", "rgb97layers.jp2"]:
    let
      r = reference(file, 0)
      tiles = tilesOf(r.fileBytes).tiles
      whole = r.pictureOf(tiles)
    var
      ends = @[0'i64]
      cut = tiles[0]
    while ends[^1] < tiles[0].span.len:
      # The next packet ends where the reader first says so.
      var
        short = ends[^1]
        enough = tiles[0].span.len
      while enough - short > 1:
        let middle = (short + enough) div 2
        cut.span.len = middle
        if cut.read().past - cut.span.offset > ends[^1]:
          enough = middle
        else:
          short = middle
      ends.add enough
    # Six resolutions of three components in three layers.
    doAssert ends.len == 1 + 6 * 3 * 3, file & ": " & $ends.len
    let first = distance(r.pictureOf(tiles, 0), whole)
    var last = first
    for i in countup(3, ends.high, 3):
      let far = distance(r.pictureOf(tiles, ends[i]), whole)
      doAssert far <= last + whole.len div 4,
        file & ", " & $ends[i] & " bytes: " & $far & " after " & $last
      last = far
    doAssert first > 1_000_000 and last == 0, file & ": " & $first & " to " & $last

testWorkedExample()
testLateFirstLayers()
testBlockThatIsIn()
testTooManyPasses()
testMadePictures()
testPartsOfMadePictures()
testPrefixes()
testDamage()
testCountIsEnough()
testUsedAgain()
testReleaseAllOrNothing()
testMemoryThatEnds()
testManyEmptyLayers()
testClaims()
testCountsBeyondInt64()
testWorkOfPrecincts()
testUnevenLayers()
testPicturesFound()
testSamples()
testPrefixesOfAPicture()
testNearerWithEveryResolution()
