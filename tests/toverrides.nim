## Reads the settings of single components, COC, QCC and RGN, and resolves styles from all levels.
## Seen to fail with each check of the component settings in codingbytes.nim taken out alone, with
## a number of one width only, without the sorting, and without each of its charges.
## `regionLevels` was seen to fail with the regions of one of the two headers not applied, and
## with those of the main header applied last. What `release` leaves: seen to fail with the lists
## emptied and COD and QCD kept.
## `anotherBudget` was seen to fail with a header that is cleared when the budget refuses.

import std/[algorithm, assertions, sequtils]
import nimJPEG2000io/[budget, coding, codingbytes, types]

const Ample = 100_000_000'i64

func segment(body: openArray[byte]): seq[byte] =
  ## The length that goes with the parameters, and these.
  @[byte((body.len + 2) shr 8), byte((body.len + 2) and 255)] & @body

func number(component, components: int): seq[byte] =
  if components < 257:
    @[byte(component)]
  else:
    @[byte(component shr 8), byte(component and 255)]

func cocBytes(component: int, body: openArray[byte], components = 3): seq[byte] =
  ## `body` starts with Scoc.
  segment(number(component, components) & @body)

func qccBytes(component: int, body: openArray[byte], components = 3): seq[byte] =
  ## `body` starts with Sqcc.
  segment(number(component, components) & @body)

func rgnBytes(component: int, body: openArray[byte], components = 3): seq[byte] =
  ## `body` starts with Srgn.
  segment(number(component, components) & @body)

type Kind = enum
  aCod
  aCoc
  aQcd
  aQcc
  aRgn

proc add(
    header: var CodingHeader,
    kind: Kind,
    data: openArray[byte],
    budget: var Budget,
    components = 3,
    extensions: set[CodingExtension] = {},
): J2kStatus =
  let span = Span(len: data.len)
  case kind
  of aCod:
    readCod(data, span, extensions, budget, header)
  of aCoc:
    readCoc(data, span, components, extensions, budget, header)
  of aQcd:
    readQcd(data, span, extensions, budget, header)
  of aQcc:
    readQcc(data, span, components, extensions, budget, header)
  of aRgn:
    readRgn(data, span, components, extensions, budget, header)

proc one(
    kind: Kind,
    data: openArray[byte],
    header: var CodingHeader,
    components = 3,
    extensions: set[CodingExtension] = {},
): J2kStatus =
  ## Reads a segment into an empty header.
  var budget: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  header = CodingHeader()
  result = header.add(kind, data, budget, components, extensions)
  if result != j2Ok:
    doAssert header == CodingHeader(), "a refused segment changed the header"
    doAssert budget.charge(costMemory, Ample) == j2Ok, "a refused segment took memory"

