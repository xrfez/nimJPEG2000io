## Fuzz the packets of a tile with libFuzzer. The first 18 bytes of the input choose, by byte:
## 0 and 1 the width and height of the tile; 2 where it starts; 3 the number of components (the low
## two bits) and the order of the packets (the high three: LRCP for 0 to 3, then RLCP, RPCL, PCRL
## and CPRL); 4 the levels, the settings of single components and the reduction; 5 the block size;
## 6 the precinct size; 7 the guard bits and exponents; 8 the wavelet (bit 0) and the block styles
## (bits 1 to 6, in the order of T.800 Table A.19, none unless bit 7 is set); 9 the number of
## layers; 10 and 11 the request; 12 where the packets end; 13 and 14 the limits and the question
## that `stop` answers with true; 15 whether they are read twice (bit 0), in how many tile-parts
## they lie (bits 1 and 2), SOP markers (bits 3 and 4, both set) and EPH markers (bits 5 and 6,
## both set); 16 whether the tile changes its order (bits 6 and 7, both set) and in how many
## volumes (bits 0 to 2, plus one), whether a component has a region of interest (bits 3 and 4,
## both set) and which (bit 5: the last, else the first); 17 the shift of that region, at least 1.
## The rest are the volumes (POC), four bytes each as `volumeOf` reads them, the length of each
## part but the last, a byte each, and the packets. Seeds made before bytes 16 and 17 have two
## zeros there, and so mean what they did.
## With bit 3 of byte 4 and bit 7 of byte 15, the headers of the packets stand apart, as PPM and
## PPT give them. Then two bytes behind the volumes, the low one first, tell their length, taken
## modulo one more than the bytes behind those two. The headers follow, and the parts hold the
## bodies alone.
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
## that the request wants. `volumes` holds the first tile-part of the first tile of rgb53poc2,
## its RLCP volume given as two, one for each resolution. `region` holds all packets of
## grey53roiwholecomponent, with the shift of its RGN. `apart` holds the first tile of grey53ppt,
## its headers apart; `apart-headers-end` lacks the last 8 bytes of these headers, and
## `apart-data-end` the last 100 of the data. `apart-sop-divided` is two empty packets whose
## headers stand apart, in two parts that divide the SOP in front of the first: a span that ends
## inside that marker is `j2CutData`. An FF that ends a part, with 91 in the next, is left unread
## and is not compared with the parts joined.
## What each named seed is named for is asserted at the start.
## From an empty corpus hardly an input reaches a block.
##
## Build and run from the project root:
##   nim c -d:release --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fpackets.nim
##   mkdir -p bin/corpus-fpackets
##   bin/fpackets -max_len=1024 -max_total_time=90 bin/corpus-fpackets tests/fuzz/seeds/fpackets

import std/assertions
import
  ../../src/nimJPEG2000io/
    [budget, changes, coding, grid, layout, packets, segments, types]

const Prefix = 18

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

func headersApart(options: openArray[byte]): bool {.raises: [].} =
  ## One bit of each of two bytes, so a quarter of the codes.
  (options[4] and 0x08) != 0 and (options[15] and 0x80) != 0

func volumeOf(code: openArray[byte]): OrderChange {.raises: [].} =
  ## A volume as `readPoc` could give it, from four bytes: the order; where the resolutions start
  ## (low three bits) and how many there are (high four, plus one); the same of the components,
  ## with a start in the low two bits; and the layers. A tile has at most 8 resolutions and 4
  ## components, so a volume can lie inside it, reach past it or stand outside.
  let
    resolution = code[1] and 7
    component = uint16(code[2] and 3)
  OrderChange(
    progression: ProgressionOrder(code[0] mod 5),
    firstResolution: resolution,
    pastResolution: resolution + 1 + (code[1] shr 4),
    firstComponent: component,
    pastComponent: component + 1 + uint16(code[2] shr 4),
    pastLayer: layersOf(code[3]),
  )

func volumeCount(data: openArray[byte]): int {.raises: [].} =
  ## Those that byte 16 asks for, as far as the input has their bytes.
  if (data[16] and 0xC0) == 0xC0:
    result = min(1 + int(data[16] and 7), (data.len - Prefix) div 4)
  else:
    result = 0

