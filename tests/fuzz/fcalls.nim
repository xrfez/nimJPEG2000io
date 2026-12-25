## Fuzz the public calls with libFuzzer: `peekJ2k` and `outputSize`, on any bytes and any options.
## The first bytes of the input choose every option, the rest is the file.
##
## Build and run from the project root:
##   nim c --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fcalls.nim
##   mkdir corpus
##   for f in tests/fixtures/*.j[p2]*; do
##     (head -c 24 /dev/zero; cat "$f") > corpus/$(basename "$f")
##   done
##   bin/fcalls -max_len=4096 -max_total_time=60 corpus
## 24 zero bytes are the default options.

import nimJPEG2000io

const
  OptionBytes = 24
  Room = 1 shl 20 ## More than any list a peek makes of an input of a few thousand bytes.

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  result = 0

func wide(low, shift: byte): int64 =
  ## A number of any size and sign from two bytes. Zero from two zero bytes.
  cast[int64]((uint64(low) shl (shift and 63)) - uint64(shift shr 6))

proc optionsOf(data: openArray[byte]): J2kOptions {.raises: [].} =
  ## Takes each option from bytes of its own.
  let limits = [
    wide(data[10], data[11]),
    wide(data[12], data[13]),
    wide(data[14], data[15]),
    wide(data[16], data[17]),
    wide(data[18], data[19]),
  ]
  result = J2kOptions(
    # The low bits give the reductions a picture can have, the next byte any other.
    reduce: int(cast[int8](data[0])) + int(cast[int8](data[1])) * 1000,
    region: J2kRect(
      x: wide(data[2], data[3]),
      y: wide(data[4], data[5]),
      width: wide(data[6], data[7]),
      height: wide(data[8], data[9]),
    ),
    maxWidth: limits[0],
    maxHeight: limits[1],
    maxSamples: limits[2],
    maxBytes: limits[3],
    maxWork: limits[4],
  )
  if (data[20] and 1) != 0:
    result.stop = proc(): bool {.gcsafe, raises: [].} =
      doAssert false, "a peek does not ask"

proc checkLists(r: J2kResult) {.raises: [].} =
  ## The lists belong together, and the channels lie side by side in a pixel.
  let info = r.info
  doAssert info.components.len <= 16384 and info.colourSpaces.len <= 1
  var stride = 0'i64
  for channel in info.outputChannels:
    doAssert channel.offset == stride and channel.depth in 1'i64 .. 38'i64
    doAssert channel.bytes in [1'i64, 2, 4, 8]
    stride += channel.bytes
  doAssert info.pixelStride == stride
  doAssert info.output.width >= 0 and info.output.height >= 0

proc checkPlaces(info: J2kInfo, fileLen: int64) {.raises: [].} =
  ## A profile is told by its place, which lies in the bytes given to the call.
  for space in info.colourSpaces:
    let place = space.iccProfile
    doAssert place.offset >= 0 and place.len >= 0
    doAssert place.offset <= fileLen and place.len <= fileLen - place.offset
    doAssert place.len == 0 or space.kind == j2cIcc

proc check(r: J2kResult, options: J2kOptions, fileLen: int) {.raises: [].} =
  r.checkLists
  r.info.checkPlaces(fileLen)
  let info = r.info
  doAssert r.written == 0 and r.describe.len > 0
  doAssert r.status notin
    {j2BadPacket, j2DamagedData, j2BufferTooSmall, j2IoFailed, j2Stopped}
  doAssert r.status == j2UnsupportedFeature or r.feature == j2fUnspecified
  let size = outputSize(info, options)
  doAssert size >= 0
  if r.ok:
    doAssert info.components.len > 0 and info.channels.len > 0
    doAssert int64(size) == info.output.width * info.output.height * info.pixelStride,
      "the two calls differ"

proc exercise(data: openArray[byte]) {.raises: [].} =
  if data.len >= OptionBytes:
    let options = optionsOf(data)
    let file = @(data.toOpenArray(OptionBytes, data.high))
    let r = peekJ2k(file, options)
    check(r, options, file.len)
    # Little memory only ever stops at the limit: the same answer, or that one.
    var little = options
    little.maxBytes = Room
    if options.maxBytes == 0 and r.ok:
      doAssert peekJ2k(file, little).status in {j2Ok, j2LimitReached}
    # A shorter file never tells more of the picture's own header than the whole one.
    let halfLen = file.len div 2
    let half = peekJ2k(file.toOpenArray(0, halfLen - 1), options)
    check(half, options, halfLen)
    if half.info.components.len > 0:
      doAssert half.info.image == r.info.image

proc testOneInput(
    data: ptr UncheckedArray[byte], len: int
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if len > 0:
    exercise(data.toOpenArray(0, len - 1))
  result = 0
