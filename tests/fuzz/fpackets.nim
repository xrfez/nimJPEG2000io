## Fuzz the packets of a tile with libFuzzer. The first 16 bytes of the input choose the size of
## the tile, its components, levels, block and precinct sizes, the bit-planes, the packet style,
## the request, the limits and where the packets end. The rest are the packets.
## The seeds are packets of the picture rgb53bgr.jp2: as they are; cut small and packed again for
## several precincts, without and with settings of single components; and the last of these with
## each block style that is read. From an empty corpus hardly an input reaches a block.
##
## Build and run from the project root:
##   nim c -d:release --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fpackets.nim
##   mkdir -p bin/corpus-fpackets
##   bin/fpackets -max_len=512 -max_total_time=60 bin/corpus-fpackets tests/fuzz/seeds/fpackets

import std/assertions
import ../../src/nimJPEG2000io/[budget, coding, grid, layout, packets, segments, types]

const Prefix = 16

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  result = 0

func side(code: uint8): int64 =
  ## 1 to 128 samples, or a power of two up to 2^31.
  if code < 0x80:
    int64(code) + 1
  else:
    1'i64 shl (code and 0x1F)

func canvasOf(options: openArray[byte]): Canvas {.raises: [].} =
  let
    x = int64(options[2] and 0x0F)
    y = int64(options[2] shr 4)
    width = side(options[0])
    height = side(options[1])
  result = Canvas(
    image: Rect(x0: x, y0: y, x1: x + width, y1: y + height),
    tileWidth: x + width,
    tileHeight: y + height,
  )
  for _ in 0 .. int(options[3] and 3):
    result.components.add Component(dx: 1, dy: 1, precision: 8)

func precinctOf(code: uint8, r, below: int): Precinct {.raises: [].} =
  ## The largest size for zero. Else four bits an axis for the highest resolution, halved for
  ## each one `below` it as far as T.800 Table A.21 allows.
  let
    least = int(r > 0)
    x = max(int(code and 0x0F) - below, least)
    y = max(int(code shr 4) - below, least)
  if code == 0:
    Precinct(x: 15, y: 15)
  else:
    Precinct(x: uint8(x), y: uint8(y))

func quantOf(code: uint8, levels: int, reversible: bool): Quantisation {.raises: [].} =
  ## The guard bits from the low three bits of `code`, the first exponent from the rest.
  result = Quantisation(
    kind: if reversible: quantNone else: quantExpounded,
    guardBits: code and 7,
    count: 1 + 3 * levels,
  )
  for i in 0 ..< int(result.count):
    result.steps[i].exponent = int16((int(code shr 3) + i) and 31)

func styleOf(options: openArray[byte], levels: int): CodingHeader {.raises: [].} =
  let flags = options[8]
  var coding = CodingParams(
    levels: levels,
    blockWidth: 2 + (options[5] and 3),
    blockHeight: 2 + ((options[5] shr 2) and 3),
    wavelet: if (flags and 1) != 0: wave53 else: wave97,
  )
  let quant = quantOf(options[7], levels, (flags and 1) != 0)
  # Only bypass and TERMALL are refused, so only they stay rare, behind 0xF8. The other four
  # styles are read, so most inputs reach them.
  let flag = BlockFlag((flags and 7) mod 6)
  if flag notin {flagBypass, flagTerminateAll} or flags >= 0xF8:
    coding.blockFlags = {flag}
  for r in 0 .. levels:
    coding.precincts[r] = precinctOf(options[6], r, levels - r)
  CodingHeader(
    hasCod: true,
    cod: Cod(
      packets: PacketStyle(
        layers: if options[9] == 0xFF: 2 else: 1,
        progression: if options[9] == 0xFE: progRlcp else: progLrcp,
        sop: options[9] == 0xFD,
        eph: options[9] == 0xFC,
      ),
      coding: coding,
    ),
    hasQuant: true,
    quant: quant,
  )

