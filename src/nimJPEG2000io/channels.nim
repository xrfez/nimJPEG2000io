## Lists the channels of a picture: the component or palette column each one comes from, and
## the colour or opacity it holds (T.800 I.5.3.4 to I.5.3.6, and T.801 M.11.7.6).

import std/algorithm
import ./[budget, grid, jp2, jpx, source, types]

const
  NoColumn* = -1 ## The column of a channel that is a component as it stands.
  ChannelsUnsupportedFeatures* = {
    j2fPalette, j2fComponentMapping, j2fChannelDefinition, j2fOpacity,
    j2fPremultipliedOpacity,
  }
    ## What `readChannels` tells and no stage decodes yet: a channel from a palette,
    ## channels that are not the components in their order, colours in another order, and
    ## opacity of either sort.

  MaxEntries = 1024'u16 # T.800 Table I.12.
  MaxColumns = 255
  MaxDepth = 38 # T.800 Table I.13.
  DirectUse = 0'u8 # T.800 Table I.14.
  PaletteMapping = 1'u8
  MappingLen = 4 # CMP, MTYP and PCOL.
  DefinitionLen = 6 # Cn, Typ and Asoc.
  WholePicture = 0'u16 # T.800 Table I.17.
  NoAssociation = high(uint16)
  ClaimBytes = 12
    # A claim, and its share of the buffer half as long that `sort` allocates.
  HolderBits = 18 # Of a claim: a channel's number and its kind.
  SpaceAt = 16'i64 # Where an ICC profile's header names its colour space.

static:
  doAssert ord(high(J2kChannelKind)) < 4 # A claim gives the kind two bits.

type
  ChannelSource* = object ## Where the samples of one channel come from.
    component*: int ## Index of the codestream's component.
    column*: int
      ## Index of the palette column that the component's samples select from, or `NoColumn`.
    offset*: int64 ## First byte of the column's value in a palette entry.
    depth*: int64
      ## Bits per sample, including the sign bit: the column's, or else the component's.
    signed*: bool ## Whether samples are signed: the column's, or else the component's.

  Palette* = object
    ## The layout of a palette whose values stay in the file, one entry after another. Each
    ## value takes the whole bytes its depth needs, big-endian, and lies in their low bits.
    entries*: int64 ## 1 to 1024, or 0 without a palette.
    entryBytes*: int64 ## Bytes from one entry to the next.
    values*: Span ## The entries' bytes in the caller's data.

  Channels* = object ## The channels of a picture, numbered from 0.
    sources*: seq[ChannelSource] ## One for each channel.
    definitions*: seq[J2kChannel]
      ## What the channels are: one row or more for each, in no fixed order.
    palette*: Palette ## The palette the sources' columns lie in.

  Column = object
    offset, depth: int64
    signed: bool

  Columns = object
    count: int
    list: array[MaxColumns, Column]

func tooShort(status: J2kStatus): J2kStatus =
  ## A recorded box is whole, so data that ends inside it means that its length is wrong.
  if status == j2CutData: j2BadBox else: status

proc chargeList(
    budget: var Budget, count, recordSize: int64
): J2kStatus {.raises: [].} =
  ## Pays for a list. The product stays small: `count` records are backed by as many bytes of
  ## the file, or by the canvas.
  result = budget.charge(costWork, count)
  if result == j2Ok:
    result = budget.charge(costMemory, count * recordSize)

proc readColumns(
    data: openArray[byte],
    reader: var Cursor,
    columns: var Columns,
    entryBytes: var int64,
): J2kStatus {.raises: [].} =
  ## Reads the depths of `columns.count` columns and places their values in an entry.
  result = j2Ok
  entryBytes = 0
  for i in 0 ..< columns.count:
    var bits = 0'u8
    result = reader.readU8(data, bits)
    let depth = int64(bits and 0x7F) + 1
    if result == j2Ok and depth > MaxDepth:
      result = j2BadBox
    if result != j2Ok:
      return
    columns.list[i] = Column(offset: entryBytes, depth: depth, signed: bits > 0x7F)
    entryBytes += (depth + 7) div 8

