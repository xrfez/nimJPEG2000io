## libFuzzer target for the box walk. The first five bytes choose file or parent, the parent's
## offset, length and missing bytes, and the work limit. The remaining bytes hold the boxes.
##
## Build (clang) and run from the project's root:
##   nim c --cc:clang --panics:on --noMain:on -d:useMalloc -d:noSignalHandler
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined
##     --passL:-fsanitize=fuzzer,address,undefined -p:src -o:bin/fboxes tests/fuzz/fboxes.nim
##   bin/fboxes -max_len=512 -max_total_time=60 <corpus folder>

import std/assertions
import nimJPEG2000io/[boxes, budget, types]

proc NimMain() {.importc, cdecl, raises: [].}

proc initialize(): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  NimMain()
  result = 0

proc checkVisit(box: Box, status: J2kStatus, previous, stop: int64) =
  doAssert status in {j2Ok, j2CutData}
  doAssert (status == j2CutData) == (box.missing > 0)
  doAssert box.content.offset - previous in [8'i64, 16]
  doAssert box.content.len >= 0 and box.content.len <= stop - box.content.offset
  if box.missing > 0:
    doAssert box.content.offset + box.content.len == stop

proc walk(
    data: openArray[byte], parent: Box, topLevel: bool, work: int64
) {.raises: [].} =
  var cursor: BoxCursor
  let opened =
    if topLevel:
      initBoxCursor(data, cursor)
    else:
      initBoxCursor(data, parent, cursor)
  if opened == j2Ok:
    let stop = parent.content.offset + parent.content.len
    var previous = parent.content.offset
    var visits = 0'i64
    var budget: Budget
    doAssert initBudget(0, work, 0, budget) == j2Ok
    var going = true
    while going:
      const Untouched = Box(content: Span(offset: -1))
      var box = Untouched
      var done = false
      let status = cursor.next(data, budget, box, done)
      if box == Untouched:
        doAssert done == (status in {j2Ok, j2CutData})
        doAssert status != j2Ok or previous == stop
        going = false
      else:
        doAssert not done
        checkVisit(box, status, previous, stop)
        previous = box.content.offset + box.content.len
        inc visits
        doAssert visits <= work
        doAssert topLevel or box.missing <= parent.missing
        going = status == j2Ok

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  const Options = 5
  result = 0
  if size in csize_t(Options) .. csize_t(high(int)):
    let topLevel = (data[0] and 1) == 0
    let len = int(size) - Options
    let parent =
      if topLevel:
        Box(content: Span(len: len))
      else:
        Box(
          content: Span(offset: int64(data[1]), len: int64(data[2])),
          missing: uint64(data[3]),
        )
    walk(data.toOpenArray(Options, int(size) - 1), parent, topLevel, int64(data[4]))
