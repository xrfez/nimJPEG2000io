## Fuzz the public calls with libFuzzer: `peekJ2k`, `outputSize` and `decodeJ2k`, on any bytes and
## any options. The first bytes of the input choose every option, when a decode is stopped, and how
## long the buffer is; bits 1 and 2 of byte 20 choose the pixels. The rest is the file. A decode
## goes into two buffers of other contents: it writes the same whole output to both, or changes
## neither.
##
## Build and run from the project root:
##   nim c -d:release --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fcalls.nim
##   mkdir corpus
##   for f in tests/fixtures/*.j[p2]* tests/fuzz/seeds/fcalls/*; do
##     case "$f" in *rgb-pixels) cp "$f" corpus/ ;;
##     *) (head -c 24 /dev/zero; cat "$f") > corpus/$(basename "$f") ;; esac
##   done
##   bin/fcalls -max_len=4096 -max_total_time=60 corpus
## A release build keeps every check on, and runs many times as many inputs as a debug one.
## 24 zero bytes are the default options, no stop, and a buffer as long as the output. The files in
## seeds/fcalls are what none of the reference pictures is: one with a colour profile, a JPX
## file that is refused for a box behind its codestream, with another height in its ihdr box than
## in SIZ, and `comment-overrun`, a JP2 file of four tiles whose main header has bytes behind its
## comment that are no marker. `rgb-pixels` already holds its 24 option bytes, with bits 1 and 2 of
## byte 20 set, and a one-pixel greyscale picture behind them: copy it as it is. So does
## `components-rgb-pixels` (byte 20 = 6, a palette picture behind it): every seed whose name ends
## in `rgb-pixels` is copied as it is.

import nimJPEG2000io

const
  OptionBytes = 24
  Room = 1 shl 20 ## More than any list a peek makes of an input of a few thousand bytes.
  # What a decode may take at most here, so that no single input takes long.
  DecodeBytes = 32'i64 shl 20
  DecodeSamples = 1'i64 shl 20
  DecodeWork = 1'i64 shl 24

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

func wide(low, shift: byte): int64 =
  ## A number of any size and sign from two bytes. Zero from two zero bytes.
  cast[int64]((uint64(low) shl (shift and 63)) - uint64(shift shr 6))

func pixelsOf(code: byte): J2kPixels =
  ## Stored samples for a quarter of the codes, so for zero too, and RGB, RGBA and components for
  ## a quarter each.
  case (code shr 1) and 3
  of 1: j2pRgb8
  of 2: j2pRgba8
  of 3: j2pComponents
  else: j2pStored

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
    pixels: pixelsOf(data[20]),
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

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  # What byte 20 gives. `rgb-pixels` sets it too, and is not given 24 zero bytes in front.
  const rgb = staticRead("seeds/fcalls/rgb-pixels")
  doAssert rgb.len > 20 and (int(rgb[20]) shr 1 and 3) == 1
  var options: array[OptionBytes, byte]
  for code, pixels in [j2pStored, j2pRgb8, j2pRgba8, j2pComponents]:
    options[20] = byte(code shl 1)
    doAssert optionsOf(options).pixels == pixels
  result = 0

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
    case options.pixels
    of j2pRgb8, j2pRgba8:
      let channels = if options.pixels == j2pRgb8: 3 else: 4
      doAssert info.outputChannels.len == channels and info.pixelStride == channels
    of j2pComponents:
      doAssert info.pixels == j2pComponents
      doAssert info.outputChannels.len == info.components.len
    of j2pStored:
      discard

func atMost(limit, most: int64): int64 =
  ## A limit of zero is the default one, which is larger. A negative one stays.
  if limit == 0 or limit > most: most else: limit

proc decodeInto(
    decoder: var J2kDecoder,
    file: openArray[byte],
    options: J2kOptions,
    stopAt: int,
    dst: var seq[byte],
): J2kResult {.raises: [].} =
  ## Stops at question `stopAt`, or never for zero.
  var asked = 0
  var asking = options
  asking.stop = proc(): bool {.gcsafe, raises: [].} =
    inc asked
    doAssert stopAt == 0 or asked <= stopAt, "asked again after it said true"
    result = asked == stopAt
  result = decoder.decodeJ2k(file, dst, asking)
  doAssert (result.status == j2Stopped) == (stopAt > 0 and asked == stopAt)

proc checkDecode(
    file: openArray[byte], options: J2kOptions, stopAt, longer: int
) {.raises: [].} =
  ## With an odd `longer` the first decoder has been used before.
  var limited = options
  limited.maxBytes = atMost(options.maxBytes, DecodeBytes)
  limited.maxSamples = atMost(options.maxSamples, DecodeSamples)
  limited.maxWork = atMost(options.maxWork, DecodeWork)
  let peek = peekJ2k(file, limited)
  let size = outputSize(peek.info, limited)
  var
    used, fresh: J2kDecoder
    a = newSeq[byte](max(size + longer, 0))
    b = newSeq[byte](a.len)
  if (longer and 1) == 1:
    discard used.decodeInto(file, limited, 0, a)
  for i in 0 ..< a.len:
    a[i] = 0xA5
    b[i] = 0x5A
  let r = used.decodeInto(file, limited, stopAt, a)
  let again = fresh.decodeInto(file, limited, stopAt, b)
  doAssert r == again
  # Only a decode reads packets, so only it can tell that a tile was shortened.
  var info = r.info
  info.incomplete = false
  doAssert info == peek.info and not peek.info.incomplete
  doAssert not r.info.incomplete or r.written > 0, "incomplete without a picture"
  doAssert r.written == 0 or r.written == size
  for i in 0 ..< a.len:
    if i < r.written:
      doAssert a[i] == b[i], "older than the call"
    else:
      doAssert a[i] == 0xA5 and b[i] == 0x5A, "changed though not written"
  if peek.status notin {j2Ok, j2CutData, j2BadHeader}:
    doAssert r == peek
  elif a.len >= size:
    doAssert r.status in
      {peek.status, j2CutData, j2BadPacket, j2DamagedData, j2LimitReached, j2Stopped}
  if r.status == j2BufferTooSmall:
    doAssert r.written == 0
  if r.status in {j2LimitReached, j2Stopped} and
      r.info.tilesAcross * r.info.tilesDown <= 1:
    doAssert r.written == 0, "the one tile was written, so nothing could end the decode"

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
    # A shorter file never tells more of the picture's own header than the whole one. There are
    # components once SIZ was read. A JPX file can be refused for a box behind its codestream
    # before that, and its half not: then the size is that of the ihdr box, which can differ.
    let halfLen = file.len div 2
    let half = peekJ2k(file.toOpenArray(0, halfLen - 1), options)
    check(half, options, halfLen)
    if half.info.components.len > 0 and r.info.components.len > 0:
      doAssert half.info.image == r.info.image
    # From zero bytes: never stopped, and a buffer of the output's length.
    checkDecode(
      file,
      options,
      int(data[21]) + 256 * int(data[22] and 3),
      int(cast[int8](data[23])),
    )

proc testOneInput(
    data: ptr UncheckedArray[byte], len: int
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if len > 0:
    exercise(data.toOpenArray(0, len - 1))
  result = 0
