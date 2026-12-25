## Decodes two code-blocks one after the other with the same scratch: ten bytes of options for
## each, then the bytes both share. The second must come out as it does with fresh scratch.
## Build and run from the root of the repository:
##   nim c -d:release --cc:clang --noMain:on --panics:on --debugger:native \
##     -d:noSignalHandler -d:useMalloc \
##     --passC:-fsanitize=fuzzer,address,undefined --passL:-fsanitize=fuzzer,address,undefined \
##     --path:src -o:bin/fpasses tests/fuzz/fpasses.nim &&
##     bin/fpasses -max_len=4096 -max_total_time=60

import std/assertions
import nimJPEG2000io/[budget, coding, passes, segments, tables, types]

proc NimMain() {.importc, cdecl, raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr cstringArray
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  NimMain()
  result = 0

const Options = 10

type Request = object
  spec: BlockSpec
  style: Style
  joined: BlockBytes

proc readRequest(options, bytes: openArray[byte], request: var Request): bool =
  ## False when the options do not make a block.
  var feature: J2kFeature
  let
    # Most blocks are small, so that more inputs run in the same time.
    large = (options[7] and 0x70) == 0x70
    width =
      if large:
        1 + (int64(options[0]) or (int64(options[1] and 0x0F) shl 8))
      else:
        1 + int64(options[0] mod 12)
    height =
      if large:
        1 + (int64(options[2]) or (int64(options[1] shr 4) shl 8))
      else:
        1 + int64(options[2] mod 12)
    planes = int(options[3] mod 40)
  result =
    initBlock(width, height, SubBand(options[4] and 3), planes, request.spec, feature) ==
    j2Ok
  if result:
    discard request.spec.setZeroPlanes(int(options[5] mod 40))
    # Up to 127 passes: also more than any block has planes for.
    request.spec.passes = int16(options[6] and 0x7F)
    for flag in BlockFlag:
      # Styles that are refused are rare, so that most inputs reach the passes.
      if options[7] >= 0xF0 and (options[8] and (1'u8 shl ord(flag))) != 0:
        request.style.coding.blockFlags.incl flag
    if options[7] == 0xEF:
      request.style.coding.blockCoder = BlockCoder(options[8] mod 3)
    request.joined.copied = (options[4] and 0x80) != 0
    if request.joined.copied:
      request.joined.storage = @bytes
    # Mostly inside the bytes, at times past them.
    request.joined.span =
      Span(offset: int64(options[8] and 0x0F), len: bytes.len - int64(options[9]))

proc run(
    request: Request,
    bytes: openArray[byte],
    scratch: var BlockScratch,
    coeff: var Coeff,
    budget: var Budget,
): J2kStatus =
  var feature: J2kFeature
  let spec = request.spec
  result = decodeBlock(
    spec, request.style, bytes, request.joined, scratch, coeff, budget, feature
  )
  if result == j2UnsupportedFeature:
    doAssert feature in PassesUnsupportedFeatures
  if result == j2Ok:
    let coded = spec.planes - spec.zeroPlanes
    for i in 0 ..< coeff.width * coeff.height:
      let
        known = int(coeff.known[i])
        missing = spec.planes - known
      doAssert known >= spec.zeroPlanes and missing >= 0
      doAssert coeff.magnitude[i] >= 0 and coeff.magnitude[i] < 1'i64 shl coded
      doAssert (coeff.magnitude[i] and ((1'i64 shl missing) - 1)) == 0
      doAssert not coeff.negative[i] or coeff.magnitude[i] != 0

func sameBlock(a, b: Coeff): bool =
  ## Compares what belongs to the block: the rest of the arrays may hold anything.
  result = a.width == b.width and a.height == b.height
  if result:
    for i in 0 ..< a.width * a.height:
      if a.negative[i] != b.negative[i] or a.magnitude[i] != b.magnitude[i] or
          a.known[i] != b.known[i]:
        return false

proc fuzz(data: openArray[byte]) =
  if data.len >= 2 * Options:
    var
      budget, ample: Budget
      scratch, freshScratch: BlockScratch
      coeff, freshCoeff: Coeff
      first, second: Request
    template bytes(): untyped =
      data.toOpenArray(2 * Options, data.high)

    # A limit in one input of sixteen: too little memory or too little work.
    let limited = (data[7] and 0x0F) == 0
    discard initBudget(
      (if limited: int64(data[8]) * 1024 else: high(int64)),
      (if limited: int64(data[9]) * 1024 else: high(int64)),
      0,
      budget,
    )
    discard initBudget(high(int64), high(int64), 0, ample)
    if readRequest(data.toOpenArray(0, Options - 1), bytes, first):
      discard run(first, bytes, scratch, coeff, budget)
    if readRequest(data.toOpenArray(Options, 2 * Options - 1), bytes, second):
      let status = run(second, bytes, scratch, coeff, budget)
      if status != j2LimitReached:
        doAssert run(second, bytes, freshScratch, freshCoeff, ample) == status
        if status == j2Ok:
          doAssert sameBlock(coeff, freshCoeff)
    doAssert scratch.release(budget) == j2Ok
    doAssert coeff.release(budget) == j2Ok

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if size > 0 and size <= csize_t(high(int)):
    fuzz(data.toOpenArray(0, int(size) - 1))
  result = 0
