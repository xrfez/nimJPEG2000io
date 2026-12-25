## Walks the tile-parts of a codestream, from the first SOT to EOC, and tells where the header
## and the data of each one lie. It goes from part to part by the lengths that SOT gives, past a
## damaged header too, and never looks for a marker inside data.

import std/algorithm
import ./[budget, coding, grid, markers, source, types]

const
  PartsUnsupportedFeatures* = {
    j2fCoc, j2fQcc, j2fRgn, j2fPoc, j2fPpt, j2fPart2AnnexA, j2fPart2AnnexB,
    j2fPart2AnnexE, j2fPart2AnnexF, j2fPart2AnnexH, j2fPart2AnnexJ, j2fPart2AnnexK,
  }
    ## What the header of a tile-part can name and `readParts` refuses. Those of Part 2 are the
    ## ones `part2Feature` gives. More than one tile or part is not refused here.

  # T.800 Table A.5.
  SotBytes = 10
  LeastPartBytes = 14'u32
  LastPartNumber = 254'u8

type
  PartFlag* = enum
    ## What is wrong with a tile-part.
    partCut ## The codestream ends before the length in SOT does.
    partUnusable
      ## The header is damaged or names a refused feature, or that of an earlier part of the
      ## tile does.

  Part* = object ## One tile-part.
    tile*: uint16 ## The tile's place in raster order (Isot).
    number*: uint8 ## The part's place among those of its tile, from zero (TPsot).
    flags*: set[PartFlag]
    next*: int32
      ## Where `PartIndex.parts` holds the tile's next part. Zero after the tile's last one, as
      ## the first part of all follows none.
    header*: Span
      ## From the SOT marker to the end of the SOD marker. The whole part when the header is
      ## damaged, as nobody knows where its data starts.
    data*: Span
      ## The packets, right behind `header`. With `partCut`, those bytes that are there.

  TileParts* = object ## The parts of one tile.
    tile*: uint16 ## The tile's place in raster order (Isot).
    count*: uint8 ## How many were found, at least one.
    announced*: uint8
      ## How many there should be (TNsot), zero when no part says so. More than `count` when
      ## parts are missing.
    usable*: uint8
      ## How many parts, from the first one on, have sound headers that name nothing refused.
      ## As many as `count` unless one of those found is unusable.
    stylesLost*: bool
      ## The tile has a COD or QCD of its own, but memory lacked to keep it in
      ## `CodingSet.tiles`. Nothing of the tile can be decoded without it.
    damaged: bool ## A part is unusable, be it in the index or the one the walk ended in.
    first*: int32
      ## Where `PartIndex.parts` holds part 0. The others follow by `Part.next`.
    last: int32
    branches: array[2, int32]
      # Tiles further down in the tree that `find` goes through, zero for none: the first tile
      # is the root and hangs below no other.

  PartIndex* = object ## The tile-parts found in a codestream.
    parts*: seq[Part] ## In the order of the file.
    tiles*: seq[TileParts]
      ## Tiles with a part, in the order of their first ones. See `find`.
    marker*: uint16
      ## The marker of the first fault: the one that names the refused feature, or at which the
      ## header was found damaged. Without such a fault the marker at which the walk stopped.
      ## Zero when there was none to read. After a success EOC, or zero when it is missing.
    feature*: J2kFeature
      ## The refused feature when the status is `j2UnsupportedFeature`.
    fault: J2kStatus
      ## The status of the first fault the walk went on behind, `j2Ok` for none.
    charged: int64 ## Bytes charged for the index and for `CodingSet.tiles`.

  Sot = object ## The fields of T.800 Table A.5.
    tile: uint16
    length: uint32
    number, count: uint8

func find*(index: PartIndex, tile: uint16): int {.raises: [].} =
  ## The place of `tile` in `index.tiles`, or -1 when no part of it was found. Takes at most 17
  ## steps, however many tiles there are.
  # Each level of the tree goes by one bit of the tile, so that no choice of tiles makes it deep.
  var at = 0
  var bits = tile
  while at < index.tiles.len and index.tiles[at].tile != tile:
    let branch = int(index.tiles[at].branches[bits and 1])
    at = if branch == 0: index.tiles.len else: branch
    bits = bits shr 1
  result = if at < index.tiles.len: at else: -1

func decodable*(index: PartIndex, tile: uint16): bool {.raises: [].} =
  ## Whether all that is there of `tile` can be decoded: a part of it was found, the headers of
  ## its parts are sound and name nothing refused, and its own styles are in `CodingSet.tiles`.
  ## Data may still be cut and later parts missing.
  ##
  ## When this is false, the first `TileParts.usable` parts can still be decoded, as those of a
  ## tile whose later parts are missing, unless `TileParts.stylesLost` is set.
  let at = index.find(tile)
  result = at >= 0 and not (index.tiles[at].damaged or index.tiles[at].stylesLost)