proc readPalette(
    data: openArray[byte],
    box: Span,
    budget: var Budget,
    palette: var Palette,
    columns: var Columns,
): J2kStatus {.raises: [].} =
  # T.800 I.5.3.4: NE, NPC, a depth for each column, then the values entry by entry.
  var
    reader: Cursor
    entries = 0'u16
    count = 0'u8
    entryBytes = 0'i64
    values: Span
  result = initCursor(data, box.offset, box.len, reader)
  if result == j2Ok:
    result = reader.readU16(data, entries)
  if result == j2Ok:
    result = reader.readU8(data, count)
  if result == j2Ok:
    if entries notin 1'u16 .. MaxEntries or count == 0:
      result = j2BadBox
    else:
      columns.count = int(count)
      result = budget.charge(costWork, int64(count))
  if result == j2Ok:
    result = readColumns(data, reader, columns, entryBytes)
  if result == j2Ok:
    result = reader.take(int64(entries) * entryBytes, values)
  if result == j2Ok:
    palette = Palette(entries: int64(entries), entryBytes: entryBytes, values: values)
  result = result.tooShort

func directSource(components: seq[Component], index: int): ChannelSource =
  ChannelSource(
    component: index,
    column: NoColumn,
    depth: components[index].precision,
    signed: components[index].signed,
  )

func mappedSource(
    components: seq[Component],
    columns: Columns,
    component, column: int,
    kind: uint8,
    source: var ChannelSource,
): J2kStatus =
  ## Resolves one entry of cmap.
  result = j2BadBox
  if component < components.len:
    case kind
    of DirectUse:
      source = directSource(components, component)
      result = j2Ok
    of PaletteMapping:
      if column < columns.count:
        let values = columns.list[column]
        source = ChannelSource(
          component: component,
          column: column,
          offset: values.offset,
          depth: values.depth,
          signed: values.signed,
        )
        result = j2Ok
    else:
      discard # Reserved, so nothing tells how the channel is made.

proc readMapping(
    data: openArray[byte],
    box: Span,
    components: seq[Component],
    columns: Columns,
    budget: var Budget,
    sources: var seq[ChannelSource],
): J2kStatus {.raises: [].} =
  # T.800 I.5.3.5: the box's length tells the number of channels.
  let count = box.len div MappingLen
  var reader: Cursor
  if count == 0 or box.len mod MappingLen != 0:
    result = j2BadBox
  else:
    result = initCursor(data, box.offset, box.len, reader).tooShort
  if result == j2Ok:
    result = budget.chargeList(count, sizeof(ChannelSource))
  if result == j2Ok:
    var list = newSeqOfCap[ChannelSource](int(count))
    for _ in 0 ..< count:
      var
        component = 0'u16
        kind, column = 0'u8
        source: ChannelSource
      # None of these can fail: the box holds `count` entries.
      discard reader.readU16(data, component)
      discard reader.readU8(data, kind)
      discard reader.readU8(data, column)
      result =
        mappedSource(components, columns, int(component), int(column), kind, source)
      if result != j2Ok:
        return
      list.add source
    sources = list

proc listComponents(
    components: seq[Component], budget: var Budget, sources: var seq[ChannelSource]
): J2kStatus {.raises: [].} =
  ## Without cmap, component i is channel i (T.800 I.5.3.5).
  result = budget.chargeList(components.len, sizeof(ChannelSource))
  if result == j2Ok:
    var list = newSeqOfCap[ChannelSource](components.len)
    for i in 0 ..< components.len:
      list.add directSource(components, i)
    sources = list

func unspecified(index: int): J2kChannel =
  J2kChannel(index: index, kind: j2chUnspecified, association: NoAssociation)

func definition(index, kind, association: uint16): J2kChannel =
  ## One row of cdef. A reserved type tells no more than an unspecified one.
  let meaning =
    case kind
    of 0: j2chColour
    of 1: j2chOpacity
    of 2: j2chPremultipliedOpacity
    else: j2chUnspecified
  J2kChannel(index: int64(index), kind: meaning, association: association)

func claim(row: J2kChannel): uint64 =
  ## What a row of cdef lays claim to, a colour or the opacity for one, above the bits that
  ## name the holder: the channel, and the sort of opacity. 0 for a row that claims nothing.
  if row.kind == j2chUnspecified or row.association == NoAssociation:
    result = 0
  else:
    let
      claimed = uint64(row.association) * 2 + uint64(row.kind != j2chColour) + 1
      holder = uint64(row.index) * 4 + uint64(ord(row.kind))
    result = claimed shl HolderBits or holder

