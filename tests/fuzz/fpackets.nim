## Fuzz the packets of a tile with libFuzzer. The first 16 bytes of the input choose, by byte:
## 0 and 1 the width and height of the tile; 2 where it starts; 3 the number of components (the low
## two bits) and the order of the packets (the high three: LRCP for 0 to 3, then RLCP, RPCL, PCRL
## and CPRL); 4 the levels, the settings of single components and the reduction; 5 the block size;
## 6 the precinct size; 7 the guard bits and exponents; 8 the wavelet (bit 0) and the block styles
## (bits 1 to 6, in the order of T.800 Table A.19, none unless bit 7 is set); 9 the number of
## layers; 10 and 11 the request; 12 where the packets end; 13 and 14 the limits and the question
## that `stop` answers with true; 15 whether they are read twice (bit 0), in how many tile-parts
## they lie (bits 1 and 2), SOP markers (bits 3 and 4, both set) and EPH markers (bits 5 and 6,
## both set). The rest are the length of each part but the last, a byte each, and the packets.
## The seeds are packets of the picture rgb53bgr.jp2: as they are; cut small and packed again for
## several precincts, without and with settings of single components; and the last of these with
## each of four block styles: reset, causal, predictable termination and segmentation symbols. Four
## more have several layers: `mixed53` and `rgb53layers` hold the first 1008 bytes of the packets of
## these pictures in tests/fixtures; `three-layers` and `twenty-layers` are small tiles whose
## packets bring no bytes, so all of them are headers. `stopped` walks the trees of 32,768 blocks in
## each of 30 layers, until `stop` says true. `parts-between` and `parts-inside` are `three-layers`
## in four parts, one of them empty, divided between two packets and inside one. `rgb53rlcp`,
## `rgb53rpcl`, `rgb53pcrl` and `rgb53cprl` hold all packets of the third tile (40 by 3) of these
## pictures in tests/fixtures, whole, in the order that each is named for. `style-bypass`,
## `style-termall`, `style-bypass-termall` and `sop-eph` hold whole packets of grey53bypass,
## grey53termall, grey53bypasstermall and grey53sopeph in tests/fixtures: those of the resolutions
## that the request wants.
## From an empty corpus hardly an input reaches a block.
##
## Build and run from the project root:
##   nim c -d:release --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fpackets.nim
##   mkdir -p bin/corpus-fpackets
##   bin/fpackets -max_len=1024 -max_total_time=90 bin/corpus-fpackets tests/fuzz/seeds/fpackets

import std/assertions
import ../../src/nimJPEG2000io/[budget, coding, grid, layout, packets, segments, types]

const Prefix = 16

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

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

func layersOf(code: uint8): uint16 {.raises: [].} =
  ## One layer for a quarter of the codes, up to 8 and up to 64 for the next two, and then more,
  ## up to the most that a COD can tell.
  case code
  of 0x00 .. 0x3F:
    1
  of 0x40 .. 0x7F:
    1 + uint16(code and 7)
  of 0x80 .. 0xBF:
    1 + uint16(code and 0x3F)
  of 0xC0 .. 0xF7:
    uint16(code)
  else:
    high(uint16)

func orderOf(code: uint8): ProgressionOrder {.raises: [].} =
  ## LRCP for codes below 128, so for zero too, then 32 codes for each other order.
  case code shr 5
  of 4: progRlcp
  of 5: progRpcl
  of 6: progPcrl
  of 7: progCprl
  else: progLrcp

func markersOf(code: uint8): tuple[sop, eph: bool] {.raises: [].} =
  ## Each marker comes with a quarter of the codes, both with one in sixteen.
  ((code and 0x18) == 0x18, (code and 0x60) == 0x60)

