## Without source.nim the import fails. Removing the bounds guards lets a read,
## skip, or sub-span cross its bounds or lets an invalid offset through.
## The span copies were seen to fail with each of the three bounds in `holds` removed.

import std/assertions
import nimJPEG2000io/[source, types]

# T.800 J.10 gives the offsets in octal and the bytes in hexadecimal.
const Example = [
  0xFF'u8, 0x4F, 0xFF, 0x51, 0x00, 0x29, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
  0x00, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01,
  0x00, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01,
  0x07, 0x01, 0x01, 0xFF, 0x5C, 0x00, 0x07, 0x40, 0x40, 0x48, 0x48, 0x50, 0xFF, 0x52,
  0x00, 0x0C, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x04, 0x04, 0x00, 0x01, 0xFF, 0x90,
  0x00, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1E, 0x00, 0x01, 0xFF, 0x93, 0xC7, 0xD4,
  0x0C, 0x01, 0x8F, 0x0D, 0xC8, 0x75, 0x5D, 0xC0, 0x7C, 0x21, 0x80, 0x0F, 0xB1, 0x76,
  0xFF, 0xD9,
]

const Fields = [
  # SOC and SIZ
  (2, 0xFF4F'u64),
  (2, 0xFF51'u64),
  (2, 41'u64),
  (2, 0'u64),
  (4, 1'u64),
  (4, 9'u64),
  (4, 0'u64),
  (4, 0'u64),
  (4, 1'u64),
  (4, 9'u64),
  (4, 0'u64),
  (4, 0'u64),
  (2, 1'u64),
  (1, 7'u64),
  (1, 1'u64),
  (1, 1'u64),
  # QCD
  (2, 0xFF5C'u64),
  (2, 7'u64),
  (1, 0x40'u64),
  (1, 0x40'u64),
  (1, 0x48'u64),
  (1, 0x48'u64),
  (1, 0x50'u64),
  # COD
  (2, 0xFF52'u64),
  (2, 12'u64),
  (1, 0'u64),
  (1, 0'u64),
  (2, 1'u64),
  (1, 0'u64),
  (1, 1'u64),
  (1, 4'u64),
  (1, 4'u64),
  (1, 0'u64),
  (1, 1'u64),
  # SOT, SOD, packet data in two chunks, and EOC
  (2, 0xFF90'u64),
  (2, 10'u64),
  (2, 0'u64),
  (4, 30'u64),
  (1, 0'u64),
  (1, 1'u64),
  (2, 0xFF93'u64),
  (8, 0xC7D40C018F0DC875'u64),
  (8, 0x5DC07C21800FB176'u64),
  (2, 0xFFD9'u64),
]

proc checkField(
    cursor: var Cursor, data: openArray[byte], width: int, expected: uint64
): J2kStatus =
  template check(read, T: untyped) =
    var value = high(T)
    result = read(cursor, data, value)
    if result == j2Ok:
      doAssert uint64(value) == expected, "J.10 field has the wrong value"
    else:
      doAssert value == high(T), "Truncated read must preserve the output"

  case width
  of 1:
    check(readU8, uint8)
  of 2:
    check(readU16, uint16)
  of 4:
    check(readU32, uint32)
  of 8:
    check(readU64, uint64)
  else:
    doAssert false, "Unexpected test field width"

proc walkExample(data: openArray[byte]): J2kStatus =
  var cursor: Cursor
  doAssert initCursor(data, 0, data.len, cursor) == j2Ok
  for (width, expected) in Fields:
    let before = cursor.position
    let status = checkField(cursor, data, width, expected)
    if status == j2Ok:
      doAssert before + int64(width) <= int64(data.len), "Read a partial field"
      doAssert cursor.position == before + int64(width),
        "Read advanced by the wrong width"
    else:
      doAssert cursor.position == before, "Truncated read moved the cursor"
      doAssert before + int64(width) > int64(data.len), "A complete field was refused"
      return status
  doAssert cursor.remaining == 0
  result = j2Ok

proc testBounds() =
  var cursor: Cursor
  doAssert initCursor(Example, 1, 1, cursor) == j2Ok
  doAssert initCursor(Example, -1, 1, cursor) == j2InvalidRequest,
    "Negative offset must be refused"
  doAssert initCursor(Example, 0, -1, cursor) == j2InvalidRequest,
    "Negative length must be refused"
  doAssert initCursor(Example, 1, high(int64), cursor) == j2CutData,
    "Overlong span must be refused"
  doAssert initCursor(Example, high(int64), 0, cursor) == j2CutData
  doAssert cursor.position == 1 and cursor.remaining == 1,
    "Invalid initialization moved cursor"

  var word = 7'u16
  doAssert cursor.readU16(Example, word) == j2CutData,
    "Read must respect the cursor span"
  doAssert word == 7 and cursor.position == 1
  doAssert initCursor(Example, 1, 2, cursor) == j2Ok
  doAssert cursor.readU16(Example.toOpenArray(0, 1), word) == j2CutData,
    "Read must respect the supplied buffer"
  doAssert word == 7 and cursor.position == 1

proc testSpans() =
  var cursor: Cursor
  doAssert initCursor(Example, 96, 4, cursor) == j2Ok
  doAssert cursor.skip(-1) == j2InvalidRequest, "Negative skip must be refused"
  doAssert cursor.position == 96
  doAssert cursor.skip(2) == j2Ok

  let allOnes = [0xFF'u8, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
  var length: uint64
  var lengthCursor: Cursor
  doAssert initCursor(allOnes, 0, allOnes.len, lengthCursor) == j2Ok
  doAssert lengthCursor.readU64(allOnes, length) == j2Ok
  doAssert length == high(uint64)
  var span = Span(offset: 9, len: 3)
  doAssert cursor.take(length, span) == j2CutData,
    "Unsigned length must be bounded before narrowing"
  doAssert cursor.take(-1'i64, span) == j2InvalidRequest,
    "Negative length must be refused"
  doAssert cursor.position == 98 and span == Span(offset: 9, len: 3)
  doAssert cursor.take(2'i64, span) == j2Ok
  doAssert span == Span(offset: 98, len: 2) and cursor.position == 100
  doAssert cursor.skip(1) == j2CutData and cursor.position == 100

  var child: Cursor
  var data = Example
  doAssert initCursor(data, span.offset, span.len, child) == j2Ok
  data[99] = 0xAB
  var word: uint16
  doAssert child.readU16(data, word) == j2Ok and word == 0xFFAB
  doAssert child.position == 100 and child.remaining == 0
  doAssert child.take(0'u64, span) == j2Ok and span == Span(offset: 100, len: 0)

proc main*() =
  testBounds()
  testSpans()
  doAssert Example.len == 100
  doAssert walkExample(Example) == j2Ok
  doAssert walkExample([]) == j2CutData
  for n in 1 ..< Example.len:
    doAssert walkExample(Example.toOpenArray(0, n - 1)) == j2CutData

when isMainModule:
  main()

block spanCopies:
  let
    data = [byte 97, 98, 99, 100] # abcd
    other = [byte 120, 121] # xy
  template check(at, count: int64, want: string) =
    let span = J2kSpan(offset: at, len: count)
    doAssert data.text(span) == want, $span
    doAssert data.bytes(span) == cast[seq[byte]](want), $span

  check(0, 4, "abcd")
  check(0, 1, "a")
  check(3, 1, "d")
  check(0, 0, "")
  check(4, 0, "")
  check(0, 5, "")
  check(4, 1, "")
  check(5, 0, "")
  check(-1, 1, "")
  check(1, -1, "")
  check(1, high(int64), "")
  check(high(int64), 1, "")
  check(low(int64), 1, "")
  # A span of a longer file.
  let far = J2kSpan(offset: 2, len: 2)
  doAssert data.text(far) == "cd" and other.text(far) == "" and other.bytes(far).len == 0
  var none: seq[byte]
  doAssert none.bytes(J2kSpan()).len == 0 and none.text(J2kSpan()) == ""
