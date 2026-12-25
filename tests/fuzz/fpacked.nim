## Fuzz the sharing out of PPM segments among tile-parts with libFuzzer, and hold it against a
## plain reading of the joined bytes.
##
## The first bytes of the input choose the budgets for memory and work and the number of
## tile-parts. A byte for each part follows: its tile, and whether its header is damaged. The
## rest are the segments, one behind the other: a byte that means nothing, the count of the bytes
## that the segment holds, its number, and those bytes. The tile-parts are written out from that.
##
## At its end the target tells how often a count and the bytes of a part lay across the seam of
## two segments. The seeds in `seeds/fpacked` have both.
##
## Build and run from the project root:
##   nim c --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fpacked.nim
##   bin/fpacked -max_len=512 -max_total_time=60 <corpus folder> tests/fuzz/seeds/fpacked

import std/[exitprocs, syncio]
import ../../src/nimJPEG2000io/[budget, coding, grid, markers, packed, parts, types]

const
  Prefix = 4
  Tiles = 4
  MaxParts = 32
  Ample = 1'i64 shl 30

type
  PartKind = object
    tile: int
    damaged: bool

  Input = object
    data: seq[byte] ## The segments, then the tile-parts.
    segments: seq[Span] ## From the length field of each to its end.
    kinds: seq[PartKind]
    sot: int64

  Sources = array[Tiles, seq[byte]]

  Outcome = object
    status: J2kStatus
    styles: CodingSet
    index: PartIndex

var splitCounts, splitShares = 0 ## Seams met, for the word at the end.

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

proc tellSeams() {.noconv.} =
  try:
    stderr.writeLine "counts over a seam: ", splitCounts, ", shares: ", splitShares
  except IOError:
    discard

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  addExitProc(tellSeams)
  result = 0

