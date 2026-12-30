## Walks the tile-parts of a codestream, from the first SOT to EOC, and tells where the header
## and the data of each one lie. It goes from part to part by the lengths that SOT gives, past a
## damaged header too, and never looks for a marker inside data.

import ./[budget, changes, coding, codingbytes, grid, markers, packed, source, types]

const
  PartsUnsupportedFeatures* = {
    j2fPart2AnnexA, j2fPart2AnnexB, j2fPart2AnnexE, j2fPart2AnnexF, j2fPart2AnnexH,
    j2fPart2AnnexJ, j2fPart2AnnexK,
  }
    ## What the header of a tile-part can name and `readParts` refuses, the ones `part2Feature`
    ## gives. More than one tile or part is not refused here.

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

  TileMark = enum ## What the parts of a tile found so far say of the ones behind them.
    tileDamaged ## A part is unusable, be it in the index or the one the walk ended in.
    tileReordered ## The header of part 0 has a POC.
    tilePacked ## A header has a PPT.
    tileInline ## A part has data and no PPT of its own.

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
      ## The tile has settings of its own, or packet headers that stand apart, but the budget
      ## lacked what it takes to keep them in order in `CodingSet.tiles` or `CodingSet.packed`.
      ## Nothing of the tile can be decoded without them.
    marks: set[TileMark] ## Taken from all its parts.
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
    hasEoc*: bool
      ## The walk reached EOC at a tile-part boundary. It stops before EOC if any part is cut.
    fault: J2kStatus
      ## The status of the first fault the walk went on behind, `j2Ok` for none.
    charged: int64 ## Bytes charged for the index. Not zero when `styleBytes` is not.
    styleBytes: int64
      ## Bytes charged for `CodingSet.tiles` and the lists in the headers there.
    packedBytes: int64 ## Bytes charged for `CodingSet.packed`.
    shares: PpmReader ## What the parts found so far have taken of the PPM segments.

  Picture = object ## What the main header says that the parts are read with.
    tiles: int64
    components: int
    extensions: set[CodingExtension]
    hasPpm: bool

  OwnHeader = object ## What the header of one part sets.
    coding: CodingHeader
    packed: PackedSeries ## Its PPT segments.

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
  ## its parts are sound and name nothing refused, and `readParts` left its own styles in
  ## `CodingSet.tiles` and its packet headers that stand apart in `CodingSet.packed`. Data may
  ## still be cut and later parts missing. A header of `CodingSet` that was released since is not
  ## seen here: `resolve` refuses it.
  ##
  ## When this is false, the first `TileParts.usable` parts can still be decoded, as those of a
  ## tile whose later parts are missing, unless `TileParts.stylesLost` is set.
  let at = index.find(tile)
  result =
    at >= 0 and not (tileDamaged in index.tiles[at].marks or index.tiles[at].stylesLost)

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

func placeOfStyles(index: PartIndex, styles: CodingSet, tile: int): int =
  ## Where `styles.tiles` holds the settings of `index.tiles[tile]`, which has some, as long as
  ## the walk goes on: until `sortTiles` both lists are in the order of the tiles' first parts.
  var past = styles.tiles.len
  result = 0
  while past - result > 1:
    let middle = result + (past - result) div 2
    if index.find(styles.tiles[middle].id) <= tile:
      result = middle
    else:
      past = middle

proc release(own: var OwnHeader, budget: var Budget): J2kStatus =
  result = own.coding.release(budget)
  if result == j2Ok:
    result = own.packed.release(budget)

func isUsable(index: PartIndex, tile: int, part: Part): bool =
  ## Whether `part` and all before it of `index.tiles[tile]` are sound. -1 stands for a new tile.
  result = partUnusable notin part.flags
  if result and tile >= 0:
    result = tileDamaged notin index.tiles[tile].marks

