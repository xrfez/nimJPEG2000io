## libFuzzer target for the JP2 and JPX wrappers and the walk over their colours. The first
## byte is the work limit, the second chooses the sound beginning that is put before the input
## (none, the signature box, or a file type box of JP2 or of JPX too), and the third where the
## file is cut for a second look. The remaining bytes hold the file.
##
## Build (clang) and run from the project's root, with small JP2 and JPX files as the first corpus:
##   nim c --cc:clang --panics:on --noMain:on -d:useMalloc -d:noSignalHandler
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined
##     --passL:-fsanitize=fuzzer,address,undefined -p:src -o:bin/fjp2 tests/fuzz/fjp2.nim
##   bin/fjp2 -max_len=512 -max_total_time=60 <corpus folder>

import std/assertions
import nimJPEG2000io/[boxes, budget, jp2, types]

const
  SignatureBox =
    [0x00'u8, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A]
  Jp2Type = [
    0x00'u8, 0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, 0x6A, 0x70, 0x32, 0x20, 0x00,
    0x00, 0x00, 0x00, 0x6A, 0x70, 0x32, 0x20,
  ]
  JpxType = [
    0x00'u8, 0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, 0x6A, 0x70, 0x78, 0x20, 0x00,
    0x00, 0x00, 0x00, 0x6A, 0x70, 0x78, 0x20,
  ]
  Beginnings = [@[], @SignatureBox, @SignatureBox & @Jp2Type, @SignatureBox & @JpxType]
  LongestBeginning = SignatureBox.len + JpxType.len
  AmpleWork = high(int64)

proc NimMain() {.importc, cdecl, raises: [].}

proc initialize(): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  NimMain()
  result = 0

func inside(span: Span, len: int): bool =
  span.offset >= 0 and span.len >= 0 and span.offset <= len and
    span.len <= len - span.offset

proc checkSpec(spec: ColourSpec, header: Span, form: J2kWrapper) =
  case spec.meth
  of 1:
    doAssert spec.colour.kind == ckEnumerated and spec.colour.profile == Span()
  of 2, 3:
    let profile = spec.colour.profile
    doAssert spec.colour.kind == ckProfile and profile.len > 0
    doAssert profile.offset >= header.offset + 11
    doAssert profile.offset + profile.len <= header.offset + header.len
  else:
    doAssert form == j2wJpx and spec == ColourSpec(meth: spec.meth)

proc checkColours(data: openArray[byte], wrapper: Wrapper, work: int64) =
  ## Walks the colours, which must hold the one that `wrapper` keeps.
  var
    budget: Budget
    cursor: ColourCursor
    spec: ColourSpec
    status = j2Ok
    done, kept = false
    visits = 0'i64
  doAssert initBudget(0, work, 0, budget) == j2Ok
  doAssert initColourCursor(data, wrapper, cursor) == j2Ok
  while status == j2Ok and not done:
    status = cursor.next(data, budget, spec, done)
    if status == j2Ok and not done:
      spec.checkSpec(wrapper.colourBox.content, wrapper.form)
      kept = kept or spec.colour == wrapper.colour
      inc visits
  doAssert visits <= work
  doAssert done == (status != j2LimitReached)
  doAssert status in {j2Ok, j2CutData, j2BadBox, j2LimitReached}
  if work == AmpleWork:
    doAssert status != j2LimitReached
    doAssert kept or wrapper.colour.kind == ckNone
  doAssert cursor.next(data, budget, spec, done) in {j2Ok, j2LimitReached}

proc check(
    data: openArray[byte], work: int64, wrapper: var Wrapper
): J2kStatus {.raises: [].} =
  ## Unwraps `data` and holds the result against what the doc comments say.
  var budget: Budget
  doAssert initBudget(0, work, 0, budget) == j2Ok
  result = unwrap(data, budget, wrapper)
  for span in [
    wrapper.codestream, wrapper.colour.profile, wrapper.bitDepths, wrapper.palette,
    wrapper.componentMap, wrapper.channelDefinitions, wrapper.resolution,
    wrapper.opacity, wrapper.colourBox.content,
  ]:
    doAssert span.inside(data.len)
  case result
  of j2Ok:
    doAssert wrapper.form in {j2wCodestream, j2wJp2, j2wJpx}
    if wrapper.form == j2wJpx:
      doAssert wrapper.header.compression == 7
    else:
      doAssert not wrapper.cut or
        wrapper.codestream.offset + wrapper.codestream.len == data.len
      doAssert wrapper.opacity == Span()
  of j2UnsupportedFeature:
    doAssert wrapper.form in {j2wUnknown, j2wJpx}
  of j2NotJpeg2000:
    doAssert wrapper == Wrapper()
  else:
    doAssert result in {j2BadBox, j2CutData, j2LimitReached}
  if result != j2Ok:
    doAssert wrapper.codestream == Span() and not wrapper.cut
  doAssert not (wrapper.opacity.recorded and wrapper.channelDefinitions.recorded)
  doAssert (wrapper.colour.profile.len > 0) == (wrapper.colour.kind == ckProfile)
  checkColours(data, wrapper, work)
  checkColours(data, wrapper, AmpleWork)

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  const Options = 3
  result = 0
  if size in csize_t(Options) .. csize_t(high(int) - LongestBeginning):
    let beginning = Beginnings[int(data[1]) mod Beginnings.len]
    var file = newSeqOfCap[byte](beginning.len + int(size) - Options)
    file.add beginning
    file.add data.toOpenArray(Options, int(size) - 1)
    var wrapper: Wrapper
    discard check(file, int64(data[0]), wrapper)
    if check(file, AmpleWork, wrapper) == j2Ok:
      # A sound file that is cut is cut data, never another fault. Only where jp2h itself does
      # not say JPEG 2000, and the ihdr of the codestream is gone, can it be refused.
      let
        len = file.len * int(data[2]) div 256
        status = check(file.toOpenArray(0, len - 1), AmpleWork, wrapper)
      doAssert status in {j2Ok, j2CutData} or (
        status == j2UnsupportedFeature and wrapper.form == j2wJpx and
        wrapper.header.compression != 7
      )
