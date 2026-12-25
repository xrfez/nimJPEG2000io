## Checks what reading the packets of a tile costs: the memory counted and charged, and the
## work. `packetMemory` of packetcounts.nim and `readPackets` of packets.nim. Without
## packets.nim the import fails. Each of these was taken out alone, of packets.nim or of
## packetcounts.nim for the counts, and a test here failed: every charge of memory, its release
## and the work of a precinct; the release before storage is built, the clearing of either tree
## and of the states. Also: the walk left unbounded at a reduced size, and `packetMemory`
## counting the precincts of the resolutions that are not read. Also: the list left out of the
## count or counted for one precinct alone; either term of the check for another budget, and
## that check in either `release`; the bytes of the spans left out of the check before a tile;
## keeping a larger scratch, or a list of another size, for the next tile; using the trees of a
## precinct again for one of as many blocks in other rows and columns; and keeping what a failed
## build had allocated. Also: trees made although the root includes nothing, or the header byte
## of such a root not charged; and each of the three checks on the number of blocks that are
## wanted.
## And of when `stop` is asked, each alone: the question while the trees are made, while the
## states of the blocks or of the precincts are, with none for few precincts, after a block,
## after a packet and in its body; after each 65,536 packets; a question due by work asked once
## when the packets make one due too; the end of the clearing after a stop; the work that is
## postponed; the memory of a tree or of the precincts given back after a stop, and those
## dropped; and the callback forgotten after the call.

import std/[assertions, strutils]
import
  nimJPEG2000io/[budget, coding, grid, layout, packets, segments, source, tables, types]
from packetstreams import Tile, budgetOf, limitsOf, span, inOnePart
from packetwriter import packed, rect

const Ample = 1'i64 shl 40

proc planned(
    canvas: Canvas, styles: CodingSet, options = J2kOptions(), tile = 0'i64
): seq[TileComponent] =
  var
    budget = budgetOf()
    plan: Plan
    feature: J2kFeature
  # Several tiles are refused, but the plan is made, and answers for each of them.
  doAssert plan(canvas, styles, options, limitsOf(options), budget, plan, feature) ==
    j2Ok or feature == j2fMultipleTiles
  for c in 0 ..< canvas.components.len:
    var tc: TileComponent
    doAssert plan.tileComponent(canvas, styles, tile, c, budget, tc, feature) == j2Ok
    result.add tc

func body(length: int): seq[byte] =
  newSeq[byte](length)

proc tile(
    data: seq[byte],
    width = 8'i64,
    height = 8'i64,
    levels = 0,
    blockSize = 6'u8,
    planes = 37,
    components = 1,
    precinct = 15'u8,
    options = J2kOptions(),
): Tile =
  ## A tile of the given shape whose bands all have `planes` bit-planes.
  var
    canvas =
      Canvas(image: rect(0, 0, width, height), tileWidth: width, tileHeight: height)
    params = CodingParams(
      levels: levels, blockWidth: blockSize, blockHeight: blockSize, wavelet: wave53
    )
    quant = Quantisation(kind: quantNone, guardBits: 7, count: 1 + 3 * levels)
  for _ in 0 ..< components:
    canvas.components.add Component(dx: 1, dy: 1, precision: 8)
  for r in 0 .. levels:
    params.precincts[r] = Precinct(x: precinct, y: precinct)
  for i in 0 ..< int(quant.count):
    quant.steps[i].exponent = int16(planes - 6) # T.800 E-2.
  let styles = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(packets: PacketStyle(layers: 1), coding: params),
      hasQuant: true,
      quant: quant,
    )
  )
  inOnePart(planned(canvas, styles, options), data)

proc read(tile: Tile, budget: var Budget): tuple[status: J2kStatus, past: int64] =
  var
    scratch: PacketScratch
    blocks: TileBlocks
    past = PacketPlace(offset: -1)
    feature: J2kFeature
  result.status = readPackets(
    tile.data, tile.spans, tile.components, nil, budget, scratch, blocks, past, feature
  )
  result.past = past.offset

const
  # The first packet of T.800 Table B.5: 3 by 2 blocks, of which it includes the first two.
  TableB5 = "1 111 000111 1100 0 0100 1 01 10 10 00100 0 0 0"
  TableB5Bytes = 5

proc countedMemory(stream: Tile): int64 =
  var feature: J2kFeature
  doAssert packetMemory(stream.components, result, feature) == j2Ok

