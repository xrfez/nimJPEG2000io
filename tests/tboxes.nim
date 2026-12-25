## Without boxes.nim the import fails. Broken on purpose, one at a time, each seen to fail
## here: the bound of the parent for a box and for its header, the bytes a cut parent lacks,
## the least length of a header, LBox=0 kept to the top level and to parents that run to the end
## of the file, the mark on such a box, a child of such a parent that is cut and not bad, the
## end of the data, `done` on a cut header, the end of the walk after a cut, and the work charge.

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
    "\x00\x00\x00\x14ftypjp2 \x00\x00\x00\x00jp2 " & "\x00\x00\x00\x2Djp2h" &
    "\x00\x00\x00\x16ihdr\x00\x00\x00\x09\x00\x00\x00\x01\x00\x01\x07\x07\x00\x00" &
    "\x00\x00\x00\x0Fcolr\x01\x00\x00\x00\x00\x00\x11"
  Codestream = 0x6A703263'u32
  Sentinel = Box(kind: 0xFFFFFFFF'u32, content: Span(offset: -1, len: -1))

func box(kind: uint32, offset, len: int, missing = 0'u64, toEnd = false): Box =
  Box(
    kind: kind, content: Span(offset: offset, len: len), missing: missing, toEnd: toEnd
  )

func parent(len: int, missing = 0'u64): Box =
  ## A box whose content is the first `len` bytes of the data.
  box(0, 0, len, missing)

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

type Expected = object
  ## A box of the example file: where it starts, where its content starts, where it ends.
  kind: uint32
  start, content, stop: int

proc checkWalk(
    data: openArray[byte],
    cursor: var BoxCursor,
    expected: openArray[Expected],
    toEnd: bool,
) =
  ## Walks `data`, a prefix of a file whose boxes are `expected`. With `toEnd` the last one
  ## has the length 0 and ends wherever the prefix ends.
  var budget = workBudget(expected.len)
  for i, want in expected:
    var got = Sentinel
    var done = false
    let status = cursor.next(data, budget, got, done)
    if data.len <= want.start:
      doAssert status == j2Ok and done and got == Sentinel,
        "a cut between boxes ends the walk"
      return
    if data.len < want.content:
      doAssert status == j2CutData and done and got == Sentinel,
        "a cut header gives no box"
    else:
      let stop = min(data.len, want.stop)
      let last = toEnd and i == expected.high
      let missing =
        if last:
          0
        else:
          want.stop - stop
      doAssert not done
      doAssert got ==
        box(want.kind, want.content, stop - want.content, uint64(missing), last)
      doAssert status == (if missing > 0: j2CutData else: j2Ok)
    if status == j2CutData:
      break
  var got = Sentinel
  var done = false
  doAssert cursor.next(data, budget, got, done) == j2Ok and done and got == Sentinel,
    "the walk ends after the last box and after a cut, without a charge"

proc checkPrefix(data: openArray[byte], toEnd: bool, stream: int) =
  let file = [
    Expected(kind: 0x6A502020, start: 0, content: 8, stop: 12),
    Expected(kind: 0x66747970, start: 12, content: 20, stop: 32),
    Expected(kind: 0x6A703268, start: 32, content: 40, stop: Preamble.len),
    Expected(
      kind: Codestream, start: Preamble.len, content: stream, stop: stream + Example.len
    ),
  ]
  const Children = [
    Expected(kind: 0x69686472, start: 40, content: 48, stop: 62),
    Expected(kind: 0x636F6C72, start: 62, content: 70, stop: Preamble.len),
  ]
  var cursor: BoxCursor
  doAssert initBoxCursor(data, cursor) == j2Ok
  checkWalk(data, cursor, file, toEnd)
  if data.len >= 40:
    let have = min(data.len, Preamble.len)
    let header = box(0x6A703268, 40, have - 40, uint64(Preamble.len - have))
    doAssert initBoxCursor(data, header, cursor) == j2Ok
    checkWalk(data.toOpenArray(0, have - 1), cursor, Children, toEnd = false)

proc checkNext(
    data: openArray[byte],
    cursor: var BoxCursor,
    status: J2kStatus,
    expected: Box,
    message: string,
) =
  ## One visit. `Sentinel` stands for no box.
  var budget = workBudget(1)
  var done = false
  var got = Sentinel
  doAssert cursor.next(data, budget, got, done) == status, message
  doAssert got == expected, message
  doAssert done == (status == j2CutData and expected == Sentinel), message

proc checkBox(data: openArray[byte], status: J2kStatus, expected: Box) =
  var cursor: BoxCursor
  doAssert initBoxCursor(data, cursor) == j2Ok
  checkNext(data, cursor, status, expected, "top-level box")

proc checkChild(
    data: openArray[byte],
    parent: Box,
    status: J2kStatus,
    expected: Box,
    message: string,
) =
  var cursor: BoxCursor
  doAssert initBoxCursor(data, parent, cursor) == j2Ok
  checkNext(data, cursor, status, expected, message)

block jp2Prefixes:
  for short in [uint32(8 + Example.len), 1'u32, 0'u32]:
    let data = wrapped(short)
    let stream = data.len - Example.len
    for i, ch in Example:
      doAssert data[stream + i] == byte(ch)
    for cut in 0 .. data.len:
      checkPrefix(data.toOpenArray(0, cut - 1), short == 0, stream)

block lengths:
  checkBox(header(0), j2Ok, box(Codestream, 8, 0, toEnd = true))
  checkBox(header(8), j2Ok, box(Codestream, 8, 0))
  checkBox(header(9), j2CutData, box(Codestream, 8, 0, 1))
  checkBox(header(15), j2CutData, box(Codestream, 8, 0, 7))
  checkBox(header(16), j2CutData, box(Codestream, 8, 0, 8))
  checkBox(header(high(uint32)), j2CutData, box(Codestream, 8, 0, high(uint32) - 8))
  checkBox(header(1), j2BadBox, Sentinel) # XLBox 0
  for short in 2'u32 .. 7'u32:
    checkBox(header(short), j2BadBox, Sentinel)
  for extended in 1'u64 .. 15'u64:
    checkBox(header(1, extended), j2BadBox, Sentinel)
  checkBox(header(1, 16), j2Ok, box(Codestream, 16, 0))
  for extended in [1'u64 shl 63, high(uint64)]:
    checkBox(
      header(1, extended) & @[0xFF'u8], j2CutData, box(Codestream, 16, 1, extended - 17)
    )
  let extended = header(1, 16)
  checkBox(extended.toOpenArray(0, 14), j2CutData, Sentinel)

block parentBounds:
  let sibling = @[0'u8]
  checkChild(
    header(9) & sibling, parent(9), j2Ok, box(Codestream, 8, 1), "fits exactly"
  )
  checkChild(header(9) & sibling, parent(8), j2BadBox, Sentinel, "one byte too long")
  checkChild(
    header(1, 17) & sibling, parent(16), j2BadBox, Sentinel, "XLBox one too long"
  )
  for extended in [1'u64 shl 63, high(uint64)]:
    checkChild(header(1, extended), parent(16), j2BadBox, Sentinel, "huge XLBox")
  checkChild(header(0), parent(8), j2BadBox, Sentinel, "LBox=0 in a superbox")
  checkChild(header(8), parent(7), j2BadBox, Sentinel, "header over the parent's end")
  checkChild(
    header(1, 16), parent(15), j2BadBox, Sentinel, "XLBox over the parent's end"
  )

block cutParent:
  checkChild(
    header(12), parent(8, 4), j2CutData, box(Codestream, 8, 0, 4), "ends with it"
  )
  checkChild(header(13), parent(8, 4), j2BadBox, Sentinel, "one byte past a cut parent")
  checkChild(
    header(1, high(uint64)),
    parent(16, high(uint64) - 16),
    j2CutData,
    box(Codestream, 16, 0, high(uint64) - 16),
    "the longest child of the longest parent",
  )
  checkChild(
    header(12) & @[0'u8, 0, 0, 0],
    parent(10, 2),
    j2CutData,
    box(Codestream, 8, 2, 2),
    "content stays inside the parent's span when the data goes on",
  )
  let data = header(1, 16)
  checkChild(data.toOpenArray(0, 5), parent(6, 2), j2CutData, Sentinel, "cut header")
  checkChild(
    data.toOpenArray(0, 5), parent(6, 1), j2BadBox, Sentinel, "7 bytes, no header"
  )
  checkChild(data.toOpenArray(0, 14), parent(15, 1), j2CutData, Sentinel, "cut XLBox")
  checkChild(
    data.toOpenArray(0, 11), parent(12, 3), j2BadBox, Sentinel, "15 bytes, no XLBox"
  )

block parentToTheEnd:
  # T.800 I.4: a box of length 0 may stand in a box of length 0. Neither says how long it is,
  # so what the data lacks there is cut and not bad (the parent's end is the file's).
  func openParent(len: int): Box =
    box(0, 0, len, toEnd = true)

  let last = header(0) & @[1'u8, 2, 3]
  checkChild(
    last, openParent(11), j2Ok, box(Codestream, 8, 3, toEnd = true), "to the end"
  )
  checkChild(last, parent(11), j2BadBox, Sentinel, "the parent has a length")
  checkChild(last, parent(11, 5), j2BadBox, Sentinel, "a cut parent has one too")
  checkChild(
    header(20) & @[1'u8], openParent(9), j2CutData, box(Codestream, 8, 1, 11), "cut"
  )
  checkChild(
    header(1, high(uint64)),
    openParent(16),
    j2CutData,
    box(Codestream, 16, 0, high(uint64) - 16),
    "the longest child",
  )
  for len in 1 .. 7:
    let short = header(8)
    checkChild(
      short.toOpenArray(0, len - 1), openParent(len), j2CutData, Sentinel, "cut header"
    )
  checkChild(header(8), openParent(8), j2Ok, box(Codestream, 8, 0), "with its length")
  for short in 2'u32 .. 7'u32:
    checkChild(header(short), openParent(8), j2BadBox, Sentinel, "reserved length")
  checkChild(header(1), openParent(16), j2BadBox, Sentinel, "XLBox 0")

  # Three boxes of length 0, each in the one before.
  let nested = header(0) & header(0) & header(0) & @[9'u8]
  var cursor: BoxCursor
  var outer = Sentinel
  doAssert initBoxCursor(nested, cursor) == j2Ok
  for level in 1 .. 3:
    var budget = workBudget(1)
    var done = false
    doAssert cursor.next(nested, budget, outer, done) == j2Ok and not done
    doAssert outer == box(Codestream, 8 * level, 25 - 8 * level, toEnd = true)
    doAssert initBoxCursor(nested, outer, cursor) == j2Ok

block cursorSetup:
  let data = header(8)
  var cursor: BoxCursor
  var budget = workBudget(0)
  var done = false
  var got = Sentinel
  doAssert initBoxCursor(data, box(0, 8, 0), cursor) == j2Ok
  doAssert initBoxCursor(data, box(0, -1, 0), cursor) == j2InvalidRequest
  doAssert initBoxCursor(data, box(0, 8, 1), cursor) == j2CutData
  doAssert cursor.next(data, budget, got, done) == j2Ok and done and got == Sentinel,
    "an empty parent ends at once and costs nothing"

  let toEnd = header(0)
  doAssert initBoxCursor(toEnd, cursor) == j2Ok
  doAssert initBoxCursor(toEnd, box(0, 8, 1), cursor) == j2CutData
  checkNext(
    toEnd,
    cursor,
    j2Ok,
    box(Codestream, 8, 0, toEnd = true),
    "a refused parent keeps the cursor",
  )

block shortenedBuffer:
  # Against the contract, but it must not give a span outside the bytes.
  let data = header(9) & @[0xFF'u8]
  for (have, expected) in [(7, Sentinel), (8, box(Codestream, 8, 0, 1))]:
    var cursor: BoxCursor
    doAssert initBoxCursor(data, parent(9), cursor) == j2Ok
    checkNext(
      data.toOpenArray(0, have - 1), cursor, j2CutData, expected, "shorter data"
    )

block budgetLimit:
  let data = header(8) & header(8)
  var cursor: BoxCursor
  doAssert initBoxCursor(data, cursor) == j2Ok
  var budget = workBudget(1)
  var done = true
  var got = Sentinel
  doAssert cursor.next(data, budget, got, done) == j2Ok and not done
  doAssert got.content == Span(offset: 8, len: 0)
  doAssert cursor.next(data, budget, got, done) == j2LimitReached and not done,
    "Each box visit must charge one unit of work"
  doAssert got.content == Span(offset: 8, len: 0),
    "A refused charge must preserve the box"
  budget = workBudget(1)
  doAssert cursor.next(data, budget, got, done) == j2Ok and not done
  doAssert got.content == Span(offset: 16, len: 0),
    "A refused charge must preserve the cursor"
