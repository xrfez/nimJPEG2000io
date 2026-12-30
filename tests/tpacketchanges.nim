## Checks the packets of tiles that change their order (POC, T.800 B.12.2 and B.12.3): the walk
## over the volumes against the plain loops of changedorders.nim, the packets of a picture put in
## other orders here, whole pictures with a POC in the main header and in those of tile-parts, and
## what the walk costs. tchanges.nim reads the segments, and tchangeprefixes.nim cuts a picture at
## every byte.
## Each of these was taken out or changed alone, and a test here failed. In packetwalk.nim: the look
## whether a packet is the next of its precinct, the end when all came, the question asked while
## packets are passed over, and the work for a volume, for its copy and for the next layers. In
## packetcounts.nim: the check that the changes are those the style asks for, the bound on the
## precincts and the checked step of their sum, and all resolutions in the tables and among the
## states. In packets.nim: the look whether packets are missing, whether bytes are left, also in a
## later part, and one state for all precincts of a tile with one layer. In positionorder.nim: the
## bounds held to the tile. In order.nim: the order of the volume.

import std/[algorithm, assertions, math, random, sequtils]
import nimJPEG2000io
import
  nimJPEG2000io/
    [budget, coding, grid, layout, order, packetcounts, packets, packetwalk, types]
import changedorders, packetstreams
from packetwriter import rect
from partstreams import left
import decoding except stream

const
  AllLayers = 65535
  AllComponents = 16384
  AllResolutions = 33
  Everything: Volume = (0, 0, AllLayers, AllResolutions, AllComponents, progLrcp)

func with(v: Volume, order: ProgressionOrder): Volume =
  result = v
  result.order = order

func limited(rs = 0, cs = 0, lye = 2, re = 3, ce = 3, order = progLrcp): Volume =
  (rs, cs, lye, re, ce, order)

const Sequences = [
  # Two volumes parted by layers, by resolutions and by components.
  @[limited(lye = 1, order = progRlcp), limited(order = progCprl)],
  @[limited(re = 1, order = progPcrl), limited(rs = 1, order = progRpcl)],
  @[limited(ce = 1), limited(cs = 1, order = progRlcp)],
  # Overlapping, one inside the next, and one again.
  @[
    limited(cs = 1, re = 2, order = progCprl),
    limited(lye = 1, ce = 2, order = progRpcl),
    limited(rs = 1, order = progPcrl),
    limited(),
  ],
  @[
    limited(lye = 1, re = 1, ce = 1),
    limited(re = 2, ce = 2, order = progRpcl),
    limited(order = progRlcp),
  ],
  @[limited(lye = 1), limited(lye = 1), limited(lye = 1), limited()],
  # The last one is not used up, and more are told than needed.
  @[limited(rs = 1), limited(order = progPcrl)],
  @[limited(order = progCprl), limited(), limited(lye = 1, order = progRpcl)],
  # Beyond the tile, partly and wholly.
  @[
    limited(rs = 3, re = 33),
    limited(cs = 3, ce = 256, order = progPcrl),
    limited(rs = 1, cs = 2, lye = AllLayers, re = 33, ce = 256, order = progCprl),
    Everything.with(progRpcl),
  ],
]

func sorted(contents: seq[(Piece, seq[byte])]): seq[(Piece, seq[byte])] =
  ## The list of blocks follows the packets, whose order is not that of the picture.
  contents.sorted(
    proc(a, b: (Piece, seq[byte])): int =
      cmp(
        (a[0].component, a[0].resolution, a[0].band, a[0].bounds.y0, a[0].bounds.x0),
        (b[0].component, b[0].resolution, b[0].band, b[0].bounds.y0, b[0].bounds.x0),
      )
  )

func hasAll(source: Source, volumes: openArray[Volume], layers: int): bool =
  source.packetsIn(volumes, layers).foldl(a + b.len, 0) ==
    source.packetsIn([Everything], layers)[0].len

proc check(source: Source, volumes: openArray[Volume], name: string) =
  ## Reads the packets in this order, of both layers and of the first alone.
  for layers in 1 .. Layers:
    let
      message = name & ", layers " & $layers
      plain = source.reordered([Everything], layers)
      want = plain.read()
      tile = source.reordered(volumes, layers)
      got = tile.read()
    doAssert source.hasAll(volumes, layers), message
    doAssert want.status == j2Ok and want.blocks.list.len > 40, message
    doAssert got.status == j2Ok, message & ": " & $got.status
    doAssert got.past == tile.data.len, message & " to its end"
    doAssert tile.contents(got).sorted == plain.contents(want).sorted, message