proc checkClaims(rows: seq[J2kChannel], budget: var Budget): J2kStatus {.raises: [].} =
  ## T.800 I.5.3.6 allows one channel for each colour and one for its opacity, except where
  ## the type or the association is not specified. A row said twice still names one channel.
  result = budget.chargeList(rows.len, ClaimBytes)
  if result == j2Ok:
    var claims = newSeqOfCap[uint64](rows.len)
    for row in rows:
      claims.add row.claim
    claims.sort
    for i in 1 ..< claims.len:
      # Claims to the same thing are neighbours now, and equal if one channel holds it.
      let (previous, current) = (claims[i - 1], claims[i])
      if current != previous and current shr HolderBits == previous shr HolderBits:
        result = j2BadBox
    discard budget.releaseMemory(int64(rows.len) * ClaimBytes) # Charged above.

proc readDefinitions(
    data: openArray[byte],
    box: Span,
    channels: int,
    oneHolder: bool,
    budget: var Budget,
    definitions: var seq[J2kChannel],
): J2kStatus {.raises: [].} =
  ## Reads the rows of cdef, and adds one for each channel it leaves out (T.800 I.5.3.6).
  ## `oneHolder` is false for a JPX file, which may give a colour to several channels.
  var
    reader: Cursor
    rows = 0'u16
  result = initCursor(data, box.offset, box.len, reader)
  if result == j2Ok:
    result = reader.readU16(data, rows)
  if result == j2Ok:
    if rows == 0 or int64(rows) * DefinitionLen > reader.remaining:
      result = j2BadBox
    else:
      result = budget.chargeList(int64(rows) + channels, sizeof(J2kChannel))
  if result == j2Ok:
    var
      list = newSeqOfCap[J2kChannel](int(rows) + channels)
      described: set[uint16]
    for _ in 0 ..< int(rows):
      var index, kind, association = 0'u16
      # None of these can fail: the box holds all rows.
      discard reader.readU16(data, index)
      discard reader.readU16(data, kind)
      discard reader.readU16(data, association)
      if int(index) >= channels:
        return j2BadBox
      described.incl index
      list.add definition(index, kind, association)
    result =
      if oneHolder:
        checkClaims(list, budget)
      else:
        j2Ok
    if result == j2Ok:
      for i in 0 ..< channels:
        if i > int(high(uint16)) or uint16(i) notin described:
          list.add unspecified(i)
      definitions = list
  result = result.tooShort

proc profileColours(data: openArray[byte], profile: Span): int {.raises: [].} =
  ## The number of colours of an ICC profile's colour space (T.800 Table I.18), or 0 if its
  ## header does not tell one that we know.
  result = 0
  var
    reader: Cursor
    space = 0'u32
  # The cursor ends with the profile, so one too short for the field is not read past.
  if initCursor(data, profile.offset, profile.len, reader) == j2Ok and
      reader.skip(SpaceAt) == j2Ok and reader.readU32(data, space) == j2Ok:
    case space
    of 0x4752_4159'u32: # 'GRAY'
      result = 1
    of 0x5247_4220'u32, # 'RGB '
        0x5859_5A20'u32, # 'XYZ '
        0x4C61_6220'u32, # 'Lab '
        0x4C75_7620'u32, # 'Luv '
        0x5943_6272'u32, # 'YCbr'
        0x5978_7920'u32, # 'Yxy '
        0x4853_5620'u32, # 'HSV '
        0x484C_5320'u32, # 'HLS '
        0x434D_5920'u32: # 'CMY '
      result = 3
    of 0x434D_594B'u32: # 'CMYK'
      result = 4
    else:
      discard