func styleOf(options: openArray[byte], levels: int): CodingHeader {.raises: [].} =
  let flags = options[8]
  var coding = CodingParams(
    levels: levels,
    # Up to 32 samples a side, or up to 64 with the next bit.
    blockWidth: 2 + (options[5] and 3) + ((options[5] shr 4) and 1),
    blockHeight: 2 + ((options[5] shr 2) and 3) + ((options[5] shr 4) and 1),
    wavelet: if (flags and 1) != 0: wave53 else: wave97,
  )
  let quant = quantOf(options[7], levels, (flags and 1) != 0)
  # Bit 7 turns the styles on, so that half the inputs keep one segment a block.
  if (flags and 0x80) != 0:
    for flag in BlockFlag:
      if (flags and (2'u8 shl ord(flag))) != 0:
        coding.blockFlags.incl flag
  for r in 0 .. levels:
    coding.precincts[r] = precinctOf(options[6], r, levels - r)
  let (sop, eph) = markersOf(options[15])
  CodingHeader(
    hasCod: true,
    cod: Cod(
      packets: PacketStyle(
        layers: layersOf(options[9]),
        progression: orderOf(options[3]),
        sop: sop,
        eph: eph,
      ),
      coding: coding,
    ),
    hasQuant: true,
    quant: quant,
  )

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  # The seeds do not show which order or marker a byte gives, so it is asked here.
  doAssert orderOf(0) == progLrcp and orderOf(128) == progRlcp
  doAssert orderOf(160) == progRpcl and orderOf(192) == progPcrl
  doAssert orderOf(224) == progCprl
  doAssert markersOf(0) == (false, false) and markersOf(0x18) == (true, false)
  doAssert markersOf(0x60) == (false, true) and markersOf(0x78) == (true, true)
  result = 0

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
  var limits: J2kLimits
  doAssert limitsInForce(request, limits) == j2Ok
  var status = plan(canvas, request, limits, plan)
  for c in 0 ..< canvas.components.len:
    if status == j2Ok:
      var tc: TileComponent
      status = plan.tileComponent(canvas, styles, 0, c, budget, tc, feature)
      result.add tc
  if status != j2Ok:
    result.setLen(0)

func partsOf(data: openArray[byte], count: int, past: int64): seq[Span] {.raises: [].} =
  ## The tile-parts, side by side: a byte for the length of each but the last, which ends at
  ## `past`. Where there are fewer bytes than lengths, one part.
  result = @[]
  var first = Prefix + int64(count)
  if first > data.len:
    result.add Span(offset: Prefix, len: past - Prefix)
  else:
    for i in 0 ..< count:
      let length = min(int64(data[Prefix + i]), data.len - first)
      result.add Span(offset: first, len: length)
      first += length
    result.add Span(offset: first, len: past - first)

func isWithinOne(part: Span, spans: openArray[Span]): bool {.raises: [].} =
  result = false
  for span in spans:
    if part.offset >= span.offset and part.offset + part.len <= span.offset + span.len:
      result = true

proc check(
    spans: openArray[Span], components: openArray[TileComponent], blocks: TileBlocks
) {.raises: [].} =
  ## What must hold for the blocks of any reading: the bytes of each are in the spans, one layer
  ## after another and those of a layer in one span, no byte belongs to two blocks, and each
  ## block is one that the request needs.
  var total = 0'i64
  for kept in blocks.list:
    let
      tc = components[kept.component]
      window = tc.windowOf(kept.resolution, kept.spec.band)
      b = kept.bounds
    doAssert max(b.x0, window.x0) < min(b.x1, window.x1)
    doAssert max(b.y0, window.y0) < min(b.y1, window.y1)
    doAssert kept.spec.passes in
      1'i16 .. int16(maxPasses(kept.spec.planes - kept.spec.zeroPlanes))
    var past = spans[0].offset
    for part in blocks.spans.spans(kept.spec):
      doAssert part.len > 0 and part.offset >= past
      past = part.offset + part.len
      total += part.len
      doAssert part.isWithinOne(spans)
  var there = 0'i64
  for span in spans:
    there += max(span.len, 0) # The input can choose a negative length.
  doAssert total <= there

proc checkInOnePart(
    data: openArray[byte],
    spans: openArray[Span],
    components: openArray[TileComponent],
    memory, work: int64,
    blocks: TileBlocks,
    past: PacketPlace,
) {.raises: [].} =
  ## Parts that were read to the end divide between two packets, and they lie side by side. So the
  ## same bytes in one part give the same, for the same work and memory.
  var
    budget: Budget
    scratch: PacketScratch
    whole: TileBlocks
    ended: PacketPlace
    feature: J2kFeature
  let
    first = spans[0].offset
    joined = Span(offset: first, len: spans[^1].offset + spans[^1].len - first)
  doAssert initBudget(memory, work, 0, budget) == j2Ok
  doAssert readPackets(
    data, [joined], components, nil, budget, scratch, whole, ended, feature
  ) == j2Ok
  doAssert ended.offset == past.offset and whole.list.len == blocks.list.len
  for i, kept in blocks.list:
    doAssert whole.list[i].bounds == kept.bounds
    doAssert whole.list[i].spec.passes == kept.spec.passes
    var bytes: seq[Span]
    for part in whole.spans.spans(whole.list[i].spec):
      bytes.add part
    var at = 0
    for part in blocks.spans.spans(kept.spec):
      doAssert at < bytes.len and bytes[at] == part
      inc at
    doAssert at == bytes.len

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
      spans = data.partsOf(int(data[15] shr 1) and 3, Prefix + there + past)
      memory =
        if data[13] < 0x40:
          int64(data[13]) * 256
        else:
          1'i64 shl 22
      work =
        if data[14] < 0x40:
          int64(data[14]) * 64
        elif data[14] < 0xF0:
          1'i64 shl 20
        else:
          1'i64 shl 22
      # The question that is answered with true, where the work is enough for some.
      last =
        if data[14] < 0xF0:
          0
        else:
          1 + int(data[14] and 3)
    var
      asked = 0
      budget: Budget
      scratch: PacketScratch
      blocks: TileBlocks
      feature: J2kFeature
      first = -1'i64 # Where the first reading ended.
      count = 0
    let stop = proc(): bool {.gcsafe, raises: [].} =
      inc asked
      asked == last
    doAssert initBudget(memory, work, 0, budget) == j2Ok
    # The second reading uses the storage of the first, whatever that one ended with.
    for _ in 0 .. int(data[15] and 1):
      var
        past = PacketPlace(offset: -1)
        counted = 0'i64
      asked = 0
      let status = readPackets(
        data, spans, components, stop, budget, scratch, blocks, past, feature
      )
      doAssert (status == j2Stopped) == (last > 0 and asked == last)
      doAssert last == 0 or asked <= last, "Asked again after it said true"
      if past.offset >= 0:
        let span = spans[past.span]
        doAssert past.offset in span.offset .. span.offset + span.len
      else:
        doAssert status != j2Ok and blocks.list.len == 0
      check(spans, components, blocks)
      if status == j2Ok:
        if first >= 0:
          doAssert past.offset == first and blocks.list.len == count,
            "Read again as before"
        elif spans.len > 1:
          checkInOnePart(data, spans, components, memory, work, blocks, past)
        first = past.offset
        count = blocks.list.len
        # What is held is within the count and the spans, whatever was read before, and in a
        # style of several segments the lengths of a packet: past the first kilobyte up to 43
        # bytes for a header byte, as readPackets says.
        doAssert packetMemory(components, counted, feature) == j2Ok
        var rest = memory - counted - blocks.spans.charged
        if components.len > 0 and severalSegments(components[0].style.coding.blockFlags):
          rest -= 1024 + 43 * there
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
