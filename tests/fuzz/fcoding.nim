## Fuzz COD, COC, QCD, QCC, RGN and style resolution with libFuzzer. The first bytes of the input
## choose the signalled extensions, the marker order, which of the four levels the segments go
## to, the tile and component resolved, the budgets, the number of components and where the
## first segment ends. The same two segments are read as COD and QCD, as COC and QCC, and the
## second one as RGN too.
##
## The last bytes of the input are runs of component settings: which list a run goes to, its
## first component, the step to the next one, how many there are and their value. So a few bytes
## make long lists in any order, with components that come twice. The result is held against a
## plain search through the runs.
##
## Build and run from the project root:
##   nim c --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fcoding.nim
##   bin/fcoding -max_len=512 -max_total_time=60 <corpus folder>

import ../../src/nimJPEG2000io/[budget, coding, codingbytes, types]

const
  Prefix = 10
  RunBytes = 6
  MaxRuns = 8
  Memory = 40_000_000'i64

type
  List = enum
    listCodings
    listQuants
    listRegions

  Run = object ## Settings of one list, whose components go up or down by steps.
    first, step, count: int
    value: uint8 ## 0 to 7: the exponent, the block width less 2, and the shift.

  Level = array[List, seq[Run]] ## What the runs put into one header.

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  result = 0

func u16(data: openArray[byte], at: int): int {.raises: [].} =
  256 * int(data[at]) + int(data[at + 1])

func componentAt(run: Run, i, components: int): int {.raises: [].} =
  result = (run.first + i * run.step) mod components
  if result < 0:
    result += components