proc colourCount(data: openArray[byte], colour: Colour): int {.raises: [].} =
  ## The number of colours of the colour space (T.800 Tables I.10 and I.18, T.801 Tables M.25
  ## and M.32), or 0 if not known.
  result = 0
  case colour.kind
  of ckEnumerated:
    case colour.number
    of 0, 15, 17, 26: # Bi-level with 1 as black or as white, grey, and scRGB grey
      result = 1
    of 1, 3, 4, 9, 11, 14, 16, 18 .. 25:
      # YCbCr (1) to (3), PhotoYCC, CMY, CIELab, sRGB, and from 18 on sYCC, CIEJab, e-sRGB,
      # ROMM-RGB, YPbPr in two sorts, e-sYCC and scRGB.
      result = 3
    of 12, 13: # CMYK and YCCK
      result = 4
    else:
      discard # Reserved.
  of ckProfile:
    result = profileColours(data, colour.profile)
  of ckNone:
    discard

proc listDefinitions(
    channels, colours: int,
    bare: bool,
    budget: var Budget,
    definitions: var seq[J2kChannel],
): J2kStatus {.raises: [].} =
  ## Without cdef the channels are the colours in their order (T.800 I.5.3.6), as many as
  ## `colours`, where 0 sets no bound. A bare codestream says nothing about them, and past
  ## the last number there is no colour.
  result = budget.chargeList(channels, sizeof(J2kChannel))
  if result == j2Ok:
    var list = newSeqOfCap[J2kChannel](channels)
    for i in 0 ..< channels:
      if bare or (colours > 0 and i >= colours) or i + 1 >= int(NoAssociation):
        list.add unspecified(i)
      else:
        list.add J2kChannel(index: i, kind: j2chColour, association: uint16(i + 1))
    definitions = list

proc listWithOpacity(
    data: openArray[byte],
    box: Span,
    channels, colours: int,
    budget: var Budget,
    definitions: var seq[J2kChannel],
): J2kStatus {.raises: [].} =
  ## Reads opct (T.801 Table M.33): the last channel is opacity for the whole picture, and the
  ## others are as without cdef. Another type says nothing of a channel.
  var
    reader: Cursor
    kind = 0'u8
  result = initCursor(data, box.offset, box.len, reader)
  if result == j2Ok:
    result = reader.readU8(data, kind)
  result = result.tooShort
  if result == j2Ok:
    result = listDefinitions(channels, colours, false, budget, definitions)
  if result == j2Ok and definitions.len > 0:
    let last = high(definitions)
    if kind == LastOpacity:
      definitions[last] = J2kChannel(index: last, kind: j2chOpacity)
    elif kind == LastPremultipliedOpacity:
      definitions[last] = J2kChannel(index: last, kind: j2chPremultipliedOpacity)

func usesPalette(sources: seq[ChannelSource]): bool =
  result = false
  for source in sources:
    if source.column != NoColumn:
      return true

func inPlace(sources: seq[ChannelSource], components: int): bool =
  ## Whether the channels are the components, each in its place.
  result = sources.len == components
  for i, source in sources:
    if source.component != i:
      return false

func inColourOrder(definitions: seq[J2kChannel]): bool =
  ## Whether every channel that holds one certain colour stands in that colour's place.
  result = true
  for row in definitions:
    if row.kind == j2chColour and row.association notin [WholePicture, NoAssociation]:
      if int64(row.association) != row.index + 1:
        return false

func has(definitions: seq[J2kChannel], kind: J2kChannelKind): bool =
  result = false
  for row in definitions:
    if row.kind == kind:
      return true

func checkBuilt(
    channels: Channels, components: int, feature: var J2kFeature
): J2kStatus =
  result = j2UnsupportedFeature
  if channels.sources.usesPalette:
    feature = j2fPalette
  elif not channels.sources.inPlace(components):
    feature = j2fComponentMapping
  elif not channels.definitions.inColourOrder:
    feature = j2fChannelDefinition
  elif channels.definitions.has(j2chOpacity):
    feature = j2fOpacity
  elif channels.definitions.has(j2chPremultipliedOpacity):
    feature = j2fPremultipliedOpacity
  else:
    result = j2Ok

