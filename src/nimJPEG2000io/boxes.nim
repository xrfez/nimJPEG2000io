## Walks JP2 boxes as byte spans in a caller-supplied buffer.

import ./[budget, source, types]

const
  ShortHeader = 8'u64
  ExtendedHeader = 16'u64

type
  Box* = object
    ## A four-byte type code and the available content, excluding the header.
    kind*: uint32
    content*: Span

  BoxCursor* = object
    ## A walk over the file or over one bounded parent.
    reader: Cursor
    topLevel: bool

  BoxHeader = object
    kind: uint32
    size, length: uint64

proc initBoxCursor*(data: openArray[byte], cursor: var BoxCursor): J2kStatus {.raises: [].} =
  ## Starts a top-level walk across the entire file.
  cursor.topLevel = true
  result = initCursor(data, 0, data.len, cursor.reader)

proc initBoxCursor*(
    data: openArray[byte], parent: Span, cursor: var BoxCursor
): J2kStatus {.raises: [].} =
  ## Starts a child walk within an available parent span. On failure, preserves the cursor.
  result = initCursor(data, parent.offset, parent.len, cursor.reader)
  if result == j2Ok:
    cursor.topLevel = false

proc readHeader(
    reader: var Cursor, data: openArray[byte], header: var BoxHeader
): J2kStatus {.raises: [].} =
  # T.800 I.4 measures both lengths from the start of LBox.
  header.size = ShortHeader
  var word: uint64
  if reader.readU64(data, word) != j2Ok:
    result = j2CutData
  else:
    header.kind = uint32(word and uint64(high(uint32)))
    header.length = word shr 32
    if header.length == 1:
      header.size = ExtendedHeader
      result = reader.readU64(data, header.length)
    else:
      result = j2Ok

proc takeBox(
    cursor: var BoxCursor, reader: var Cursor, dataLen: int64, kind: uint32,
    payload: uint64, box: var Box
): J2kStatus {.raises: [].} =
  if not cursor.topLevel and payload > uint64(reader.remaining):
    result = j2BadBox
  else:
    # The complete header lies in both bounds, so the available byte count is nonnegative.
    let available = min(reader.remaining, dataLen - reader.position)
    let present = min(payload, uint64(available))
    var content: Span
    discard reader.take(present, content)
    box = Box(kind: kind, content: content)
    if present < payload:
      cursor.reader = default(Cursor)
      result = j2CutData
    else:
      cursor.reader = reader
      result = j2Ok

proc next*(
    cursor: var BoxCursor, data: openArray[byte], budget: var Budget, box: var Box,
    done: var bool
): J2kStatus {.raises: [].} =
  ## Visits one box for one unit of work. Use the same file bytes throughout the walk.
  ## At the end, returns `j2Ok` with `done` true and preserves `box`.
  ## For a cut payload, fills `box` with the available content and returns `j2CutData`.
  ## Other failures preserve `box` and the cursor. `done` is false on every visit.
  let remaining = cursor.reader.remaining
  done = remaining == 0
  if done:
    result = j2Ok
  else:
    result = budget.charge(costWork, 1)
    if result == j2Ok:
      var reader = cursor.reader
      var header: BoxHeader
      result = readHeader(reader, data, header)
      if result == j2Ok:
        if header.size == ShortHeader and header.length == 0:
          # T.800 I.4 gives LBox=0 file scope. This walk accepts it at the top level.
          if cursor.topLevel:
            result = cursor.takeBox(
              reader, data.len, header.kind, uint64(remaining) - ShortHeader, box
            )
          else:
            result = j2BadBox
        elif header.length < header.size:
          result = j2BadBox
        else:
          result = cursor.takeBox(
            reader, data.len, header.kind, header.length - header.size, box
          )
      elif not cursor.topLevel and uint64(remaining) < header.size:
        result = j2BadBox