proc testVolumes(source: Source) =
  doAssert source.reordered([Whole]).data ==
    source.tile.data[
      int(source.tile.span.offset) ..<
        int(source.tile.span.offset + source.tile.span.len)
    ]
  for i, volumes in Sequences:
    source.check(volumes, "sequence " & $i)
  # Each order behind each one, with a first volume that ends inside every dimension.
  for first in Orders:
    source.check([Everything.with(first)], $first)
    for second in Orders:
      let part = limited(lye = 1, re = 2, ce = 2, order = first)
      source.check([part, Everything.with(second)], $first & ", " & $second)

proc testEarlyEnd(source: Source) =
  # The volumes end before all packets came. What they bring is there, and more bytes are not
  # those of any packet that the headers tell of.
  for volumes in [@[limited(lye = 1)], @[limited(re = 2), limited(ce = 1)]]:
    let tile = source.reordered(volumes)
    doAssert not source.hasAll(volumes, Layers)
    let got = tile.read()
    doAssert got.status == j2Ok and got.past == tile.data.len, $got.status
    var more = tile
    more.spans.add span(tile.data.len, 0)
    doAssert more.read().status == j2Ok, "an empty part"
    more.data.add 0
    for spans in [
      @[span(0, more.data.len)],
      @[span(0, tile.data.len), span(tile.data.len, 0), span(tile.data.len, 1)],
    ]:
      more.spans = spans
      let longer = more.read()
      doAssert longer.status == j2BadPacket and longer.past == got.past, $longer.status
      doAssert longer.blocks.pieces == got.blocks.pieces
  # Behind all packets of the tile bytes count for nothing, as without changes.
  var whole = source.reordered([limited(), limited()])
  whole.data.add 0
  inc whole.spans[0].len
  let got = whole.read()
  doAssert got.status == j2Ok and got.past == whole.data.len - 1

proc component(tile: Rect, grid: Grid, layers: int): TileComponent =
  let
    canvas = Canvas(
      image: tile,
      tileX: tile.x0,
      tileY: tile.y0,
      tileWidth: tile.x1 - tile.x0,
      tileHeight: tile.y1 - tile.y0,
      components: @[Component(dx: grid.dx, dy: grid.dy, precision: 8)],
    )
    styles = CodingSet(
      main: CodingHeader(
        hasCod: true,
        cod: Cod(
          coding: CodingParams(
            levels: grid.levels,
            wavelet: wave53,
            blockWidth: 2,
            blockHeight: 2,
            precincts: grid.precincts,
          ),
          packets: PacketStyle(layers: uint16(layers)),
        ),
        hasQuant: true,
        quant: Quantisation(kind: quantNone, count: 1 + 3 * grid.levels),
        changes: @[OrderChange()],
      )
    )
  var
    budget = budgetOf()
    feature: J2kFeature
  # One sample is wanted, so that a large tile has no long list of blocks.
  doAssert Plan(
    region: rect(tile.x0, tile.y0, tile.x0 + 1, tile.y0 + 1),
    output: rect(tile.x0, tile.y0, tile.x0 + 1, tile.y0 + 1),
    pixelSpacing: 1,
  ).tileComponent(canvas, styles, 0, 0, budget, result, feature) == j2Ok