iterator partsOf*(index: PartIndex, tile: uint16): lent Part {.raises: [].} =
  ## The parts of `tile` in the order of their numbers. None when no part of it was found.
  ## The index must not change or be released inside the loop.
  let at = index.find(tile)
  var place =
    if at < 0:
      -1
    else:
      int(index.tiles[at].first)
  while place >= 0:
    yield index.parts[place]
    let next = int(index.parts[place].next)
    place = if next == 0: -1 else: next

proc addTile(index: var PartIndex, fresh: TileParts) =
  ## Hangs a tile that `find` does not find where it will look for it.
  let place = index.tiles.len
  var at = 0
  var bits = fresh.tile
  while at < place:
    let side = bits and 1
    if index.tiles[at].branches[side] == 0:
      index.tiles[at].branches[side] = int32(place)
    at = int(index.tiles[at].branches[side])
    bits = bits shr 1
  index.tiles.add fresh

proc reserve[T](list: var seq[T], budget: var Budget, charged: var int64): J2kStatus =
  ## Makes room for one more entry, doubling the room when it is used up.
  result = j2Ok
  if list.len == list.capacity:
    let held = int64(list.len) * sizeof(T)
    let room = max(1, 2 * list.len)
    # Old and new storage are both live while the entries move.
    result = budget.charge(costMemory, int64(room) * sizeof(T))
    if result == j2Ok:
      var larger = newSeqOfCap[T](room)
      for entry in list.mitems:
        larger.add move(entry)
      list = move(larger)
      charged += int64(room) * sizeof(T) - held
      result = budget.releaseMemory(held)

proc add(
    index: var PartIndex,
    part: Part,
    announced: uint8,
    own: CodingHeader,
    budget: var Budget,
    styles: var CodingSet,
): J2kStatus =
  ## Adds a part with its place in the chain of its tile, and the tile's own coding styles. The
  ## parts that follow an unusable one are unusable too.
  let tile = index.find(part.tile)
  let overrides = own.hasCod or own.hasQuant
  result = index.parts.reserve(budget, index.charged)
  if result == j2Ok and tile < 0:
    result = index.tiles.reserve(budget, index.charged)
  if result == j2Ok and overrides:
    result = styles.tiles.reserve(budget, index.charged)
  if result == j2Ok:
    # At most 255 parts for each of 65535 tiles, which an int32 counts.
    let place = int32(index.parts.len)
    index.parts.add part
    if tile < 0:
      index.addTile TileParts(
        tile: part.tile,
        count: 1,
        announced: announced,
        usable: uint8(partUnusable notin part.flags),
        damaged: partUnusable in part.flags,
        first: place,
        last: place,
      )
    else:
      index.parts[index.tiles[tile].last].next = place
      index.tiles[tile].last = place
      inc index.tiles[tile].count
      if announced != 0:
        index.tiles[tile].announced = announced
      if index.tiles[tile].damaged:
        index.parts[place].flags.incl partUnusable
      elif partUnusable in part.flags:
        index.tiles[tile].damaged = true
      else:
        inc index.tiles[tile].usable
    if overrides:
      styles.tiles.add TileCoding(id: part.tile, header: own)

proc note(index: var PartIndex, marker: uint16) =
  if index.fault == j2Ok:
    index.marker = marker

proc refuse(index: var PartIndex, part: var Part, feature: J2kFeature, marker: uint16) =
  # Building a feature takes its name out of the set, which ends its refusal here.
  if feature in PartsUnsupportedFeatures:
    part.flags.incl partUnusable
    if index.fault == j2Ok:
      index.fault = j2UnsupportedFeature
      index.feature = feature
      index.marker = marker

proc readSot(data: openArray[byte], content: Span, sot: var Sot): J2kStatus =
  if content.len != SotBytes:
    result = j2BadHeader
  else:
    var cursor: Cursor
    result = initCursor(data, content.offset, content.len, cursor)
    if result == j2Ok:
      discard cursor.skip(2)
      discard cursor.readU16(data, sot.tile)
      discard cursor.readU32(data, sot.length)
      discard cursor.readU8(data, sot.number)
      discard cursor.readU8(data, sot.count)

