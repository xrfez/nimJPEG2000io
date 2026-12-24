## Without boxes.nim the import fails. Removing header, parent, file or budget
## checks misclassifies a box, exposes bytes beyond its bounds, or skips a work limit.

import std/assertions
import nimJPEG2000io/[boxes, budget, types]

const
  # T.800 J.10 prints these bytes in hexadecimal and each row offset in octal.
  Example =
    "\xFF\x4F\xFF\x51\x00\x29\x00\x00\x00\x00\x00\x01\x00\x00\x00\x09" &
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x09" &
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x07\x01\x01\xFF\x5C\x00" &
    "\x07\x40\x40\x48\x48\x50\xFF\x52\x00\x0C\x00\x00\x00\x01\x00\x01" &
    "\x04\x04\x00\x01\xFF\x90\x00\x0A\x00\x00\x00\x00\x00\x1E\x00\x01" &
    "\xFF\x93\xC7\xD4\x0C\x01\x8F\x0D\xC8\x75\x5D\xC0\x7C\x21\x80\x0F" &
    "\xB1\x76\xFF\xD9"
  Preamble =
    "\x00\x00\x00\x0CjP  \x0D\x0A\x87\x0A" &
    "\x00\x00\x00\x14ftypjp2 \x00\x00\x00\x00jp2 " &
    "\x00\x00\x00\x2Djp2h" &
    "\x00\x00\x00\x16ihdr\x00\x00\x00\x09\x00\x00\x00\x01\x00\x01\x07\x07\x00\x00" &
    "\x00\x00\x00\x0Fcolr\x01\x00\x00\x00\x00\x00\x11"
  Codestream = 0x6A703263'u32
  Sentinel = Box(kind: 0xFFFFFFFF'u32, content: Span(offset: -1, len: -1))

proc appendBe(data: var seq[byte], value: uint64, width: int) =
  for i in countdown(width - 1, 0):
    data.add byte((value shr (i * 8)) and 0xFF)

proc header(short: uint32, extended = 0'u64): seq[byte] =
  result = @[]
  result.appendBe(short, 4)
  result.appendBe(Codestream, 4)
  if short == 1:
    result.appendBe(extended, 8)

proc wrapped(short: uint32): seq[byte] =
  result = @[]
  for ch in Preamble:
    result.add byte(ch)
  result.add header(short, uint64(16 + Example.len))
  for ch in Example:
    result.add byte(ch)

proc workBudget(work: int64): Budget =
  doAssert initBudget(0, work, 0, result) == j2Ok

proc checkChildren(data: openArray[byte], parent: Span, budget: var Budget) =
  var cursor: BoxCursor
  doAssert initBoxCursor(data, parent, cursor) == j2Ok
  var done = true
  var box = Sentinel
  doAssert cursor.next(data, budget, box, done) == j2Ok and not done
  doAssert box == Box(kind: 0x69686472'u32, content: Span(offset: 48, len: 14))
  doAssert cursor.next(data, budget, box, done) == j2Ok and not done
  doAssert box == Box(kind: 0x636F6C72'u32, content: Span(offset: 70, len: 7))
  doAssert cursor.next(data, budget, box, done) == j2Ok and done,
    "Nested walk must stop before the codestream sibling"

proc checkPrefix(data: openArray[byte], zeroLength: bool, streamStart: int) =
  const Kinds = [0x6A502020'u32, 0x66747970, 0x6A703268, Codestream]
  const Starts = [0, 12, 32, Preamble.len]
  let ends = [12, 32, Preamble.len, streamStart + Example.len]
  let contentStarts = [8, 20, 40, streamStart]
  var cursor: BoxCursor
  doAssert initBoxCursor(data, cursor) == j2Ok
  var budget = workBudget(6)
  var done = true
  for i, start in Starts:
    var box = Sentinel
    let status = cursor.next(data, budget, box, done)
    if data.len == start:
      doAssert status == j2Ok and done and box == Sentinel,
        "End of parent must preserve the box and report done"
      return
    if data.len < contentStarts[i]:
      doAssert status == j2CutData and not done and box == Sentinel,
        "Incomplete top-level header must report cut data without a box"
      return
    let stop = min(data.len, ends[i])
    let expected = if stop < ends[i] and not (zeroLength and i == 3): j2CutData else: j2Ok
    doAssert status == expected and not done, "Unexpected status for a complete box header"
    doAssert box == Box(
      kind: Kinds[i], content: Span(offset: contentStarts[i], len: stop - contentStarts[i])
    ), "Box must expose exactly its available content"
    if i == 2 and status == j2Ok:
      checkChildren(data, box.content, budget)
    if i == 3:
      for j in 0..<int(box.content.len):
        doAssert data[streamStart + j] == byte(Example[j]), "J.10 codestream byte changed"
    if status == j2CutData:
      doAssert cursor.next(data, budget, box, done) == j2Ok and done,
        "Cut payload must finish the walk"
      return
  var box = Sentinel
  doAssert cursor.next(data, budget, box, done) == j2Ok and done and box == Sentinel

proc checkBox(data: openArray[byte], status: J2kStatus, expected: Box) =
  var cursor: BoxCursor
  doAssert initBoxCursor(data, cursor) == j2Ok
  var budget = workBudget(1)
  var done = true
  var box = Sentinel
  doAssert cursor.next(data, budget, box, done) == status and not done,
    "Unexpected status for top-level box length"
  doAssert box == expected, "Unexpected top-level box content"

proc checkBadChild(data: openArray[byte], parent: Span, message: string) =
  var cursor: BoxCursor
  doAssert initBoxCursor(data, parent, cursor) == j2Ok
  var budget = workBudget(1)
  var done = true
  var box = Sentinel
  doAssert cursor.next(data, budget, box, done) == j2BadBox and not done, message
  doAssert box == Sentinel, "Malformed child must preserve the box"

block jp2Prefixes:
  for short in [uint32(8 + Example.len), 1'u32, 0'u32]:
    let data = wrapped(short)
    let streamStart = data.len - Example.len
    for cut in 0..data.len:
      checkPrefix(data.toOpenArray(0, cut - 1), short == 0, streamStart)

block lengths:
  let empty = Box(kind: Codestream, content: Span(offset: 8, len: 0))
  checkBox(header(0), j2Ok, empty)
  checkBox(header(8), j2Ok, empty)
  checkBox(header(9), j2CutData, empty)
  for short in 2'u32..7'u32:
    checkBox(header(short), j2BadBox, Sentinel)
  for extended in [0'u64, 7, 8, 15]:
    checkBox(header(1, extended), j2BadBox, Sentinel)
  checkBox(
    header(1, 16), j2Ok, Box(kind: Codestream, content: Span(offset: 16, len: 0))
  )
  for extended in [1'u64 shl 63, high(uint64)]:
    var data = header(1, extended)
    data.add 0xFF'u8
    checkBox(data, j2CutData, Box(kind: Codestream, content: Span(offset: 16, len: 1)))
  let extended = header(1, 16)
  checkBox(extended.toOpenArray(0, 14), j2CutData, Sentinel)

block parentBounds:
  checkBadChild(header(9) & @[0'u8], Span(offset: 0, len: 8),
    "A short child cannot take one byte from a sibling")
  checkBadChild(header(1, 17) & @[0'u8], Span(offset: 0, len: 16),
    "An extended child cannot take one byte from a sibling")
  checkBadChild(header(1, high(uint64)), Span(offset: 0, len: 16),
    "An extended child past both its parent and EOF must be a bad box")
  checkBadChild(header(0), Span(offset: 0, len: 8), "Nested LBox=0 must be a bad box")
  checkBadChild(header(8), Span(offset: 0, len: 7),
    "A child's short header cannot cross its parent")
  checkBadChild(header(1, 16), Span(offset: 0, len: 15),
    "A child's extended header cannot cross its parent")

block cursorSetup:
  let data = header(8)
  var cursor: BoxCursor
  var budget = workBudget(0)
  var done = false
  var box = Sentinel
  doAssert initBoxCursor(data, Span(offset: 8, len: 0), cursor) == j2Ok
  doAssert initBoxCursor(data, Span(offset: -1, len: 0), cursor) == j2InvalidRequest
  doAssert initBoxCursor(data, Span(offset: 8, len: 1), cursor) == j2CutData
  doAssert cursor.next(data, budget, box, done) == j2Ok and done and box == Sentinel,
    "Empty child span must finish without a work charge or box"

  let toEnd = header(0)
  doAssert initBoxCursor(toEnd, cursor) == j2Ok
  doAssert initBoxCursor(toEnd, Span(offset: 8, len: 1), cursor) == j2CutData
  budget = workBudget(1)
  doAssert cursor.next(toEnd, budget, box, done) == j2Ok and not done,
    "Failed child setup must preserve top-level scope"

block shortenedBuffer:
  let data = header(9) & @[0xFF'u8]
  var cursor: BoxCursor
  var budget = workBudget(2)
  var done = true
  var box = Sentinel
  doAssert initBoxCursor(data, Span(offset: 0, len: 9), cursor) == j2Ok
  doAssert cursor.next(data.toOpenArray(0, 6), budget, box, done) == j2CutData and
    box == Sentinel, "Missing file bytes must report a cut header inside a valid parent"
  doAssert cursor.next(data.toOpenArray(0, 7), budget, box, done) == j2CutData and
    box == Box(kind: Codestream, content: Span(offset: 8, len: 0)),
    "Missing file bytes must shorten content inside a valid parent"

block budgetLimit:
  let data = header(8) & header(8)
  var cursor: BoxCursor
  doAssert initBoxCursor(data, cursor) == j2Ok
  var budget = workBudget(1)
  var done = true
  var box = Sentinel
  doAssert cursor.next(data, budget, box, done) == j2Ok and not done
  doAssert box.content == Span(offset: 8, len: 0)
  doAssert cursor.next(data, budget, box, done) == j2LimitReached and not done,
    "Each box visit must charge one unit of work"
  doAssert box.content == Span(offset: 8, len: 0), "A refused charge must preserve the box"
  budget = workBudget(1)
  doAssert cursor.next(data, budget, box, done) == j2Ok and not done
  doAssert box.content == Span(offset: 16, len: 0), "A refused charge must preserve the cursor"
