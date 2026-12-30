## Reads the packet headers that stand apart from their packets: those of all tile-parts in the
## PPM segments of the main header (T.800 A.7.4), or those of a tile in the PPT segments of its
## tile-parts (A.7.5). No packet header is looked into: what a tile gets is a list of places in the
## file, in the order of its packets, and they are copied only to join them for the tile at hand.
##
## The bytes of a segment cost no work: what is done for each segment and each tile-part is paid
## for by the unit that its marker costs.

import std/algorithm
import ./[budget, coding, source, types]

const CountBytes = 4 # Nppm, T.800 Table A.38.

type PpmReader* = object
  ## How much of the PPM segments the tile-parts before have taken. The default is the start.
  segment: int ## The place of the segment that comes next.
  taken: int64 ## The bytes of it that are gone, fewer than it has.
  short: bool ## A tile-part did not find its count, or fewer bytes than it says.

proc release*(series: var PackedSeries, budget: var Budget): J2kStatus {.raises: [].} =
  ## Empties `series.segments` and returns their charge to the budget they were read with.
  ## `series.numbers` stays. Another budget, with less charged than that, returns
  ## `j2InvalidRequest` and changes nothing.
  result = budget.releaseMemory(series.charged)
  if result == j2Ok:
    series.segments = @[]
    series.charged = 0

proc readPacked*(
    data: openArray[byte], span: Span, budget: var Budget, series: var PackedSeries
): J2kStatus {.raises: [].} =
  ## Reads the number of a PPM or PPT and appends the segment to `series`. `span` starts after the
  ## marker code and ends with the segment, as `readSegment` gives it.
  ## Returns `j2BadHeader` for a number that `series` has already and for a segment without a byte
  ## behind it, `j2CutData` when `span` passes the end of the bytes given, and `j2LimitReached`
  ## when the budget lacks the memory for one more entry. A failed read leaves `series` unchanged.
  ##
  ## T.800 Table A.38 wants a PPM to have at least the four bytes of a count. Fewer are read as
  ## well: a series may run on from one segment into the next, and the end of it can be shorter.
  var cursor: Cursor
  result = initCursor(data, span.offset, span.len, cursor)
  if result == j2Ok:
    var number: uint8
    discard cursor.skip(2) # The length, which `span` has.
    discard cursor.readU8(data, number)
    if cursor.remaining == 0 or number in series.numbers:
      result = j2BadHeader
    else:
      result = series.segments.reserve(budget, series.charged)
      if result == j2Ok:
        let bytes = Span(offset: cursor.position, len: cursor.remaining)
        series.segments.add PackedSegment(id: number, bytes: bytes)
        series.numbers.incl number

proc finish*(series: var PackedSeries, budget: var Budget): J2kStatus {.raises: [].} =
  ## Puts the segments of a header that was read to its end in the order of their numbers. Costs
  ## no work when they are, else n log n units for n segments. The numbers may start anywhere and
  ## leave some out (T.800 A.7.4 and A.7.5 ask only for the order), so a gap is not told here. A
  ## lost segment of a PPM nearly always shows in its counts (`isEven`), one of a PPT only to the
  ## reader of the packets.
  ## Returns `j2LimitReached` when the budget lacks the work or the memory to sort. Then the list
  ## is emptied.
  result = series.segments.sortById(budget)
  if result != j2Ok:
    discard series.release(budget)

func next(reader: var PpmReader, series: PackedSeries, most: int64): Span =
  ## Takes the bytes that come next, up to `most` and to the end of their segment. None are left
  ## when it is empty.
  result = Span()
  if reader.segment < series.segments.len:
    let bytes = series.segments[reader.segment].bytes
    let count = min(most, bytes.len - reader.taken)
    result = Span(offset: bytes.offset + reader.taken, len: count)
    reader.taken += count
    if reader.taken == bytes.len:
      inc reader.segment
      reader.taken = 0

func readCount(
    reader: var PpmReader, data: openArray[byte], series: PackedSeries, count: var int64
): bool =
  ## Reads an Nppm, whose bytes can lie in several segments. False when they are not all there.
  count = 0
  for _ in 1 .. CountBytes:
    let place = reader.next(series, 1)
    if place.len == 0 or place.offset notin 0'i64 ..< int64(data.len):
      return false
    count = (count shl 8) or int64(data[int(place.offset)])
  result = true