func check(sot: Sot, tileCount: int64, index: PartIndex): J2kStatus =
  ## Whether the fields are legal, alone and beside the parts of the tile found before.
  var found, announced = 0'u8
  let tile = index.find(sot.tile)
  if tile >= 0:
    found = index.tiles[tile].count
    announced = index.tiles[tile].announced
  if int64(sot.tile) >= tileCount or sot.length in 1'u32 ..< LeastPartBytes:
    result = j2BadHeader
  elif sot.number > LastPartNumber or sot.number != found:
    # T.800 A.4.2: the parts of a tile stand in the order of their numbers, which start at 0.
    result = j2BadHeader
  elif sot.count != 0 and announced != 0 and sot.count != announced:
    # TNsot is the right number or zero, so that two parts cannot differ.
    result = j2BadHeader
  elif max(sot.count, announced) != 0 and sot.number >= max(sot.count, announced):
    result = j2BadHeader
  else:
    result = j2Ok

proc collect(
    data: openArray[byte],
    segment: Segment,
    extensions: set[CodingExtension],
    budget: var Budget,
    part: var Part,
    own: var CodingHeader,
    index: var PartIndex,
): J2kStatus =
  ## Hands one segment of a part's header to its reader, refuses it by name, or passes over it.
  result = j2Ok
  if part.number != 0 and
      segment.marker in [MarkerCod, MarkerCoc, MarkerRgn, MarkerQcd, MarkerQcc]:
    # T.800 A.6.1 to A.6.5: only the tile's first part may hold these.
    result = j2BadHeader
  else:
    case segment.marker
    of MarkerCod:
      # T.800 A.6.1 and A.6.4: at most one COD and one QCD a tile.
      if own.hasCod:
        result = j2BadHeader
      else:
        result = readCod(data, segment.content, extensions, budget, own)
    of MarkerQcd:
      if own.hasQuant:
        result = j2BadHeader
      else:
        result = readQcd(data, segment.content, extensions, budget, own)
    of MarkerCoc:
      index.refuse(part, j2fCoc, segment.marker)
    of MarkerQcc:
      index.refuse(part, j2fQcc, segment.marker)
    of MarkerRgn:
      index.refuse(part, j2fRgn, segment.marker)
    of MarkerPoc:
      index.refuse(part, j2fPoc, segment.marker)
    of MarkerPpt:
      index.refuse(part, j2fPpt, segment.marker)
    of MarkerSoc, MarkerCap, MarkerSiz, MarkerTlm, MarkerPrf, MarkerPlm, MarkerPpm,
        MarkerCrg, MarkerSot, MarkerSop, MarkerEph, MarkerEoc:
      # T.800 Table A.2: not in the header of a tile-part, or not a second time.
      result = j2BadHeader
    else:
      var feature: J2kFeature
      if part2Feature(segment.marker, feature):
        index.refuse(part, feature, segment.marker)
      # COM and reserved ones are passed over (T.800 A.1), and so is PLT, which only repeats
      # lengths that the packets have themselves (T.800 A.7.3).

proc readHeader(
    cursor: var Cursor,
    data: openArray[byte],
    extensions: set[CodingExtension],
    budget: var Budget,
    part: var Part,
    own: var CodingHeader,
    index: var PartIndex,
): J2kStatus =
  ## Reads the segments behind SOT and the SOD that ends them.
  result = j2Ok
  var segment: Segment
  while result == j2Ok and segment.marker != MarkerSod:
    result = cursor.readSegment(data, budget, segment)
    index.note(segment.marker)
    if result == j2Ok and segment.marker != MarkerSod:
      result = collect(data, segment, extensions, budget, part, own, index)

func endsWithEoc(data: openArray[byte], span: Span): bool =
  let stop = int(span.offset + span.len)
  span.len >= 2 and data[stop - 2] == 0xFF and data[stop - 1] == 0xD9

func startsNext(data: openArray[byte], at, limit: int64): bool =
  ## Whether a part or EOC starts at `at`, with its marker before `limit`.
  result = false
  var next: Cursor
  if initCursor(data, at, limit - at, next) == j2Ok:
    var code: uint16
    if next.readU16(data, code) == j2Ok:
      result = code in [MarkerSot, MarkerEoc]

proc passDamaged(index: var PartIndex, part: var Part, whole: Span) =
  ## Makes one span of a part whose header is damaged, and keeps the fault if it is the first.
  part.header = whole
  part.data = Span(offset: whole.offset + whole.len)
  if index.fault == j2Ok:
    index.fault = j2BadHeader # `index.marker` is the one the reading stopped at.