proc freeMemory(budget: Budget): int64 =
  ## The largest charge the budget still takes.
  for shift in countdown(40, 0):
    var probe = budget
    if probe.charge(costMemory, result + (1'i64 shl shift)) == j2Ok:
      result += 1'i64 shl shift

proc unused(budget: var Budget, memory: int64): bool =
  ## Whether all of the budget's memory is free.
  result = budget.charge(costMemory, memory) == j2Ok
  if result:
    doAssert budget.releaseMemory(memory) == j2Ok

const NothingIncluded = "1 1 0000"
  ## A header that builds the trees of a band of 4 by 4 blocks and includes none: the root says
  ## that one is, and each of the four nodes below it that none is.

proc testMemory() =
  # Precincts of several shapes, of which the largest has a header that needs the trees of all
  # its bands: 13 by 4 blocks each, so two nodes below the root.
  let
    data = @[0x00'u8, 0x00, 0x00] & packed("1 100 100 100")
    stream = tile(data, width = 400, height = 100, levels = 3, blockSize = 4)
    exact = stream.countedMemory
  var budget = budgetOf(memory = exact)
  doAssert stream.read(budget).status == j2Ok, "The count is enough"
  budget = budgetOf(memory = exact - 1)
  doAssert stream.read(budget).status == j2LimitReached, "The count is not too much"

  # A second tile takes no more, and the release gives everything back.
  budget = budgetOf()
  var
    scratch: PacketScratch
    blocks: TileBlocks
    past: PacketPlace
    feature: J2kFeature
  let two = tile(packed(TableB5) & body(8), width = 192, height = 128)
  var left: int64
  for turn in 0 .. 40:
    doAssert readPackets(
      two.data, two.spans, two.components, nil, budget, scratch, blocks, past, feature
    ) == j2Ok
    doAssert blocks.list.len == 2, "Every tile starts with an empty list"
    if turn == 0:
      left = budget.freeMemory
    doAssert budget.freeMemory == left,
      "Tile " & $turn & " takes no more than the first"
  doAssert not budget.unused(Ample)
  var other = budgetOf()
  doAssert scratch.release(other) == j2InvalidRequest and
    blocks.release(other) == j2InvalidRequest, "Another budget lacks the charge"
  doAssert scratch.release(budget) == j2Ok
  doAssert blocks.release(budget) == j2Ok
  doAssert budget.unused(Ample), "All charges are given back"

proc testRefusedMemory() =
  # Whatever step the memory ends at, the scratch can be used and released afterwards.
  let
    data = packed(TableB5) & body(8) & packed(TableB5) & body(8)
    stream = tile(data, width = 192, height = 128, components = 2)
  var
    refusals = 0
    status = j2LimitReached
  while status != j2Ok:
    let memory = int64(refusals) * 16
    var
      budget = budgetOf(memory = memory)
      scratch: PacketScratch
      blocks: TileBlocks
      past: PacketPlace
      feature: J2kFeature
    status = readPackets(
      stream.data, stream.spans, stream.components, nil, budget, scratch, blocks, past,
      feature,
    )
    doAssert status in {j2Ok, j2LimitReached}
    inc refusals
    doAssert scratch.release(budget) == j2Ok and blocks.release(budget) == j2Ok
    doAssert budget.unused(memory)
  doAssert int64(refusals) * 16 > stream.countedMemory

proc testManyBlocks() =
  # 100 blocks of a byte each: the spans grow past their first capacity, and the list keeps
  # their order.
  var
    header = "1"
    blocks = 0
  for y in 0 ..< 10:
    for x in 0 ..< 10:
      # Both trees say 1 at each node that is met for the first time.
      var levels = 1
      for shift in 1 .. 4:
        if x mod (1 shl shift) == 0 and y mod (1 shl shift) == 0:
          inc levels
      header.add repeat('1', 2 * levels) & "0 0 001"
      inc blocks
  let
    bits = packed(header)
    stream = tile(bits & body(blocks), width = 40, height = 40, blockSize = 2)
  var
    budget = budgetOf()
    scratch: PacketScratch
    kept: TileBlocks
    past: PacketPlace
    feature: J2kFeature
  doAssert readPackets(
    stream.data, stream.spans, stream.components, nil, budget, scratch, kept, past,
    feature,
  ) == j2Ok
  doAssert kept.list.len == 100
  for i, entry in kept.list:
    let (x, y) = (4 * (i mod 10), 4 * (i div 10))
    doAssert entry.bounds == rect(x, y, x + 4, y + 4)
    var spans: seq[Span]
    for part in kept.spans.spans(entry.spec):
      spans.add part
    doAssert spans == @[span(bits.len + i, 1)]
  doAssert scratch.release(budget) == j2Ok and kept.release(budget) == j2Ok
  doAssert budget.unused(Ample), "The storage it grew out of is given back"

proc leastWork(stream: Tile): int64 =
  while true:
    var budget = budgetOf(work = result)
    let status = stream.read(budget).status
    if status == j2Ok:
      break
    doAssert status == j2LimitReached
    inc result

proc testWork() =
  # 16 blocks have two trees of 21 nodes. Clearing them costs what building them does.
  let
    empty = tile(@[0x00'u8, 0x00], 16, 16, blockSize = 2, components = 2)
    once =
      tile(packed(NothingIncluded) & @[0x00'u8], 16, 16, blockSize = 2, components = 2)
    twice = tile(
      packed(NothingIncluded) & packed(NothingIncluded),
      16,
      16,
      blockSize = 2,
      components = 2,
    )
    steps = 16 * 3
      # The path of each block in the inclusion tree, which is always walked.
    first = once.leastWork - empty.leastWork
  doAssert first >= steps + 16 + 2 * 21,
    "A precinct is charged when it is built: " & $first
  doAssert twice.leastWork - once.leastWork == first, "and when it is used again"

proc testReducedSize() =
  # 256 by 256 samples in blocks of 16 and five levels, so a packet for each of six
  # resolutions. Each needs its trees and brings no byte: the bands of the first three have one
  # block, which is included, those above have more and leave them out.
  const
    Levels = 5
    OneBlock = "1 1 0 0 000"
    MoreBlocks = "1 0000"
  var
    data = packed("1" & OneBlock)
    ends = @[data.len] # Where the packet of each resolution ends.
  for r in 1 .. Levels:
    data.add packed("1" & repeat(if r < 3: OneBlock else: MoreBlocks, 3))
    ends.add data.len
  var full, last: tuple[memory, work: int64]
  for reduce in 0 .. Levels:
    let
      options = J2kOptions(reduce: reduce)
      stream = tile(data, 256, 256, Levels, blockSize = 4, options = options)
      wanted = ends[Levels - reduce]
      memory = stream.countedMemory
      work = stream.leastWork
    var budget = budgetOf()
    doAssert stream.read(budget) == (j2Ok, int64(wanted)), "Reduction " & $reduce
    budget = budgetOf(memory = memory)
    doAssert stream.read(budget).status == j2Ok
    budget = budgetOf(memory = memory - 1)
    doAssert stream.read(budget).status == j2LimitReached
    # A file that ends after the last wanted packet lacks nothing that is read.
    var cut = stream
    cut.span.len = wanted
    budget = budgetOf()
    doAssert cut.read(budget).status == j2Ok, "Cut after reduction " & $reduce
    cut.span.len = wanted - 1
    doAssert cut.read(budget).status == j2CutData
    if reduce == 0:
      full = (memory, work)
    else:
      doAssert memory < full.memory and memory <= last.memory,
        "Memory at reduction " & $reduce & ": " & $memory
      doAssert work < last.work, "Work at reduction " & $reduce & ": " & $work
    last = (memory, work)

proc spanBytes(): int64 =
  ## What the spans of a tile with a few blocks are charged.
  var
    budget = budgetOf()
    list: BlockSpans
    spec: BlockSpec
    feature: J2kFeature
  doAssert initBlock(4, 4, LL, 8, spec, feature) == j2Ok
  doAssert list.add(spec, 1, span(0, 1), budget) == j2Ok
  Ample - budget.freeMemory

proc testListIsCounted() =
  # Six blocks, of which the packet includes two. All are counted, the region's one alone too.
  let
    data = packed(TableB5) & body(8)
    stream = tile(data, width = 192, height = 128)
    one = J2kOptions(region: J2kRect(width: 1, height: 1))
    part = tile(data, width = 192, height = 128, options = one)
  doAssert stream.countedMemory - part.countedMemory == 5 * sizeof(TileBlock)
  # Each component has a block in LL and one in each band of resolution 1, and a row of the
  # packet order's table for each resolution.
  let
    single = tile(@[], levels = 1)
    double = tile(@[], levels = 1, components = 2)
  doAssert double.countedMemory - single.countedMemory ==
    4 * sizeof(TileBlock) + 2 * sizeof(int64)
  # The least limit that reads is the count and the spans.
  let least = stream.countedMemory + spanBytes()
  var budget = budgetOf(memory = least)
  doAssert stream.read(budget).status == j2Ok, "The count and the spans are enough"
  budget = budgetOf(memory = least - 1)
  doAssert stream.read(budget).status == j2LimitReached

type Reader = object ## Storage that is used again, and the budget it is charged to.
  budget: Budget
  scratch: PacketScratch
  blocks: TileBlocks

proc read(reader: var Reader, tile: Tile): J2kStatus =
  var
    past: PacketPlace
    feature: J2kFeature
  readPackets(
    tile.data, tile.spans, tile.components, nil, reader.budget, reader.scratch,
    reader.blocks, past, feature,
  )

proc held(reader: Reader): int64 =
  Ample - reader.budget.freeMemory

func places(blocks: TileBlocks): seq[(Rect, int64)] =
  ## Each block and where its bytes start.
  for kept in blocks.list:
    for part in blocks.spans.spans(kept.spec):
      result.add (kept.bounds, part.offset)

proc testStorageFollowsTheTile() =
  # A tile after a larger one holds what it would alone, also when its packets are empty and
  # build nothing.
  let
    data = packed(TableB5) & body(8)
    large = tile(data, width = 192, height = 128)
    small = tile(packed("1 1 1 0 0 001") & body(1))
    empty = tile(@[0x00'u8])
  for next in [small, empty]:
    var
      alone = Reader(budget: budgetOf())
      after = Reader(budget: budgetOf())
    doAssert alone.read(next) == j2Ok and after.read(large) == j2Ok
    doAssert after.read(next) == j2Ok
    doAssert after.held == alone.held, $after.held & " and " & $alone.held
  # So the largest tile's least limit reads any sequence of tiles.
  var reader = Reader(budget: budgetOf(memory = large.countedMemory + spanBytes()))
  for next in [small, large, empty, large]:
    doAssert reader.read(next) == j2Ok

proc testFailedBuild() =
  # A precinct whose storage does not fit leaves none of it behind.
  let stream = tile(packed(NothingIncluded), 16, 16, blockSize = 2)
  var refusals = 0
  for memory in 0'i64 ..< stream.countedMemory:
    var reader = Reader(budget: budgetOf(memory = memory))
    doAssert reader.read(stream) == j2LimitReached
    # The list is made before the first packet and stays.
    let list = 16 * sizeof(TileBlock)
    let kept = if memory >= list: list else: 0
    doAssert reader.budget.freeMemory == memory - kept, "Left behind at " & $memory
    inc refusals
  doAssert refusals > 0

proc testAnotherBudget() =
  let stream = tile(packed(TableB5) & body(8), width = 192, height = 128)
  # The scratch alone and the blocks alone still hold a charge.
  for released in ["neither", "scratch", "blocks"]:
    var reader = Reader(budget: budgetOf())
    doAssert reader.read(stream) == j2Ok
    if released == "scratch":
      doAssert reader.scratch.release(reader.budget) == j2Ok
    elif released == "blocks":
      doAssert reader.blocks.release(reader.budget) == j2Ok
    let own = reader.budget
    reader.budget = budgetOf()
    doAssert reader.read(stream) == j2InvalidRequest, "Released " & released
    doAssert reader.held == 0
    reader.budget = own
    doAssert reader.scratch.release(reader.budget) == j2Ok
    doAssert reader.blocks.release(reader.budget) == j2Ok
    doAssert reader.held == 0, "Released " & released

proc testShortBudgetReleasesNothing() =
  # A budget that has some of the scratch's charge, not all, keeps what it has.
  let stream = tile(packed(TableB5) & body(8), width = 192, height = 128)
  var reader = Reader(budget: budgetOf())
  doAssert reader.read(stream) == j2Ok
  doAssert reader.blocks.release(reader.budget) == j2Ok
  var other = budgetOf()
  doAssert other.charge(costMemory, reader.held - 1) == j2Ok
  let free = other.freeMemory
  doAssert reader.scratch.release(other) == j2InvalidRequest
  doAssert other.freeMemory == free
  doAssert reader.scratch.release(reader.budget) == j2Ok and reader.held == 0

proc testBlocksReleaseAllOrNothing() =
  # The list and its spans are one charge: a budget that has the bytes of either, not of both,
  # keeps what it has, and so do the blocks.
  let stream = tile(packed(TableB5) & body(8), width = 192, height = 128)
  var reader = Reader(budget: budgetOf())
  doAssert reader.read(stream) == j2Ok
  let scratchAndBlocks = reader.held
  doAssert reader.scratch.release(reader.budget) == j2Ok
  let
    all = reader.held
    spans = reader.blocks.spans.charged
  doAssert spans > 0 and spans < all
  for memory in [spans, all - spans, all - 1]:
    var other = budgetOf()
    doAssert other.charge(costMemory, memory) == j2Ok
    let free = other.freeMemory
    doAssert reader.blocks.release(other) == j2InvalidRequest
    doAssert other.freeMemory == free, "Taken from a budget with " & $memory
    doAssert reader.blocks.spans.charged == spans and reader.blocks.list.len == 2
  # Reading again asks the same of its budget.
  var full = Reader(budget: budgetOf())
  doAssert full.read(stream) == j2Ok
  full.budget = budgetOf()
  doAssert full.budget.charge(costMemory, scratchAndBlocks - 1) == j2Ok
  doAssert full.read(stream) == j2InvalidRequest,
    "A budget without the bytes of the spans"
  doAssert full.held == scratchAndBlocks - 1
  doAssert reader.blocks.release(reader.budget) == j2Ok and reader.held == 0

proc testEqualCountsOfOtherShapes() =
  # 5 by 2 blocks and then 2 by 5: as many blocks, in trees of other rows and columns.
  # Each packet includes the first block and the last.
  let
    wide = tile(
      packed("1 1111 1111 0 0 001 0 0 110 0 0 1 111 0 0 001") & body(2),
      width = 20,
      height = 8,
      blockSize = 2,
    )
    tall = tile(
      packed("1 1111 1111 0 0 001 0 0 0 0 110 1 111 0 0 001") & body(2),
      width = 8,
      height = 20,
      blockSize = 2,
    )
  for (first, second) in [(wide, tall), (tall, wide)]:
    var
      used = Reader(budget: budgetOf())
      fresh = Reader(budget: budgetOf())
    doAssert used.read(first) == j2Ok
    doAssert used.read(second) == j2Ok and fresh.read(second) == j2Ok
    doAssert used.held == fresh.held
    let corner =
      if second == wide:
        rect(16, 4, 20, 8)
      else:
        rect(4, 16, 8, 20)
    doAssert used.blocks.places == @[(rect(0, 0, 4, 4), 4'i64), (corner, 5'i64)]

proc testClaims() =
  # Two bytes that claim 2^26 blocks end at the caller's limits, not in an allocation.
  let stream = tile(@[0xC0'u8, 0x00], 32768, 32768, blockSize = 2)
  var budget = budgetOf(memory = DefaultMaxBytes, work = DefaultMaxWork)
  doAssert stream.read(budget).status == j2LimitReached
  budget = budgetOf(work = 1 shl 20)
  doAssert stream.read(budget).status == j2LimitReached
  # An empty packet needs no trees, however large its precinct. The list is for the blocks
  # that are wanted, so a request for all of them does not fit.
  let all = tile(@[0x00'u8], 32768, 32768, blockSize = 2)
  budget = budgetOf(memory = DefaultMaxBytes)
  doAssert all.read(budget).status == j2LimitReached
  # Nor does one that is not empty and whose root says that no block is included.
  let one = J2kOptions(region: J2kRect(width: 1, height: 1))
  for header in [0x00'u8, 0x80]:
    let nothing = tile(@[header], 32768, 32768, blockSize = 2, options = one)
    budget = budgetOf(memory = 1024, work = 100)
    doAssert nothing.read(budget) == (j2Ok, 1'i64), "Header " & $header

proc testOneBandAlone() =
  # Resolution 1 of 32 by 32 samples has 4 by 4 blocks in each band. A packet that includes
  # blocks of one band pays for the trees of that band.
  proc reading(bands: string): tuple[memory, work: int64] =
    let stream = tile(@[0x00'u8] & packed("1" & bands), 32, 32, 1, blockSize = 2)
    var reader = Reader(budget: budgetOf())
    doAssert reader.read(stream) == j2Ok
    (reader.held, stream.leastWork)

  const Some = "1 0000"
  let
    none = reading("0 0 0")
    all = reading(Some & Some & Some)
  for bands in [Some & "0 0", "0" & Some & "0", "0 0" & Some]:
    let one = reading(bands)
    doAssert 3 * (one.memory - none.memory) == all.memory - none.memory, bands
    # Less a byte or two of header, which the longer packet has more of.
    doAssert all.work - none.work - 3 * (one.work - none.work) in -2'i64 .. 2'i64, bands
  # A header byte of which only the roots of bands left out are read costs its work too. One row
  # of samples has HL alone at resolution 1. The last such byte must only be affordable, so
  # there are two.
  const OneBlock = "1 1 0 0 000"
  let
    three = packed("1" & OneBlock & "0 0")
    single = packed("1" & OneBlock)
    square = tile(@[0x00'u8, 0x00] & three & three, 8, 8, 1, components = 2)
    row = tile(@[0x00'u8, 0x00] & single & single, 8, 1, 1, components = 2)
  doAssert three.len == single.len + 1
  doAssert square.leastWork == row.leastWork + 2

proc testCountsOfHugePictures() =
  # Nothing is looked at once a precinct: 2^62 of them, of 2 by 2 samples, are counted at once.
  const Side = 1'i64 shl 32 - 2
  let
    one = J2kOptions(region: J2kRect(width: 1, height: 1))
    stream =
      tile(@[0x00'u8, 0x80, 0x00], Side, Side, levels = 1, precinct = 1, options = one)
  var budget = budgetOf(memory = 1 shl 12, work = 1 shl 12)
  doAssert stream.countedMemory < 1 shl 12
  doAssert stream.read(budget) == (j2CutData, 3'i64)
  # More blocks than a list can have are a matter of the limits, however they come about: as
  # the sum of the bands, in one band alone, and as a number that fits and bytes that do not.
  for (side, levels, precinct, blockSize) in [
    (Side, 1, 1, 2), (Side + 1, 0, 15, 0), (1'i64 shl 30, 0, 0, 2)
  ]:
    let whole =
      tile(@[0x00'u8], side, side, levels, uint8(blockSize), precinct = uint8(precinct))
    var
      bytes = -1'i64
      feature: J2kFeature
    doAssert packetMemory(whole.components, bytes, feature) == j2LimitReached, $side
    doAssert bytes == -1
    budget = budgetOf(high(int64), high(int64))
    doAssert whole.read(budget).status == j2LimitReached

# When `stop` is asked.

type
  Asked = ref object ## What a `stop` callback knows of the questions it was asked.
    count: int
    last: int ## The one it answers with true. None when zero.

  Stoppable = object ## Storage that is used again, and what its last reading said.
    reader: Reader
    asked: Asked
    status: J2kStatus
    past: int64

func stopper(asked: Asked): StopAsked =
  result = proc(): bool {.gcsafe, raises: [].} =
    inc asked.count
    asked.count == asked.last

proc read(s: var Stoppable, tile: Tile, last = 0) =
  var
    past = PacketPlace(offset: -1)
    feature: J2kFeature
  s.asked = Asked(last: last)
  s.status = readPackets(
    tile.data,
    tile.spans,
    tile.components,
    stopper(s.asked),
    s.reader.budget,
    s.reader.scratch,
    s.reader.blocks,
    past,
    feature,
  )
  s.past = past.offset

proc stoppable(work = Ample): Stoppable =
  Stoppable(reader: Reader(budget: budgetOf(work = work)))

proc questionsDue(s: Stoppable): int =
  ## One for each 2^20 units of the work that is charged.
  var left = 0'i64
  for shift in countdown(40, 0):
    var probe = s.reader.budget
    if probe.charge(costWork, left + (1'i64 shl shift)) == j2Ok:
      left += 1'i64 shl shift
  int((Ample - left) div WorkPerQuestion)

proc checkGivenBack(s: var Stoppable) =
  ## After a stop the storage reads the next tile as fresh storage does, and all of it goes back.
  let next = tile(packed(TableB5) & body(8), width = 192, height = 128)
  var fresh = stoppable()
  s.read(next)
  fresh.read(next)
  doAssert s.status == j2Ok and s.past == fresh.past and s.asked.count == 0
  doAssert s.reader.blocks.places == fresh.reader.blocks.places
  doAssert s.reader.scratch.release(s.reader.budget) == j2Ok
  doAssert s.reader.blocks.release(s.reader.budget) == j2Ok
  doAssert s.reader.budget.unused(Ample), "All memory is given back"

const Million = 4096
  ## Samples a side of a precinct of 1024 by 1024 blocks: 1,048,576 blocks, and 1,398,101 nodes
  ## in each tree.

proc millionBlocks(data: seq[byte], options = J2kOptions(), components = 1): Tile =
  tile(
    data, Million, Million, blockSize = 2, components = components, options = options
  )

let OneSample = J2kOptions(region: J2kRect(width: 1, height: 1))
  ## Not a constant: clang refuses the C code of one that holds a nil callback.

proc testStopInsideAPacket() =
  # One byte that builds the trees and walks them for a million blocks, and brings none.
  let stream = millionBlocks(packed(NothingIncluded), OneSample)
  var whole = stoppable()
  whole.read(stream)
  doAssert whole.status == j2Ok and whole.questionsDue >= 14
  let asked = whole.asked.count
  doAssert abs(asked - whole.questionsDue) <= 1, $asked & " questions"
  for last in [1, 2, asked - 1]:
    var s = stoppable()
    s.read(stream, last)
    doAssert s.status == j2Stopped and s.asked.count == last, "Question " & $last
    doAssert s.past == 0 and s.reader.blocks.list.len == 0
    # The first two come while the trees are made, so there is no storage yet but the list.
    if last < 3:
      doAssert s.reader.held == sizeof(TileBlock), "Question " & $last & " came late"
    s.checkGivenBack()

proc testStopWhileStatesAreMade() =
  # The work ends with the last state, so nothing can ask after them: the third question comes
  # while the states of the blocks are set.
  let
    stream = millionBlocks(packed(NothingIncluded), OneSample)
    built = 2 * 1_398_101 + Million div 4 * (Million div 4) + 2
      # The place and the header byte.
  var s = Stoppable(reader: Reader(budget: budgetOf(work = built + 1)))
  s.read(stream)
  doAssert s.status == j2LimitReached and s.asked.count == 3, $s.asked.count
  # The next precinct uses the storage again, and is asked for while that is cleared.
  let two = millionBlocks(
    packed(NothingIncluded) & packed(NothingIncluded), OneSample, components = 2
  )
  var whole = stoppable()
  whole.read(two)
  doAssert whole.status == j2Ok
  doAssert abs(whole.asked.count - whole.questionsDue) <= 1, $whole.asked.count
  s = stoppable()
  s.read(two, whole.asked.count div 2 + 1)
  doAssert s.status == j2Stopped and s.past == 1
  s.checkGivenBack()

proc testStopInABody() =
  # Every one of 257 by 256 blocks has a byte. A stop leaves those before it.
  const (Columns, Rows) = (257, 256)
  var header = "1"
  for y in 0 ..< Rows:
    for x in 0 ..< Columns:
      var levels = 1
      while levels < 10 and x mod (1 shl levels) == 0 and y mod (1 shl levels) == 0:
        inc levels
      header.add repeat('1', 2 * levels) & "0 0 001"
  let stream =
    tile(packed(header) & body(Columns * Rows), 4 * Columns, 4 * Rows, blockSize = 2)
  var whole = stoppable()
  whole.read(stream)
  doAssert whole.status == j2Ok and whole.reader.blocks.list.len == Columns * Rows
  doAssert whole.asked.count == whole.questionsDue + 1, $whole.asked.count
  var s = stoppable()
  s.read(stream, whole.asked.count)
  doAssert s.status == j2Stopped and s.past == 0
  doAssert s.reader.blocks.places == whole.reader.blocks.places[0 ..< 1 shl 16]
  s.checkGivenBack()

proc testStopBetweenLayers() =
  # The first packet brings a block, and very many empty ones follow. A stop between two of
  # them leaves what the data leave that end there.
  const Layers = 65_535
  var stream = tile(
    packed("1 1 1 0 0 001") & body(1) & newSeq[byte](9 * Layers - 1), components = 9
  )
  for tc in stream.components.mitems:
    tc.style.packets.layers = Layers
  # The 589,815 packets ask once for each 65,536 of them, and the work once.
  var s = stoppable()
  s.read(stream)
  doAssert s.status == j2Ok and s.asked.count == 9 and s.questionsDue == 1,
    $s.asked.count
  s.read(stream, 1)
  doAssert s.status == j2Stopped and s.asked.count == 1
  doAssert s.past in 1 shl 16 .. 9 * Layers - 1
  var cut = stream
  cut.span.len = s.past
  var ended = stoppable()
  ended.read(cut)
  doAssert ended.status == j2CutData and ended.past == s.past
  doAssert s.reader.blocks.places == ended.reader.blocks.places
  doAssert s.reader.blocks.places == @[(rect(0, 0, 8, 8), 1'i64)]
  s.checkGivenBack()

proc testStopWhilePrecinctsAreMade() =
  # 1024 by 1025 precincts of 2 by 2 samples in two layers, and no packet: their states take
  # much longer than a unit each. With fewer than 2^20 nothing is asked.
  for (rows, questions) in [(1025'i64, 17), (64, 0)]:
    var stream =
      tile(@[], 2 * 1024, 2 * rows, blockSize = 2, precinct = 1, options = OneSample)
    stream.components[0].style.packets.layers = 2
    if questions > 0:
      var s = stoppable()
      s.read(stream, 2)
      doAssert s.status == j2Stopped and s.asked.count == 2, $s.asked.count
      s.checkGivenBack()
    else:
      var s = stoppable()
      s.read(stream)
      doAssert s.status == j2CutData and s.asked.count == 0

proc testStopAfterManyPackets() =
  # 16384 components of 8 by 8 samples in 9 layers: 147,456 packets of one zero byte, each
  # empty. They charge too little work for a question by work, so one comes after each 65,536.
  const Layers = 9
  var stream = tile(newSeq[byte](16384 * Layers), components = 16384)
  for tc in stream.components.mitems:
    tc.style.packets.layers = Layers
  var whole = stoppable()
  whole.read(stream)
  doAssert whole.status == j2Ok and whole.past == 16384 * Layers
  doAssert whole.asked.count == 2, $whole.asked.count
  var s = stoppable()
  s.read(stream, 2)
  doAssert s.status == j2Stopped and s.asked.count == 2, $s.asked.count
  doAssert s.past == 2 * 65_536, $s.past
  s.checkGivenBack()

proc testDueQuestionIsAskedOnce() =
  # A question that the work makes due is asked once, also when the packets make one due too.
  var
    asked = Asked()
    budget = budgetOf()
    questions = initQuestions(stopper(asked), budget)
  doAssert budget.charge(costWork, WorkPerQuestion) == j2Ok
  doAssert questions.askWhenDue(budget, anyway = true) == j2Ok
  doAssert asked.count == 1, $asked.count
  doAssert questions.askWhenDue(budget, anyway = true) == j2Ok
  doAssert asked.count == 2, "No work is due, so the packets alone ask"
  doAssert questions.askWhenDue(budget) == j2Ok
  doAssert asked.count == 2, "Nothing is due and nothing asks"

type Witness = object
  gone: ptr bool

proc `=destroy`(w: Witness) =
  if w.gone != nil:
    w.gone[] = true

proc testCallbackIsNotKept() =
  # The storage outlives the call, and what the callback holds does not.
  var
    gone = false
    reader = Reader(budget: budgetOf())

  proc readOnce(gone: ptr bool) =
    let
      witness = (ref Witness)(gone: gone)
      stream = tile(@[0x00'u8])
      stop = proc(): bool {.gcsafe, raises: [].} =
        witness == nil
    var
      past: PacketPlace
      feature: J2kFeature
    doAssert readPackets(
      stream.data, stream.spans, stream.components, stop, reader.budget, reader.scratch,
      reader.blocks, past, feature,
    ) == j2Ok

  readOnce(addr gone)
  doAssert gone, "The scratch holds the callback"

testMemory()
testRefusedMemory()
testManyBlocks()
testWork()
testClaims()
testOneBandAlone()
testCountsOfHugePictures()
testReducedSize()
testListIsCounted()
testStorageFollowsTheTile()
testFailedBuild()
testAnotherBudget()
testShortBudgetReleasesNothing()
testBlocksReleaseAllOrNothing()
testEqualCountsOfOtherShapes()
testStopInsideAPacket()
testStopWhileStatesAreMade()
testStopInABody()
testStopBetweenLayers()
testStopWhilePrecinctsAreMade()
testStopAfterManyPackets()
testDueQuestionIsAskedOnce()
testCallbackIsNotKept()
