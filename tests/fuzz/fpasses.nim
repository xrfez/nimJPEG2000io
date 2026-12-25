## Decodes two code-blocks one after the other with the same scratch: twelve bytes of options
## for each, of which the last is the shift of a region of interest, then the bytes both share.
## The second must come out as it does with fresh scratch.
## When the style makes several segments, the shared bytes begin with a length for each piece
## that `split` cuts the passes into, a few passes at a time as packets bring them.
## The reused scratch and coefficients live on from input to input and are released every few
## hundred: a failure that depends on an earlier block may not show with its input alone.
## The seeds are three blocks with all their passes, 64x64, 4096x1 and 5x11, one of 5x11 with
## every pass terminated, one of 5x11 with raw passes, two of 5x11 with every option of the
## style, one of them with a wrong segmentation symbol, and one of 5x11 with a region of interest.
## Build from the root of the repository, run the seeds once, then fuzz from an empty corpus:
## the seeds are large blocks, and mutating them leaves time for far fewer inputs.
##   nim c -d:release --cc:clang --noMain:on --panics:on --debugger:native \
##     -d:noSignalHandler -d:useMalloc \
##     --passC:-fsanitize=fuzzer,address,undefined --passL:-fsanitize=fuzzer,address,undefined \
##     --path:src -o:bin/fpasses tests/fuzz/fpasses.nim &&
##     mkdir -p bin/corpus-fpasses &&
##     bin/fpasses -runs=0 tests/fuzz/seeds/fpasses &&
##     bin/fpasses -max_len=4096 -max_total_time=60 bin/corpus-fpasses

import std/assertions
import nimJPEG2000io/[budget, coding, passes, segments, tables, types]

proc NimMain() {.importc, cdecl, raises: [].}

const
  Options = 12
  Rounds = 500 ## Inputs between two releases of the reused storage.

type
  Request = object
    spec: BlockSpec
    style: Style
    joined: BlockBytes
    damaged: bool ## A segment was moved after `join`, so the request may be refused.
    foreign: bool ## The default style with segments, which must be refused.

  Storage = object ## What decoding a block uses again, and the budget it is charged to.
    scratch: BlockScratch
    coeff: Coeff
    budget: Budget

var
  reused: Storage # libFuzzer hands no state to its calls.
  inputs = 0