proc testWalks() =
  # Tiles and volumes of all shapes. Components can lack resolutions that others have.
  var
    rng = initRand(77_001)
    unlike, incomplete, unused = 0
  for trial in 0 ..< 3000:
    let
      (x, y) = (rng.rand(20), rng.rand(20))
      tile = rect(x, y, x + rng.rand(1 .. 9), y + rng.rand(1 .. 9))
      layers = rng.rand(1 .. 3)
    var
      grids: seq[Grid]
      components: seq[TileComponent]
      volumes: seq[Volume]
    for _ in 1 .. rng.rand(1 .. 3):
      var grid = Grid(dx: rng.rand(1 .. 3), dy: rng.rand(1 .. 3), levels: rng.rand(3))
      for r in 0 .. grid.levels:
        for size in [addr grid.precincts[r].x, addr grid.precincts[r].y]:
          size[] = uint8(rng.rand(int(r > 0) .. 3))
      grids.add grid
      components.add component(tile, grid, layers)
    for _ in 1 .. rng.rand(1 .. 6):
      let (rs, cs) = (rng.rand(4), rng.rand(2))
      volumes.add (
        rs,
        cs,
        rng.rand(1 .. 4),
        rng.rand(rs + 1 .. 5),
        rng.rand(cs + 1 .. 4),
        rng.sample(Orders),
      )
    let
      want = volumesOf(tile, grids, layers, volumes)
      all = volumesOf(tile, grids, layers, [Everything])[0].len
    var
      walk: Walk
      budget = budgetOf()
      questions: Questions
      key: PacketKey
      done = false
    doAssert startWalk(components, volumes.map(change), budget, questions, walk) == j2Ok
    for v, keys in want:
      for wanted in keys:
        doAssert walk.next(budget, questions, key, done) == j2Ok and not done
        let got: Key =
          (int(key.layer), int(key.resolution), int(key.component), int(key.precinct))
        doAssert got == wanted, $trial & ", volume " & $v & ": " & $got & $wanted
    doAssert walk.next(budget, questions, key, done) == j2Ok and done, $trial
    let given = want.foldl(a + b.len, 0)
    doAssert walk.lacksPackets == (given < all), $trial
    unlike += int(grids.anyIt(it.levels != grids[0].levels))
    incomplete += int(given < all)
    unused += int(given == all and want[^1].len == 0)
  doAssert unlike > 500 and incomplete > 500 and unused > 200,
    $(unlike, incomplete, unused)

func poc(volumes: openArray[Volume]): string =
  result = "\xFF\x5F" & be(2 + 7 * volumes.len, 2)
  for v in volumes:
    result.add char(v.rs) & char(v.cs) & be(v.lye, 2)
    result.add char(v.re) & char(v.ce mod 256) & char(ord(v.order))

func joined(packets: openArray[seq[byte]]): string =
  for packet in packets:
    for value in packet:
      result.add char(value)

func byteVolumes(volumes: openArray[Volume]): seq[Volume] =
  ## With numbers of components that a byte holds. A zero stands for 256.
  for v in volumes:
    result.add v
    result[^1].ce = min(v.ce, 256)

proc testPictures(sources: seq[Source]) =
  let
    plain = tiled(Picture)
    data = plain.toBytes
    requests = [
      J2kOptions(),
      J2kOptions(reduce: 1),
      J2kOptions(reduce: 2),
      J2kOptions(reduce: 1, region: J2kRect(x: 30, y: 9, width: 29, height: 40)),
      J2kOptions(region: J2kRect(x: 7, y: 5, width: 3, height: 2)),
    ]
    wants = requests.mapIt(data.decode(it))
  doAssert plain.parts.len == sources.len and wants.allIt(it.r.ok)
  for i, sequence in Sequences:
    let volumes = sequence.byteVolumes
    # A POC of the main header for all tiles, and one of its own for each tile, which beats it.
    for ofTiles in [false, true]:
      var picture = plain
      picture.lead.add poc(
        if ofTiles:
          @[limited(re = 1)]
        else:
          volumes
      )
      for t, part in picture.parts.mpairs:
        if ofTiles:
          part.header = poc(volumes)
        part.packets = sources[t].packetsIn(volumes).concat.joined
      let changed = picture.toBytes
      for r, options in requests:
        let got = changed.decode(options)
        doAssert peekJ2k(changed, options).ok and got.r.ok, got.r.describe
        doAssert got.pixels == wants[r].pixels, "sequence " & $i & ", " & $ofTiles