func inputOf(data: openArray[byte]): Input {.raises: [].} =
  let count = min(int(data[3]) mod (MaxParts + 1), data.len - Prefix)
  result = Input(data: @(data.toOpenArray(Prefix + count, data.high)))
  var at = 0
  while at + 3 <= result.data.len:
    let bytes = min(int(result.data[at + 1]), result.data.len - at - 3)
    result.segments.add Span(offset: at, len: 3 + bytes)
    at += 3 + bytes
  # A byte in front of the first SOT stands for the main header.
  result.data.add 0
  result.sot = result.data.len
  var numbers: array[Tiles, byte]
  for i in 0 ..< count:
    let kind = PartKind(
      tile: int(data[Prefix + i] and 3), damaged: (data[Prefix + i] and 4) != 0
    )
    result.kinds.add kind
    # A damaged header holds an SOP.
    let length = if kind.damaged: 16'u8 else: 14
    result.data.add [
      0xFF'u8, 0x90, 0, 10, 0, byte(kind.tile), 0, 0, 0, length, numbers[kind.tile], 0
    ]
    if kind.damaged:
      result.data.add [0xFF'u8, 0x91]
    result.data.add [0xFF'u8, 0x93]
    inc numbers[kind.tile]
  result.data.add [0xFF'u8, 0xD9]

func canvas(): Canvas {.raises: [].} =
  Canvas(
    image: Rect(x1: Tiles, y1: 1),
    tileWidth: 1,
    tileHeight: 1,
    components: @[Component(dx: 1, dy: 1, precision: 8)],
  )

proc read(input: Input, memory, work: int64): Outcome {.raises: [].} =
  ## Reads the segments and the parts within limits, and gives all the memory back.
  var budget: Budget
  discard initBudget(memory, work, 0, budget)
  result = Outcome()
  for span in input.segments:
    if result.status == j2Ok:
      result.status = readPacked(input.data, span, budget, result.styles.ppm)
  if result.status == j2Ok:
    result.status = result.styles.ppm.finish(budget)
  if result.status == j2Ok:
    result.status = readParts(
      input.data,
      Span(len: input.data.len),
      canvas(),
      MainHeader(sot: input.sot),
      budget,
      result.styles,
      result.index,
    )
  var
    index = result.index
    styles = result.styles
  doAssert release(index, styles, budget) == j2Ok, "more given back than charged"
  doAssert release(styles.ppm, budget) == j2Ok, "more given back than charged"
  doAssert budget.charge(costMemory, memory) == j2Ok, "memory stays charged"

proc join(
    input: Input, joined: var seq[byte], seams: var seq[int]
): bool {.raises: [].} =
  ## Joins the segments in the order of their numbers, which may start anywhere and leave some
  ## out. False when two have one number, or a segment is empty. `seams` are the places where a
  ## segment ends.
  var places: array[256, int]
  for i, span in input.segments:
    let number = input.data[int(span.offset) + 2]
    if span.len == 3 or places[number] != 0:
      return false
    places[number] = i + 1
  for number in 0 .. 255:
    if places[number] != 0:
      let span = input.segments[places[number] - 1]
      joined.add input.data.toOpenArray(
        int(span.offset) + 3, int(span.offset + span.len) - 1
      )
      seams.add joined.len
  result = true

proc share(
    input: Input, joined: openArray[byte], seams: openArray[int], sources: var Sources
): bool {.raises: [].} =
  ## Gives each tile the bytes of its parts up to a damaged one. False when the series does not
  ## go with the parts.
  var
    at = 0
    lost: array[Tiles, bool]
  result = true
  for kind in input.kinds:
    var count = 0'i64
    let first = at
    if joined.len - at < 4:
      result = false
      at = joined.len
    else:
      for i in 0 .. 3:
        count = 256 * count + int64(joined[at + i])
      at += 4
    let there = int(min(count, int64(joined.len - at)))
    result = result and there == count
    lost[kind.tile] = lost[kind.tile] or kind.damaged
    if not lost[kind.tile]:
      for i in at ..< at + there:
        sources[kind.tile].add joined[i]
    for seam in seams:
      splitCounts += int(at - first == 4 and seam > first and seam < at)
      splitShares += int(seam > at and seam < at + there)
    at += there
  result = result and at == joined.len

proc sourceOf(input: Input, r: Outcome, tile: int): seq[byte] {.raises: [].} =
  result = @[]
  for i in r.styles.headersOf(uint16(tile)):
    let own = r.styles.packed[i]
    doAssert int(own.id) == tile and own.span.len > 0, "an empty or foreign span"
    result.add input.data.toOpenArray(
      int(own.span.offset), int(own.span.offset + own.span.len) - 1
    )

func expected(input: Input, isEven: bool): J2kStatus {.raises: [].} =
  ## The status of the parts.
  var seen: set[0 .. Tiles - 1]
  result = j2Ok
  for kind in input.kinds:
    seen.incl kind.tile
    if kind.damaged:
      result = j2BadHeader
  if result == j2Ok and (not isEven or seen.card < Tiles):
    result = j2CutData

proc exercise(data: openArray[byte]) {.raises: [].} =
  if data.len >= Prefix:
    let input = inputOf(data)
    var
      joined: seq[byte]
      seams: seq[int]
      sources: Sources
    let sound = input.join(joined, seams)
    var status = j2BadHeader
    if sound:
      # Without a segment the headers stand in the packets, and nothing is lacking.
      let isEven = input.share(joined, seams, sources) or input.segments.len == 0
      status = input.expected(isEven)
    let full = input.read(Ample, Ample)
    doAssert full.status == status, "another status than the plain reading"
    if sound:
      doAssert full.index.parts.len == input.kinds.len, "a part not found"
      for tile in 0 ..< Tiles:
        doAssert input.sourceOf(full, tile) == sources[tile], "other bytes"

    let short = input.read(64 * int64(data[0]) + int64(data[1]), int64(data[2]))
    doAssert short.status in {status, j2LimitReached}, "a limit called something else"
    if sound:
      for tile in 0 ..< Tiles:
        let got = input.sourceOf(short, tile)
        doAssert got.len <= sources[tile].len, "more bytes within less memory"
        for i, value in got:
          doAssert value == sources[tile][i], "other bytes within less memory"
        # The status can be that of a fault before the limit. What is lost then shows in the index.
        let at = short.index.find(uint16(tile))
        let whole = full.index.find(uint16(tile))
        if at >= 0 and not short.index.tiles[at].stylesLost:
          if short.index.tiles[at].count == full.index.tiles[whole].count:
            doAssert got.len == sources[tile].len, "bytes lost without a word"
        doAssert short.status != status or status == j2BadHeader or
          got.len == sources[tile].len, "the status of a whole reading"

proc testOneInput(
    data: ptr UncheckedArray[byte], len: int
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if len > 0:
    exercise(data.toOpenArray(0, len - 1))
  result = 0