func stylesOf(data: openArray[byte]): CodingSet {.raises: [].} =
  ## The headers of the tile: what the prefix says, and the volumes behind it.
  let
    levels = int(data[4] and 7)
    last = uint16(data[3] and 3)
  result = CodingSet(main: styleOf(data, levels))
  if (data[4] and 0x20) != 0 and levels > 0:
    # A COC: the last component has other levels than the rest.
    result.main.codings =
      @[ComponentCoding(id: last, coding: styleOf(data, levels - 1).cod.coding)]
  if (data[4] and 0x10) != 0:
    # A QCC: the last component has other guard bits and exponents. Its steps, one for each
    # sub-band of the main levels, are enough with and without the COC.
    let reversible = (data[8] and 1) != 0
    result.main.quants = @[
      ComponentQuant(id: last, quant: quantOf(data[7] xor data[3], levels, reversible))
    ]
  if (data[16] and 0x18) == 0x18:
    let id = if (data[16] and 0x20) != 0: last else: 0'u16
    result.main.regions = @[
      ComponentRegion(
        id: id, region: Region(kind: regionMaxshift, shift: max(data[17], 1))
      )
    ]
  for i in 0 ..< data.volumeCount:
    let at = Prefix + 4 * i
    result.main.changes.add volumeOf(data.toOpenArray(at, at + 3))

proc componentsOf(
    options: openArray[byte], styles: CodingSet
): seq[TileComponent] {.raises: [].} =
  ## The tile as the headers would give it. Empty when the plan refuses the request.
  let
    canvas = canvasOf(options)
    width = canvas.image.x1 - canvas.image.x0
    height = canvas.image.y1 - canvas.image.y0
  var
    request = J2kOptions(reduce: int(options[4] shr 6))
    budget: Budget
    plan: Plan
    feature: J2kFeature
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
  elif options.headersApart:
    for tc in result.mitems:
      tc.style.headers = headersInParts

func partsOf(
    data: openArray[byte], head, count: int, past: int64
): seq[Span] {.raises: [].} =
  ## The tile-parts, side by side behind the `head` bytes of prefix and volumes: a byte for the
  ## length of each but the last, which ends at `past`. Where there are fewer bytes than lengths,
  ## one part.
  result = @[]
  var first = int64(head) + count
  if first > data.len:
    result.add Span(offset: head, len: past - head)
  else:
    for i in 0 ..< count:
      let length = min(int64(data[head + i]), data.len - first)
      result.add Span(offset: first, len: length)
      first += length
    result.add Span(offset: first, len: past - first)

type Division = object ## Where the headers and the packets of an input lie.
  headers: Slice[int] ## Empty when they stand in the packets.
  body: int ## The bytes behind the headers: the part lengths and the packets.
  spans: seq[Span]

func divisionOf(data: openArray[byte]): Division {.raises: [].} =
  var head = Prefix + 4 * data.volumeCount
  result = Division(headers: head .. head - 1)
  if data.headersApart and data.len - head >= 2:
    let
      rest = data.len - head - 2
      length = (int(data[head]) + 256 * int(data[head + 1])) mod (rest + 1)
    result.headers = head + 2 ..< head + 2 + length
    head += 2 + length
  result.body = data.len - head
  # Mostly the whole rest of the input, at times up to 8 bytes less or 7 more.
  let past =
    if data[12] >= 0xF0:
      int64(data[12]) - 0xF8
    else:
      0
  result.spans = data.partsOf(head, int(data[15] shr 1) and 3, int64(data.len) + past)

func sopUnread(data: openArray[byte], spans: openArray[Span]): bool {.raises: [].} =
  ## Whether a part ends on FF and the next begins with 91. `skipSop` leaves that FF unread, so
  ## the parts joined can take the marker and stop later. A cut further into the marker is
  ## `j2CutData` and is not compared.
  result = false
  for i in 1 .. spans.high:
    let
      start = int(spans[i].offset)
      prev = spans[i - 1]
    if spans[i].len > 0 and prev.len > 0 and prev.offset + prev.len == int64(start) and
        start > 0 and start < data.len and data[start - 1] == 0xFF and
        data[start] == 0x91:
      result = true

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
    doAssert kept.spec.passes in 1'i16 .. int16(maxPasses(kept.spec.codedPlanes))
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
    changes: openArray[OrderChange],
    memory, work: int64,
    blocks: TileBlocks,
    past: PacketPlace,
    headers: openArray[byte],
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
    data,
    [joined],
    components,
    nil,
    budget,
    scratch,
    whole,
    ended,
    feature,
    changes,
    headers,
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