proc keepPacked(
    index: var PartIndex,
    data: openArray[byte],
    tile: int,
    part: Part,
    own: PackedSeries,
    budget: var Budget,
    styles: var CodingSet,
): J2kStatus =
  ## Puts the packet headers that stand apart behind those of the parts before it. Those of an
  ## unusable part are dropped with its packets, but it has a share in the PPM segments like any
  ## other, behind which the next part's begins.
  let keep = index.isUsable(tile, part)
  if styles.ppm.numbers != {}:
    result = index.shares.takeShare(
      data, styles.ppm, part.tile, keep, budget, styles.packed, index.packedBytes
    )
  elif keep:
    result = styles.packed.add(part.tile, own, budget, index.packedBytes)
  else:
    result = j2Ok

proc goOn(
    index: var PartIndex,
    tile: int,
    part: Part,
    own: var OwnHeader,
    budget: var Budget,
    styles: var CodingSet,
): J2kStatus =
  ## Puts the changes of the packet order in the header of a later part, the only settings it can
  ## have, behind those of the parts before it (T.800 B.12.3), and empties `own`. Those of an
  ## unusable part are dropped with its packets.
  result = j2Ok
  if own.coding.changes.len > 0:
    if index.isUsable(tile, part):
      let place = index.placeOfStyles(styles, tile)
      template kept(): untyped =
        styles.tiles[place].header.changes

      result = kept.reserve(budget, index.styleBytes, own.coding.changes.len)
      if result == j2Ok:
        kept.add own.coding.changes
    if result == j2Ok:
      result = own.coding.release(budget)

func marksOf(part: Part, own: OwnHeader): set[TileMark] =
  ## What a part says of the ones behind it.
  result = {}
  if partUnusable in part.flags:
    result.incl tileDamaged
  if own.coding.changes.len > 0:
    result.incl tileReordered
  if own.packed.segments.len > 0:
    result.incl tilePacked
  elif part.data.len > 0:
    result.incl tileInline

proc link(
    index: var PartIndex, tile: int, part: Part, announced: uint8, marks: set[TileMark]
) =
  ## Appends a part, for which there is room, to the parts and to the chain of its tile.
  # At most 255 parts for each of 65535 tiles, which an int32 counts.
  let place = int32(index.parts.len)
  let usable = index.isUsable(tile, part)
  index.parts.add part
  if not usable:
    index.parts[place].flags.incl partUnusable
  if tile < 0:
    index.addTile TileParts(
      tile: part.tile,
      count: 1,
      announced: announced,
      usable: uint8(usable),
      marks: marks,
      first: place,
      last: place,
    )
  else:
    index.parts[index.tiles[tile].last].next = place
    index.tiles[tile].last = place
    inc index.tiles[tile].count
    if announced != 0:
      index.tiles[tile].announced = announced
    if usable:
      inc index.tiles[tile].usable
    index.tiles[tile].marks.incl marks

proc add(
    index: var PartIndex,
    data: openArray[byte],
    part: Part,
    announced: uint8,
    own: var OwnHeader,
    budget: var Budget,
    styles: var CodingSet,
): J2kStatus =
  ## Adds a part with its place in the chain of its tile, the tile's own coding styles, which
  ## leaves those of `own` empty, and the packet headers that stand apart. The parts that follow
  ## an unusable one are unusable too. On failure nothing is added.
  let tile = index.find(part.tile)
  let marks = marksOf(part, own)
  let overrides =
    tile < 0 and (own.coding.hasCodingQuantOrRegion or tileReordered in marks)
  let packedBefore = styles.packed.len
  result = index.parts.reserve(budget, index.charged)
  if result == j2Ok:
    result = index.keepPacked(data, tile, part, own.packed, budget, styles)
  if result == j2Ok:
    if tile < 0:
      result = index.tiles.reserve(budget, index.charged)
    else:
      result = index.goOn(tile, part, own, budget, styles)
  if result == j2Ok and overrides:
    result = styles.tiles.reserve(budget, index.styleBytes)
  if result == j2Ok:
    index.link(tile, part, announced, marks)
    if overrides:
      index.styleBytes += own.coding.handOver
      styles.tiles.add TileCoding(id: part.tile)
      swap(styles.tiles[^1].header, own.coding)
  else:
    styles.packed.setLen(packedBefore)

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

