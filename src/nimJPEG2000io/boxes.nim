## Walks the boxes of a JP2 file, or of one box that holds others, as byte spans within the
## caller's buffer.

import ./[budget, source, types]

const
  ShortHeader = 8'u64
  ExtendedHeader = 16'u64

type
  Box* = object ## A box's type code and the part of its content that the data holds.
    kind*: uint32 ## The four-byte type code (TBox).
    content*: Span ## Starts after the header.
    missing*: uint64 ## Content bytes past the end of the data. Zero for a whole box.

  BoxCursor* = object ## A walk over the file or over the children of one box.
    reader: Cursor
    missing: uint64
      # How far a box may run past the reader's end and still be cut, not bad.
    topLevel: bool

  BoxHeader = object
    kind: uint32
    size, length: uint64 # Bytes of the header, and of the whole box with it.

proc initBoxCursor*(
    data: openArray[byte], cursor: var BoxCursor
): J2kStatus {.raises: [].} =
  ## Starts a walk over the boxes of the whole file.
  cursor = BoxCursor(missing: high(uint64), topLevel: true)
  result = initCursor(data, 0, data.len, cursor.reader)

proc initBoxCursor*(
    data: openArray[byte], parent: Box, cursor: var BoxCursor
): J2kStatus {.raises: [].} =
  ## Starts a walk over the children of `parent`, which may itself be cut. A parent whose
  ## content lies outside `data` is refused and leaves the cursor unchanged.
  var reader: Cursor
  result = initCursor(data, parent.content.offset, parent.content.len, reader)
  if result == j2Ok:
    cursor = BoxCursor(reader: reader, missing: parent.missing)

func leavesParent(cursor: BoxCursor, len: uint64): bool {.raises: [].} =
  ## Whether the next `len` bytes pass the end that the parent declared. The end of the data
  ## may come before it.
  let present = uint64(cursor.reader.remaining)
  result = len > present and len - present > cursor.missing

proc readHeader(
    cursor: BoxCursor, data: openArray[byte], reader: var Cursor, header: var BoxHeader
): J2kStatus {.raises: [].} =
  # T.800 I.4: LBox, TBox, then XLBox if LBox is 1. Both lengths count the header.
  header.size = ShortHeader
  var word = 0'u64
  result = reader.readU64(data, word)
  if result == j2Ok:
    header.kind = uint32(word and 0xFFFF_FFFF'u64)
    header.length = word shr 32
    if header.length == 1:
      header.size = ExtendedHeader
      result = reader.readU64(data, header.length)
    elif header.length == 0 and cursor.topLevel:
      # T.800 I.4: a length of 0 means up to the end of the file.
      header.length = uint64(cursor.reader.remaining)
  if result == j2Ok:
    # Lengths 2 to 7 are reserved, and an XLBox counts its own 16 bytes (T.800 Table I.1).
    # A length of 0 that is left here stands in a superbox or in XLBox.
    if header.length < header.size or cursor.leavesParent(header.length):
      result = j2BadBox
  elif cursor.leavesParent(header.size):
    result = j2BadBox

proc next*(
    cursor: var BoxCursor,
    data: openArray[byte],
    budget: var Budget,
    box: var Box,
    done: var bool,
): J2kStatus {.raises: [].} =
  ## Reads the next box for one unit of work. Pass the same `data` throughout the walk.
  ##
  ## - `j2Ok`: `box` is whole, or `done` is true and the walk is over.
  ## - `j2CutData`: the data ends inside this box, and the walk ends with it. `box` holds the
  ##   content that exists, or `done` is true because not even the header is whole.
  ## - `j2BadBox`: the length is not legal or passes the end of the parent.
  ##
  ## `box` changes only when a box is given. The cursor stays in place on `j2BadBox` and when
  ## the budget refuses. `done` is true only when no box is given and none follows.
  done = cursor.reader.remaining == 0
  if done:
    result = j2Ok
  else:
    result = budget.charge(costWork, 1)
    if result == j2Ok:
      var reader = cursor.reader
      var header: BoxHeader
      result = cursor.readHeader(data, reader, header)
      if result == j2Ok:
        # The content may be cut; what the data holds of it lies within both bounds.
        let len = header.length - header.size
        let available = min(reader.remaining, int64(data.len) - reader.position)
        let present = min(len, uint64(available))
        box = Box(kind: header.kind, missing: len - present)
        discard reader.take(present, box.content)
        cursor.reader = reader
        if box.missing > 0:
          result = j2CutData
      elif result == j2CutData:
        done = true
        cursor.reader = default(Cursor)