proc initialize(
    argc: ptr cint, argv: ptr cstringArray
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  NimMain()
  doAssert initBudget(high(int64), high(int64), 0, reused.budget) == j2Ok
  result = 0

proc joinPieces(options, bytes: openArray[byte], request: var Request) =
  ## Cuts the bytes after the lengths into pieces. Those past the end are empty.
  var
    budget: Budget
    list: BlockSpans
    fed = request.spec
    runs: Runs
    feature: J2kFeature
    at = int64(request.spec.passes)
    piece = 0
  let
    passes = min(int(request.spec.passes), maxPasses(fed.codedPlanes))
    most = 1 + int(options[9] and 0x1F) # The passes of a packet.
  doAssert initBudget(high(int64), 0, 0, budget) == j2Ok
  fed.passes = 0
  while fed.passes < passes:
    let count = min(most, passes - fed.passes)
    # A style that is not built still has its segments, so only the block coder is refused.
    let status = split(request.style, fed.passes, count, runs, feature)
    if status != j2Ok:
      doAssert status == j2UnsupportedFeature and feature in SegmentsUnsupportedFeatures
      return
    for run in runs.list[0 ..< runs.count]:
      let
        wanted =
          if piece < bytes.len:
            int64(bytes[piece])
          else:
            0
        len = clamp(bytes.len - at, 0, wanted)
      doAssert list.add(fed, run.passes, Span(offset: at, len: len), budget) == j2Ok
      at += len
      inc piece
  doAssert list.join(fed, request.style, bytes, request.joined, budget) == j2Ok
  request.damaged = (options[4] and 0x20) != 0
  if request.damaged:
    # Often outside the block's bytes, or for a pass the block does not have.
    request.joined.segments[int(options[8]) mod MaxPasses] =
      Span(offset: int64(options[9]) - 16, len: int64(options[7]) - 16)
    if options[9] == 0xFF:
      request.joined.segmentCount = int(options[7]) - 16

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
    shift = int(options[11])
  result =
    initBlock(
      width, height, SubBand(options[4] and 3), planes, request.spec, feature, shift
    ) == j2Ok
  if result:
    # With a region of interest the empty planes can be many, and so can the passes. Without
    # one there are up to 127: also more than any block has planes for.
    discard request.spec.setZeroPlanes(
      if shift == 0:
        int(options[5] mod 40)
      else:
        int(options[5]) + int(options[3] shr 6)
    )
    request.spec.passes = int16(options[6] and 0x7F)
    if shift > 0:
      request.spec.passes *= 7
    for flag in BlockFlag:
      if (options[10] and (1'u8 shl ord(flag))) != 0:
        request.style.coding.blockFlags.incl flag
    # The other block coders are refused, so they are rare: most inputs reach the passes.
    if options[7] == 0xEF:
      request.style.coding.blockCoder = BlockCoder(options[8] mod 3)
    if severalSegments(request.style.coding.blockFlags):
      joinPieces(options, bytes, request)
    else:
      request.joined.copied = (options[4] and 0x80) != 0
      if request.joined.copied:
        request.joined.storage = @bytes
      # Mostly inside the bytes, at times past them.
      request.joined.span =
        Span(offset: int64(options[8] and 0x0F), len: bytes.len - int64(options[9]))
      # At times with segments, as `join` lists them for another style only.
      request.foreign = (options[4] and 0x30) == 0x30
      if request.foreign:
        request.joined.segmentCount = 1 + int(options[9]) mod MaxPasses
        for segment in request.joined.segments.mitems:
          segment = request.joined.span

proc run(request: Request, bytes: openArray[byte], storage: var Storage): J2kStatus =
  var feature: J2kFeature
  let
    spec = request.spec
    symbols = flagSegmentation in request.style.coding.blockFlags
  result = decodeBlock(
    spec, request.style, bytes, request.joined, storage.scratch, storage.coeff,
    storage.budget, feature,
  )
  if result == j2UnsupportedFeature:
    doAssert feature in PassesUnsupportedFeatures
  elif severalSegments(request.style.coding.blockFlags) and not request.damaged:
    doAssert result in {j2Ok, j2DamagedData, j2LimitReached}
  elif request.foreign:
    # A span outside the bytes or too little work is refused before the segments are looked at.
    doAssert result in {j2InvalidRequest, j2CutData, j2LimitReached}
    if result == j2CutData:
      doAssert request.joined.span.len > bytes.len - request.joined.span.offset
  doAssert result != j2DamagedData or symbols, "only a symbol tells of damage"
  if result in {j2Ok, j2DamagedData}:
    template coeff(): untyped =
      storage.coeff

    # No magnitude has a bit above the first plane that is coded, which counts for the band
    # only without a region of interest.
    let coded =
      if spec.shift == 0:
        spec.codedPlanes
      else:
        int(spec.planes)
    for i in 0 ..< coeff.width * coeff.height:
      let
        known = int(coeff.known[i])
        missing = spec.planes - known
      doAssert missing >= 0 and (spec.shift > 0 or known >= spec.zeroPlanes)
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

proc release(storage: var Storage) =
  doAssert storage.scratch.release(storage.budget) == j2Ok
  doAssert storage.coeff.release(storage.budget) == j2Ok

proc fuzz(data: openArray[byte]) =
  if data.len >= 2 * Options:
    var
      fresh: Storage
      first, second: Request
    template bytes(): untyped =
      data.toOpenArray(2 * Options, data.high)

    # Fresh storage has a limit in one input of sixteen: too little memory or too little work.
    let limited = (data[7] and 0x0F) == 0
    discard initBudget(
      (if limited: int64(data[8]) * 1024 else: high(int64)),
      (if limited: int64(data[9]) * 1024 else: high(int64)),
      0,
      fresh.budget,
    )
    if readRequest(data.toOpenArray(0, Options - 1), bytes, first):
      discard run(first, bytes, reused)
    if readRequest(data.toOpenArray(Options, 2 * Options - 1), bytes, second):
      let
        status = run(second, bytes, reused)
        freshStatus = run(second, bytes, fresh)
      if freshStatus != j2LimitReached:
        doAssert freshStatus == status
        if status in {j2Ok, j2DamagedData}:
          doAssert sameBlock(reused.coeff, fresh.coeff)
    release(fresh)
    inc inputs
    if inputs mod Rounds == 0:
      release(reused)

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if size > 0 and size <= csize_t(high(int)):
    fuzz(data.toOpenArray(0, int(size) - 1))
  result = 0
