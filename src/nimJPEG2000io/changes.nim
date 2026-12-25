## Reads the changes of the packet order that a POC signals (T.800 A.6.6), in the main header or
## in that of a tile-part, and tells which of them a tile's packets follow (B.12.2 and B.12.3).
## Each is a volume of packets with an order of its own.

import std/algorithm
import ./[budget, coding, codingbytes, order, source, types]

const
  # T.800 Table A.32.
  MaxPastResolution = 33
  MaxPastComponent = 16384
  ZeroPastComponent = 256 # What a zero stands for, in one byte and in two.

proc readNumber(cursor: var Cursor, data: openArray[byte], wide: bool): uint16 =
  ## Reads the number of a component, whose bytes are there.
  if wide:
    discard cursor.readU16(data, result)
  else:
    var narrow: uint8
    discard cursor.readU8(data, narrow)
    result = narrow

proc readChange(
    cursor: var Cursor, data: openArray[byte], wide: bool, change: var OrderChange
): J2kStatus =
  ## Reads one volume, whose bytes are there.
  var order: uint8
  discard cursor.readU8(data, change.firstResolution)
  change.firstComponent = cursor.readNumber(data, wide)
  discard cursor.readU16(data, change.pastLayer)
  discard cursor.readU8(data, change.pastResolution)
  change.pastComponent = cursor.readNumber(data, wide)
  discard cursor.readU8(data, order)
  if change.pastComponent == 0:
    change.pastComponent = ZeroPastComponent

  # The upper limits are those of the format. A volume may reach beyond the tile.
  if change.pastResolution <= change.firstResolution or
      change.pastResolution > MaxPastResolution:
    result = j2BadHeader
  elif change.pastComponent <= change.firstComponent or
      change.pastComponent > MaxPastComponent:
    result = j2BadHeader
  elif change.pastLayer == 0 or order > uint8(high(ProgressionOrder)):
    result = j2BadHeader
  else:
    change.progression = ProgressionOrder(order)
    result = j2Ok

proc readPoc*(
    data: openArray[byte],
    span: Span,
    components: int,
    part: uint8,
    budget: var Budget,
    header: var CodingHeader,
): J2kStatus {.raises: [].} =
  ## Reads Lpoc and its volumes into `header.changes`. `span` starts after the marker code and
  ## ends with the segment, `components` is the number of components in SIZ, and `part` the number
  ## of the tile-part whose header it is, zero for the main header.
  ## Returns `j2CutData` when `span` or Lpoc passes the end of the bytes given,
  ## `j2LimitReached` when the budget lacks the work, one unit a byte, or the memory, and
  ## `j2BadHeader` for a header that has a POC already, a length that is not that of one or more
  ## volumes, and a value that T.800 Table A.32 does not allow. A volume that reaches beyond the
  ## tile is allowed.
  ## A failed read leaves the header unchanged. The caller tracks marker placement.
  var cursor: Cursor
  result = openSegment(data, span, budget, cursor)
  if result == j2Ok:
    let wide = components >= WideComponents
    let size = if wide: 9'i64 else: 7'i64
    let count = int(cursor.remaining div size)
    if header.changes.len > 0 or count == 0 or cursor.remaining mod size != 0:
      result = j2BadHeader
    var change = OrderChange(part: part)
    # All are checked before the first one takes memory.
    var ahead = cursor
    for _ in 0 ..< count:
      if result == j2Ok:
        result = ahead.readChange(data, wide, change)
    if result == j2Ok:
      result = header.reserveChanges(count, budget)
    if result == j2Ok:
      for _ in 0 ..< count:
        discard cursor.readChange(data, wide, change)
        header.changes.add change

func bounds*(change: OrderChange): PacketBounds {.raises: [].} =
  ## The limits of a volume, which `startWithin` clips to the tile. They start at layer zero:
  ## packets that an earlier volume of the tile gave are not in the codestream a second time
  ## (T.800 B.12.2).
  PacketBounds(
    layers: Extent(past: int64(change.pastLayer)),
    resolutions:
      Extent(first: int64(change.firstResolution), past: int64(change.pastResolution)),
    components:
      Extent(first: int64(change.firstComponent), past: int64(change.pastComponent)),
  )

func changesOf*(styles: CodingSet, tile: uint16): lent seq[OrderChange] {.raises: [].} =
  ## The volumes that the packets of `tile` follow one after the other: its own, and those of the
  ## main header when it has none. Empty when COD alone gives the order. `styles` are as
  ## `readParts` left them. Takes at most 17 steps, however many tiles have settings.
  let place = styles.tiles.lowerBound(
    tile,
    func (own: TileCoding, id: uint16): int =
      cmp(own.id, id),
  )
  if place < styles.tiles.len and styles.tiles[place].id == tile and
      styles.tiles[place].header.changes.len > 0:
    result = styles.tiles[place].header.changes
  else:
    result = styles.main.changes
