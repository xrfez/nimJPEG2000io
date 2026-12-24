## Fuzz COD, QCD, and style resolution with libFuzzer. The prefix selects the capabilities,
## marker order, COD span length, tile and component IDs, and work budget.

import ../../src/nimJPEG2000io/[budget, coding, types]

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  result = 0

proc exercise(data: openArray[byte]) {.raises: [].} =
  const prefix = 5
  if data.len >= prefix:
    let flags = data[0]
    var extensions: set[CodingExtension]
    if (flags and 1) != 0:
      extensions.incl extPart2
    if (flags and 2) != 0:
      extensions.incl extHt
    let codLen = min(int(data[1]), data.len - prefix)
    let codSpan = Span(offset: prefix, len: codLen)
    let qcdSpan = Span(offset: prefix + codLen, len: data.len - prefix - codLen)
    var budget: Budget
    discard initBudget(0, 4 * int64(data[4]), 0, budget)
    var styles: CodingSet
    if (flags and 4) == 0:
      discard readCod(data, codSpan, extensions, budget, styles.main)
      discard readQcd(data, qcdSpan, budget, styles.main)
    else:
      discard readQcd(data, qcdSpan, budget, styles.main)
      discard readCod(data, codSpan, extensions, budget, styles.main)
    var resolved: Style
    discard resolve(styles, uint16(data[2]), uint16(data[3]), budget, resolved)

proc testOneInput(
    data: ptr UncheckedArray[byte], len: int
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if len > 0:
    exercise(data.toOpenArray(0, len - 1))
  result = 0