proc endInside(index: var PartIndex, part: Part) =
  ## Judges the tile of an unusable part the walk ends in as if the walk had gone on.
  let tile = index.find(part.tile)
  if tile >= 0 and partUnusable in part.flags:
    index.tiles[tile].damaged = true

proc readPart(
    cursor: var Cursor,
    data: openArray[byte],
    sot: Sot,
    extensions: set[CodingExtension],
    budget: var Budget,
    styles: var CodingSet,
    index: var PartIndex,
): J2kStatus =
  ## Reads the part whose SOT ends at the cursor, adds it and moves past its data. A part with
  ## cut data is added too, and one with a damaged header when its length leads to the next part.
  let
    start = cursor.position - SotBytes - 2 # Psot counts from the SOT marker.
    available = cursor.position + cursor.remaining
    # T.800 A.4.2: without a length, all that is left before EOC.
    stop =
      if sot.length == 0:
        available
      else:
        start + int64(sot.length)
  var part = Part(tile: sot.tile, number: sot.number)
  if stop > available:
    part.flags.incl partCut
  var body: Cursor
  var own: CodingHeader
  result =
    initCursor(data, cursor.position, min(stop, available) - cursor.position, body)
  if result == j2Ok:
    result = body.readHeader(data, extensions, budget, part, own, index)
    if result == j2CutData and sot.length != 0 and partCut notin part.flags:
      # The bytes are there, but the header does not fit into the part's own length.
      result = j2BadHeader
  if result == j2Ok:
    part.header = Span(offset: start, len: body.position - start)
    part.data = Span(offset: body.position, len: body.remaining)
    if sot.length == 0 and endsWithEoc(data, part.data):
      part.data.len -= 2
  elif result == j2BadHeader:
    part.flags.incl partUnusable
    if startsNext(data, stop, available):
      index.passDamaged(part, Span(offset: start, len: stop - start))
      own = CodingHeader()
      result = j2Ok
  if result == j2Ok:
    result = index.add(part, sot.count, own, budget, styles)
  if result == j2Ok:
    result = cursor.skip(part.data.offset + part.data.len - cursor.position)
    if partCut in part.flags:
      result = j2CutData
  else:
    index.endInside(part)

func atEnd(cursor: Cursor, data: openArray[byte]): bool =
  # T.800 A.4.4, note 2: a stream without its EOC is still of use, and so is one that ends
  # within it.
  cursor.remaining == 0 or (
    cursor.remaining == 1 and data[int(cursor.position)] == 0xFF
  )

proc walkParts(
    cursor: var Cursor,
    data: openArray[byte],
    tileCount: int64,
    extensions: set[CodingExtension],
    budget: var Budget,
    styles: var CodingSet,
    index: var PartIndex,
): J2kStatus =
  result = j2Ok
  var segment: Segment
  while result == j2Ok and segment.marker != MarkerEoc:
    if cursor.atEnd(data):
      index.note(0)
      break
    result = cursor.readSegment(data, budget, segment)
    index.note(segment.marker)
    if segment.marker notin [MarkerSot, MarkerEoc]:
      # Bytes between two parts: a length in an SOT is wrong, wherever they end.
      if result != j2LimitReached:
        result = j2BadHeader
    elif result == j2Ok and segment.marker == MarkerSot:
      var sot: Sot
      result = readSot(data, segment.content, sot)
      if result == j2Ok:
        result = check(sot, tileCount, index)
      if result == j2Ok:
        result = cursor.readPart(data, sot, extensions, budget, styles, index)

func lacking(index: PartIndex, tileCount: int64): bool =
  ## Whether a tile has no part (T.800 B.11 wants one) or fewer than announced (A.4.2).
  result = int64(index.tiles.len) < tileCount
  for tile in index.tiles:
    result = result or tile.announced > tile.count

func byTile(a, b: TileCoding): int =
  cmp(a.id, b.id)

proc sortTiles(
    styles: var CodingSet, budget: var Budget, index: var PartIndex
): J2kStatus =
  ## Brings the styles of the tiles into the order `resolve` relies on. The file may have the
  ## tiles in any order.
  result = j2Ok
  if not styles.tiles.isSorted(byTile):
    # `sort` merges by way of a copy of one half.
    let copied = int64(styles.tiles.len div 2) * sizeof(TileCoding)
    result = budget.charge(costMemory, copied)
    if result == j2Ok:
      styles.tiles.sort(byTile)
      result = budget.releaseMemory(copied)
    else:
      # Out of order they would be read as if some were not there, and without them their tiles
      # would be decoded with the styles of the main header.
      for own in styles.tiles:
        index.tiles[index.find(own.id)].stylesLost = true
      let held = int64(styles.tiles.capacity) * sizeof(TileCoding)
      styles.tiles = @[]
      index.charged -= held
      discard budget.releaseMemory(held)

