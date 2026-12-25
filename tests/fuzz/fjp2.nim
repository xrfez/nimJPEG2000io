## libFuzzer target for the JP2 wrapper. The first byte is the work limit, the second chooses
## the sound beginning that is put before the input (none, the signature box, or the file type
## box too), and the third where the file is cut for a second look. The remaining bytes hold
## the file.
##
## Build (clang) and run from the project's root, with small JP2 files as the first corpus:
##   nim c --cc:clang --panics:on --noMain:on -d:useMalloc -d:noSignalHandler
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined
##     --passL:-fsanitize=fuzzer,address,undefined -p:src -o:bin/fjp2 tests/fuzz/fjp2.nim
##   bin/fjp2 -max_len=512 -max_total_time=60 <corpus folder>

import std/assertions
import nimJPEG2000io/[budget, jp2, types]

const
  Beginning = [
    0x00'u8, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A, 0x00,
    0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, 0x6A, 0x70, 0x32, 0x20, 0x00, 0x00, 0x00,
    0x00, 0x6A, 0x70, 0x32, 0x20,
  ]
  BeginningLens = [0, 12, Beginning.len]

proc NimMain() {.importc, cdecl, raises: [].}

proc initialize(): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  NimMain()
  result = 0

func inside(span: Span, len: int): bool =
  span.offset >= 0 and span.len >= 0 and span.offset <= len and
    span.len <= len - span.offset

proc check(data: openArray[byte], work: int64): J2kStatus {.raises: [].} =
  ## Unwraps `data` and holds the result against what the doc comments say.
  var budget: Budget
  doAssert initBudget(0, work, 0, budget) == j2Ok
  var wrapper: Wrapper
  result = unwrap(data, budget, wrapper)
  for span in [
    wrapper.codestream, wrapper.colour.profile, wrapper.bitDepths, wrapper.palette,
    wrapper.componentMap, wrapper.channelDefinitions, wrapper.resolution,
  ]:
    doAssert span.inside(data.len)
  case result
  of j2Ok:
    doAssert wrapper.form in {j2wCodestream, j2wJp2}
    doAssert not wrapper.cut or
      wrapper.codestream.offset + wrapper.codestream.len == data.len
  of j2UnsupportedFeature:
    doAssert wrapper.form in {j2wUnknown, j2wJpx}
  of j2NotJpeg2000:
    doAssert wrapper == Wrapper()
  else:
    doAssert result in {j2BadBox, j2CutData, j2LimitReached}
  if result != j2Ok:
    doAssert wrapper.codestream == Span() and not wrapper.cut
  doAssert (wrapper.colour.profile.len > 0) == (wrapper.colour.kind == ckProfile)

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  const
    Options = 3
    AmpleWork = high(int64)
  result = 0
  if size in csize_t(Options) .. csize_t(high(int) - Beginning.len):
    let before = BeginningLens[int(data[1]) mod BeginningLens.len]
    var file = newSeqOfCap[byte](before + int(size) - Options)
    file.add Beginning.toOpenArray(0, before - 1)
    file.add data.toOpenArray(Options, int(size) - 1)
    discard check(file, int64(data[0]))
    if check(file, AmpleWork) == j2Ok:
      # A sound file that is cut is cut data, never another fault.
      let len = file.len * int(data[2]) div 256
      doAssert check(file.toOpenArray(0, len - 1), AmpleWork) in {j2Ok, j2CutData}