proc append(
    spans: var seq[PackedSpan],
    tile: uint16,
    span: Span,
    budget: var Budget,
    charged: var int64,
): J2kStatus =
  result = spans.reserve(budget, charged)
  if result == j2Ok:
    spans.add PackedSpan(id: tile, span: span)

proc takeShare*(
    reader: var PpmReader,
    data: openArray[byte],
    series: PackedSeries,
    tile: uint16,
    keep: bool,
    budget: var Budget,
    spans: var seq[PackedSpan],
    charged: var int64,
): J2kStatus {.raises: [].} =
  ## Takes the count and the bytes of the next tile-part, one of `tile`, and appends their places
  ## to `spans` if `keep` says so. To be called for each tile-part in the order of the file, also
  ## for a damaged one. `series` was finished, and `data` are the bytes it was read from.
  ## What the series does not hold is left out, and `isEven` tells. The memory that `spans` takes
  ## is added to `charged`, by the size of what is there and never by what a count claims.
  ## Returns `j2LimitReached` when the budget lacks it. Some places can then be appended already.
  result = j2Ok
  var left: int64
  if not reader.readCount(data, series, left):
    left = 0
    reader.short = true
  while result == j2Ok and left > 0:
    let piece = reader.next(series, left)
    if piece.len == 0:
      left = 0
      reader.short = true
    else:
      left -= piece.len
      if keep:
        result = spans.append(tile, piece, budget, charged)

func isEven*(reader: PpmReader, series: PackedSeries): bool {.raises: [].} =
  ## Whether the tile-parts that took their share found all of it and left nothing.
  not reader.short and reader.segment == series.segments.len

proc add*(
    spans: var seq[PackedSpan],
    tile: uint16,
    series: PackedSeries,
    budget: var Budget,
    charged: var int64,
): J2kStatus {.raises: [].} =
  ## Appends the places of the PPT segments of a tile-part, one of `tile`, on the terms of
  ## `takeShare`.
  result = j2Ok
  for segment in series.segments:
    if result == j2Ok:
      result = spans.append(tile, segment.bytes, budget, charged)

func headersOf*(styles: CodingSet, tile: uint16): Slice[int] {.raises: [].} =
  ## Where `styles.packed` holds the packet headers of `tile`: joined in that order they are the
  ## headers of its packets, one after the other, with the EPH of each if COD asks for it. A
  ## header can run on from one span into the next.
  ## Empty when `Style.headers` of the tile says that they stand in the packets. Also for a tile
  ## with a PPM that holds none of its headers, which is why that has to be asked first.
  ## `styles` are as `readParts` left them. Each end is found by
  ## halving the list.
  func byTile(own: PackedSpan, id: uint16): int =
    cmp(own.id, id)

  styles.packed.lowerBound(tile, byTile) ..< styles.packed.upperBound(tile, byTile)

func joinedBytes*(styles: CodingSet, tile: uint16): int64 {.raises: [].} =
  ## Counts the memory that `joinHeaders` charges for `tile`: that of its headers, and none for a
  ## tile with fewer than two spans, which need no joining.
  let own = styles.headersOf(tile)
  result = 0
  if own.len > 1:
    for i in own:
      result += styles.packed[i].span.len

proc joinHeaders*(
    data: openArray[byte],
    styles: CodingSet,
    tile: uint16,
    budget: var Budget,
    joined: var seq[byte],
): J2kStatus {.raises: [].} =
  ## Copies the packet headers of `tile` into `joined`, one span after the other, as one header can
  ## lie in several. Empty for a tile without `joinedBytes`. `data` are the bytes that `styles`
  ## were read from. No work is charged: the bytes are never more than those of the segments.
  ## Returns `j2LimitReached` when the budget lacks the memory, and leaves `joined` as it was. The
  ## caller gives `joined.len` bytes back when it drops them.
  let count = styles.joinedBytes(tile)
  result = budget.charge(costMemory, count)
  if result == j2Ok:
    joined = newSeqOfCap[byte](int(count))
    if count > 0:
      for i in styles.headersOf(tile):
        let span = styles.packed[i].span
        joined.add data.toOpenArray(int(span.offset), int(span.offset + span.len) - 1)