proc testTileParts(sources: seq[Source]) =
  # The first tile in three parts. A volume ends inside a part and another goes over the seam;
  # the header of the second part brings the volumes that its packets come to.
  let
    plain = tiled(Picture)
    want = plain.toBytes.decode
    volumes = @[
      limited(lye = 1, order = progCprl),
      limited(re = 2, order = progPcrl),
      limited(order = progRlcp),
    ]
    packets = sources[0].packetsIn(volumes)
    all = packets.concat
    first = packets[0].len
  doAssert packets.allIt(it.len > 6)
  for (cut, second) in [
    (first, first + 3),
    (first - 2, first + packets[1].len + 1),
    (first + 2, all.len),
    (0, first),
  ]:
    # A volume has to be told no later than its first packet (T.800 A.6.6).
    let told = if cut > first: 2 else: 1
    var picture = plain
    picture.parts = @[
      TilePart(
        count: 3, header: poc(volumes[0 ..< told]), packets: all[0 ..< cut].joined
      ),
      TilePart(
        number: 1,
        count: 3,
        header: poc(volumes[told .. ^1]),
        packets: all[cut ..< second].joined,
      ),
      TilePart(number: 2, count: 3, packets: all[second .. ^1].joined),
    ]
    picture.parts.add plain.parts[1 .. ^1]
    let got = picture.toBytes.decode
    doAssert got.r.ok and got.pixels == want.pixels, $cut & ": " & got.r.describe
  # The volumes end with the first layer. Bytes behind that change the status alone.
  var short = plain
  let layered = sources[0].packetsIn([limited(lye = 1), limited()])
  short.parts[0].header = poc([limited(lye = 1)])
  short.parts[0].packets = layered[0].joined
  let ended = short.toBytes.decode
  doAssert ended.r.ok and ended.pixels != want.pixels, ended.r.describe
  short.parts[0].packets = layered.concat.joined
  let longer = short.toBytes.decode
  doAssert longer.r.status == j2BadPacket and longer.pixels == ended.pixels