proc checkHeld(
    components: openArray[TileComponent],
    changes: openArray[OrderChange],
    headerBytes: int,
    left: int64,
    budget: var Budget,
) {.raises: [].} =
  ## What is held is within the count and the spans, whatever was read before, and in a style of
  ## several segments the lengths of a packet: past the first kilobyte up to 43 bytes for a
  ## header byte, as readPackets says. `left` is the limit less the spans.
  var
    counted = 0'i64
    feature: J2kFeature
  doAssert packetMemory(components, counted, feature, changes) == j2Ok
  var rest = left - counted
  if components.len > 0 and severalSegments(components[0].style.coding.blockFlags):
    rest -= 1024 + 43 * int64(headerBytes)
  if rest > 0:
    doAssert budget.charge(costMemory, rest) == j2Ok
    doAssert budget.releaseMemory(rest) == j2Ok

proc checkSuccess(
    data: openArray[byte],
    spans: openArray[Span],
    components: openArray[TileComponent],
    changes: openArray[OrderChange],
    memory, work: int64,
    blocks: TileBlocks,
    past: PacketPlace,
    headers: openArray[byte],
    headerBytes: int,
    budget: var Budget,
    again: bool,
    ended: int64,
    count: int,
) {.raises: [].} =
  ## A reading that succeeded: the same as the first, or the parts joined, and within its memory.
  if again:
    doAssert past.offset == ended and blocks.list.len == count, "Read again as before"
  elif spans.len > 1 and not data.sopUnread(spans):
    checkInOnePart(
      data, spans, components, changes, memory, work, blocks, past, headers
    )
  checkHeld(components, changes, headerBytes, memory - blocks.spans.charged, budget)

type Outcome = object ## What the last reading of an input gave.
  first: J2kStatus ## That of the first reading, which has all of the work.
  status: J2kStatus
  bytes: int64 ## Those in blocks.
  past: PacketPlace