func takesChanges(index: PartIndex, part: Part): bool =
  ## Whether the header of a part may have a POC. That of a later one goes on from the first
  ## part's, which has to be there (T.800 A.6.6). A damaged tile may have lost it.
  result = part.number == 0
  if not result:
    let tile = index.find(part.tile)
    result = {tileReordered, tileDamaged} * index.tiles[tile].marks != {}

func takesPacked(index: PartIndex, part: Part): bool =
  ## Whether the header of a part may have a PPT. The packet headers of one tile are not both
  ## there and in the packets, and a PPT comes before the packets it is for (T.800 A.7.5): after
  ## data without a PPT before it none may follow. A damaged tile may have lost it.
  let tile = index.find(part.tile)
  result = tile < 0
  if not result:
    let marks = index.tiles[tile].marks
    result = tileInline notin marks or {tilePacked, tileDamaged} * marks != {}

proc collect(
    data: openArray[byte],
    segment: Segment,
    picture: Picture,
    budget: var Budget,
    part: var Part,
    own: var OwnHeader,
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
      if own.coding.hasCod:
        result = j2BadHeader
      else:
        result = readCod(data, segment.content, picture.extensions, budget, own.coding)
    of MarkerQcd:
      if own.coding.hasQuant:
        result = j2BadHeader
      else:
        result = readQcd(data, segment.content, picture.extensions, budget, own.coding)
    of MarkerCoc:
      result = readCoc(
        data, segment.content, picture.components, picture.extensions, budget,
        own.coding,
      )
    of MarkerQcc:
      result = readQcc(
        data, segment.content, picture.components, picture.extensions, budget,
        own.coding,
      )
    of MarkerRgn:
      result = readRgn(
        data, segment.content, picture.components, picture.extensions, budget,
        own.coding,
      )
    of MarkerPoc:
      if index.takesChanges(part):
        result = readPoc(
          data, segment.content, picture.components, part.number, budget, own.coding
        )
      else:
        result = j2BadHeader
    of MarkerPpt:
      # T.800 A.7.4: not beside a PPM.
      if not picture.hasPpm and index.takesPacked(part):
        result = readPacked(data, segment.content, budget, own.packed)
      else:
        result = j2BadHeader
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
    picture: Picture,
    budget: var Budget,
    part: var Part,
    own: var OwnHeader,
    index: var PartIndex,
): J2kStatus =
  ## Reads the segments behind SOT and the SOD that ends them, and puts what they set in order.
  result = j2Ok
  var segment: Segment
  while result == j2Ok and segment.marker != MarkerSod:
    result = cursor.readSegment(data, budget, segment)
    index.note(segment.marker)
    if result == j2Ok and segment.marker != MarkerSod:
      result = collect(data, segment, picture, budget, part, own, index)
  if result == j2Ok:
    result = own.coding.finish(budget)
  if result == j2Ok:
    result = own.packed.finish(budget)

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
    index.tiles[tile].marks.incl tileDamaged

