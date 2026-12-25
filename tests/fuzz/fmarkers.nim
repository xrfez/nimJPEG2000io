## Fuzz the main header with libFuzzer. The first bytes of the input choose the budgets for
## memory and work, where the codestream's span starts and ends, and where a second reading of
## the same bytes is cut.
##
## The seeds in `seeds/fmarkers` have a POC, which a minute from an empty corpus did not reach, or
## a PPM in several segments, one of them with a number left out.
##
## Build and run from the project root:
##   nim c --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fmarkers.nim
##   bin/fmarkers -max_len=512 -max_total_time=60 <corpus folder> tests/fuzz/seeds/fmarkers

import
  ../../src/nimJPEG2000io/[budget, changes, coding, grid, markers, order, packed, types]

const Prefix = 6

type Outcome = object
  status: J2kStatus
  canvas: Canvas
  styles: CodingSet
  header: MainHeader

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  result = 0

proc read(data: openArray[byte], span: Span): Outcome {.raises: [].} =
  var budget: Budget
  discard initBudget(128 * int64(data[0]), 8 * int64(data[1]), 0, budget)
  result = Outcome()
  result.status =
    readMainHeader(data, span, budget, result.canvas, result.styles, result.header)
  var styles = result.styles
  let components = int64(result.canvas.components.len) * sizeof(Component)
  doAssert release(styles.main, budget) == j2Ok, "more given back than charged"
  doAssert release(styles.ppm, budget) == j2Ok, "more given back than charged"
  doAssert budget.charge(costMemory, 128 * int64(data[0]) - components) == j2Ok,
    "memory stays charged"

proc check(data: openArray[byte], span: Span, r: Outcome) {.raises: [].} =
  let whole = r.canvas.components.len > 0
  doAssert not whole or validate(r.canvas) == j2Ok, "a canvas that is not valid"
  for i, own in r.styles.main.codings:
    doAssert int(own.id) < r.canvas.components.len, "a component that is not there"
    doAssert i == 0 or r.styles.main.codings[i - 1].id < own.id, "COC out of order"
  for i, own in r.styles.main.quants:
    doAssert int(own.id) < r.canvas.components.len, "a component that is not there"
    doAssert i == 0 or r.styles.main.quants[i - 1].id < own.id, "QCC out of order"
  for i, own in r.styles.main.regions:
    doAssert int(own.id) < r.canvas.components.len, "a component that is not there"
    doAssert i == 0 or r.styles.main.regions[i - 1].id < own.id, "RGN out of order"
    doAssert own.region.kind == regionMaxshift or extPart2 in r.header.extensions,
      "Part 2 unsaid"
  for change in r.styles.main.changes:
    doAssert change.part == 0, "a tile-part's volume in the main header"
    let volume = change.bounds
    for (extent, most) in {
      volume.layers: 65535'i64, volume.resolutions: 33'i64, volume.components: 16384'i64
    }:
      doAssert extent.first in 0 ..< extent.past and extent.past <= most,
        "an empty volume"
  doAssert changesOf(r.styles, 0) == r.styles.main.changes
  for i, segment in r.styles.ppm.segments:
    doAssert segment.id in r.styles.ppm.numbers, "a PPM whose number was not kept"
    doAssert i == 0 or r.styles.ppm.segments[i - 1].id < segment.id, "PPM out of order"
    let start = segment.bytes.offset
    doAssert segment.bytes.len > 0 and
      start + segment.bytes.len <= span.offset + span.len,
      "a PPM of nothing or past the codestream"
    doAssert data[int(start) - 1] == segment.id, "a PPM of another number"
  doAssert r.styles.packed.len == 0
  if r.status == j2Ok:
    doAssert whole and r.styles.main.hasCod and r.styles.main.hasQuant,
      "records missing"
    doAssert r.header.sot > span.offset and r.header.sot + 2 <= span.offset + span.len
    doAssert data[int(r.header.sot)] == 0xFF and data[int(r.header.sot) + 1] == 0x90
  elif r.status == j2UnsupportedFeature:
    doAssert whole and r.header.feature in MarkersUnsupportedFeatures, "wrong refusal"
    doAssert r.header.marker != 0, "a refusal without its marker"
  else:
    doAssert r.status in {j2CutData, j2BadHeader, j2LimitReached, j2InvalidRequest}

proc exercise(data: openArray[byte]) {.raises: [].} =
  if data.len >= Prefix:
    let start = int64(data[2]) - 8 # Also before the data, and past its end.
    let span = Span(offset: Prefix + start, len: int64(data.len) - int64(data[3]))
    check(data, span, read(data, span))

    let all = Span(offset: Prefix, len: data.len - Prefix)
    let full = read(data, all)
    check(data, all, full)
    let cut =
      Span(offset: Prefix, len: min(256 * int64(data[4]) + int64(data[5]), all.len))
    let part = read(data, cut)
    check(data, cut, part)
    # A cut header is never called damaged, unless it is.
    if full.status == j2Ok:
      let past = cut.offset + cut.len >= full.header.sot + 2
      doAssert part.status == (if past: j2Ok else: j2CutData), "wrong status when cut"
    elif full.status == j2UnsupportedFeature:
      doAssert part.status in {j2UnsupportedFeature, j2CutData},
        "wrong refusal when cut"

proc testOneInput(
    data: ptr UncheckedArray[byte], len: int
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if len > 0:
    exercise(data.toOpenArray(0, len - 1))
  result = 0
