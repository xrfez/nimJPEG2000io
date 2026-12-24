## Reads coding and quantisation defaults and resolves the style of one tile-component.

import ./[budget, source, types]

const
  MaxLevels = 32
  MaxSteps = 1 + 3 * MaxLevels

type
  CodingExtension* = enum
    ## Capabilities identified by SIZ and CAP before reading COD.
    extPart2, extHt
  Wavelet* = enum
    wave97, wave53, wavePart2
  Quantiser* = enum
    quantNone, quantDerived, quantExpounded
  ComponentTransform* = enum
    ctNone, ctPart1, ctPart2, ctReversible, ctIrreversible
  BlockCoder* = enum
    blockMq, blockHt, blockHtMixed
  ProgressionOrder* = enum
    progLrcp, progRlcp, progRpcl, progPcrl, progCprl
  Precinct* = object
    x*, y*: uint8 ## Width and height exponents.
  Step* = object
    exponent*: int16 ## Derived exponents can be negative (T.800 E-5).
    mantissa*: uint16 ## The unsigned 11-bit mantissa, zero for reversible steps.
  CodingParams* = object
    ## Coding parameters that can be overridden by COC.
    levels*: range[0'i64..int64(MaxLevels)]
    blockWidth*, blockHeight*: uint8 ## Code-block dimension exponents.
    blockStyle*: uint8 ## The low six coding pass flags.
    blockCoder*: BlockCoder
    wavelet*: Wavelet
    waveletId*: uint8 ## The signalled transformation byte, including a Part 2 filter ID.
    precincts*: array[MaxLevels + 1, Precinct] ## In ascending resolution order.
  PacketStyle* = object
    ## Tile-wide COD parameters.
    progression*: ProgressionOrder
    layers*: uint16
    sop*, eph*: bool
    transform*: ComponentTransform ## The signalled MCT selector.
  Cod* = object
    scod*: uint8 ## Raw Scod, including bits assigned by extended capabilities.
    packets*: PacketStyle
    coding*: CodingParams
  Quantisation* = object
    ## Steps in codestream sub-band order. Count zero denotes an absent marker.
    kind*: Quantiser
    guardBits*: uint8
    count*: range[0'i64..int64(MaxSteps)]
    steps*: array[MaxSteps, Step]
  ComponentCoding* = object
    ## COC and QCC overrides for one component, independently present.
    id*: uint16
    hasCoding*: bool
    coding*: CodingParams
    quant*: Quantisation
  CodingHeader* = object
    ## Defaults and sparse component overrides in one header.
    hasCod*: bool
    cod*: Cod
    quant*: Quantisation
    components*: seq[ComponentCoding] ## At most one entry per component ID.
  TileCoding* = object
    ## Overrides from the first tile-part header of the tile.
    id*: uint16
    header*: CodingHeader
  CodingSet* = object
    ## Signalled styles from the main header and tiles with overrides.
    main*: CodingHeader
    tiles*: seq[TileCoding] ## At most one entry per tile ID.
  Style* = object
    ## Effective coding and quantisation for one tile-component.
    packets*: PacketStyle
    coding*: CodingParams
    transform*: ComponentTransform ## Effective MCT for this component.
    quantiser*: Quantiser
    guardBits*: uint8
    stepCount*: range[0'i64..int64(MaxSteps)]
    steps*: array[MaxSteps, Step] ## One step per sub-band, including derived steps.

proc openSegment(
    data: openArray[byte], span: Span, budget: var Budget, cursor: var Cursor
): J2kStatus {.raises: [].} =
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

proc readPackets(
    cursor: var Cursor, data: openArray[byte], flags: uint8,
    extensions: set[CodingExtension], packets: var PacketStyle,
): J2kStatus {.raises: [].} =
  var progression, transform: uint8
  var layers: uint16
  discard cursor.readU8(data, progression)
  discard cursor.readU16(data, layers)
  discard cursor.readU8(data, transform)

  # T.800 Tables A.13–A.17, with the extended MCT selector gated by Rsiz.
  let maxTransform = if extPart2 in extensions: 2'u8 else: 1'u8
  if progression > uint8(high(ProgressionOrder)) or layers == 0 or transform > maxTransform:
    result = j2BadHeader
  else:
    packets = PacketStyle(
      progression: ProgressionOrder(progression), layers: layers,
      sop: (flags and 2) != 0, eph: (flags and 4) != 0,
      transform: ComponentTransform(transform),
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
    for r in 0..<count:
      var precinct = 0xff'u8
      if explicit:
        discard cursor.readU8(data, precinct)
      let x = precinct and 15
      let y = precinct shr 4
      if r != 0 and (x == 0 or y == 0):
        result = j2BadHeader
        break
      coding.precincts[r] = Precinct(x: x, y: y)

proc readCoding(
    cursor: var Cursor, data: openArray[byte], precincts: bool,
    extensions: set[CodingExtension], coding: var CodingParams,
): J2kStatus {.raises: [].} =
  var levels, width, height, flags, wavelet: uint8
  discard cursor.readU8(data, levels)
  discard cursor.readU8(data, width)
  discard cursor.readU8(data, height)
  discard cursor.readU8(data, flags)
  discard cursor.readU8(data, wavelet)
  # T.800 A.1.3 and Tables A.18–A.20: ignore x bits and check the block area in exponent form.
  let x = (width and 15) + 2
  let y = (height and 15) + 2
  if int64(levels) > int64(MaxLevels) or x + y > 12:
    result = j2BadHeader
  elif wavelet > 1 and extPart2 notin extensions:
    result = j2BadHeader
  elif extHt in extensions and (flags and 0xc0) == 0x80:
    result = j2BadHeader
  else:
    coding = CodingParams(
      levels: int64(levels), blockWidth: x, blockHeight: y, blockStyle: flags and 63,
      wavelet: Wavelet(min(wavelet, 2)), waveletId: wavelet,
    )
    if extHt in extensions and (flags and 0x40) != 0:
      coding.blockCoder = if (flags and 0x80) != 0: blockHtMixed else: blockHt
    result = readPrecincts(cursor, data, precincts, coding)

proc readCod*(
    data: openArray[byte], span: Span, extensions: set[CodingExtension], budget: var Budget,
    header: var CodingHeader,
): J2kStatus {.raises: [].} =
  ## Reads Lcod and its parameters into a main or first tile-part header.
  ## A failed read leaves the header unchanged. The caller tracks marker placement and uniqueness.
  var cursor: Cursor
  result = openSegment(data, span, budget, cursor)
  if result == j2Ok:
    if cursor.remaining < 10:
      result = j2BadHeader
    else:
      var cod: Cod
      var flags: uint8
      discard cursor.readU8(data, flags)
      cod.scod = flags
      result = readPackets(cursor, data, flags, extensions, cod.packets)
      if result == j2Ok:
        result = readCoding(cursor, data, (flags and 1) != 0, extensions, cod.coding)
        if result == j2Ok:
          header.cod = cod
          header.hasCod = true

proc readSteps(
    cursor: var Cursor, data: openArray[byte], quant: var Quantisation
): J2kStatus {.raises: [].} =
  let bytes = cursor.remaining
  let width = if quant.kind == quantNone: 1'i64 else: 2'i64
  let count = bytes div width
  # T.800 A.6.4 and Tables A.28–A.30. Check the list independently of COD/COC.
  if count > int64(MaxSteps) or bytes mod width != 0 or count mod 3 != 1:
    result = j2BadHeader
  elif quant.kind == quantDerived and count != 1:
    result = j2BadHeader
  else:
    quant.count = count
    if quant.kind == quantNone:
      for i in 0..<count:
        var word: uint8
        discard cursor.readU8(data, word)
        quant.steps[i].exponent = int16(word shr 3)
    else:
      for i in 0..<count:
        var word: uint16
        discard cursor.readU16(data, word)
        quant.steps[i] = Step(exponent: int16(word shr 11), mantissa: word and 2047)
    result = j2Ok

proc readQcd*(
    data: openArray[byte], span: Span, budget: var Budget, header: var CodingHeader
): J2kStatus {.raises: [].} =
  ## Reads Lqcd and its parameters independently of COD.
  ## A failed read leaves the header unchanged. The caller tracks marker placement and uniqueness.
  var cursor: Cursor
  result = openSegment(data, span, budget, cursor)
  if result == j2Ok:
    var flags: uint8
    if cursor.readU8(data, flags) != j2Ok or (flags and 31) > uint8(high(Quantiser)):
      result = j2BadHeader
    else:
      var quant = Quantisation(kind: Quantiser(flags and 31), guardBits: flags shr 5)
      result = readSteps(cursor, data, quant)
      if result == j2Ok:
        header.quant = quant

proc findOverride[T](
    records: openArray[T], id: uint16, budget: var Budget, index: var int
): J2kStatus {.raises: [].} =
  result = budget.charge(costWork, records.len)
  if result == j2Ok:
    index = -1
    for i, record in records:
      if record.id == id:
        index = i
        break

proc apply(
    header: CodingHeader, component: uint16, budget: var Budget, style: var Style,
    quant: var Quantisation,
): J2kStatus {.raises: [].} =
  # T.800 A.6.1, A.6.2, A.6.4 and A.6.5: each component override beats its header's default.
  if header.hasCod:
    style.packets = header.cod.packets
    style.coding = header.cod.coding
  if header.quant.count != 0:
    quant = header.quant

  var index: int
  result = findOverride(header.components, component, budget, index)
  if result == j2Ok:
    if index >= 0:
      let override = header.components[index]
      if override.hasCoding:
        style.coding = override.coding
      if override.quant.count != 0:
        quant = override.quant

func componentTransform(style: Style, component: uint16): ComponentTransform {.raises: [].} =
  # T.800 Table A.17 and Annex G: the Part 1 transform is applied only to the first three.
  result = style.packets.transform
  if result == ctPart1:
    if component > 2:
      result = ctNone
    else:
      case style.coding.wavelet
      of wave53: result = ctReversible
      of wave97: result = ctIrreversible
      of wavePart2: discard # Filter reversibility is defined by the signalled Part 2 kernel.

proc resolveSteps(
    quant: Quantisation, budget: var Budget, style: var Style
): J2kStatus {.raises: [].} =
  let count = 1 + 3 * style.coding.levels
  let needed = if quant.kind == quantDerived: 1'i64 else: count
  if quant.count < needed or
      (quant.kind == quantDerived and quant.steps[0].exponent notin 0'i16..31'i16):
    result = j2BadHeader
  else:
    result = budget.charge(costWork, count)
    if result == j2Ok:
      style.quantiser = quant.kind
      style.guardBits = quant.guardBits
      style.stepCount = count
      if quant.kind == quantDerived:
        # T.800 E-5 and F.3.1: each successive triplet is one decomposition level shallower.
        let base = quant.steps[0]
        style.steps[0] = base
        for i in 1..<count:
          style.steps[i] = Step(exponent: base.exponent - int16((i - 1) div 3),
            mantissa: base.mantissa)
      else:
        for i in 0..<count:
          style.steps[i] = quant.steps[i]

proc resolve*(
    set: CodingSet, tile, component: uint16, budget: var Budget, style: var Style
): J2kStatus {.raises: [].} =
  ## Resolves the two override chains independently. Returns j2BadHeader for missing
  ## coding defaults or insufficient quantisation steps. Leaves style unchanged on failure.
  if not set.main.hasCod:
    result = j2BadHeader
  else:
    var resolved: Style
    var quant: Quantisation
    result = apply(set.main, component, budget, resolved, quant)
    if result == j2Ok:
      var index: int
      result = findOverride(set.tiles, tile, budget, index)
      if result == j2Ok:
        if index >= 0:
          result = apply(set.tiles[index].header, component, budget, resolved, quant)
        if result == j2Ok:
          result = resolveSteps(quant, budget, resolved)
          if result == j2Ok:
            resolved.transform = componentTransform(resolved, component)
            style = resolved