proc readChannels*(
    data: openArray[byte],
    wrapper: Wrapper,
    canvas: Canvas,
    budget: var Budget,
    channels: var Channels,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Fills `channels` anew from the boxes that `unwrap` recorded for the same `data`, and from
  ## a valid `canvas`. Without boxes, component i is channel i. In a bare codestream all
  ## channels are unspecified.
  ##
  ## Without a cdef box channel i holds colour i + 1, up to the number of colours of
  ## `wrapper.colour`. That is 1 for grey, 4 for CMYK and 3 for sRGB, sYCC and the like, for
  ## each number of T.800 Table I.10 and T.801 Table M.25, also in a JP2 file. For an ICC
  ## profile it is what the colour space in its header says: 1 for grey, 4 for CMYK, and 3 for
  ## RGB, XYZ, Lab, Luv, YCbCr, Yxy, HSV, HLS and CMY. The channels past that number are
  ## unspecified, without an association. With another colour space, or none, the number has
  ## no bound.
  ##
  ## With an opct box of a JPX file the last channel is opacity for the whole picture, and the
  ## others are colours as without a cdef box, which does not count then. A chroma key makes
  ## no channel, and `unwrap` refuses it.
  ##
  ## Component depths and signs are the codestream's, so the bpcc box is never looked at. A
  ## channel that the cdef box leaves out stays unspecified, whatever colours are left over,
  ## and so is one of a reserved type. A cdef row that repeats another is listed again.
  ## Whether the colour space has a channel's colour, and whether an opacity channel is
  ## unsigned as T.800 I.5.3.6 wants it, is not checked.
  ##
  ## Costs one unit of work a palette column, a channel and a definition, and the memory of
  ## the two lists. Both are charged once a box is known to hold what it claims; a cdef box
  ## is charged its rows and one more for each channel. To compare its rows takes another
  ## unit and 12 bytes a row, and that memory is given back. A JPX file's rows are not
  ## compared.
  ##
  ## - `j2UnsupportedFeature`: `channels` is complete, but decoding it takes `feature`, one of
  ##   `ChannelsUnsupportedFeatures`. A box that changes nothing is not refused. When several
  ##   apply, `feature` is the first of: a palette, a mapping, another order of the colours,
  ##   opacity, premultiplied opacity.
  ## - `j2BadBox`: a pclr, cmap, cdef or opct box is too short for what it claims, holds a
  ##   value that is not legal, or names a component, column or channel that is not there.
  ##   Also a palette without a cmap box to say who uses it. Except in a JPX file (form
  ##   `j2wJpx`, not one that is read as JP2), also a cdef box that gives one colour, or its
  ##   opacity, to two channels, or both sorts of opacity to one colour (T.800 I.5.3.6). A
  ##   JPX file may do so (T.801 M.11.7.5): it is complete in `channels`, and refused, where
  ##   that is not built, by the name of the feature.
  ## - `j2CutData`: what else is `j2BadBox`, in a JPX file (form `j2wJpx`) that ends too
  ##   early (`wrapper.cut`): the lost bytes may have held the box that is missing, or one in
  ##   place of the box that is wrong. Every bad box beside `cut` is told so, also where no
  ##   lost byte could mend it.
  ## - `j2LimitReached`: `budget` refuses a list.
  ##
  ## On the last three `channels` keeps what was read before. `feature` changes only when a
  ## feature is refused.
  channels = Channels()
  result = j2Ok
  var columns: Columns
  if wrapper.palette.recorded:
    result = readPalette(data, wrapper.palette, budget, channels.palette, columns)
  if result == j2Ok:
    if wrapper.componentMap.recorded:
      result = readMapping(
        data, wrapper.componentMap, canvas.components, columns, budget, channels.sources
      )
    elif wrapper.palette.recorded:
      result = j2BadBox # T.800 I.5.3.4. The samples would pass for colours.
    else:
      result = listComponents(canvas.components, budget, channels.sources)
  if result == j2Ok:
    let count = channels.sources.len
    if wrapper.opacity.recorded:
      result = listWithOpacity(
        data,
        wrapper.opacity,
        count,
        colourCount(data, wrapper.colour),
        budget,
        channels.definitions,
      )
    elif wrapper.channelDefinitions.recorded:
      result = readDefinitions(
        data,
        wrapper.channelDefinitions,
        count,
        wrapper.form != j2wJpx,
        budget,
        channels.definitions,
      )
    else:
      result = listDefinitions(
        count,
        colourCount(data, wrapper.colour),
        wrapper.form == j2wCodestream,
        budget,
        channels.definitions,
      )
  if result == j2Ok:
    result = checkBuilt(channels, canvas.components.len, feature)
  elif result == j2BadBox and wrapper.cut and wrapper.form == j2wJpx:
    result = j2CutData