proc componentsOf(options: openArray[byte]): seq[TileComponent] {.raises: [].} =
  ## The tile as the headers would give it. Empty when the plan refuses the request.
  let
    canvas = canvasOf(options)
    levels = int(options[4] and 7)
    width = canvas.image.x1 - canvas.image.x0
    height = canvas.image.y1 - canvas.image.y0
  var
    styles = CodingSet(main: styleOf(options, levels))
    request = J2kOptions(reduce: int(options[4] shr 6))
    budget: Budget
    plan: Plan
    feature: J2kFeature
  let last = uint16(canvas.components.len - 1)
  if (options[4] and 0x20) != 0 and levels > 0:
    # A COC: the last component has other levels than the rest.
    styles.main.codings =
      @[ComponentCoding(id: last, coding: styleOf(options, levels - 1).cod.coding)]
  if (options[4] and 0x10) != 0:
    # A QCC: the last component has other guard bits and exponents. Its steps, one for each
    # sub-band of the main levels, are enough with and without the COC.
    let reversible = (options[8] and 1) != 0
    styles.main.quants = @[
      ComponentQuant(
        id: last, quant: quantOf(options[7] xor options[3], levels, reversible)
      )
    ]
  if options[10] != 0:
    request.region = J2kRect(
      x: int64(options[10]) mod width,
      y: int64(options[11]) mod height,
      width: 1 + int64(options[10] shr 4),
      height: 1 + int64(options[11] shr 4),
    )
  discard initBudget(0, 1_000_000, 0, budget)
  var status = plan(canvas, styles, request, budget, plan, feature)
  for c in 0 ..< canvas.components.len:
    if status == j2Ok:
      var tc: TileComponent
      status = plan.tileComponent(canvas, styles, 0, c, budget, tc, feature)
      result.add tc
  if status != j2Ok:
    result.setLen(0)

proc check(
    span: Span, components: openArray[TileComponent], blocks: TileBlocks
) {.raises: [].} =
  ## What must hold for the blocks of any reading: their bytes are in the span, one after
  ## another, and each block is one that the request needs.
  var past = span.offset
  for kept in blocks.list:
    let
      tc = components[kept.component]
      window = tc.windowOf(kept.resolution, kept.spec.band)
      b = kept.bounds
    doAssert max(b.x0, window.x0) < min(b.x1, window.x1)
    doAssert max(b.y0, window.y0) < min(b.y1, window.y1)
    doAssert kept.spec.passes in
      1'i16 .. int16(maxPasses(kept.spec.planes - kept.spec.zeroPlanes))
    for part in blocks.spans.spans(kept.spec):
      doAssert part.len > 0 and part.offset >= past
      past = part.offset + part.len
      doAssert past <= span.offset + span.len

proc fuzz(data: openArray[byte]) {.raises: [].} =
  if data.len >= Prefix:
    let
      components = componentsOf(data.toOpenArray(0, Prefix - 1))
      there = int64(data.len - Prefix)
      # Mostly the whole rest of the input, at times up to 8 bytes less or 7 more.
      past =
        if data[12] >= 0xF0:
          int64(data[12]) - 0xF8
        else:
          0
      span = Span(offset: Prefix, len: there + past)
      memory =
        if data[13] < 0x40:
          int64(data[13]) * 256
        else:
          1'i64 shl 22
      work =
        if data[14] < 0x40:
          int64(data[14]) * 64
        else:
          1'i64 shl 20
    var
      budget: Budget
      scratch: PacketScratch
      blocks: TileBlocks
      feature: J2kFeature
    doAssert initBudget(memory, work, 0, budget) == j2Ok
    # The second reading uses the storage of the first, whatever that one ended with.
    for _ in 0 .. int(data[15] and 1):
      var
        past = -1'i64
        counted = 0'i64
      let status =
        readPackets(data, span, components, budget, scratch, blocks, past, feature)
      if past >= 0:
        doAssert past >= span.offset and past <= span.offset + span.len
      else:
        doAssert status != j2Ok and blocks.list.len == 0
      check(span, components, blocks)
      if status == j2Ok:
        # What is held is within the count and the spans, whatever was read before.
        doAssert packetMemory(components, counted, feature) == j2Ok
        let rest = memory - counted - blocks.spans.charged
        if rest > 0:
          doAssert budget.charge(costMemory, rest) == j2Ok
          doAssert budget.releaseMemory(rest) == j2Ok
    doAssert scratch.release(budget) == j2Ok
    doAssert blocks.release(budget) == j2Ok
    doAssert budget.charge(costMemory, memory) == j2Ok, "All memory is given back"

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if size > 0 and size <= csize_t(high(int)):
    fuzz(data.toOpenArray(0, int(size) - 1))
  result = 0
