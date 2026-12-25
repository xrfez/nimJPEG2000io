## libFuzzer target for the channel boxes. Nine bytes of options come first: the work limit,
## the memory limit in units of 64 bytes, how the codestream is wrapped with the boxes that
## are there and whether the file is cut, the number of components, a depth and sign for them, and the lengths of pclr,
## cmap and cdef in the bytes that remain, and the enumerated number of the colour. cdef
## also gets what is left after its length. opct, if there, gets all that follows cmap.
##
## Build (clang) and run from the project's root. An empty corpus will do:
##   nim c --cc:clang --panics:on --noMain:on -d:useMalloc -d:noSignalHandler
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined
##     --passL:-fsanitize=fuzzer,address,undefined -p:src -o:bin/fchannels
##     tests/fuzz/fchannels.nim
##   bin/fchannels -max_len=512 -max_total_time=60 <corpus folder>

import std/assertions
import nimJPEG2000io/[budget, channels, grid, jp2, types]

const
  Options = 9
  Ample = high(int64)

proc NimMain() {.importc, cdecl, raises: [].}

proc initialize(): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  NimMain()
  result = 0

func canvas(count: int, first: uint8): Canvas =
  result = Canvas(image: Rect(x1: 1, y1: 1), tileWidth: 1, tileHeight: 1)
  for i in 0 ..< count:
    let bits = int(first) + i
    result.components.add Component(
      dx: 1, dy: 1, precision: bits mod 38 + 1, signed: bits mod 3 == 0
    )

func wrapper(data: openArray[byte]): Wrapper =
  ## Spans that lie one after another behind the options, each inside the data.
  result = Wrapper(
    form: J2kWrapper(data[2] and 3),
    cut: (data[2] and 128) != 0,
    colour: Colour(kind: ckEnumerated, number: uint32(data[8])),
  )
  var offset = int64(Options)
  let left = int64(data.len) - offset
  let palette = min(int64(data[5]), left)
  let mapping = min(int64(data[6]), left - palette)
  if (data[2] and 4) != 0:
    result.palette = Span(offset: offset, len: palette)
  offset += palette
  if (data[2] and 8) != 0:
    result.componentMap = Span(offset: offset, len: mapping)
  offset += mapping
  if (data[2] and 64) != 0:
    result.opacity = Span(offset: offset, len: int64(data.len) - offset)
  if (data[2] and 16) != 0:
    let rest = int64(data.len) - offset
    let len =
      if (data[2] and 32) != 0:
        rest
      else:
        min(int64(data[7]), rest)
    result.channelDefinitions = Span(offset: offset, len: len)

proc checkSources(channels: Channels, canvas: Canvas, dataLen: int) =
  let palette = channels.palette
  doAssert palette.entries * palette.entryBytes == palette.values.len
  doAssert palette.values.offset + palette.values.len <= dataLen
  for source in channels.sources:
    doAssert source.component in 0 ..< canvas.components.len
    doAssert source.depth in 1'i64 .. 38'i64
    if source.column == NoColumn:
      let component = canvas.components[source.component]
      doAssert source.depth == component.precision
      doAssert source.signed == component.signed
    else:
      doAssert source.column in 0 ..< 255 and palette.entries in 1'i64 .. 1024'i64
      doAssert source.offset + (source.depth + 7) div 8 <= palette.entryBytes

proc checkDefinitions(channels: Channels) =
  var told = newSeq[bool](channels.sources.len)
  for row in channels.definitions:
    doAssert row.index in 0'i64 ..< int64(told.len)
    told[int(row.index)] = true
  doAssert false notin told, "every channel has a row"

proc check(
    data: openArray[byte], wrapper: Wrapper, canvas: Canvas, memory, work: int64
): J2kStatus =
  ## Reads the boxes and holds the result against what the doc comments say.
  var
    budget: Budget
    channels: Channels
    feature: J2kFeature
  doAssert initBudget(memory, work, 0, budget) == j2Ok
  result = readChannels(data, wrapper, canvas, budget, channels, feature)
  doAssert result in {j2Ok, j2UnsupportedFeature, j2BadBox, j2CutData, j2LimitReached}
  doAssert result != j2CutData or (wrapper.cut and wrapper.form == j2wJpx)
  if result == j2UnsupportedFeature:
    doAssert feature in ChannelsUnsupportedFeatures
  else:
    doAssert feature == j2fUnspecified
  checkSources(channels, canvas, data.len)
  if result in {j2Ok, j2UnsupportedFeature}:
    checkDefinitions(channels)
  else:
    doAssert channels.definitions.len == 0

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  result = 0
  if size in csize_t(Options) .. csize_t(high(int)):
    let
      picture = canvas(int(data[3] and 15), data[4])
      boxes = wrapper(data.toOpenArray(0, int(size) - 1))
      free = check(data.toOpenArray(0, int(size) - 1), boxes, picture, Ample, Ample)
      limited = check(
        data.toOpenArray(0, int(size) - 1),
        boxes,
        picture,
        int64(data[1]) * 64,
        int64(data[0]),
      )
    doAssert free != j2LimitReached
    doAssert limited in {free, j2LimitReached}, "limits change nothing else"
