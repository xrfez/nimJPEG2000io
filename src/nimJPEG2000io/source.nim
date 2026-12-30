## Reads integers and takes sub-spans by offset within the caller's bytes.
## Failed operations leave the cursor and output arguments unchanged.
## Also copies the bytes that a `J2kSpan` names.

import ./types

func holds(data: openArray[byte], span: J2kSpan): bool =
  # Subtracted, not added: the end of a span can pass high(int64).
  span.offset >= 0 and span.len >= 0 and span.len <= data.len - span.offset

func bytes*(data: openArray[byte], span: J2kSpan): seq[byte] {.raises: [].} =
  ## Copies the bytes of `span`. Empty when the span has a negative offset or length, or does
  ## not lie wholly within `data`.
  if data.holds(span):
    result = @(data.toOpenArray(int(span.offset), int(span.offset + span.len) - 1))

func text*(data: openArray[byte], span: J2kSpan): string {.raises: [].} =
  ## Copies the bytes of `span` as text, without checking the encoding. Empty as for `bytes`.
  if data.holds(span):
    result = newString(int(span.len))
    for i in 0 ..< result.len:
      result[i] = char(data[int(span.offset) + i])

type Cursor* = object
  ## Byte position and exclusive end of a span within a caller-supplied buffer.
  position, limit: int64

func position*(cursor: Cursor): int64 {.inline, raises: [].} =
  ## Returns the current byte offset from the beginning of the buffer.
  cursor.position

func remaining*(cursor: Cursor): int64 {.inline, raises: [].} =
  ## Returns the number of bytes remaining within the span.
  cursor.limit - cursor.position

proc initCursor*(
    data: openArray[byte], offset, len: int64, cursor: var Cursor
): J2kStatus {.raises: [].} =
  ## Opens a span of `len` bytes at `offset`. Negative arguments are invalid.
  ## A span extending outside `data` returns `j2CutData`.
  if offset < 0 or len < 0:
    result = j2InvalidRequest
  elif len > int64(data.len) - offset:
    result = j2CutData
  else:
    cursor = Cursor(position: offset, limit: offset + len)
    result = j2Ok

proc readBigEndian[T: SomeUnsignedInt](
    cursor: var Cursor, data: openArray[byte], value: var T
): J2kStatus {.raises: [].} =
  const width = int64(sizeof(T))
  if width > cursor.remaining or width > int64(data.len) - cursor.position:
    result = j2CutData
  else:
    let stop = cursor.position + width
    var word = 0'u64
    for i in int(cursor.position) ..< int(stop):
      word = (word shl 8) or uint64(data[i])
    value = T(word)
    cursor.position = stop
    result = j2Ok

proc readU8*(
    cursor: var Cursor, data: openArray[byte], value: var uint8
): J2kStatus {.inline, raises: [].} =
  ## Reads one byte. If it is unavailable, returns `j2CutData`.
  readBigEndian(cursor, data, value)

proc readU16*(
    cursor: var Cursor, data: openArray[byte], value: var uint16
): J2kStatus {.inline, raises: [].} =
  ## Reads a big-endian unsigned 16-bit value or returns `j2CutData`.
  readBigEndian(cursor, data, value)

proc readU32*(
    cursor: var Cursor, data: openArray[byte], value: var uint32
): J2kStatus {.inline, raises: [].} =
  ## Reads a big-endian unsigned 32-bit value or returns `j2CutData`.
  readBigEndian(cursor, data, value)

proc readU64*(
    cursor: var Cursor, data: openArray[byte], value: var uint64
): J2kStatus {.inline, raises: [].} =
  ## Reads a big-endian unsigned 64-bit value or returns `j2CutData`.
  readBigEndian(cursor, data, value)

proc take*(cursor: var Cursor, n: uint64, span: var Span): J2kStatus {.raises: [].} =
  ## Takes the next `n` bytes as offsets. Returns `j2CutData` if the span is too short.
  if n > uint64(cursor.remaining):
    result = j2CutData
  else:
    let len = int64(n)
    span = Span(offset: cursor.position, len: len)
    cursor.position += len
    result = j2Ok

proc take*(cursor: var Cursor, n: int64, span: var Span): J2kStatus {.raises: [].} =
  ## Takes the next `n` bytes as offsets. A negative length is invalid.
  ## Returns `j2CutData` if the span is too short.
  if n < 0:
    result = j2InvalidRequest
  else:
    result = cursor.take(uint64(n), span)

proc skip*(cursor: var Cursor, n: int64): J2kStatus {.raises: [].} =
  ## Skips `n` bytes. A negative length is invalid and an overrun returns `j2CutData`.
  var span: Span
  result = cursor.take(n, span)
