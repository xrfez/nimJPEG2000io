## libFuzzer target for the resolutions and the XML, UUID, label and association boxes. Six
## bytes of options come first: the work limit, how the input is wrapped (its two low bits
## are the form of the file, the third puts a sound signature and file type box before it),
## where the file is cut for a second look, and the offset (two bytes) and the length of the
## content that is read as a 'res ' box and walked as an association box. The remaining bytes
## hold the file. Every association box that a walk gives is walked too.
##
## Build (clang) and run from the project's root. An empty corpus will do:
##   nim c --cc:clang --panics:on --noMain:on -d:useMalloc -d:noSignalHandler
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined
##     --passL:-fsanitize=fuzzer,address,undefined -p:src -o:bin/fmetadata
##     tests/fuzz/fmetadata.nim
##   bin/fmetadata -max_len=512 -max_total_time=60 <corpus folder>

import std/[assertions, math, options]
import nimJPEG2000io/[budget, metadata, types]

const
  Options = 6
  Ample = high(int64)
  Beginning = [
    0x00'u8, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A, 0x00,
    0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, 0x6A, 0x70, 0x32, 0x20, 0x00, 0x00, 0x00,
    0x00, 0x6A, 0x70, 0x32, 0x20,
  ]

type Walked = object
  items: seq[MetadataBox]
  status: J2kStatus

proc NimMain() {.importc, cdecl, raises: [].}

proc initialize(): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  NimMain()
  result = 0

proc workBudget(work: int64): Budget =
  ## Any charge of memory is refused.
  result = Budget()
  doAssert initBudget(0, work, 0, result) == j2Ok

proc check(resolution: Option[Resolution]) =
  if resolution.isSome:
    for density in [resolution.get.across, resolution.get.down]:
      doAssert density.numerator != 0 and density.denominator != 0
      doAssert density.perMetre.classify == fcNormal and density.perMetre > 0

proc checkResolutions(data: openArray[byte], content: Span, work: int64) =
  var
    free = workBudget(Ample)
    limited = workBudget(work)
    all, some: Resolutions
  doAssert readResolution(data, content, free, all) == j2Ok
  check(all.capture)
  check(all.display)
  let status = readResolution(data, content, limited, some)
  if status == j2Ok:
    doAssert some == all, "a limit changes nothing else"
  else:
    doAssert status == j2LimitReached
    doAssert some.capture.isNone or some.capture == all.capture
    doAssert some.display.isNone or some.display == all.display

proc drain(
    data: openArray[byte],
    cursor: var MetadataCursor,
    inside: Span,
    top: bool,
    budget: var Budget,
): Walked =
  ## Walks to the end and holds each box against what the doc comments say. `inside` is what
  ## the boxes must lie in.
  result = Walked()
  var
    item: MetadataBox
    done = false
    position = inside.offset
  while result.status == j2Ok and not done:
    result.status = cursor.next(data, budget, item, done)
    if result.status == j2Ok and not done:
      # Each box starts where the one before it ended or later, and its header takes 8.
      doAssert item.data.offset >= position + 8 and item.data.len >= 0
      position = item.data.offset + item.data.len
      doAssert position <= inside.offset + inside.len
      doAssert not (top and item.kind == mkLabel)
      if item.kind == mkUuid:
        for i, value in item.id:
          doAssert value == data[int(item.data.offset) - item.id.len + i]
      else:
        doAssert item.id == default(typeof(item.id))
      result.items.add item
  doAssert result.status in {j2Ok, j2CutData, j2BadBox, j2LimitReached}
  doAssert done == (result.status != j2LimitReached)

proc walk(data: openArray[byte], form: J2kWrapper, work: int64): Walked =
  ## Walks the top level.
  var
    budget = workBudget(work)
    cursor: MetadataCursor
  doAssert initMetadataCursor(data, form, cursor) == j2Ok
  result = drain(data, cursor, Span(offset: 0, len: data.len), true, budget)
  doAssert result.items.len <= work
  if form == j2wCodestream:
    doAssert result == Walked()

proc walkInside(data: openArray[byte], first: seq[MetadataBox], work: int64) =
  ## Walks the associations of `first` and all that they hold, on one budget.
  var
    budget = workBudget(work)
    waiting = first
    boxes = 0'i64
  while waiting.len > 0:
    let parent = waiting.pop
    var cursor: MetadataCursor
    let started = initMetadataCursor(data, parent, cursor)
    let got = drain(data, cursor, parent.data, false, budget)
    if started != j2Ok:
      doAssert got == Walked(), "a refused start leaves a walk that is over"
    else:
      # A header takes 8 bytes, so no box holds itself.
      for item in got.items:
        if item.kind == mkAssociation:
          doAssert item.data.len <= parent.data.len - 8
          waiting.add item
    boxes += got.items.len
  doAssert boxes <= work

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  result = 0
  if size in csize_t(Options) .. csize_t(high(int) - Beginning.len):
    let
      work = int64(data[0])
      form = J2kWrapper(data[1] and 3)
      before = if (data[1] and 4) != 0: Beginning.len else: 0
    var file = newSeqOfCap[byte](before + int(size) - Options)
    file.add Beginning.toOpenArray(0, before - 1)
    file.add data.toOpenArray(Options, int(size) - 1)
    let content =
      Span(offset: int64(data[3]) * 256 + int64(data[4]), len: int64(data[5]))
    checkResolutions(file, content, work)

    let whole = walk(file, form, Ample)
    doAssert whole.status != j2LimitReached
    var associations: seq[MetadataBox] = @[]
    for item in whole.items:
      if item.kind == mkAssociation:
        associations.add item
    walkInside(file, associations, Ample)
    walkInside(file, associations, work)
    walkInside(file, @[MetadataBox(kind: mkAssociation, data: content)], work)

    let limited = walk(file, form, work)
    doAssert limited.status in {whole.status, j2LimitReached}
    doAssert limited.items == whole.items[0 ..< limited.items.len]

    # A cut file gives the same boxes up to the cut. Only the last one, if its length is 0,
    # goes on to the end of the file and is given shorter.
    let len = file.len * int(data[2]) div 256
    let cut = walk(file.toOpenArray(0, len - 1), form, Ample)
    for i, item in cut.items:
      if i < cut.items.high or cut.status != j2Ok:
        doAssert item == whole.items[i]
    if whole.status == j2CutData:
      doAssert cut.status in {j2Ok, j2CutData}
