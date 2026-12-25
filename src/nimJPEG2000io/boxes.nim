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
    missing*: uint64
      ## Content bytes past the end of the data. Zero for a whole box, and for one that runs
      ## to the end of the file.
    toEnd*: bool
      ## The header gives no length: the box runs to the end of the file (T.800 I.4). Nothing
      ## tells then whether the data holds all of it.

  BoxCursor* = object ## A walk over the file or over the children of one box.
    reader: Cursor
    missing: uint64
      # How far a box may run past the reader's end and still be cut, not bad.
    toEnd: bool # On what runs to the end of the file, so a box in it may do so too.

  BoxHeader = object
    kind: uint32
    size, length: uint64 # Bytes of the header, and of the whole box with it.
    toEnd: bool # LBox is 0.

proc initBoxCursor*(
    data: openArray[byte], cursor: var BoxCursor
): J2kStatus {.raises: [].} =
  ## Starts a walk over the boxes of the whole file.
  cursor = BoxCursor(missing: high(uint64), toEnd: true)
  result = initCursor(data, 0, data.len, cursor.reader)

proc initBoxCursor*(
    data: openArray[byte], parent: Box, cursor: var BoxCursor
): J2kStatus {.raises: [].} =
  ## Starts a walk over the children of `parent`, which may itself be cut or run to the end of
  ## the file. A parent whose content lies outside `data` is refused and leaves the cursor
  ## unchanged.
  var reader: Cursor
  result = initCursor(data, parent.content.offset, parent.content.len, reader)
  if result == j2Ok:
    # Without a written length nothing bounds how much of the parent the data lacks.
    let missing =
      if parent.toEnd:
        high(uint64)
      else:
        parent.missing
    cursor = BoxCursor(reader: reader, missing: missing, toEnd: parent.toEnd)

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
    elif header.length == 0 and cursor.toEnd:
      # T.800 I.4: a length of 0 means up to the end of the file, and the box around this one
      # must have it too.
      header.length = uint64(cursor.reader.remaining)
      header.toEnd = true
  if result == j2Ok:
    # Lengths 2 to 7 are reserved, and an XLBox counts its own 16 bytes (T.800 Table I.1).
    # A length of 0 that is left here stands in XLBox, or in a parent that has a length.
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
  ## - `j2BadBox`: the length is not legal or passes the end that the parent's own length
  ##   gives. A parent that runs to the end of the file has none: the box is cut there.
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
        box = Box(kind: header.kind, missing: len - present, toEnd: header.toEnd)
        discard reader.take(present, box.content)
        cursor.reader = reader
        if box.missing > 0:
          result = j2CutData
      elif result == j2CutData:
        done = true
        cursor.reader = default(Cursor)