proc fuzz(data: openArray[byte]): Outcome {.raises: [].} =
  result = Outcome(status: j2InvalidRequest)
  if data.len >= Prefix:
    let
      styles = stylesOf(data)
      components = componentsOf(data.toOpenArray(0, Prefix - 1), styles)
      division = data.divisionOf
      spans = division.spans
      headers = division.headers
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
    for reading in 0 .. int(data[15] and 1):
      var past = PacketPlace(offset: -1)
      asked = 0
      let status = readPackets(
        data,
        spans,
        components,
        stop,
        budget,
        scratch,
        blocks,
        past,
        feature,
        styles.changesOf(0),
        data.toOpenArray(headers.a, headers.b),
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
        let headerBytes = if data.headersApart: headers.len else: division.body
        checkSuccess(
          data,
          spans,
          components,
          styles.changesOf(0),
          memory,
          work,
          blocks,
          past,
          data.toOpenArray(headers.a, headers.b),
          headerBytes,
          budget,
          first >= 0,
          first,
          count,
        )
        first = past.offset
        count = blocks.list.len
      if reading == 0:
        result.first = status
      result.status = status
      result.past = past
      result.bytes = 0
      for kept in blocks.list:
        for part in blocks.spans.spans(kept.spec):
          result.bytes += part.len
    doAssert scratch.release(budget) == j2Ok
    doAssert blocks.release(budget) == j2Ok
    doAssert budget.charge(costMemory, memory) == j2Ok, "All memory is given back"

type Seed = object ## A kept seed and what it is named for.
  name, bytes: string
  flags: set[BlockFlag]
  order: ProgressionOrder ## Of COD.
  volumes: seq[tuple[order: ProgressionOrder, resolutions: Slice[int]]]
  shift: int
  sop, eph: bool
  status: J2kStatus
  noBytes: bool ## No block gets any.
  layers: int ## Where the name tells them.
  parts: int ## Where there are several. Of three-layers, one is empty.
  split: int ## Where a part boundary cuts an SOP, after this many of its bytes.
  blocks: int ## Code-blocks in each layer, where the name is about them.
  apart: tuple[headers, data: int] ## Lengths, where the headers stand apart.

template seed(file: string, fields: varargs[untyped]): Seed =
  Seed(name: file, bytes: staticRead("seeds/fpackets/" & file), fields)

const ThreeLayers = staticRead("seeds/fpackets/three-layers")

const Seeds = [
  seed("style-reset", flags: {flagReset}),
  seed("style-causal", flags: {flagCausal}),
  seed("style-pterm", flags: {flagPredictable}),
  seed("style-segsym", flags: {flagSegmentation}),
  seed("style-bypass", flags: {flagBypass}),
  seed("style-termall", flags: {flagTerminateAll}),
  seed("style-bypass-termall", flags: {flagBypass, flagTerminateAll}),
  seed("rgb53rlcp", order: progRlcp),
  seed("rgb53rpcl", order: progRpcl),
  seed("rgb53pcrl", order: progPcrl),
  seed("rgb53cprl", order: progCprl),
  seed("sop-eph", sop: true, eph: true),
  seed("volumes", volumes: @[(progRlcp, 0 .. 0), (progRlcp, 1 .. 1)]),
  seed("region", shift: 12),
  seed("parts-between", noBytes: true, layers: 3, parts: 4),
  seed("parts-inside", status: j2CutData, noBytes: true, layers: 3, parts: 4),
  seed("stopped", status: j2Stopped, noBytes: true, layers: 30, blocks: 32_768),
  seed("three-layers", noBytes: true, layers: 3),
  seed("twenty-layers", noBytes: true, layers: 20),
  seed("apart", apart: (38, 961)),
  seed("apart-headers-end", status: j2CutData, apart: (30, 961)),
  seed("apart-data-end", status: j2CutData, apart: (38, 861)),
  seed(
    "apart-sop-divided",
    status: j2CutData,
    sop: true,
    noBytes: true,
    apart: (2, 7),
    parts: 2,
    split: 3,
  ),
]

proc check(seed: Seed) {.raises: [].} =
  ## A change to what a byte means must not leave a seed with another meaning than its name.
  let
    data = @(seed.bytes.toOpenArrayByte(0, seed.bytes.high))
    styles = stylesOf(data)
    components = componentsOf(data.toOpenArray(0, Prefix - 1), styles)
  doAssert components.len > 0, seed.name
  let style = components[0].style
  doAssert style.coding.blockFlags == seed.flags, seed.name
  doAssert style.packets.progression == seed.order, seed.name
  doAssert (style.packets.sop, style.packets.eph) == (seed.sop, seed.eph), seed.name
  doAssert int(style.region.shift) == seed.shift, seed.name
  let changes = styles.changesOf(0)
  doAssert changes.len == seed.volumes.len, seed.name
  for i, (order, resolutions) in seed.volumes:
    doAssert changes[i].progression == order, seed.name
    doAssert int(changes[i].firstResolution) == resolutions.a, seed.name
    doAssert int(changes[i].pastResolution) == resolutions.b + 1, seed.name
  if seed.layers > 0:
    doAssert int(style.packets.layers) == seed.layers, seed.name
  if seed.blocks > 0:
    let
      image = canvasOf(data).image
      area = (image.x1 - image.x0) * (image.y1 - image.y0)
      side = style.coding.blockWidth + style.coding.blockHeight
    doAssert style.coding.levels == 0 and area shr side == seed.blocks, seed.name
  let division = data.divisionOf
  doAssert data.headersApart == (seed.apart != (0, 0)), seed.name
  if data.headersApart:
    doAssert (division.headers.len, division.body) == seed.apart, seed.name
  doAssert division.spans.len == max(seed.parts, 1), seed.name
  if seed.split > 0:
    let start = int(division.spans[0].offset)
    doAssert division.spans[0].len == int64(seed.split), seed.name
    doAssert start + 1 < data.len and data[start] == 0xFF and data[start + 1] == 0x91,
      seed.name
  let outcome = fuzz(data)
  doAssert outcome.first == seed.status, seed.name
  # After a stop the second reading has only the work that is left.
  doAssert outcome.status == seed.status or seed.status == j2Stopped, seed.name
  doAssert (outcome.bytes == 0) == seed.noBytes, seed.name
  if seed.parts > 0 and seed.layers > 0:
    # The packets of three-layers, divided. Read to the end, the last part is reached, so every
    # division lies between two packets; else one lies inside a packet.
    var joined: string
    var empty = 0
    for span in division.spans:
      empty += int(span.len == 0)
      for i in span.offset ..< span.offset + span.len:
        joined.add char(data[int(i)])
    doAssert empty == 1, seed.name
    doAssert joined == ThreeLayers[Prefix ..^ 1], seed.name
    if outcome.status == j2Ok:
      doAssert outcome.past.span == division.spans.high, seed.name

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
  # A quarter of the codes, and no seed from before has either bit.
  var options: array[Prefix, byte]
  options[4] = 0x08
  doAssert not options.headersApart
  options[15] = 0x80
  doAssert options.headersApart
  options[4] = 0
  doAssert not options.headersApart
  for seed in Seeds:
    check(seed)
  result = 0

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if size > 0 and size <= csize_t(high(int)):
    discard fuzz(data.toOpenArray(0, int(size) - 1))
  result = 0
