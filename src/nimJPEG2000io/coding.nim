## Reads the coding and quantisation settings of COD, COC, QCD and QCC and the regions of interest
## of RGN, and resolves the style of one tile-component from them. Its records also hold the
## changes of the packet order, which `changes.nim` reads.
## Every value the standard allows is read, including ones no decoder here handles yet. A value
## T.800 reserves returns `j2BadHeader`, unless the file signals the extension it belongs to:
## then it is kept under an enum value of its own, with the number as signalled beside it.

import std/[algorithm, bitops]
import ./[budget, source, types]

const
  MaxLevels = 32
  MaxSteps = 1 + 3 * MaxLevels
  WideComponents* = 257 ## From here on a component's number takes two bytes.

type
  CodingExtension* = enum
    ## Extensions the file signals in SIZ and CAP, which precede the segments read here.
    extPart2 ## T.801, by the top bit of Rsiz.
    extHt ## High-throughput blocks (T.814), by CAP.

  Wavelet* = enum
    ## The transformations of T.800 Table A.20, in the standard's order of their numbers.
    wave97
    wave53
    wavePart2

  Quantiser* = enum
    ## The quantisation styles of T.800 Table A.28, in the standard's order of their numbers.
    quantNone
    quantDerived
    quantExpounded
    quantPart2

  RegionKind* = enum
    ## The styles of a region of interest. T.800 Table A.25 gives zero to the first and reserves
    ## all other numbers.
    regionMaxshift
    regionPart2

  ComponentTransform* = enum
    ## COD signals one of the first three, numbered in the standard's order (T.800 Table
    ## A.17). `Style.transform` replaces `ctPart1` by the transform
    ## that goes with the component's wavelet, and keeps it only beside `wavePart2`.
    ctNone
    ctPart1
    ctPart2
    ctReversible
    ctIrreversible

  BlockCoder* = enum
    ## The block coder, from the bits T.814 assigns in the style of T.800 Table A.19.
    blockMq
    blockHt
    blockHtMixed

  BlockFlag* = enum
    ## Coding pass options in the bit order of T.800 Table A.19.
    flagBypass
    flagReset
    flagTerminateAll
    flagCausal
    flagPredictable
    flagSegmentation

  ProgressionOrder* = enum
    ## The orders of T.800 Table A.16, in the standard's order of their numbers.
    progLrcp
    progRlcp
    progRpcl
    progPcrl
    progCprl

  Precinct* = object ## The precinct size of one resolution (T.800 Table A.21).
    x*, y*: uint8 ## Width and height exponents.

  Step* = object ## One sub-band's step (T.800 Tables A.29 and A.30).
    exponent*: int16 ## Derived exponents can be negative (T.800 E-5).
    mantissa*: uint16 ## The unsigned 11-bit mantissa, zero for reversible steps.

  CodingParams* = object ## Coding parameters that can be overridden by COC.
    levels*: range[0'i64 .. int64(MaxLevels)]
    blockWidth*, blockHeight*: uint8 ## Code-block dimension exponents.
    blockFlags*: set[BlockFlag]
    blockCoder*: BlockCoder
    wavelet*: Wavelet
    waveletId*: uint8 ## The signalled wavelet byte.
    precincts*: array[MaxLevels + 1, Precinct] ## In ascending resolution order.

  PacketStyle* = object ## Tile-wide COD parameters.
    progression*: ProgressionOrder
    layers*: uint16
    sop*, eph*: bool
    transform*: ComponentTransform ## As signalled, for all components.
    transformId*: uint8 ## The signalled transform byte.

  Cod* = object ## The parameters of a COD marker segment (T.800 Table A.12).
    scod*: uint8 ## Raw Scod, including bits assigned by extended capabilities.
    packets*: PacketStyle
    coding*: CodingParams

  Quantisation* = object
    ## Steps in codestream sub-band order. For `quantPart2` there are none, only `values`.
    kind*: Quantiser
    kindId*: uint8 ## The signalled style number.
    guardBits*: uint8
    count*: range[0'i64 .. int64(MaxSteps)]
    steps*: array[MaxSteps, Step]
    values*: Span ## The unread step bytes of a `quantPart2` marker.

  ComponentCoding* = object ## The coding parameters of one component, from a COC.
    id*: uint16
    coding*: CodingParams

  ComponentQuant* = object ## The quantisation of one component, from a QCC.
    id*: uint16
    quant*: Quantisation

  Region* = object
    ## How the coefficients of a region of interest stand above the others. The zero value is
    ## that of a component without a region.
    kind*: RegionKind
    kindId*: uint8 ## The signalled style number.
    shift*: uint8
      ## The scaling value s of T.800 H.1, in bit-planes. Zero changes nothing. Always zero for
      ## `regionPart2`, which is a region all the same.
    values*: Span ## The unread parameters of a `regionPart2` marker.

  ComponentRegion* = object ## The region of interest of one component, from an RGN.
    id*: uint16
    region*: Region

  OrderChange* = object
    ## One progression order volume of a POC, as signalled (T.800 Table A.32): packets that
    ## follow each other in an order of their own. `changes.bounds` gives its limits as
    ## `order.nim` takes them.
    progression*: ProgressionOrder
    part*: uint8
      ## The number of the tile-part whose header brings it, zero for the main header. The
      ## packets of earlier parts cannot need it.
    firstResolution*, pastResolution*: uint8
    firstComponent*, pastComponent*: uint16
    pastLayer*: uint16 ## The first layer is always zero.

  CodingHeader* = object
    ## Defaults and sparse component overrides in one header.
    # The flags stand together, so that the header of a tile takes no room for their padding.
    hasCod*, hasQuant*: bool
    released: bool
      ## Set by `release`, which clears all else: not the same as a header that never held
      ## anything.
    cod*: Cod
    quant*: Quantisation
    codings*: seq[ComponentCoding]
      ## In the order of the file until `finish`, then in ascending order of id, one entry an id.
      ## `resolve` relies on it.
    quants*: seq[ComponentQuant] ## Ordered as `codings`.
    regions*: seq[ComponentRegion] ## Ordered as `codings`.
    changes*: seq[OrderChange]
      ## The volumes of POC in the order in which they count, those of a tile from all its parts.
      ## Empty without a POC.
    charged: int64 ## Bytes charged for the four lists.

  TileCoding* = object
    ## Overrides from the first tile-part header of the tile, and the changes of the packet
    ## order from all of them.
    id*: uint16
    header*: CodingHeader

  CodingSet* = object ## Signalled styles from the main header and tiles with overrides.
    main*: CodingHeader
    tiles*: seq[TileCoding]
      ## In ascending order of id, one entry an id. `resolve` relies on it.
    tilesReleased: bool ## `tiles` is empty because `releaseTiles` dropped what it held.

  Style* = object ## Effective coding and quantisation for one tile-component.
    packets*: PacketStyle
    coding*: CodingParams
    transform*: ComponentTransform ## Effective MCT for this component.
    hasChanges*: bool
      ## A POC gives the order of the tile's packets, and `packets.progression` counts for
      ## nothing. See `changes.changesOf`.
    quant*: Quantisation ## One step for each sub-band, derived steps written out.
    region*: Region
      ## The region of interest, whose shift stands on top of the bit-planes that `quant` gives.

proc reserve*[T](
    list: var seq[T], budget: var Budget, charged: var int64, more = 1
): J2kStatus {.raises: [].} =
  ## Makes room for `more` entries, at least doubling the room when it does not hold them, and
  ## adds what `list` then holds more than before to `charged`.
  ## Returns `j2LimitReached` when the budget lacks the memory, and leaves `list` as it was.
  result = j2Ok
  if list.capacity - list.len < more:
    let held = int64(list.capacity) * sizeof(T)
    let room = max(list.len + more, 2 * list.len)
    # Old and new storage are both live while the entries move.
    result = budget.charge(costMemory, int64(room) * sizeof(T))
    if result == j2Ok:
      var larger = newSeqOfCap[T](room)
      for entry in list.mitems:
        larger.add move(entry)
      list = move(larger)
      charged += int64(room) * sizeof(T) - held
      result = budget.releaseMemory(held)

func byId*[T](a, b: T): int {.raises: [].} =
  ## The order `resolve` relies on.
  cmp(a.id, b.id)

proc sortById*[T](list: var seq[T], budget: var Budget): J2kStatus {.raises: [].} =
  ## Sorts by id. A list that is in order costs no work, another n log n units for n entries, and
  ## its memory is charged for as long as it takes.
  ## Returns `j2LimitReached` when the budget lacks either, and leaves `list` as it was.
  result = j2Ok
  if not list.isSorted(byId[T]):
    result = budget.charge(costWork, int64(list.len) * (fastLog2(list.len) + 1))
    if result == j2Ok:
      # `sort` merges by way of a copy of one half.
      let copied = int64(list.len div 2) * sizeof(T)
      result = budget.charge(costMemory, copied)
      if result == j2Ok:
        list.sort(byId[T])
        result = budget.releaseMemory(copied)

proc openSegment*(
    data: openArray[byte], span: Span, budget: var Budget, cursor: var Cursor
): J2kStatus {.raises: [].} =
  ## Puts the cursor on the parameters of a segment. `span` starts after the marker code and ends
  ## with the segment. Charges a unit of work for each of its bytes.
  ## Returns `j2CutData` when the length signalled passes the end of `span`, `j2BadHeader` when
  ## it ends before, and `j2LimitReached` when the budget lacks the work.
  result = initCursor(data, span.offset, span.len, cursor)
  if result == j2Ok:
    var length: uint16
    result = cursor.readU16(data, length)
    if result == j2Ok:
      # T.800 A.1.4: Lxxx counts itself and the parameters, excluding the marker code.
      if int64(length) > span.len:
        result = j2CutData
      elif int64(length) < span.len:
        result = j2BadHeader
      else:
        result = budget.charge(costWork, span.len)

proc readPacketStyle(
    cursor: var Cursor,
    data: openArray[byte],
    flags: uint8,
    extensions: set[CodingExtension],
    packets: var PacketStyle,
): J2kStatus {.raises: [].} =
  var progression, transform: uint8
  var layers: uint16
  discard cursor.readU8(data, progression)
  discard cursor.readU16(data, layers)
  discard cursor.readU8(data, transform)

  # T.800 Tables A.13, A.14, A.16 and A.17.
  if progression > uint8(high(ProgressionOrder)) or layers == 0:
    result = j2BadHeader
  elif transform > 1 and extPart2 notin extensions:
    result = j2BadHeader
  else:
    packets = PacketStyle(
      progression: ProgressionOrder(progression),
      layers: layers,
      sop: (flags and 2) != 0,
      eph: (flags and 4) != 0,
      transform: ComponentTransform(min(transform, uint8(ctPart2))),
      transformId: transform,
    )
    result = j2Ok

proc readPrecincts(
    cursor: var Cursor, data: openArray[byte], explicit: bool, coding: var CodingParams
): J2kStatus {.raises: [].} =
  # T.800 Tables A.13 and A.21: one byte per resolution, starting at LL.
  let count = coding.levels + 1
  let bytes = if explicit: count else: 0
  if cursor.remaining != bytes:
    result = j2BadHeader
  else:
    result = j2Ok
    for r in 0 ..< count:
      var precinct = 0xff'u8
      if explicit:
        discard cursor.readU8(data, precinct)
      let x = precinct and 15
      let y = precinct shr 4
      if r != 0 and (x == 0 or y == 0):
        result = j2BadHeader
        break
      coding.precincts[r] = Precinct(x: x, y: y)

func toFlags(style: uint8): set[BlockFlag] {.raises: [].} =
  result = {}
  for flag in BlockFlag:
    if (style and (1'u8 shl ord(flag))) != 0:
      result.incl flag

proc readCoding(
    cursor: var Cursor,
    data: openArray[byte],
    precincts: bool,
    extensions: set[CodingExtension],
    coding: var CodingParams,
): J2kStatus {.raises: [].} =
  var levels, width, height, flags, wavelet: uint8
  discard cursor.readU8(data, levels)
  discard cursor.readU8(data, width)
  discard cursor.readU8(data, height)
  discard cursor.readU8(data, flags)
  discard cursor.readU8(data, wavelet)
  # T.800 A.1.3 and Tables A.18–A.20: "x" bits are ignored. Both exponents are at least 2, so
  # the limit on their sum also keeps each at 10 or below.
  let x = (width and 15) + 2
  let y = (height and 15) + 2
  if levels > MaxLevels or x + y > 12:
    result = j2BadHeader
  elif wavelet > 1 and extPart2 notin extensions:
    result = j2BadHeader
  elif extHt in extensions and (flags and 0xc0) == 0x80:
    # T.814 gives the top bits 01 (all blocks) and 11 (mixed) a meaning, not 10.
    result = j2BadHeader
  else:
    coding = CodingParams(
      levels: int64(levels),
      blockWidth: x,
      blockHeight: y,
      blockFlags: toFlags(flags),
      wavelet: Wavelet(min(wavelet, uint8(wavePart2))),
      waveletId: wavelet,
    )
    if extHt in extensions and (flags and 0x40) != 0:
      coding.blockCoder = if (flags and 0x80) != 0: blockHtMixed else: blockHt
    result = readPrecincts(cursor, data, precincts, coding)

proc readCod*(
    data: openArray[byte],
    span: Span,
    extensions: set[CodingExtension],
    budget: var Budget,
    header: var CodingHeader,
): J2kStatus {.raises: [].} =
  ## Reads Lcod and its parameters into a main or first tile-part header. `span` starts after
  ## the marker code and ends with the segment.
  ## Returns `j2CutData` when `span` or Lcod passes the end of the bytes given,
  ## `j2LimitReached` when the budget lacks the work, and `j2BadHeader` for an illegal value or
  ## length.
  ## A failed read leaves the header unchanged. The caller tracks marker placement and uniqueness.
  var cursor: Cursor
  result = openSegment(data, span, budget, cursor)
  if result == j2Ok:
    # Scod, SGcod and the fixed part of SPcod. The reads up to the precincts rely on it.
    if cursor.remaining < 10:
      result = j2BadHeader
    else:
      var cod: Cod
      var flags: uint8
      discard cursor.readU8(data, flags)
      cod.scod = flags
      result = readPacketStyle(cursor, data, flags, extensions, cod.packets)
      if result == j2Ok:
        result = readCoding(cursor, data, (flags and 1) != 0, extensions, cod.coding)
        if result == j2Ok:
          header.cod = cod
          header.hasCod = true

proc readComponent(
    cursor: var Cursor, data: openArray[byte], components: int, id: var uint16
): J2kStatus {.raises: [].} =
  # T.800 Tables A.22, A.24 and A.31.
  if components < WideComponents:
    var narrow: uint8
    result = cursor.readU8(data, narrow)
    id = narrow
  else:
    result = cursor.readU16(data, id)
  # The segment has the length it says, so that a number cut short is a wrong length.
  if result != j2Ok or int(id) >= components:
    result = j2BadHeader

proc readCoc*(
    data: openArray[byte],
    span: Span,
    components: int,
    extensions: set[CodingExtension],
    budget: var Budget,
    header: var CodingHeader,
): J2kStatus {.raises: [].} =
  ## Reads Lcoc and its parameters and appends them to `header.codings`, which `finish` puts in
  ## order. `span` starts after the marker code and ends with the segment, `components` is the
  ## number of components in SIZ.
  ## Returns `j2CutData` when `span` or Lcoc passes the end of the bytes given,
  ## `j2LimitReached` when the budget lacks the work or the memory for one more entry, and
  ## `j2BadHeader` for an illegal value or length and a component that is not there.
  ## A failed read leaves the header unchanged. The caller tracks marker placement, and `finish`
  ## tells a second COC for one component.
  var cursor: Cursor
  result = openSegment(data, span, budget, cursor)
  if result == j2Ok:
    var fresh: ComponentCoding
    result = readComponent(cursor, data, components, fresh.id)
    if result == j2Ok:
      # Scoc and the fixed part of SPcoc. The reads up to the precincts rely on it.
      if cursor.remaining < 6:
        result = j2BadHeader
      else:
        var flags: uint8
        discard cursor.readU8(data, flags)
        # T.800 Table A.23 reserves every other value, unlike Table A.13.
        if flags > 1:
          result = j2BadHeader
        else:
          result = readCoding(cursor, data, flags == 1, extensions, fresh.coding)
          if result == j2Ok:
            result = header.codings.reserve(budget, header.charged)
            if result == j2Ok:
              header.codings.add fresh

proc readSteps(
    cursor: var Cursor, data: openArray[byte], quant: var Quantisation
): J2kStatus {.raises: [].} =
  let bytes = cursor.remaining
  let width = if quant.kind == quantNone: 1'i64 else: 2'i64
  let count = bytes div width
  # T.800 equation A-4: a whole number of levels gives 3n + 1 steps. Whether they are enough is
  # known only when COD and COC are, because the markers come in any order (A.1.3).
  if count > MaxSteps or bytes mod width != 0 or count mod 3 != 1:
    result = j2BadHeader
  elif quant.kind == quantDerived and count != 1:
    result = j2BadHeader
  else:
    quant.count = count
    if quant.kind == quantNone:
      for i in 0 ..< count:
        var word: uint8
        discard cursor.readU8(data, word)
        quant.steps[i].exponent = int16(word shr 3)
    else:
      for i in 0 ..< count:
        var word: uint16
        discard cursor.readU16(data, word)
        quant.steps[i] = Step(exponent: int16(word shr 11), mantissa: word and 2047)
    result = j2Ok

proc readQuant(
    cursor: var Cursor,
    data: openArray[byte],
    extensions: set[CodingExtension],
    quant: var Quantisation,
): J2kStatus {.raises: [].} =
  # T.800 Table A.28. A segment without the style reads as style 0 without steps, which is
  # refused.
  var flags: uint8
  discard cursor.readU8(data, flags)
  let id = flags and 31
  quant = Quantisation(
    kind: Quantiser(min(id, uint8(quantPart2))), kindId: id, guardBits: flags shr 5
  )
  if quant.kind != quantPart2:
    result = readSteps(cursor, data, quant)
  elif extPart2 in extensions:
    result = cursor.take(cursor.remaining, quant.values)
  else:
    result = j2BadHeader

proc readQcd*(
    data: openArray[byte],
    span: Span,
    extensions: set[CodingExtension],
    budget: var Budget,
    header: var CodingHeader,
): J2kStatus {.raises: [].} =
  ## Reads Lqcd and its parameters independently of COD. `span` starts after the marker code and
  ## ends with the segment.
  ## Returns `j2CutData` when `span` or Lqcd passes the end of the bytes given,
  ## `j2LimitReached` when the budget lacks the work, and `j2BadHeader` for an illegal value or
  ## length.
  ## A failed read leaves the header unchanged. The caller tracks marker placement and uniqueness.
  var cursor: Cursor
  result = openSegment(data, span, budget, cursor)
  if result == j2Ok:
    var quant: Quantisation
    result = readQuant(cursor, data, extensions, quant)
    if result == j2Ok:
      header.quant = quant
      header.hasQuant = true

proc readQcc*(
    data: openArray[byte],
    span: Span,
    components: int,
    extensions: set[CodingExtension],
    budget: var Budget,
    header: var CodingHeader,
): J2kStatus {.raises: [].} =
  ## Reads Lqcc and its parameters and appends them to `header.quants`. All else is as in
  ## `readCoc`.
  var cursor: Cursor
  result = openSegment(data, span, budget, cursor)
  if result == j2Ok:
    var fresh: ComponentQuant
    result = readComponent(cursor, data, components, fresh.id)
    if result == j2Ok:
      result = readQuant(cursor, data, extensions, fresh.quant)
      if result == j2Ok:
        result = header.quants.reserve(budget, header.charged)
        if result == j2Ok:
          header.quants.add fresh

proc readRegion(
    cursor: var Cursor,
    data: openArray[byte],
    extensions: set[CodingExtension],
    region: var Region,
): J2kStatus {.raises: [].} =
  # T.800 Tables A.24 to A.26. A segment without the style reads as style 0 without a shift,
  # which is refused.
  var id: uint8
  discard cursor.readU8(data, id)
  region = Region(kind: RegionKind(min(id, uint8(regionPart2))), kindId: id)
  if region.kind == regionMaxshift:
    if cursor.remaining != 1:
      result = j2BadHeader
    else:
      result = cursor.readU8(data, region.shift)
  elif extPart2 in extensions:
    result = cursor.take(cursor.remaining, region.values)
  else:
    result = j2BadHeader

proc readRgn*(
    data: openArray[byte],
    span: Span,
    components: int,
    extensions: set[CodingExtension],
    budget: var Budget,
    header: var CodingHeader,
): J2kStatus {.raises: [].} =
  ## Reads Lrgn and its parameters and appends them to `header.regions`. T.800 reserves every
  ## style but Maxshift: another is `j2BadHeader`, unless the file signals Part 2, and then kept
  ## as `regionPart2`. All else is as in `readCoc`.
  var cursor: Cursor
  result = openSegment(data, span, budget, cursor)
  if result == j2Ok:
    var fresh: ComponentRegion
    result = readComponent(cursor, data, components, fresh.id)
    if result == j2Ok:
      result = readRegion(cursor, data, extensions, fresh.region)
      if result == j2Ok:
        result = header.regions.reserve(budget, header.charged)
        if result == j2Ok:
          header.regions.add fresh

func hasCodingOrQuant*(header: CodingHeader): bool {.raises: [].} =
  ## Whether a COD, COC, QCD or QCC was read into the header: those that CAP changes the reading
  ## of. An RGN does not count.
  header.hasCod or header.hasQuant or header.codings.len > 0 or header.quants.len > 0

func hasCodingQuantOrRegion*(header: CodingHeader): bool {.raises: [].} =
  ## Whether a COD, COC, QCD, QCC or RGN was read into the header.
  header.hasCodingOrQuant or header.regions.len > 0

func overrideBytes*(header: CodingHeader): int64 {.raises: [].} =
  ## The memory that `release` gives back for the settings of single components and the changes
  ## of the packet order. Zero once `handOver` gave it to another owner.
  header.charged

func handOver*(header: var CodingHeader): int64 {.raises: [].} =
  ## Returns `overrideBytes`, which the caller has to give back to the budget from now on.
  ## `release` of the header then gives nothing back.
  result = header.charged
  header.charged = 0

proc reserveChanges*(
    header: var CodingHeader, more: int, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Makes room for `more` entries of `header.changes`, whose memory `release` gives back.
  ## Returns `j2LimitReached` when the budget lacks it, and leaves the header as it was.
  header.changes.reserve(budget, header.charged, more)

proc emptyLists(header: var CodingHeader, budget: var Budget): J2kStatus =
  result = budget.releaseMemory(header.charged)
  if result == j2Ok:
    header.codings = @[]
    header.quants = @[]
    header.regions = @[]
    header.changes = @[]
    header.charged = 0

proc release*(header: var CodingHeader, budget: var Budget): J2kStatus {.raises: [].} =
  ## Clears the header whole and returns the charge of its lists to the budget they were read
  ## with. `resolve` refuses it from then on, so that no picture is read with what is left of it.
  result = header.emptyLists(budget)
  if result == j2Ok:
    header = CodingHeader(released: true)

proc clearTiles*(styles: var CodingSet) {.raises: [].} =
  ## Makes `styles.tiles` ready to be filled anew. No charge is given back.
  styles.tiles = @[]
  styles.tilesReleased = false

proc releaseTiles*(styles: var CodingSet) {.raises: [].} =
  ## Drops the settings of the tiles, whose charge the caller has given back. `resolve` refuses
  ## every tile from then on, until `clearTiles`: with the main header alone, a tile whose own
  ## settings are gone would pass for one that never had any.
  styles.tiles = @[]
  styles.tilesReleased = true

proc putInOrder[T](list: var seq[T], budget: var Budget): J2kStatus {.raises: [].} =
  ## Sorts a list, and finds a component that has two entries.
  result = list.sortById(budget)
  var i = 1
  while result == j2Ok and i < list.len:
    if list[i - 1].id == list[i].id:
      result = j2BadHeader
    inc i

proc finish*(header: var CodingHeader, budget: var Budget): J2kStatus {.raises: [].} =
  ## Puts the component settings of a header that was read to its end into the order `resolve`
  ## relies on. Lists that are in order cost no work, others n log n units for n entries.
  ## Returns `j2BadHeader` for a component with two COC, two QCC or two RGN (T.800 A.6.2, A.6.5
  ## and A.6.3), and `j2LimitReached` when the budget lacks the work or the memory to sort. All
  ## lists are then released: out of order they would be read as if some were not there.
  result = header.codings.putInOrder(budget)
  if result == j2Ok:
    result = header.quants.putInOrder(budget)
  if result == j2Ok:
    result = header.regions.putInOrder(budget)
  if result != j2Ok:
    # COD and QCD stay: a header that is refused still tells the levels and layers.
    discard header.emptyLists(budget)

proc findOverride[T](
    records: openArray[T], id: uint16, budget: var Budget, index: var int
): J2kStatus {.raises: [].} =
  # Bisects by index, as a record is large. `records` is in ascending order of id.
  index = -1
  result = j2Ok
  if records.len > 0:
    # The most steps it can take.
    result = budget.charge(costWork, fastLog2(records.len) + 1)
  if result == j2Ok:
    var first = 0
    var past = records.len
    while index < 0 and first < past:
      let middle = first + (past - first) div 2
      if records[middle].id < id:
        first = middle + 1
      elif records[middle].id > id:
        past = middle
      else:
        index = middle

proc apply(
    header: CodingHeader, component: uint16, budget: var Budget, style: var Style
): J2kStatus {.raises: [].} =
  # T.800 A.6.1 to A.6.5: each component override beats its header's default.
  if header.hasCod:
    style.packets = header.cod.packets
    style.coding = header.cod.coding
  if header.hasQuant:
    style.quant = header.quant
  if header.changes.len > 0:
    style.hasChanges = true # T.800 A.6.6: a POC beats COD, wherever either stands.

  var index: int
  result = findOverride(header.codings, component, budget, index)
  if result == j2Ok:
    if index >= 0:
      style.coding = header.codings[index].coding
    result = findOverride(header.quants, component, budget, index)
  if result == j2Ok:
    if index >= 0:
      style.quant = header.quants[index].quant
    result = findOverride(header.regions, component, budget, index)
  if result == j2Ok:
    if index >= 0:
      style.region = header.regions[index].region

func componentTransform(
    style: Style, component: uint16
): ComponentTransform {.raises: [].} =
  # T.800 Table A.17 and Annex G: the Part 1 transform is applied only to the first three.
  result = style.packets.transform
  if result == ctPart1:
    if component > 2:
      result = ctNone
    else:
      case style.coding.wavelet
      of wave53:
        result = ctReversible
      of wave97:
        result = ctIrreversible
      of wavePart2:
        discard # Filter reversibility is defined by the signalled Part 2 kernel.

func matches(wavelet: Wavelet, quantiser: Quantiser): bool {.raises: [].} =
  # T.800 Table A.29 is for the reversible wavelet only and Table A.30 for the irreversible one.
  # What Part 2 adds is judged where it is decoded.
  case wavelet
  of wave53:
    quantiser in {quantNone, quantPart2}
  of wave97:
    quantiser != quantNone
  of wavePart2:
    true

proc resolveSteps(
    quant: Quantisation, levels: int64, budget: var Budget, resolved: var Quantisation
): J2kStatus {.raises: [].} =
  let count = 1 + 3 * levels
  let needed = if quant.kind == quantDerived: 1'i64 else: count
  if quant.kind == quantPart2:
    resolved = quant
    result = j2Ok
  elif quant.count < needed or
      (quant.kind == quantDerived and quant.steps[0].exponent notin 0'i16 .. 31'i16):
    result = j2BadHeader
  else:
    result = budget.charge(costWork, count)
    if result == j2Ok:
      resolved = Quantisation(
        kind: quant.kind, kindId: quant.kindId, guardBits: quant.guardBits, count: count
      )
      if quant.kind == quantDerived:
        # T.800 E-5 and Table F.1: after LL, every three sub-bands are one level shallower.
        let base = quant.steps[0]
        resolved.steps[0] = base
        for i in 1 ..< count:
          resolved.steps[i] = Step(
            exponent: base.exponent - int16((i - 1) div 3), mantissa: base.mantissa
          )
      else:
        for i in 0 ..< count:
          resolved.steps[i] = quant.steps[i]

func bitPlanes*(quant: Quantisation, band: int): int {.raises: [].} =
  ## Mb, the most bit-planes a coefficient of a sub-band can have (T.800 E-2). `quant` comes from
  ## `resolve`, and `band` counts from zero in codestream order. Zero when the header leaves no
  ## planes, and for a band without a step.
  result = 0
  if band >= 0 and band < quant.count:
    result = max(int(quant.guardBits) + int(quant.steps[band].exponent) - 1, 0)

proc resolve*(
    styles: CodingSet, tile, component: uint16, budget: var Budget, style: var Style
): J2kStatus {.raises: [].} =
  ## Resolves coding and quantisation, each on its own, in the order tile component, tile
  ## default, main component, main default, and the region of interest in the order tile, main
  ## header, none. Neither a region nor a change of the packet order is refused here: whoever
  ## decodes has to look at `Style.region` and `Style.hasChanges`.
  ## Ask `PartIndex.decodable` first: a tile whose own settings are damaged or lost resolves as if
  ## it had none.
  ## Returns `j2BadHeader` when the main header lacks COD or QCD, when there are fewer steps than
  ## sub-bands, when the main header, the tile's own or all tiles were released, or when a Part 1
  ## wavelet has a quantiser meant for the other one, and `j2LimitReached` when the budget lacks
  ## the work.
  ## Leaves `style` unchanged on failure.
  if styles.tilesReleased:
    result = j2BadHeader
  elif not (styles.main.hasCod and styles.main.hasQuant):
    # T.800 A.6.1 and A.6.4: exactly one of each, even if every tile overrides it.
    result = j2BadHeader
  else:
    var resolved: Style
    result = apply(styles.main, component, budget, resolved)
    if result == j2Ok:
      var index: int
      result = findOverride(styles.tiles, tile, budget, index)
      if result == j2Ok:
        if index >= 0:
          # Without the tile's own settings the main header's would pass for them.
          if styles.tiles[index].header.released:
            result = j2BadHeader
          else:
            result = apply(styles.tiles[index].header, component, budget, resolved)
    if result == j2Ok:
      if matches(resolved.coding.wavelet, resolved.quant.kind):
        let signalled = resolved.quant
        result = resolveSteps(signalled, resolved.coding.levels, budget, resolved.quant)
        if result == j2Ok:
          resolved.transform = componentTransform(resolved, component)
          style = resolved
      else:
        result = j2BadHeader