proc readPart(
    cursor: var Cursor,
    data: openArray[byte],
    sot: Sot,
    picture: Picture,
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
  var own: OwnHeader
  result =
    initCursor(data, cursor.position, min(stop, available) - cursor.position, body)
  if result == j2Ok:
    result = body.readHeader(data, picture, budget, part, own, index)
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
      discard own.release(budget)
      result = j2Ok
  if result == j2Ok:
    result = index.add(data, part, sot.count, own, budget, styles)
  if result == j2Ok:
    result = cursor.skip(part.data.offset + part.data.len - cursor.position)
    if partCut in part.flags:
      result = j2CutData
  else:
    index.endInside(part)
  # What was kept has another owner by now.
  discard own.release(budget)

func atEnd(cursor: Cursor, data: openArray[byte]): bool =
  # T.800 A.4.4, note 2: a stream without its EOC is still of use, and so is one that ends
  # within it.
  cursor.remaining == 0 or (
    cursor.remaining == 1 and data[int(cursor.position)] == 0xFF
  )

proc walkParts(
    cursor: var Cursor,
    data: openArray[byte],
    picture: Picture,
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
        result = check(sot, picture.tiles, index)
      if result == j2Ok:
        result = cursor.readPart(data, sot, picture, budget, styles, index)
  # A recovered header fault can keep `index.marker` even after the walk reached EOC.
  index.hasEoc = segment.marker == MarkerEoc

func lacking(index: PartIndex, tileCount: int64): bool =
  ## Whether a tile has no part (T.800 B.11 wants one) or fewer than announced (A.4.2).
  result = int64(index.tiles.len) < tileCount
  for tile in index.tiles:
    result = result or tile.announced > tile.count

proc sortTiles(
    styles: var CodingSet, budget: var Budget, index: var PartIndex
): J2kStatus =
  ## Brings the styles of the tiles into the order `resolve` relies on. The file may have the
  ## tiles in any order.
  result = styles.tiles.sortById(budget)
  if result != j2Ok:
    # Out of order they would be read as if some were not there, and without them their tiles
    # would be decoded with the styles of the main header.
    for own in styles.tiles:
      index.tiles[index.find(own.id)].stylesLost = true
    styles.tiles = @[]
    discard budget.releaseMemory(index.styleBytes)
    index.styleBytes = 0

proc sortPacked(
    styles: var CodingSet, budget: var Budget, index: var PartIndex
): J2kStatus =
  ## Brings the packet headers of the tiles into the order `resolve` relies on. Those of one tile
  ## keep the order of the file, which is that of its parts.
  result = styles.packed.sortById(budget)
  if result != j2Ok:
    # Without them a tile would pass for one whose headers stand in its packets.
    for own in styles.packed:
      index.tiles[index.find(own.id)].stylesLost = true
    styles.packed = @[]
    discard budget.releaseMemory(index.packedBytes)
    index.packedBytes = 0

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
  ## the same span, with the first SOT reached. The COD, COC, QCD, QCC, RGN and POC of a tile go to
  ## `styles.tiles`, which is filled anew in ascending order of tile; `styles.main` stays. The
  ## changes of the packet order that later parts of a tile bring stand behind those of its first;
  ## those of a later part that is unusable are not kept. Neither they nor a region of interest are
  ## refused here: `resolve` tells them, and `tileComponent` refuses them. The same goes for packet
  ## headers that stand apart: `styles.packed` is filled anew with those of the usable parts, from
  ## `styles.ppm`, which `readMainHeader` filled and which stays, or from the PPT of the parts.
  ##
  ## `index.decodable` tells which tiles can be decoded, whatever the status is, and
  ## `TileParts.usable` how much of the others. A damaged part costs its tile that part and those
  ## behind it, whether or not the walk goes on after it.
  ##
  ## A part is in the index once its header was read to the end, and one whose data is cut is
  ## too. A part with a damaged header is there as unusable when its SOT is sound and another SOT
  ## or EOC stands where its Psot ends: the walk goes on there. A header that names a refused
  ## feature makes its part unusable as well, and never stops the walk. Anything else that is
  ## damaged or cut ends the walk, and so does a limit: the parts before it stay, and that part
  ## and the ones behind it, later tiles with them, are not in the index. A bad SOT is held
  ## against no tile, as nobody knows whose it is.
  ## The packet lengths in a PLT are passed over unread.
  ## Bytes behind EOC are not looked at, and a missing EOC is no fault when no tile is seen to lack
  ## a part: `index.marker` is then zero if no earlier fault was recorded. `index.hasEoc`
  ## records EOC even when `index.marker` names a fault. Three damaged streams cannot be told
  ## from whole ones here, and only their packets tell the rest:
  ## - TNsot is zero in every part, and a part that is not the last has a Psot of zero: the parts
  ##   behind it count as its data;
  ## - TNsot is zero in every part, and the file ends exactly behind one of them;
  ## - the last part has a Psot of zero, and its data is cut: `partCut in flags` is false for it.
  ##
  ## Returns the status of the first fault, and `index.marker` is its marker. It stays even if a
  ## later part is cut or damaged, the walk meets a limit or the styles cannot be sorted.
  ## - `j2UnsupportedFeature` for a legal header that needs a feature of
  ##   `PartsUnsupportedFeatures`, named in `index.feature`;
  ## - `j2CutData` when the span ends within a header or before the data of a part does, when a
  ##   tile has no part or fewer than announced, with EOC or without, and when the PPM segments do
  ##   not hold a count and its bytes for each part, or hold more: then a part or a PPM segment
  ##   is missing. What they lack is lacking in `styles.packed`;
  ## - `j2BadHeader` for an illegal value, a marker out of place, a header longer than its part,
  ##   bytes between two parts, a canvas without tiles, a tile the canvas does not have, and part
  ##   numbers that do not count up from zero or pass the number announced. Also for a PPT beside a
  ##   PPM or behind data of its tile that came without one, for what `readPacked` calls bad, and
  ##   for a second POC in one header, and for one in a later part when the tile's first has none.
  ##   A second COC, QCC or RGN for one component shows only at the header's end: `index.marker`
  ##   is then SOD;
  ## - `j2InvalidRequest` for a span with a negative offset or length, when `header.sot` is not
  ##   behind the span's first byte or is past its end, and for an `index` that still holds the
  ##   charge of a call before, which leaves `index`, `styles` and the budget as they were;
  ## - `j2LimitReached` when the budget lacks the work, one unit a marker, the bytes of COD, COC,
  ##   QCD, QCC, RGN and POC, what `finish` takes and n log n units for the styles of n tiles in
  ##   disorder, as for n entries of `styles.packed`, or the memory for the parts found, the
  ##   styles of tiles and the packet headers that stand apart. When it lacks what sorting takes,
  ##   `styles.tiles` or `styles.packed` is empty, and the tiles with an entry there have
  ##   `stylesLost` set, also when a fault before gives the status.
  ##
  ## The memory stays charged until `release`, on success and on failure alike.
  if index.charged != 0:
    # Emptied now, it could never give its charge back.
    result = j2InvalidRequest
  else:
    index = PartIndex()
    styles.clearTiles()
    var cursor: Cursor
    result = initCursor(data, span.offset, span.len, cursor)
    if result == j2Ok:
      if header.sot <= span.offset or header.sot >= span.offset + span.len:
        result = j2InvalidRequest
      else:
        var picture = Picture(
          components: canvas.components.len,
          extensions: header.extensions,
          hasPpm: styles.ppm.numbers != {},
        )
        result = tileCount(canvas, picture.tiles)
        if result == j2Ok:
          discard cursor.skip(header.sot - span.offset)
          result = cursor.walkParts(data, picture, budget, styles, index)
          if index.fault != j2Ok:
            result = index.fault
          for sorted in [
            sortTiles(styles, budget, index), sortPacked(styles, budget, index)
          ]:
            if result == j2Ok:
              result = sorted
          if result == j2Ok:
            if index.lacking(picture.tiles) or not index.shares.isEven(styles.ppm):
              result = j2CutData

proc release*(
    index: var PartIndex, styles: var CodingSet, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Empties the index, `styles.tiles` and `styles.packed` and returns their charge to the budget
  ## that `readParts` was given. Nothing can be planned or decoded with `styles` from then on,
  ## until `readParts` fills the tiles again. Another budget, with less charged than that, returns
  ## `j2InvalidRequest` and changes nothing.
  result = budget.releaseMemory(index.charged + index.styleBytes + index.packedBytes)
  if result == j2Ok:
    index = PartIndex()
    styles.releaseTiles()