proc testMarkers(source: Source) =
  # The number of an SOP counts on from volume to volume.
  for volumes in Sequences:
    var tile = source.tile.changed(volumes)
    for tc in tile.components.mitems:
      tc.style.packets.sop = true
    for i, packet in source.packetsIn(volumes).concat:
      tile.data.add @[0xFF'u8, 0x91, 0, 4, 0, uint8(i)] & packet
    tile.spans = @[span(0, tile.data.len)]
    let got = tile.read()
    doAssert got.status == j2Ok and got.past == tile.data.len

proc least(isEnough: proc(limit: int64): bool): int64 =
  var past = 1'i64 shl 40
  while result < past:
    let half = (result + past) div 2
    if isEnough(half):
      past = half
    else:
      result = half + 1

proc testMemory(source: Source) =
  # Empty packets build no states, so reading takes the list, the tables and the records of the
  # states' precincts, and no byte less is enough.
  let plain = source.tile.components
  for (volumes, tables) in [
    (@[limited(lye = 1), limited(order = progRlcp)], 9 * 16 + 47 * 2 + 2 * 10),
    (@[limited(order = progCprl)], 9 * 104 + 47 * 2 + 10),
  ]:
    for layers in 1 .. Layers:
      var
        tile = source.tile.changed(volumes, layers)
        counts: PacketCounts
        bytes = 0'i64
        feature: J2kFeature
      doAssert plain.len == 3
      tile.data = newSeq[byte](47 * layers)
      tile.spans = @[span(0, tile.data.len)]
      doAssert countPackets(tile.components, counts, feature, tile.changes) == j2Ok
      doAssert packetMemory(tile.components, bytes, feature, tile.changes) == j2Ok
      doAssert counts.table == tables, $counts.table
      doAssert bytes == counts.states + counts.list + counts.table
      let
        records = counts.precincts * sizeof(PrecinctState)
        needed = least(
          proc(limit: int64): bool =
            var budget = budgetOf(memory = limit)
            tile.read(budget).status == j2Ok
        )
      doAssert needed == records + counts.list + counts.table, $needed

  # A smaller size reads the same packets, so its states are the same too.
  var
    tile = source.tile.changed([limited()], 1)
    whole, reduced: PacketCounts
    feature: J2kFeature
  doAssert countPackets(tile.components, whole, feature, tile.changes) == j2Ok
  for tc in tile.components.mitems:
    tc.resolution = 0
  doAssert countPackets(tile.components, reduced, feature, tile.changes) == j2Ok
  doAssert reduced.states == whole.states and reduced.table == whole.table

proc testUncountable() =
  # More precincts than can have a next layer each, in one component and in two together.
  const Side = 3_037_000_499'i64 # Its square is just within int64.
  let tile = rect(0, 0, Side, Side)
  var feature: J2kFeature
  for spacings in [@[1], @[8, 1], @[1, 8]]:
    var components: seq[TileComponent]
    for spacing in spacings:
      components.add component(tile, Grid(dx: spacing, dy: spacing), 1)
    var bytes = -1'i64
    doAssert packetMemory(components, bytes, feature, [change(Everything)]) ==
      j2LimitReached and bytes == -1
  let one = @[component(tile, Grid(dx: 64, dy: 64), 1)]
  var bytes = 0'i64
  doAssert packetMemory(one, bytes, feature, [change(Everything)]) == j2Ok
  doAssert bytes > 2 * (Side div 64) ^ 2

proc testChangesLeftOut(source: Source) =
  # A caller that forgets the changes, or gives some to a tile without, reads no packet.
  var
    forgotten = source.reordered([Everything])
    invented = source.reordered([Everything])
  forgotten.changes = @[]
  for tc in invented.components.mitems:
    tc.style.hasChanges = false
  for tile in [forgotten, invented]:
    let got = tile.read()
    doAssert got.status == j2InvalidRequest and got.blocks.list.len == 0

proc read(
    tile: Tile, work: int64, stop: StopAsked = nil
): tuple[status: J2kStatus, past, used: int64] =
  var
    budget = budgetOf(work = work)
    scratch: PacketScratch
    blocks: TileBlocks
    past: PacketPlace
    feature: J2kFeature
  result.status = readPackets(
    tile.data, tile.spans, tile.components, stop, budget, scratch, blocks, past,
    feature, tile.changes,
  )
  result.past = past.offset
  result.used = work - budget.left(costWork, work)

proc testVolumesInVain(source: Source) =
  # Thousands of volumes that give nothing before the last one: each packet passed over takes
  # work, and so does a volume without any.
  const Times = 40_000
  for (vain, units) in [
    (limited(lye = 1), 47), # The packets of a layer.
    (limited(lye = 1, order = progRpcl), 47),
    (limited(rs = 3, re = 33), 5),
    (limited(cs = 3, ce = 256, order = progCprl), 5),
  ]:
    let
      volumes = @[limited(lye = 1)] & newSeqWith(Times, vain) & @[limited()]
      packets = source.packetsIn([limited(lye = 1), limited()])
    var tile = source.tile.changed(volumes)
    for packet in packets.concat:
      tile.data.add packet
    tile.spans = @[span(0, tile.data.len)]
    let
      first = packets[0].foldl(a + b.len, 0)
      name = $vain
      whole = tile.read(1'i64 shl 40)
      needed = whole.used
    doAssert whole.status == j2Ok and needed > Times * units, name & ": " & $needed
    # A budget that ends among them leaves the first layer.
    let half = tile.read(needed div 2)
    doAssert (half.status, half.past) == (j2LimitReached, int64(first)), name
    # A question comes every 2^20 units, and the first yes ends the walk.
    let due = int(needed div WorkPerQuestion)
    var asked = 0
    let count: StopAsked = proc(): bool =
      inc asked
    doAssert tile.read(needed, count).status == j2Ok
    if units > 5:
      doAssert asked in due - 1 .. due and asked > 0, name & ": " & $asked
      asked = 0
      let stop: StopAsked = proc(): bool =
        inc asked
        true
      let stopped = tile.read(needed, stop)
      doAssert (stopped.status, stopped.past) == (j2Stopped, int64(first)), name
      doAssert asked == 1 and stopped.used < WorkPerQuestion + 1000, $stopped.used
  # When all packets came the volumes left are not looked at any more.
  let volumes = @[limited()] & newSeqWith(Times, limited())
  var tile = source.reordered([limited()])
  tile.changes = volumes.map(change)
  let got = tile.read(1'i64 shl 40)
  doAssert got.status == j2Ok and got.used < 2 * Times, $got.used

proc testManyPrecincts() =
  # Each next layer is paid for before the first packet.
  const Side = 1024
  var tile = Tile(
    components: @[component(rect(0, 0, Side, Side), Grid(dx: 1, dy: 1), 1)],
    changes: @[change(Everything)],
  )
  doAssert tile.read(Side * Side).status == j2LimitReached
  let got = tile.read(1'i64 shl 40)
  doAssert got.status == j2CutData and got.used > Side * Side, $got.used

proc main() =
  let sources = sources()
  testWalks()
  testVolumes(sources[0])
  testVolumes(sources[3])
  testEarlyEnd(sources[0])
  testPictures(sources)
  testTileParts(sources)
  testMarkers(sources[0])
  testMemory(sources[0])
  testUncountable()
  testChangesLeftOut(sources[0])
  testVolumesInVain(sources[0])
  testManyPrecincts()

main()