proc readParts*(
    data: openArray[byte],
    span: Span,
    canvas: Canvas,
    header: MainHeader,
    budget: var Budget,
    styles: var CodingSet,
    index: var PartIndex,
): J2kStatus {.raises: [].} =
  ## Walks the tile-parts of the codestream in `span` and fills `index` anew; `release` comes
  ## first when it is filled already. `canvas` and `header` are those `readMainHeader` filled from
  ## the same span, with the first SOT reached. The COD and QCD of a tile go to `styles.tiles`,
  ## which is filled anew in ascending order of tile; `styles.main` stays.
  ##
  ## `index.decodable` tells which tiles can be decoded, whatever the status is, and
  ## `TileParts.usable` how much of the others. A damaged part costs its tile that part and those
  ## behind it, whether or not the walk goes on after it. A part is in the
  ## index once its header was read to the end, and one whose data is cut is too. A part with a
  ## damaged header is there as unusable when its SOT is sound and another SOT or EOC stands
  ## where its Psot ends: the walk goes on there. A header that names a refused feature makes its
  ## part unusable as well, and never stops the walk. Anything else that is damaged or cut ends
  ## the walk, and so does a limit: the parts before it stay, and that part and the ones behind
  ## it, later tiles with them, are not in the index. A bad SOT is held against no tile, as nobody
  ## knows whose it is.
  ## The packet lengths in a PLT are passed over unread.
  ## Bytes behind EOC are not looked at, and a missing EOC is no fault when no tile is seen to lack
  ## a part: `index.marker` is then zero. Three damaged streams cannot be told from whole ones
  ## here, and only their packets tell the rest:
  ## - TNsot is zero in every part, and a part that is not the last has a Psot of zero: the parts
  ##   behind it count as its data;
  ## - TNsot is zero in every part, and the file ends exactly behind one of them;
  ## - the last part has a Psot of zero, and its data is cut: its `cut` is false.
  ##
  ## Returns the status of the first fault, and `index.marker` is its marker. It stays even if a
  ## later part is cut or damaged, the walk meets a limit or memory lacks to sort the styles.
  ## - `j2UnsupportedFeature` for a legal header that needs a feature of
  ##   `PartsUnsupportedFeatures`, named in `index.feature`;
  ## - `j2CutData` when the span ends within a header or before the data of a part does, and when
  ##   a tile has no part or fewer than announced, with EOC or without;
  ## - `j2BadHeader` for an illegal value, a marker out of place, a header longer than its part,
  ##   bytes between two parts, a canvas without tiles, a tile the canvas does not have, and part
  ##   numbers that do not count up from zero or pass the number announced;
  ## - `j2InvalidRequest` for a span with a negative offset or length, when `header.sot` is not
  ##   behind the span's first byte or is past its end, and for an `index` that still holds the
  ##   charge of a call before, which leaves `index`, `styles` and the budget as they were;
  ## - `j2LimitReached` when the budget lacks the work, one unit a marker and the bytes of COD and
  ##   QCD, or the memory for the parts found and the styles of tiles. When it lacks only the
  ##   memory to sort those styles, `styles.tiles` is empty, and the tiles they belong to have
  ##   `stylesLost` set, also when a fault before gives the status.
  ##
  ## The memory stays charged until `release`, on success and on failure alike.
  if index.charged != 0:
    # Emptied now, it could never give its charge back.
    result = j2InvalidRequest
  else:
    index = PartIndex()
    styles.tiles = @[]
    var cursor: Cursor
    result = initCursor(data, span.offset, span.len, cursor)
    if result == j2Ok:
      if header.sot <= span.offset or header.sot >= span.offset + span.len:
        result = j2InvalidRequest
      else:
        var tiles: int64
        result = tileCount(canvas, tiles)
        if result == j2Ok:
          discard cursor.skip(header.sot - span.offset)
          result =
            cursor.walkParts(data, tiles, header.extensions, budget, styles, index)
          if index.fault != j2Ok:
            result = index.fault
          let sorted = sortTiles(styles, budget, index)
          if result == j2Ok:
            result = sorted
          if result == j2Ok and index.lacking(tiles):
            result = j2CutData

proc release*(
    index: var PartIndex, styles: var CodingSet, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Empties the index and `styles.tiles` and returns their charge to the budget that
  ## `readParts` was given.
  result = budget.releaseMemory(index.charged)
  if result == j2Ok:
    index = PartIndex()
    styles.tiles = @[]
