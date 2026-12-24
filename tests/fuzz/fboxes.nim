## libFuzzer target for JP2 box spans. The first four bytes select file or parent,
## parent offset and length, and the work limit. The remaining bytes hold the boxes.

import std/assertions
import nimJPEG2000io/[boxes, budget, types]

proc NimMain() {.importc, cdecl, raises: [].}

proc initialize(): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  NimMain()
  result = 0

proc walk(data: openArray[byte], parent: Span, topLevel: bool, work: int64) {.raises: [].} =
  var cursor: BoxCursor
  let opened =
    if topLevel: initBoxCursor(data, cursor)
    else: initBoxCursor(data, parent, cursor)
  if opened == j2Ok:
    let stop = parent.offset + parent.len
    var previousEnd = parent.offset
    var budget: Budget
    doAssert initBudget(0, work, 0, budget) == j2Ok
    while true:
      var box = Box(content: Span(offset: -1))
      var done: bool
      let status = cursor.next(data, budget, box, done)
      if box.content.offset >= 0:
        doAssert not done and status in {j2Ok, j2CutData}
        doAssert box.content.offset > previousEnd and box.content.offset <= stop
        doAssert box.content.len >= 0 and box.content.len <= stop - box.content.offset
        previousEnd = box.content.offset + box.content.len
      else:
        doAssert done or status != j2Ok
      if done or status != j2Ok:
        break

proc testOneInput(data: ptr UncheckedArray[byte], size: csize_t): cint {.
    cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  result = 0
  if size in 4.csize_t..csize_t(high(int)):
    let topLevel = (data[0] and 1) == 0
    let len = int(size) - 4
    let parent =
      if topLevel: Span(offset: 0, len: len)
      else: Span(offset: int64(data[1]), len: int64(data[2]))
    walk(data.toOpenArray(4, int(size) - 1), parent, topLevel, int64(data[3]))