const
  PlainCoding = [0'u8, 0, 4, 4, 0, 1] # Scoc, no levels, blocks of 64 by 64, 5/3.
  PlainQuant = [0x40'u8, 0x48] # Two guard bits, exponent 9.
  PlainRegion = [0'u8, 37] # Maxshift by 37.

func plain(kind: Kind, component: int, components = 3): seq[byte] =
  ## A sound segment for one component.
  case kind
  of aCoc:
    cocBytes(component, PlainCoding, components)
  of aQcc:
    qccBytes(component, PlainQuant, components)
  of aRgn:
    rgnBytes(component, PlainRegion, components)
  of aCod, aQcd:
    @[]

block componentNumbers:
  # T.800 Tables A.22, A.24 and A.31: one byte below 257 components, else two.
  var header: CodingHeader
  for (components, last) in [(1, 0), (3, 2), (256, 255), (257, 256), (16384, 16383)]:
    for id in [0, last]:
      doAssert one(aCoc, cocBytes(id, PlainCoding, components), header, components) ==
        j2Ok
      doAssert header.codings.len == 1 and int(header.codings[0].id) == id
      doAssert header.codings[0].coding.blockWidth == 6, "read from the wrong place"
      doAssert header.quants.len == 0 and not header.hasCod and
        header.hasCodingQuantOrRegion
      doAssert one(aQcc, qccBytes(id, PlainQuant, components), header, components) ==
        j2Ok
      doAssert header.quants.len == 1 and int(header.quants[0].id) == id
      doAssert header.quants[0].quant.steps[0] == Step(exponent: 9)
      doAssert header.codings.len == 0 and not header.hasQuant and
        header.hasCodingQuantOrRegion
      doAssert one(aRgn, plain(aRgn, id, components), header, components) == j2Ok
      doAssert header.regions ==
        @[ComponentRegion(id: uint16(id), region: Region(shift: 37))]
      doAssert header.hasCodingQuantOrRegion and not header.hasCodingOrQuant,
        "CAP depends on no region"
    if components != 256:
      for id in [last + 1, 255, 65535]:
        if id > last and (components > 256 or id < 256):
          let message = "component " & $id & " of " & $components
          doAssert one(aCoc, cocBytes(id, PlainCoding, components), header, components) ==
            j2BadHeader, message
          doAssert one(aQcc, qccBytes(id, PlainQuant, components), header, components) ==
            j2BadHeader, message
          doAssert one(aRgn, plain(aRgn, id, components), header, components) ==
            j2BadHeader, message
  # The other width leaves a byte too many or too few.
  for (bytes, components) in [(256, 257), (257, 256)]:
    doAssert one(aCoc, cocBytes(0, PlainCoding, bytes), header, components) ==
      j2BadHeader, "COC of the other width"
    # A QCC with one byte less has no step, and with one more a step too many.
    doAssert one(aQcc, qccBytes(0, PlainQuant, bytes), header, components) == j2BadHeader,
      "QCC of the other width"
    doAssert one(aRgn, plain(aRgn, 0, bytes), header, components) == j2BadHeader,
      "RGN of the other width"

block overrideFields:
  var header: CodingHeader
  proc coc(at: int, value: byte, extensions: set[CodingExtension] = {}): J2kStatus =
    var body = PlainCoding
    body[at] = value
    one(aCoc, cocBytes(1, body), header, extensions = extensions)

  # Scoc: every other value is reserved, while Scod has further bits.
  for value in 0'u8 .. 255:
    doAssert coc(0, value) == (if value == 0: j2Ok else: j2BadHeader), "Scoc " & $value
  for (at, value, status) in [
    (1, 32'u8, j2Ok),
    (1, 33'u8, j2BadHeader),
    (2, 8'u8, j2BadHeader), # 1024 by 64: more than 4096 samples.
    (2, 6'u8, j2BadHeader),
    (3, 5'u8, j2BadHeader),
    (3, 0'u8, j2Ok),
    (5, 0'u8, j2Ok),
    (5, 2'u8, j2BadHeader),
  ]:
    doAssert coc(at, value) == status, "byte " & $at & " with " & $value
  doAssert coc(1, 32) == j2Ok and header.codings[0].coding.levels == 32
  doAssert header.codings[0].coding.precincts[32] == Precinct(x: 15, y: 15)
  doAssert coc(4, 0x3f) == j2Ok
  doAssert header.codings[0].coding.blockFlags == {low(BlockFlag) .. high(BlockFlag)}
  doAssert header.codings[0].coding.blockCoder == blockMq
  for (style, coder) in {0x40'u8: blockHt, 0x80'u8: blockMq, 0xc0'u8: blockHtMixed}:
    doAssert coc(4, style) == j2Ok
    doAssert header.codings[0].coding.blockCoder == coder, "style " & $style
  # What other parts add is read as in COD.
  doAssert coc(5, 2, {extPart2}) == j2Ok
  doAssert header.codings[0].coding.wavelet == wavePart2
  doAssert coc(4, 0x40, {extHt}) == j2Ok
  doAssert header.codings[0].coding.blockCoder == blockHt
  doAssert coc(4, 0x80, {extHt}) == j2BadHeader, "mixed blocks without HT accepted"

  # Precincts, for no level and for the most.
  for levels in [0, 1, 32]:
    var body = @PlainCoding
    body[0] = 1
    body[1] = byte(levels)
    for r in 0 .. levels:
      body.add(if r == 0: 0x00'u8 else: 0x21)
    doAssert one(aCoc, cocBytes(1, body), header) == j2Ok
    doAssert header.codings[0].coding.precincts[0] == Precinct()
    if levels > 0:
      doAssert header.codings[0].coding.precincts[levels] == Precinct(x: 1, y: 2)
    doAssert one(aCoc, cocBytes(1, body[0 ..^ 2]), header) == j2BadHeader, "one too few"
    doAssert one(aCoc, cocBytes(1, body & 0x21'u8), header) == j2BadHeader, "too many"

  proc qcc(body: openArray[byte], extensions: set[CodingExtension] = {}): J2kStatus =
    one(aQcc, qccBytes(2, body), header, extensions = extensions)

  doAssert qcc([0xe0'u8, 0xff]) == j2Ok
  doAssert header.quants[0].quant.guardBits == 7 and
    header.quants[0].quant.steps[0] == Step(exponent: 31)
  doAssert qcc([1'u8, 0xff, 0xff]) == j2Ok
  doAssert header.quants[0].quant.kind == quantDerived and
    header.quants[0].quant.steps[0] == Step(exponent: 31, mantissa: 2047)
  doAssert qcc(@[2'u8] & newSeq[byte](2 * 97)) == j2Ok
  doAssert header.quants[0].quant.count == 97 and
    header.quants[0].quant.kind == quantExpounded
  doAssert qcc(@[2'u8] & newSeq[byte](2 * 100)) == j2BadHeader, "100 steps"
  doAssert qcc(@[1'u8] & newSeq[byte](2 * 4)) == j2BadHeader, "four derived steps"
  doAssert qcc([3'u8, 0, 0]) == j2BadHeader, "unknown quantiser accepted"
  doAssert qcc([3'u8, 0, 0], {extPart2}) == j2Ok
  doAssert header.quants[0].quant ==
    Quantisation(kind: quantPart2, kindId: 3, values: Span(offset: 4, len: 2))

block regionFields:
  var header: CodingHeader
  for shift in 0'u8 .. 255:
    doAssert one(aRgn, rgnBytes(1, [0'u8, shift]), header) == j2Ok
    doAssert header.regions[0].region == Region(shift: shift)
  # T.800 Table A.25 reserves every other style. Part 2 gives some a meaning and parameters of
  # their own.
  for style in 1'u8 .. 255:
    let data = rgnBytes(1, [style, 5, 6, 7])
    doAssert one(aRgn, data, header) == j2BadHeader, "Srgn " & $style
    doAssert one(aRgn, data, header, extensions = {extHt}) == j2BadHeader
    doAssert one(aRgn, data, header, extensions = {extPart2}) == j2Ok
    doAssert header.regions[0].region ==
      Region(kind: regionPart2, kindId: style, values: Span(offset: 4, len: 3))
  # Maxshift stays as it is there.
  doAssert one(aRgn, rgnBytes(1, [0'u8, 5]), header, extensions = {extPart2}) == j2Ok
  doAssert header.regions[0].region == Region(shift: 5)
  doAssert one(aRgn, rgnBytes(1, [0'u8, 5, 6]), header, extensions = {extPart2}) ==
    j2BadHeader

block overrideLengths:
  var header: CodingHeader
  for components in [256, 257]:
    for (kind, whole) in {
      aCoc: cocBytes(0, PlainCoding, components),
      aQcc: qccBytes(0, PlainQuant, components),
      aRgn: plain(aRgn, 0, components),
    }:
      for n in 0 ..< whole.len:
        let cut = whole[0 ..< n]
        doAssert one(kind, cut, header, components) == j2CutData, "prefix " & $n
        if n >= 2:
          var short = cut
          short[1] = byte(n)
          doAssert one(kind, short, header, components) == j2BadHeader,
            $kind & " of " & $n & " bytes"
      doAssert one(kind, whole & 0'u8, header, components) == j2BadHeader

block sixtyFourLevels:
  # Which of the three overrides there are, for coding and for quantisation: every combination,
  # with the segments in either order. The levels are told apart by the width of their blocks
  # and by their exponents, the packets by the number of layers.
  func cod(level: int): seq[byte] =
    segment([0'u8, 0, 0, byte(level), 0, 0, byte(level), 0, 0, 1])

  func coc(component, level: int): seq[byte] =
    cocBytes(component, [0'u8, 0, byte(level), 0, 0, 1])

  func qcd(level: int): seq[byte] =
    segment([0'u8, byte(level shl 3)])

  func qcc(component, level: int): seq[byte] =
    qccBytes(component, [0'u8, byte(level shl 3)])

  proc read(segments: seq[(Kind, seq[byte])], backwards: bool): CodingHeader =
    var budget: Budget
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    let order =
      if backwards:
        reversed(segments)
      else:
        segments
    for (kind, data) in order:
      doAssert result.add(kind, data, budget) == j2Ok
    doAssert result.finish(budget) == j2Ok

  for present in 0 .. 63:
    for backwards in [false, true]:
      proc has(bit: int): bool =
        (present and (1 shl bit)) != 0

      var main = @[(aCod, cod(1)), (aQcd, qcd(1))]
      var own: seq[(Kind, seq[byte])]
      # A neighbour's settings stand on each side.
      if has(0):
        main.add [(aCoc, coc(0, 7)), (aCoc, coc(1, 2)), (aCoc, coc(2, 7))]
      if has(1):
        own.add (aCod, cod(3))
      if has(2):
        own.add [(aCoc, coc(2, 7)), (aCoc, coc(1, 4)), (aCoc, coc(0, 7))]
      if has(3):
        main.add [(aQcc, qcc(2, 7)), (aQcc, qcc(1, 2)), (aQcc, qcc(0, 7))]
      if has(4):
        own.add (aQcd, qcd(3))
      if has(5):
        own.add [(aQcc, qcc(0, 7)), (aQcc, qcc(1, 4)), (aQcc, qcc(2, 7))]
      let styles = CodingSet(
        main: read(main, backwards),
        tiles: @[TileCoding(id: 5, header: read(own, backwards))],
      )
      func winner(first: int): int =
        ## T.800 A.6.2 and A.6.5: the last level present counts.
        result = 1
        for i in 0 .. 2:
          if (present and (1 shl (first + i))) != 0:
            result = 2 + i

      var budget: Budget
      doAssert initBudget(0, 100, 0, budget) == j2Ok
      var style: Style
      let message = "levels " & $present
      doAssert resolve(styles, 5, 1, budget, style) == j2Ok, message
      doAssert int(style.coding.blockWidth) == 2 + winner(0), message
      doAssert int(style.quant.steps[0].exponent) == winner(3), message
      doAssert int(style.packets.layers) == (if has(1): 3 else: 1), message
      # Another tile knows nothing of these.
      doAssert resolve(styles, 4, 1, budget, style) == j2Ok
      doAssert int(style.coding.blockWidth) == 2 + (if has(0): 2 else: 1), message
      doAssert int(style.quant.steps[0].exponent) == (if has(3): 2 else: 1), message

block regionLevels:
  # Component 1 with a region in neither header, in one or in both, among those of the others.
  # T.800 A.6.3: the tile's counts, also when it has no shift.
  const None = -1
  for inMain in [None, 0, 1, 37, 255]:
    for inTile in [None, 0, 1, 37, 255]:
      for beside in [@[], @[2, 0]]:
        var budget: Budget
        doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
        var styles = CodingSet(tiles: @[TileCoding(id: 5)])
        let cod = segment(@[0'u8, 0, 0, 1, 0] & PlainCoding[1 .. ^1])
        doAssert styles.main.add(aCod, cod, budget) == j2Ok
        doAssert styles.main.add(aQcd, segment(PlainQuant), budget) == j2Ok
        proc fill(header: var CodingHeader, own, other: int) =
          for id in beside:
            doAssert header.add(aRgn, rgnBytes(id, [0'u8, byte(other)]), budget) == j2Ok
          if own != None:
            doAssert header.add(aRgn, rgnBytes(1, [0'u8, byte(own)]), budget) == j2Ok
          doAssert header.finish(budget) == j2Ok

        styles.main.fill(inMain, 88)
        styles.tiles[0].header.fill(inTile, 99)
        for (tile, component, shift) in [
          (4, 1, max(inMain, 0)),
          (
            5,
            1,
            if inTile == None:
              max(inMain, 0)
            else:
              inTile,
          ),
          (4, 2, if beside.len > 0: 88 else: 0),
          (5, 0, if beside.len > 0: 99 else: 0),
        ]:
          var style: Style
          doAssert resolve(styles, uint16(tile), uint16(component), budget, style) ==
            j2Ok
          doAssert style.region == Region(shift: uint8(shift)),
            "main " & $inMain & ", tile " & $inTile & ": " & $style.region
          # A region touches nothing else.
          style.region = Region()
          var without = CodingSet(main: styles.main)
          without.main.regions = @[]
          var bare: Style
          doAssert resolve(without, 0, uint16(component), budget, bare) == j2Ok
          doAssert style == bare

block anyOrder:
  # The segments of two components among COD and QCD, in all 5040 orders.
  let segments = [
    (aCod, @[0'u8, 12, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1]),
    (aQcd, segment(PlainQuant)),
    (aCoc, cocBytes(1, PlainCoding)),
    (aCoc, cocBytes(0, [0'u8, 0, 3, 4, 0, 1])),
    (aQcc, qccBytes(2, PlainQuant)),
    (aQcc, qccBytes(0, [0x20'u8, 0x50])),
    (aRgn, plain(aRgn, 1)),
  ]
  var order = toSeq(0 .. segments.high)
  var expected = CodingHeader()
  var orders = 0
  while true:
    var budget: Budget
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    var header: CodingHeader
    for i in order:
      let (kind, data) = segments[i]
      doAssert header.add(kind, data, budget) == j2Ok
    doAssert header.finish(budget) == j2Ok
    if orders == 0:
      expected = header
      doAssert header.codings.mapIt(int(it.id)) == @[0, 1]
      doAssert header.quants.mapIt(int(it.id)) == @[0, 2]
    doAssert header == expected, "the order of the segments counts"
    doAssert header.overrideBytes ==
      2 * (sizeof(ComponentCoding) + sizeof(ComponentQuant)) + sizeof(ComponentRegion)
    doAssert header.release(budget) == j2Ok and header.overrideBytes == 0
    doAssert header.codings.len == 0 and header.quants.len == 0
    doAssert header.regions.len == 0
    doAssert not (header.hasCod or header.hasQuant), "COD or QCD stayed"
    doAssert budget.charge(costMemory, Ample) == j2Ok, "memory stays charged"
    inc orders
    if not order.nextPermutation():
      break
  doAssert orders == 5040

block twice:
  for kind in [aCoc, aQcc, aRgn]:
    for ids in [@[1, 1], @[0, 1, 0], @[2, 1, 0, 1], @[0, 1, 2, 2]]:
      var budget: Budget
      doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
      var header: CodingHeader
      for id in ids:
        doAssert header.add(kind, plain(kind, id), budget) == j2Ok
      doAssert header.finish(budget) == j2BadHeader, $kind & " twice: " & $ids
      doAssert header == CodingHeader(), "settings nobody can trust stay"
      doAssert budget.charge(costMemory, Ample) == j2Ok, "memory stays charged"

block anotherBudget:
  # A budget that the header is not charged to gives nothing back, and the header keeps its charge.
  var budget, other: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  doAssert initBudget(Ample, Ample, 0, other) == j2Ok
  var header: CodingHeader
  for kind in [aCoc, aQcc, aRgn]:
    doAssert header.add(kind, plain(kind, 1), budget) == j2Ok
  let before = header
  doAssert header.release(other) == j2InvalidRequest
  doAssert header == before, "cleared without its charge given back"
  doAssert header.release(budget) == j2Ok
  doAssert budget.charge(costMemory, Ample) == j2Ok, "memory stays charged"

block manyOverrides:
  const
    Count = 16384
    Log = 15 # floor(log2 Count) + 1
  type Order = enum
    ascending
    descending
    shuffled

  func componentAt(order: Order, i: int): int =
    case order
    of ascending:
      i
    of descending:
      Count - 1 - i
    of shuffled:
      # An odd factor reaches every number once.
      (i * 6007 + 11) mod Count

  proc fill(kind: Kind, order: Order, memory, work: int64): (J2kStatus, CodingHeader) =
    var budget: Budget
    doAssert initBudget(memory, work, 0, budget) == j2Ok
    var header: CodingHeader
    result[0] = j2Ok
    for i in 0 ..< Count:
      if result[0] == j2Ok:
        let id = componentAt(order, i)
        result[0] = header.add(kind, plain(kind, id, Count), budget, Count)
    if result[0] == j2Ok:
      result[0] = header.finish(budget)
    result[1] = header
    doAssert header.release(budget) == j2Ok
    doAssert budget.charge(costMemory, memory) == j2Ok, "memory stays charged"

  doAssert sizeof(ComponentCoding) < 100, "a COC pays for steps"
  doAssert sizeof(ComponentQuant) < 440, "a QCC pays for precincts"
  doAssert sizeof(ComponentRegion) <= 40, "an RGN pays for steps"
  for (kind, bytes, record) in {
    aCoc: (10, sizeof(ComponentCoding)),
    aQcc: (6, sizeof(ComponentQuant)),
    aRgn: (6, sizeof(ComponentRegion)),
  }.mapIt((it[0], it[1][0], it[1][1])):
    # The records, and half as many again while they move into twice the room or are sorted.
    let memory = int64(Count) * record + int64(Count div 2) * record
    for order in Order:
      let sorting =
        if order == ascending:
          0
        else:
          Count * Log
      let work = int64(Count) * bytes + sorting
      let message = $kind & " " & $order
      let (status, header) = fill(kind, order, memory, work)
      doAssert status == j2Ok, message & ": " & $status
      doAssert header.overrideBytes == int64(Count) * record, message
      for i in 0 ..< Count:
        let id =
          case kind
          of aCoc:
            header.codings[i].id
          of aQcc:
            header.quants[i].id
          else:
            header.regions[i].id
        doAssert int(id) == i, message & ": out of order"
      doAssert fill(kind, order, memory, work - 1)[0] == j2LimitReached,
        message & ": work not charged"
      doAssert fill(kind, order, memory - 1, work)[0] == j2LimitReached,
        message & ": memory not charged"

  # Sorting alone lacks the memory: three entries have room for four, and need one more.
  for (kind, record) in {
    aCoc: sizeof(ComponentCoding),
    aQcc: sizeof(ComponentQuant),
    aRgn: sizeof(ComponentRegion),
  }:
    for lacking in [0, 1]:
      var budget: Budget
      doAssert initBudget(7'i64 * record - lacking, Ample, 0, budget) == j2Ok
      var header: CodingHeader
      for id in [2, 1, 0]:
        doAssert header.add(kind, plain(kind, id), budget) == j2Ok
      # Only what sorting needs is left.
      doAssert budget.charge(costMemory, 2'i64 * record) == j2Ok
      doAssert header.finish(budget) == (if lacking == 0: j2Ok else: j2LimitReached)
      doAssert (header == CodingHeader()) == (lacking == 1), "a list in disorder stays"
