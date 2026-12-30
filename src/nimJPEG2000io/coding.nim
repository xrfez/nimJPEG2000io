## The records of a header's coding and quantisation settings, regions of interest and changes of
## the packet order, with the lists of single components' settings and their charge, where the
## packet headers stand, and the style of one tile-component resolved from them.
## `codingbytes.nim`, `changes.nim` and `packed.nim` read the segments that fill them.

import std/[algorithm, bitops]
import ./[budget, types]

const
  MaxLevels* = 32 ## The most decomposition levels (T.800 Table A.15).
  MaxSteps* = 1 + 3 * MaxLevels ## One step for each sub-band of that many levels.

type
  CodingExtension* = enum
    ## Extensions the file signals in SIZ and CAP, which precede the segments of the settings.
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
    ## The block coder, from the bits T.814 assigns in the style of T.800 Table A.19. A file can
    ## have them set without a CAP that signals `extHt`.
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

  HeaderPlace* = enum
    ## Where the packet headers of a tile stand.
    headersInPackets ## Each before the bytes of its packet (T.800 B.10).
    headersInMain ## In the PPM segments of the main header (T.800 A.7.4).
    headersInParts ## In the PPT segments of its tile-parts (T.800 A.7.5).

  PackedSegment* = object ## What one PPM or PPT holds.
    id*: uint8 ## Its number among those of its header (Zppm, Zppt).
    bytes*: Span ## All behind the number, at least one byte.

  PackedSeries* = object
    ## The PPM segments of a main header, or the PPT of one tile-part.
    segments*: seq[PackedSegment]
      ## In the order of the file until `packed.finish`, then in ascending order of id, which can
      ## leave numbers out.
    numbers*: set[uint8]
      ## The numbers that were read. They stay when the segments are released, so that a header
      ## that had some never passes for one without.
    charged*: int64 ## Bytes charged for `segments`.

  PackedSpan* = object ## A run of bytes with packet headers of one tile.
    id*: uint16 ## The tile's place in raster order.
    span*: Span ## Never empty.

  CodingSet* = object
    ## Signalled styles from the main header and tiles with overrides, and the packet headers
    ## that stand apart from their packets.
    main*: CodingHeader
    tiles*: seq[TileCoding]
      ## In ascending order of id, one entry an id. `resolve` relies on it.
    ppm*: PackedSeries ## The PPM segments of the main header.
    packed*: seq[PackedSpan]
      ## The packet headers of the tiles, from PPM or PPT. In ascending order of id, those of one
      ## tile in the order of its packets. `resolve` relies on it. See `packed.headersOf`.
    tilesReleased: bool
      ## `tiles` and `packed` are empty because `releaseTiles` dropped what they held.

  Style* = object ## Effective coding and quantisation for one tile-component.
    packets*: PacketStyle
    coding*: CodingParams
    transform*: ComponentTransform ## Effective MCT for this component.
    hasChanges*: bool
      ## A POC gives the order of the tile's packets, and `packets.progression` counts for
      ## nothing. See `changes.changesOf`.
    headers*: HeaderPlace
      ## Where the headers of the tile's packets stand. Outside the packets, `packed.headersOf`
      ## tells where.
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

proc append[T](
    list: var seq[T], entry: T, budget: var Budget, charged: var int64
): J2kStatus {.raises: [].} =
  result = list.reserve(budget, charged)
  if result == j2Ok:
    list.add entry

proc add*(
    header: var CodingHeader, own: ComponentCoding, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Appends the settings of one component, which `finish` puts in order. `release` gives their
  ## memory back.
  ## Returns `j2LimitReached` when the budget lacks it, and leaves the header as it was.
  header.codings.append(own, budget, header.charged)

proc add*(
    header: var CodingHeader, own: ComponentQuant, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Appends the quantisation of one component, on the terms of the settings above.
  header.quants.append(own, budget, header.charged)

proc add*(
    header: var CodingHeader, own: ComponentRegion, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Appends the region of interest of one component, on the same terms.
  header.regions.append(own, budget, header.charged)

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
  ## Makes `styles.tiles` and `styles.packed` ready to be filled anew. No charge is given back.
  styles.tiles = @[]
  styles.packed = @[]
  styles.tilesReleased = false

proc releaseTiles*(styles: var CodingSet) {.raises: [].} =
  ## Drops the settings of the tiles and where their packet headers stand, whose charge the
  ## caller has given back. `resolve` refuses every tile from then on, until `clearTiles`: with
  ## the main header alone, a tile whose own settings are gone would pass for one that never had
  ## any.
  styles.tiles = @[]
  styles.packed = @[]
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

proc findHeaders(
    styles: CodingSet, tile: uint16, budget: var Budget, place: var HeaderPlace
): J2kStatus {.raises: [].} =
  ## Tells where the packet headers of a tile stand. A PPM holds those of all tiles (T.800 A.7.4).
  result = j2Ok
  if styles.ppm.numbers != {}:
    place = headersInMain
  else:
    var index: int
    result = findOverride(styles.packed, tile, budget, index)
    if result == j2Ok and index >= 0:
      place = headersInParts

proc resolve*(
    styles: CodingSet, tile, component: uint16, budget: var Budget, style: var Style
): J2kStatus {.raises: [].} =
  ## Resolves coding and quantisation, each on its own, in the order tile component, tile
  ## default, main component, main default, and the region of interest in the order tile, main
  ## header, none. Neither a region nor packet headers that stand apart are refused here, and a
  ## change of the packet order is only told: whoever decodes has to look at `Style.region`,
  ## `Style.headers` and `Style.hasChanges`.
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
      result = styles.findHeaders(tile, budget, resolved.headers)
    if result == j2Ok:
      if matches(resolved.coding.wavelet, resolved.quant.kind):
        let signalled = resolved.quant
        result = resolveSteps(signalled, resolved.coding.levels, budget, resolved.quant)
        if result == j2Ok:
          resolved.transform = componentTransform(resolved, component)
          style = resolved
      else:
        result = j2BadHeader
