## Fuzz COD, QCD, and style resolution with libFuzzer. The first bytes of the input choose the
## signalled extensions, the marker order, which of the four levels the segments go to, the tile
## and component resolved, the work budget and where the COD segment ends.
##
## Build and run from the project root:
##   nim c --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fcoding.nim
##   bin/fcoding -max_len=512 -max_total_time=60 <corpus folder>

import ../../src/nimJPEG2000io/[budget, coding, types]

const Prefix = 6

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  result = 0

proc readHeader(
    data: openArray[byte],
    codLen: int,
    qcdFirst: bool,
    extensions: set[CodingExtension],
    budget: var Budget,
    header: var CodingHeader,
) {.raises: [].} =
  let codSpan = Span(offset: Prefix, len: codLen)
  let qcdSpan = Span(offset: Prefix + codLen, len: data.len - Prefix - codLen)
  if qcdFirst:
    discard readQcd(data, qcdSpan, extensions, budget, header)
    discard readCod(data, codSpan, extensions, budget, header)
  else:
    discard readCod(data, codSpan, extensions, budget, header)
    discard readQcd(data, qcdSpan, extensions, budget, header)

func placed(header: CodingHeader, flags, id: uint8): CodingSet {.raises: [].} =
  ## The header as main defaults, and by two bits also as overrides of tile and component `id`.
  result = CodingSet(main: header)
  let component = ComponentCoding(
    id: id,
    hasCoding: header.hasCod,
    coding: header.cod.coding,
    hasQuant: header.hasQuant,
    quant: header.quant,
  )
  if (flags and 8) != 0:
    result.main.components.add component
  if (flags and 16) != 0:
    result.tiles.add TileCoding(id: id, header: header)
    result.tiles[0].header.components.add component

proc exercise(data: openArray[byte]) {.raises: [].} =
  if data.len >= Prefix:
    let flags = data[0]
    var extensions: set[CodingExtension]
    if (flags and 1) != 0:
      extensions.incl extPart2
    if (flags and 2) != 0:
      extensions.incl extHt
    let codLen = min(int(data[1]), data.len - Prefix)
    var budget: Budget
    discard initBudget(0, 4 * int64(data[4]), 0, budget)
    var header: CodingHeader
    readHeader(data, codLen, (flags and 4) != 0, extensions, budget, header)
    var style: Style
    let status = resolve(
      placed(header, flags, data[5]), uint16(data[2]), uint16(data[3]), budget, style
    )
    if status != j2Ok:
      doAssert style == Style(), "failed resolution changed the style"
    elif style.quant.kind != quantPart2:
      doAssert style.quant.count == 1 + 3 * style.coding.levels,
        "not one step per sub-band"

proc testOneInput(
    data: ptr UncheckedArray[byte], len: int
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if len > 0:
    exercise(data.toOpenArray(0, len - 1))
  result = 0
