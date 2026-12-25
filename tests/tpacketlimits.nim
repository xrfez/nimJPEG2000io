## Checks what reading the packets of a tile costs: the memory counted and charged, and the
## work. `packetMemory` and `readPackets` of packets.nim. Without packets.nim the import fails.
## Each of these was taken out of packets.nim alone, and a test here failed: every charge of
## memory, its release and the work of a precinct; the release before storage is built, the
## clearing of either tree and of the states. Also: the walk left unbounded at a reduced size,
## and `packetMemory` counting the precincts of the resolutions that are not read.

import std/[assertions, strutils]
import
  nimJPEG2000io/[budget, coding, grid, layout, packets, segments, source, tables, types]

const Ample = 1'i64 shl 40

type Tile = object ## What `readPackets` is given.
  components: seq[TileComponent]
  data: seq[byte]
  span: Span

proc budgetOf(memory = Ample, work = Ample): Budget =
  doAssert initBudget(memory, work, 0, result) == j2Ok

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func span(offset, len: int64): Span =
  Span(offset: offset, len: len)

proc planned(
    canvas: Canvas, styles: CodingSet, options = J2kOptions(), tile = 0'i64
): seq[TileComponent] =
  var
    budget = budgetOf()
    plan: Plan
    feature: J2kFeature
  # Several tiles are refused, but the plan is made, and answers for each of them.
  doAssert plan(canvas, styles, options, budget, plan, feature) == j2Ok or
    feature == j2fMultipleTiles
  for c in 0 ..< canvas.components.len:
    var tc: TileComponent
    doAssert plan.tileComponent(canvas, styles, tile, c, budget, tc, feature) == j2Ok
    result.add tc

proc packed(bits: string): seq[byte] =
  ## Header bits as bytes, with a zero bit stuffed after each FF. Blanks mean nothing.
  var
    current = 0'u8
    free = 8
  for c in bits:
    if c != ' ':
      dec free
      current = current or (uint8(c == '1') shl free)
      if free == 0:
        result.add current
        free = if current == 0xFF: 7 else: 8
        current = 0
  if free != 8:
    result.add current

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
  Tile(
    components: planned(canvas, styles, options), data: data, span: span(0, data.len)
  )

proc read(tile: Tile, budget: var Budget): tuple[status: J2kStatus, past: int64] =
  var
    scratch: PacketScratch
    blocks: TileBlocks
    feature: J2kFeature
  result.past = -1
  result.status = readPackets(
    tile.data, tile.span, tile.components, budget, scratch, blocks, result.past, feature
  )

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

const NothingIncluded = "1 0"
  ## A header that builds the trees of one band and includes no block.

proc testMemory() =
  # Precincts of several shapes, each with a header that needs its trees.
  let
    data = packed("1 0") & packed("1 0 0 0") & packed("1 0 0 0") & packed("1 0 0 0")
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
    past: int64
    feature: J2kFeature
  let two = tile(packed(TableB5) & body(8), width = 192, height = 128)
  var left: int64
  for turn in 0 .. 40:
    doAssert readPackets(
      two.data, two.span, two.components, budget, scratch, blocks, past, feature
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
      past: int64
      feature: J2kFeature
    status = readPackets(
      stream.data, stream.span, stream.components, budget, scratch, blocks, past,
      feature,
    )
    doAssert status in {j2Ok, j2LimitReached}
    inc refusals
    doAssert scratch.release(budget) == j2Ok and blocks.release(budget) == j2Ok
    doAssert budget.unused(memory)
  doAssert int64(refusals) * 16 > stream.countedMemory

proc testManyBlocks() =
  # 100 blocks of a byte each: the list grows past its first capacity and keeps its order.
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
    past: int64
    feature: J2kFeature
  doAssert readPackets(
    stream.data, stream.span, stream.components, budget, scratch, kept, past, feature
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
    steps = 16 * 3 # The path of each block in the inclusion tree.
    first = once.leastWork - empty.leastWork
  doAssert first >= steps + 16 + 2 * 21,
    "A precinct is charged when it is built: " & $first
  doAssert twice.leastWork - once.leastWork == first, "and when it is used again"

proc testReducedSize() =
  # 256 by 256 samples in blocks of 16 and five levels, so a packet for each of six
  # resolutions, all of which say nothing of any block.
  const Levels = 5
  var
    data = packed("1 0")
    ends = @[data.len] # Where the packet of each resolution ends.
  for r in 1 .. Levels:
    data.add packed("1 000")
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

proc testClaims() =
  # Two bytes that claim 2^26 blocks end at the caller's limits, not in an allocation.
  let stream = tile(@[0x80'u8, 0x00], 32768, 32768, blockSize = 2)
  var budget = budgetOf(memory = DefaultMaxBytes, work = DefaultMaxWork)
  doAssert stream.read(budget).status == j2LimitReached
  budget = budgetOf(work = 1 shl 20)
  doAssert stream.read(budget).status == j2LimitReached
  # An empty packet needs no trees, however large its precinct.
  let nothing = tile(@[0x00'u8], 32768, 32768, blockSize = 2)
  budget = budgetOf(memory = 1024, work = 100)
  doAssert nothing.read(budget).status == j2Ok

testMemory()
testRefusedMemory()
testManyBlocks()
testWork()
testClaims()
testReducedSize()