func find(runs: seq[Run], component, components: int): tuple[times: int, value: uint8] =
  ## How often `component` is in the runs, and the value it has there.
  result = (0, 0'u8)
  for run in runs:
    for i in 0 ..< run.count:
      if run.componentAt(i, components) == component:
        inc result.times
        result.value = run.value

proc readDefaults(
    data: openArray[byte],
    codSpan, qcdSpan: Span,
    flags: uint8,
    components: int,
    extensions: set[CodingExtension],
    budget: var Budget,
    header: var CodingHeader,
) {.raises: [].} =
  if (flags and 4) != 0:
    discard readQcd(data, qcdSpan, extensions, budget, header)
    discard readQcc(data, qcdSpan, components, extensions, budget, header)
    discard readCoc(data, codSpan, components, extensions, budget, header)
    discard readCod(data, codSpan, extensions, budget, header)
    discard readRgn(data, qcdSpan, components, extensions, budget, header)
  else:
    discard readRgn(data, qcdSpan, components, extensions, budget, header)
    discard readCod(data, codSpan, extensions, budget, header)
    discard readCoc(data, codSpan, components, extensions, budget, header)
    discard readQcd(data, qcdSpan, extensions, budget, header)
    discard readQcc(data, qcdSpan, components, extensions, budget, header)

func ordered(header: CodingHeader): bool {.raises: [].} =
  result = true
  for i in 1 ..< header.codings.len:
    result = result and header.codings[i - 1].id < header.codings[i].id
  for i in 1 ..< header.quants.len:
    result = result and header.quants[i - 1].id < header.quants[i].id
  for i in 1 ..< header.regions.len:
    result = result and header.regions[i - 1].id < header.regions[i].id

proc giveBack(
    header: var CodingHeader, budget: var Budget, memory: int64
) {.raises: [].} =
  doAssert header.release(budget) == j2Ok, "more given back than charged"
  doAssert header.overrideBytes == 0
  doAssert header.codings.len + header.quants.len + header.regions.len == 0
  doAssert budget.charge(costMemory, memory) == j2Ok, "memory stays charged"

proc exerciseSegments(data: openArray[byte]) {.raises: [].} =
  ## The segments as they are, on main and tile level.
  let flags = data[0]
  var extensions: set[CodingExtension]
  if (flags and 1) != 0:
    extensions.incl extPart2
  if (flags and 2) != 0:
    extensions.incl extHt
  let codLen = min(int(data[1]), data.len - Prefix)
  let codSpan = Span(offset: Prefix, len: codLen)
  let qcdSpan = Span(offset: Prefix + codLen, len: data.len - Prefix - codLen)
  let components = 1 + data.u16(6) mod 16384
  let memory = 8 * int64(data[8])
  var budget: Budget
  discard initBudget(memory, 4 * int64(data[4]), 0, budget)
  var header: CodingHeader
  readDefaults(data, codSpan, qcdSpan, flags, components, extensions, budget, header)
  for own in header.codings:
    doAssert int(own.id) < components, "a component that is not there"
  for own in header.quants:
    doAssert int(own.id) < components, "a component that is not there"
  for own in header.regions:
    doAssert int(own.id) < components, "a component that is not there"
    if own.region.kind == regionPart2:
      doAssert extPart2 in extensions and own.region.shift == 0, "Part 2 unsaid"
    else:
      doAssert own.region == Region(shift: own.region.shift)
  doAssert header.finish(budget) in {j2Ok, j2LimitReached}
  var styles = CodingSet(main: header)
  if (flags and 16) != 0:
    styles.tiles.add TileCoding(id: data[5], header: header)
  var style: Style
  let status = resolve(styles, uint16(data[2]), uint16(data[3]), budget, style)
  if status != j2Ok:
    doAssert style == Style(), "failed resolution changed the style"
  elif style.quant.kind != quantPart2:
    doAssert style.quant.count == 1 + 3 * style.coding.levels,
      "not one step per sub-band"
  header.giveBack(budget, memory)

func runsOf(data: openArray[byte], levels: var array[2, Level]) {.raises: [].} =
  var at = data.len - RunBytes
  var runs = 0
  while at >= Prefix and runs < MaxRuns:
    let run = Run(
      first: data.u16(at + 1),
      step: int(cast[int8](data[at + 3])),
      # At most 504, so that eight runs make 4032 entries and an input stays fast.
      count: (int(data[at + 4]) shr 2) shl int(data[at] shr 6),
      value: data[at + 5] and 7,
    )
    let level = int(data[at] and 1)
    let list =
      if (data[at] and 2) != 0:
        listCodings
      elif (data[at] and 4) != 0:
        listRegions
      else:
        listQuants
    levels[level][list].add run
    at -= RunBytes
    inc runs

proc add(
    header: var CodingHeader, run: Run, list: List, components: int, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Reads a segment for each component of the run.
  result = j2Ok
  # The length, the component in one byte or two, and the parameters.
  let start = if components > 256: 4 else: 3
  let past = start + (if list == listCodings: 6 else: 2)
  var bytes: array[10, byte]
  bytes[1] = byte(past)
  case list
  of listCodings:
    bytes[start + 2] = run.value
    bytes[start + 5] = 1
  of listQuants:
    bytes[start + 1] = run.value shl 3
  of listRegions:
    bytes[start + 1] = run.value
  for i in 0 ..< run.count:
    if result == j2Ok:
      let id = run.componentAt(i, components)
      bytes[2] = byte(id shr 8)
      bytes[start - 1] = byte(id and 255)
      let span = Span(len: past)
      result =
        case list
        of listCodings:
          readCoc(bytes, span, components, {}, budget, header)
        of listQuants:
          readQcc(bytes, span, components, {}, budget, header)
        of listRegions:
          readRgn(bytes, span, components, {}, budget, header)

proc fill(
    header: var CodingHeader, level: Level, components: int, budget: var Budget
): J2kStatus {.raises: [].} =
  result = j2Ok
  for list, runs in level:
    for run in runs:
      if result == j2Ok:
        result = header.add(run, list, components, budget)
  let finished = header.finish(budget)
  if result == j2Ok:
    result = finished
  doAssert header.ordered, "out of order, or a component twice"

proc exerciseLists(data: openArray[byte]) {.raises: [].} =
  ## Long lists on main and tile level, held against the runs they were made of.
  var levels: array[2, Level]
  runsOf(data, levels)
  let components = 1 + data.u16(6) mod 16384
  let component = data.u16(2) mod components
  let memory =
    if (data[0] and 32) != 0:
      1024 * int64(data[8])
    else:
      Memory
  let work =
    if (data[0] and 64) != 0:
      256 * int64(data[9])
    else:
      Memory
  var budget: Budget
  discard initBudget(memory, work, 0, budget)
  var styles = CodingSet(tiles: @[TileCoding(id: 1)])
  let status = [
    styles.main.fill(levels[0], components, budget),
    styles.tiles[0].header.fill(levels[1], components, budget),
  ]
  var values: array[List, uint8]
  var twice = false
  for level in levels:
    for list, runs in level:
      let own = runs.find(component, components)
      twice = twice or own.times > 1
      if own.times > 0:
        values[list] = own.value
  if status == [j2Ok, j2Ok]:
    doAssert not twice, "a component twice"
    styles.main.hasCod = true
    styles.main.hasQuant = true
    styles.main.cod.coding.wavelet = wave53
    styles.main.cod.coding.blockWidth = 2
    styles.main.quant.count = 1
    var ample: Budget
    discard initBudget(0, 100, 0, ample)
    var style: Style
    doAssert resolve(styles, 1, uint16(component), ample, style) == j2Ok
    doAssert style.coding.blockWidth == values[listCodings] + 2,
      "another component's coding"
    doAssert style.quant.steps[0].exponent == int16(values[listQuants]),
      "another one's steps"
    doAssert style.region == Region(shift: values[listRegions]), "another one's region"
  else:
    for s in status:
      doAssert s in {j2Ok, j2BadHeader, j2LimitReached}
  doAssert styles.tiles[0].header.release(budget) == j2Ok
  styles.main.giveBack(budget, memory)

proc exercise(data: openArray[byte]) {.raises: [].} =
  if data.len >= Prefix:
    exerciseSegments(data)
    exerciseLists(data)

proc testOneInput(
    data: ptr UncheckedArray[byte], len: int
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if len > 0:
    exercise(data.toOpenArray(0, len - 1))
  result = 0
