## Reads COD and QCD and resolves styles. Seen to fail with each check of coding.nim and
## codingbytes.nim taken out alone, with tile overrides applied before the main header's, with
## equation E-5 counting sub-bands instead of levels, and with the default precinct exponent 14.
## The override lookup was seen to fail when it scanned the list, did not charge its work, charged
## it step by step, or bisected one entry off.
## `bandPlanes` was seen to fail without the lower bound of zero, and without either end of the
## check that the band has a step.
## COC and QCC are read in toverrides.nim.

import std/[assertions, sequtils]
import ../src/nimJPEG2000io/[budget, coding, codingbytes, types]

const
  # T.800 J.10.1, from Lqcd at octal 057 through the last COD byte at octal 103.
  Example = [
    0'u8, 7, 0x40, 0x40, 0x48, 0x48, 0x50, 0xff, 0x52, 0, 12, 0, 0, 0, 1, 0, 1, 4, 4, 0,
    1,
  ]
  QcdSpan = Span(offset: 0, len: 7)
  CodSpan = Span(offset: 9, len: 12)
  BasicCod = [0'u8, 12, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1]

proc ampleBudget(): Budget =
  doAssert initBudget(0, 10000, 0, result) == j2Ok

proc cod(
    data: openArray[byte],
    header: var CodingHeader,
    extensions: set[CodingExtension] = {},
): J2kStatus =
  var budget = ampleBudget()
  readCod(data, Span(len: data.len), extensions, budget, header)

proc qcd(
    data: openArray[byte],
    header: var CodingHeader,
    extensions: set[CodingExtension] = {},
): J2kStatus =
  var budget = ampleBudget()
  readQcd(data, Span(len: data.len), extensions, budget, header)

proc codField(at: int, value: byte, expected: J2kStatus, message: string) =
  var data = BasicCod
  data[at] = value
  var header: CodingHeader
  doAssert cod(data, header) == expected, message

block workedExample:
  var styles: array[2, Style]
  for i in 0 .. 1:
    var s: CodingSet
    var budget = ampleBudget()
    if i == 0:
      doAssert readQcd(Example, QcdSpan, {}, budget, s.main) == j2Ok
      doAssert readCod(Example, CodSpan, {}, budget, s.main) == j2Ok
    else:
      doAssert readCod(Example, CodSpan, {}, budget, s.main) == j2Ok
      doAssert readQcd(Example, QcdSpan, {}, budget, s.main) == j2Ok
    doAssert resolve(s, 0, 0, budget, styles[i]) == j2Ok
  let style = styles[0]
  doAssert style == styles[1], "marker order changes style"
  doAssert style.packets.progression == progLrcp and style.packets.layers == 1
  doAssert style.transform == ctNone and not style.packets.sop and not style.packets.eph
  doAssert style.coding.levels == 1 and style.coding.wavelet == wave53
  doAssert style.coding.blockWidth == 6 and style.coding.blockHeight == 6
  doAssert style.coding.blockFlags == {} and style.coding.blockCoder == blockMq
  for r in 0 .. 1:
    doAssert style.coding.precincts[r] == Precinct(x: 15, y: 15)
  doAssert style.quant.kind == quantNone and style.quant.guardBits == 2 and
    style.quant.count == 4
  for i, exponent in [8'i16, 9, 9, 10]:
    doAssert style.quant.steps[i] == Step(exponent: exponent)

block segmentBounds:
  var budget = ampleBudget()
  var header: CodingHeader
  doAssert readCod(Example, CodSpan, {}, budget, header) == j2Ok
  doAssert readQcd(Example, QcdSpan, {}, budget, header) == j2Ok
  let original = header
  for n in 0'i64 ..< CodSpan.len:
    doAssert readCod(Example, Span(offset: CodSpan.offset, len: n), {}, budget, header) ==
      j2CutData, "COD prefix accepted"
  for n in 0'i64 ..< QcdSpan.len:
    doAssert readQcd(Example, Span(len: n), {}, budget, header) == j2CutData,
      "QCD prefix accepted"
  doAssert header == original, "partial read changed the header"
  doAssert readCod(Example, Span(offset: high(int64), len: 12), {}, budget, header) ==
    j2CutData
  doAssert readQcd(Example, Span(offset: -1, len: 7), {}, budget, header) ==
    j2InvalidRequest
  doAssert readQcd(Example, Span(len: 8), {}, budget, header) == j2BadHeader,
    "trailing bytes accepted"
  doAssert cod([0'u8, 2], header) == j2BadHeader, "short COD body accepted"
  # Without the length check this would read as four steps where Lqcd leaves room for one.
  doAssert qcd([0'u8, 4, 0x40, 0x40, 0x48, 0x48, 0x50], header) == j2BadHeader,
    "bytes after Lqcd accepted"

block shortSegments:
  # Cut like a prefix, but with a length field that agrees.
  var header: CodingHeader
  for n in 2 ..< int(CodSpan.len):
    var data = BasicCod
    data[1] = byte(n)
    doAssert cod(data.toOpenArray(0, n - 1), header) == j2BadHeader,
      "short COD accepted"
  for n in 2 .. int(QcdSpan.len):
    var data: array[7, byte]
    data[1] = byte(n)
    # T.800 equation A-4: one step without levels, four with one level.
    let expected = if n in {4, 7}: j2Ok else: j2BadHeader
    doAssert qcd(data.toOpenArray(0, n - 1), header) == expected,
      "wrong QCD length accepted"

block codFields:
  var header: CodingHeader
  for order in ProgressionOrder:
    var data = BasicCod
    data[3] = byte(ord(order))
    doAssert cod(data, header) == j2Ok
    doAssert header.cod.packets.progression == order
  codField(3, 5, j2BadHeader, "unknown progression accepted")
  codField(5, 0, j2BadHeader, "zero layers accepted")
  codField(6, 2, j2BadHeader, "unsignalled Part 2 MCT accepted")
  codField(6, 1, j2Ok, "Part 1 MCT refused")
  codField(7, 32, j2Ok, "32 decomposition levels refused")
  codField(7, 33, j2BadHeader, "33 decomposition levels accepted")
  codField(8, 9, j2BadHeader, "oversize code-block width accepted")
  codField(9, 9, j2BadHeader, "oversize code-block height accepted")
  codField(11, 2, j2BadHeader, "unsignalled Part 2 wavelet accepted")
  codField(11, 0, j2Ok, "9/7 wavelet refused")
  codField(2, 1, j2BadHeader, "missing precinct byte accepted")

  var data = BasicCod
  data[2] = 0xfe
  data[4] = 255
  data[5] = 255
  data[8] = 0xf8
  data[10] = 0xff
  doAssert cod(data, header) == j2Ok
  doAssert header.cod.scod == 0xfe and header.cod.packets.layers == 65535
  doAssert header.cod.packets.sop and header.cod.packets.eph
  doAssert header.cod.coding.blockWidth == 10 and header.cod.coding.blockHeight == 2
  doAssert header.cod.coding.blockFlags == {low(BlockFlag) .. high(BlockFlag)}
  doAssert header.cod.coding.blockCoder == blockHtMixed,
    "High-throughput blocks taken for plain ones without the extension"
  for (style, coder) in {0x3f'u8: blockMq, 0x40'u8: blockHt, 0x80'u8: blockMq}:
    data[10] = style
    doAssert cod(data, header) == j2Ok
    doAssert header.cod.coding.blockCoder == coder, "style " & $style
  # T.800 Table A.19, from the least significant bit.
  for bit, flag in [
    flagBypass, flagReset, flagTerminateAll, flagCausal, flagPredictable,
    flagSegmentation,
  ]:
    var single = BasicCod
    single[10] = 1'u8 shl bit
    doAssert cod(single, header) == j2Ok
    doAssert header.cod.coding.blockFlags == {flag}, "wrong block style bit"
  data[9] = 1
  doAssert cod(data, header) == j2BadHeader, "oversize code-block area accepted"
  data[8] = 0
  data[9] = 8
  doAssert cod(data, header) == j2Ok
  doAssert header.cod.coding.blockWidth == 2 and header.cod.coding.blockHeight == 10

  data = BasicCod
  data[6] = 2
  data[11] = 255
  doAssert cod(data, header, {extPart2}) == j2Ok
  doAssert header.cod.packets.transform == ctPart2
  doAssert header.cod.coding.wavelet == wavePart2 and header.cod.coding.waveletId == 255
  doAssert header.cod.packets.transformId == 2
  data[6] = 255
  doAssert cod(data, header, {extPart2}) == j2Ok
  doAssert header.cod.packets.transform == ctPart2 and
    header.cod.packets.transformId == 255
  data = BasicCod
  data[10] = 0x40
  doAssert cod(data, header, {extHt}) == j2Ok
  doAssert header.cod.coding.blockCoder == blockHt
  data[10] = 0xc0
  doAssert cod(data, header, {extHt}) == j2Ok
  doAssert header.cod.coding.blockCoder == blockHtMixed
  data[10] = 0x80
  doAssert cod(data, header, {extHt}) == j2BadHeader, "HTMIXED without HT accepted"

block markerFlags:
  # T.800 Table A.13: 2 is SOP, 4 is EPH.
  for (scod, sop, eph) in [(2'u8, true, false), (4'u8, false, true)]:
    var data = BasicCod
    data[2] = scod
    var header: CodingHeader
    doAssert cod(data, header) == j2Ok
    doAssert header.cod.packets.sop == sop and header.cod.packets.eph == eph,
      "SOP and EPH bits confused"

block precinctCount:
  var header: CodingHeader
  doAssert cod([0'u8, 13, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0xff], header) == j2BadHeader,
    "precinct byte without Scod bit 0 accepted"
  doAssert cod([0'u8, 14, 1, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0xff, 0xff], header) ==
    j2BadHeader, "one precinct byte too many accepted"

block refusedSegments:
  # Refused after parsing has started, unlike a cut segment.
  var header: CodingHeader
  var budget = ampleBudget()
  doAssert readCod(Example, CodSpan, {}, budget, header) == j2Ok
  doAssert readQcd(Example, QcdSpan, {}, budget, header) == j2Ok
  let original = header
  doAssert qcd([0'u8, 6, 2, 0, 0, 0], header) == j2BadHeader
  doAssert header == original, "refused QCD changed the header"
  var data = BasicCod
  data[7] = 33
  doAssert cod(data, header) == j2BadHeader
  doAssert header == original, "refused COD changed the header"

block precinctBounds:
  var header: CodingHeader
  var data: array[45, byte]
  for i, b in BasicCod:
    data[i] = b
  data[1] = 45
  data[2] = 1
  data[7] = 32
  for i in 13 ..< data.len:
    data[i] = 0xff
  doAssert cod(data, header) == j2Ok
  doAssert header.cod.coding.levels == 32
  doAssert header.cod.coding.precincts[0] == Precinct(x: 0, y: 0)
  doAssert header.cod.coding.precincts[32] == Precinct(x: 15, y: 15)
  # T.800 Table A.21: the low four bits are the width exponent.
  data[13] = 0x21
  doAssert cod(data, header) == j2Ok
  doAssert header.cod.coding.precincts[1] == Precinct(x: 1, y: 2),
    "precinct exponents swapped"
  for b in [0xf0'u8, 0x0f]:
    data[13] = b
    doAssert cod(data, header) == j2BadHeader,
      "zero high-resolution precinct exponent accepted"

block quantFields:
  var s: CodingSet
  var budget = ampleBudget()
  var style: Style
  doAssert cod(BasicCod, s.main) == j2Ok
  doAssert qcd([0'u8, 4, 0xe0, 0xff], s.main) == j2Ok
  doAssert resolve(s, 0, 0, budget, style) == j2Ok
  doAssert style.quant.guardBits == 7 and style.quant.steps[0] == Step(exponent: 31)
  doAssert qcd([0'u8, 4, 0, 0], s.main) == j2Ok
  doAssert s.main.quant.guardBits == 0 and s.main.quant.steps[0] == Step()
  for value in [3'u8, 31]:
    doAssert qcd([0'u8, 4, value, 0], s.main) == j2BadHeader,
      "unknown quantiser accepted"
  doAssert qcd([0'u8, 2], s.main) == j2BadHeader, "missing Sqcd accepted"
  doAssert qcd([0'u8, 3, 0], s.main) == j2BadHeader, "empty quantiser accepted"
  doAssert qcd([0'u8, 6, 2, 0, 0, 0], s.main) == j2BadHeader,
    "partial quantisation word accepted"
  doAssert qcd([0'u8, 5, 0, 0, 0], s.main) == j2BadHeader,
    "invalid sub-band list size accepted"
  # Four steps are a valid count, but only for the expounded style.
  doAssert qcd([0'u8, 11, 1, 0, 0, 0, 0, 0, 0, 0, 0], s.main) == j2BadHeader,
    "extra derived steps accepted"
  var data: array[197, byte]
  data[1] = 197
  data[2] = 2
  data[195] = 255
  data[196] = 255
  doAssert qcd(data, s.main) == j2Ok
  doAssert s.main.quant.count == 97 and s.main.quant.steps[0] == Step()
  doAssert s.main.quant.steps[96] == Step(exponent: 31, mantissa: 2047)
  var oversized: array[203, byte]
  oversized[1] = 203
  oversized[2] = 2
  doAssert qcd(oversized, s.main) == j2BadHeader, "too many quantisation steps accepted"

block part2Quantiser:
  var s: CodingSet
  var style: Style
  var budget = ampleBudget()
  const segment = [0'u8, 5, 0x43, 0x12, 0x34]
  doAssert cod(BasicCod, s.main) == j2Ok
  doAssert qcd(segment, s.main, {extHt}) == j2BadHeader,
    "unsignalled Part 2 quantiser accepted"
  doAssert qcd(segment, s.main, {extPart2}) == j2Ok,
    "signalled Part 2 quantiser refused"
  doAssert resolve(s, 0, 0, budget, style) == j2Ok
  doAssert style.quant ==
    Quantisation(
      kind: quantPart2, kindId: 3, guardBits: 2, values: Span(offset: 3, len: 2)
    )
  doAssert qcd([0'u8, 4, 0, 0], s.main, {extPart2}) == j2Ok
  doAssert s.main.quant.kind == quantNone, "Part 1 quantiser taken for a Part 2 one"

block waveletAndQuantiser:
  # T.800 Tables A.29 and A.30.
  for (wavelet, quantiser, expected) in [
    (0'u8, 0'u8, j2BadHeader),
    (0'u8, 1'u8, j2Ok),
    (0'u8, 2'u8, j2Ok),
    (0'u8, 3'u8, j2Ok),
    (1'u8, 0'u8, j2Ok),
    (1'u8, 1'u8, j2BadHeader),
    (1'u8, 2'u8, j2BadHeader),
    (1'u8, 3'u8, j2Ok),
    (2'u8, 0'u8, j2Ok),
    (2'u8, 1'u8, j2Ok),
    (2'u8, 2'u8, j2Ok),
    (2'u8, 3'u8, j2Ok),
  ]:
    var s: CodingSet
    var style: Style
    var budget = ampleBudget()
    var data = BasicCod
    data[11] = wavelet
    doAssert cod(data, s.main, {extPart2}) == j2Ok
    if quantiser == 0:
      doAssert qcd([0'u8, 4, 0, 0], s.main) == j2Ok
    else:
      doAssert qcd([0'u8, 5, quantiser, 0, 0], s.main, {extPart2}) == j2Ok
    doAssert resolve(s, 0, 0, budget, style) == expected,
      "wavelet and quantiser do not go together"

block resolvedSteps:
  var s: CodingSet
  var style = Style(quant: Quantisation(guardBits: 7))
  var budget = ampleBudget()
  var data = BasicCod
  data[7] = 2
  data[11] = 0
  doAssert cod(data, s.main) == j2Ok
  doAssert qcd([0'u8, 5, 0x41, 0x02, 0x34], s.main) == j2Ok
  doAssert resolve(s, 0, 0, budget, style) == j2Ok
  doAssert style.quant.kind == quantDerived and style.quant.guardBits == 2 and
    style.quant.count == 7
  for i, exponent in [0'i16, 0, 0, 0, -1, -1, -1]:
    doAssert style.quant.steps[i] == Step(exponent: exponent, mantissa: 0x234),
      "wrong E-5 step"
  let original = style
  s.main.quant.steps[0].exponent = low(int16)
  doAssert resolve(s, 0, 0, budget, style) == j2BadHeader,
    "invalid derived base accepted"
  doAssert qcd([0'u8, 5, 2, 0, 0], s.main) == j2Ok
  doAssert resolve(s, 0, 0, budget, style) == j2BadHeader, "too few steps accepted"
  doAssert style == original, "failed resolution changed style"
  data[7] = 0
  doAssert cod(data, s.main) == j2Ok
  doAssert qcd([0'u8, 11, 2, 8, 1, 16, 2, 24, 3, 32, 4], s.main) == j2Ok
  doAssert resolve(s, 0, 0, budget, style) == j2Ok
  doAssert style.quant.count == 1 and
    style.quant.steps[0] == Step(exponent: 1, mantissa: 1)
  doAssert style.quant.steps[1] == Step(), "unneeded steps carried into resolved style"

block bandPlanes:
  # T.800 E-2, for every guard, every exponent E-5 can reach and every band.
  const Bands = 1 + 3 * 32
  for guardBits in 0 .. 7:
    for first in -31 .. 31:
      # Each band has an exponent of its own, so that a wrong band shows.
      var quant = Quantisation(guardBits: uint8(guardBits), count: Bands)
      for band in 0 ..< Bands:
        quant.steps[band].exponent = int16((first + 31 + band) mod 63 - 31)
      for band in 0 ..< Bands:
        let planes = guardBits + (first + 31 + band) mod 63 - 31 - 1
        doAssert quant.bitPlanes(band) == (if planes < 0: 0 else: planes),
          "guard " & $guardBits & ", exponent " & $quant.steps[band].exponent
  var quant = Quantisation(guardBits: 2, count: 4)
  for step in quant.steps.mitems:
    step.exponent = 8
  doAssert quant.bitPlanes(3) == 9
  for band in [low(int), -1, 4, Bands, high(int)]:
    doAssert quant.bitPlanes(band) == 0, "planes of band " & $band
  # Of the worked example T.800 J.10.1: two guard bits, exponents 8, 9, 9 and 10.
  var s: CodingSet
  var budget = ampleBudget()
  var style: Style
  doAssert readCod(Example, CodSpan, {}, budget, s.main) == j2Ok
  doAssert readQcd(Example, QcdSpan, {}, budget, s.main) == j2Ok
  doAssert resolve(s, 0, 0, budget, style) == j2Ok
  for band, planes in [9, 10, 10, 11]:
    doAssert style.quant.bitPlanes(band) == planes, "J.10, band " & $band

proc codingParams(width: uint8, wavelet = wave53): CodingParams =
  CodingParams(blockWidth: width, blockHeight: 2, wavelet: wavelet)

proc quantisation(exponent: int16, kind = quantNone): Quantisation =
  result = Quantisation(kind: kind, count: 1)
  result.steps[0] = Step(exponent: exponent)

block precedence:
  var s = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(
        packets: PacketStyle(layers: 1, transform: ctPart1), coding: codingParams(2)
      ),
      hasQuant: true,
      quant: quantisation(2),
      codings: @[ComponentCoding(id: 1, coding: codingParams(3))],
      quants: @[
        ComponentQuant(id: 1, quant: quantisation(3)),
        ComponentQuant(id: 2, quant: quantisation(3)),
      ],
    ),
    tiles: @[
      TileCoding(
        id: 7,
        header: CodingHeader(
          hasCod: true,
          cod: Cod(
            packets: PacketStyle(layers: 4, progression: progCprl, transform: ctPart1),
            coding: codingParams(4),
          ),
          hasQuant: true,
          quant: quantisation(4),
          codings: @[ComponentCoding(id: 1, coding: codingParams(5))],
          quants: @[ComponentQuant(id: 2, quant: quantisation(5))],
        ),
      ),
      TileCoding(
        id: 8,
        header: CodingHeader(
          codings: @[ComponentCoding(id: 2, coding: codingParams(6, wave97))],
          quants: @[ComponentQuant(id: 2, quant: quantisation(6, quantExpounded))],
        ),
      ),
    ],
  )
  var budget = ampleBudget()
  var style: Style
  for (tile, comp, width, exponent, layers, progression, transform) in [
    (0, 0, 2, 2, 1, progLrcp, ctReversible),
    (0, 1, 3, 3, 1, progLrcp, ctReversible),
    (7, 0, 4, 4, 4, progCprl, ctReversible),
    (7, 1, 5, 4, 4, progCprl, ctReversible),
    (7, 2, 4, 5, 4, progCprl, ctReversible),
    (7, 3, 4, 4, 4, progCprl, ctNone),
    (8, 1, 3, 3, 1, progLrcp, ctReversible),
    (8, 2, 6, 6, 1, progLrcp, ctIrreversible),
  ]:
    doAssert resolve(s, uint16(tile), uint16(comp), budget, style) == j2Ok
    doAssert int(style.coding.blockWidth) == width and
      int(style.quant.steps[0].exponent) == exponent,
      "wrong coding or quantisation precedence"
    doAssert int(style.packets.layers) == layers and
      style.packets.progression == progression
    doAssert style.transform == transform
  s.main.hasCod = false
  doAssert resolve(s, 7, 0, budget, style) == j2BadHeader, "missing main COD accepted"
  s.main.hasCod = true
  s.main.hasQuant = false
  doAssert resolve(s, 7, 0, budget, style) == j2BadHeader, "missing main QCD accepted"

block workLimits:
  var budget: Budget
  var s: CodingSet
  var style: Style
  doAssert readCod(Example, CodSpan, {}, budget, s.main) == j2LimitReached,
    "COD work bypassed"
  doAssert readQcd(Example, QcdSpan, {}, budget, s.main) == j2LimitReached,
    "QCD work bypassed"
  var ample = ampleBudget()
  doAssert readCod(Example, CodSpan, {}, ample, s.main) == j2Ok
  doAssert readQcd(Example, QcdSpan, {}, ample, s.main) == j2Ok
  doAssert resolve(s, 0, 0, budget, style) == j2LimitReached, "step work bypassed"
  s.main.codings = @[ComponentCoding(id: 1)]
  doAssert initBudget(0, 4, 0, budget) == j2Ok
  doAssert resolve(s, 0, 0, budget, style) == j2LimitReached, "COC lookup bypassed"
  s.main.codings.setLen(0)
  s.main.quants = @[ComponentQuant(id: 1)]
  doAssert initBudget(0, 4, 0, budget) == j2Ok
  doAssert resolve(s, 0, 0, budget, style) == j2LimitReached, "QCC lookup bypassed"
  s.main.quants.setLen(0)
  s.tiles = @[TileCoding(id: 0)]
  doAssert initBudget(0, 4, 0, budget) == j2Ok
  doAssert resolve(s, 0, 0, budget, style) == j2LimitReached, "tile work bypassed"
  # The refusal of a lookup's work is not lost behind the entry it would find.
  s.main.codings = @[ComponentCoding(id: 0)]
  var none: Budget
  doAssert resolve(s, 0, 0, none, style) == j2LimitReached, "refused lookup lost"

proc overrides(ids: openArray[uint16]): seq[ComponentCoding] =
  ## One coding override a component, told apart by its code-block width.
  result = @[]
  for i, id in ids:
    result.add ComponentCoding(id: id, coding: codingParams(uint8(3 + i)))

block overrideLookup:
  # Below, on, between and above the entries of an empty list, one entry and several.
  for ids in [newSeq[uint16](), @[10'u16], @[10'u16, 20, 30, 40, 50]]:
    var inComponents = CodingSet(
      main: CodingHeader(
        hasCod: true,
        cod: Cod(coding: codingParams(2)),
        hasQuant: true,
        quant: quantisation(2),
        codings: overrides(ids),
      )
    )
    var inTiles = inComponents
    inTiles.main.codings = @[]
    for i, id in ids:
      let header =
        CodingHeader(hasCod: true, cod: Cod(coding: codingParams(uint8(3 + i))))
      inTiles.tiles.add TileCoding(id: id, header: header)
    for id in [0'u16, 9, 10, 11, 20, 29, 30, 40, 50, 51, high(uint16)]:
      let at = ids.find(id)
      let width =
        if at < 0:
          2
        else:
          3 + at
      var budget = ampleBudget()
      var style: Style
      doAssert resolve(inComponents, 0, id, budget, style) == j2Ok
      doAssert int(style.coding.blockWidth) == width, "wrong component override"
      doAssert resolve(inTiles, id, 0, budget, style) == j2Ok
      doAssert int(style.coding.blockWidth) == width, "wrong tile override"

block lookupCost:
  # floor(log2 n) + 1 units whatever is looked for, and one for the only step of the style.
  for (count, cost) in [(0, 0), (1, 1), (2, 2), (3, 2), (4, 3), (5, 3), (8, 4)]:
    var s = CodingSet(
      main: CodingHeader(
        hasCod: true,
        cod: Cod(coding: codingParams(2)),
        hasQuant: true,
        quant: quantisation(2),
        codings: overrides(toSeq(0 ..< count).mapIt(uint16(it))),
      )
    )
    for id in 0 .. count:
      for lacking in [0, 1]:
        var budget: Budget
        doAssert initBudget(0, cost + 1 - lacking, 0, budget) == j2Ok
        var style: Style
        let message = "component " & $id & " among " & $count
        doAssert resolve(s, 0, uint16(id), budget, style) ==
          (if lacking == 0: j2Ok else: j2LimitReached), message
        doAssert lacking == 1 or budget.charge(costWork, 1) == j2LimitReached,
          message & ": charged too little"

block lookupWork:
  const
    Components = 16384
    Tiles = 4
    # A bisection of n entries takes at most floor(log2 n) + 1 steps: 15 for each of the lists
    # in the main header, 15 in the tile's, 3 for the tiles, and 1 unit for the only step.
    Bound = int64(Tiles * Components) * (2 * 15 + 2 * 15 + 3 + 1)
  let codings = toSeq(0 ..< Components).mapIt(
      ComponentCoding(id: uint16(it), coding: codingParams(2))
    )
  let quants = toSeq(0 ..< Components).mapIt(
      ComponentQuant(id: uint16(it), quant: quantisation(1))
    )
  var s = CodingSet(
    main: CodingHeader(
      hasCod: true,
      cod: Cod(coding: codingParams(2)),
      hasQuant: true,
      quant: quantisation(1),
      codings: codings,
      quants: quants,
    )
  )
  for tile in 0 ..< Tiles:
    let header = CodingHeader(codings: codings, quants: quants)
    s.tiles.add TileCoding(id: uint16(tile), header: header)
  var budget: Budget
  doAssert initBudget(0, Bound, 0, budget) == j2Ok
  var style: Style
  for tile in 0 ..< Tiles:
    for component in 0 ..< Components:
      doAssert resolve(s, uint16(tile), uint16(component), budget, style) == j2Ok,
        "lookup work grows with the length of the list"
