## Reads the coding and quantisation settings of COD, COC, QCD and QCC and the regions of interest
## of RGN from their bytes into the records of `coding.nim`.
## Every value the standard allows is read, including ones no decoder here handles yet. A value
## T.800 reserves returns `j2BadHeader`, unless the file signals the extension it belongs to:
## then it is kept under an enum value of its own, with the number as signalled beside it.
## The bit of High-throughput blocks is kept whether or not the file signals them, for whoever
## decodes to refuse. The one above it is passed over when it stands alone in a file that does
## not signal them: T.800 Table A.19 lets a decoder ignore both.

import ./[budget, coding, source, types]

const WideComponents* = 257 ## From here on a component's number takes two bytes.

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
  ## Reads SPcod or SPcoc, whose fixed part is there. Of the two upper bits of the code-block
  ## style, which T.800 Table A.19 lets a decoder ignore, 0x80 alone is passed over without
  ## `extHt` and bad with it, and 0x40 is always kept.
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
    if (flags and 0x40) != 0:
      # Also without CAP: read as plain blocks they would give a wrong picture without a word.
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
            result = header.add(fresh, budget)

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
        result = header.add(fresh, budget)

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
        result = header.add(fresh, budget)
