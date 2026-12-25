## Finds the codestream in a bare stream or a JP2 file, and records what the header boxes say
## about the picture. Spans are byte ranges within the caller's buffer.

import ./[boxes, budget, source, types]

const
  SignatureBox =
    [0x00'u8, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A]
    # T.800 I.5.1 fixes all 12 bytes.
  StreamStart = [0xFF'u8, 0x4F, 0xFF, 0x51] # SOC, and SIZ right after it (T.800 A.5.1).

  # Box types (T.800 Table I.2).
  FileTypeBox = 0x6674_7970'u32 # 'ftyp'
  HeaderBox = 0x6A70_3268'u32 # 'jp2h'
  ImageHeaderBox = 0x6968_6472'u32 # 'ihdr'
  BitDepthsBox = 0x6270_6363'u32 # 'bpcc'
  ColourBox = 0x636F_6C72'u32 # 'colr'
  PaletteBox = 0x7063_6C72'u32 # 'pclr'
  ComponentMapBox = 0x636D_6170'u32 # 'cmap'
  ChannelDefinitionsBox = 0x6364_6566'u32 # 'cdef'
  ResolutionBox = 0x7265_7320'u32 # 'res '
  CodestreamBox = 0x6A70_3263'u32 # 'jp2c'

  Jp2Brand = 0x6A70_3220'u32 # 'jp2 '
  JpxBrand = 0x6A70_7820'u32 # 'jpx '

  ImageHeaderLen = 14'u64 # T.800 I.5.3.1: 22 bytes with the box's header.
  EnumeratedMethod = 1'u8 # T.800 Table I.9.
  ProfileMethod = 2'u8
  ColourFieldsLen = 3'i64 # METH, PREC and APPROX.

type
  ImageHeader* = object
    ## The fields of ihdr as the file gives them, unchecked. All zero until it is read.
    ## Its last field, IPR, is not kept.
    height*, width*: int64
    components*: int64
    bpc*: uint8
      ## Bit depth less one, with the high bit set for signed samples. 255 when the depths
      ## differ and `Wrapper.bitDepths` holds them.
    compression*: uint8 ## 7 in every file that follows the standard.
    colourUnknown*: bool ## The colour boxes are only a guess of the file's writer.

  ColourKind* = enum
    ## Which way a colour box names the colour space.
    ckNone ## No colour box, or none with a method we know.
    ckEnumerated ## By a number.
    ckProfile ## By an ICC profile.

  Colour* = object ## What one colour box says.
    kind*: ColourKind
    number*: uint32
      ## The file's own number of an enumerated colour space: 16 sRGB, 17 grey, 18 sYCC.
      ## Others are not defined by T.800.
    profile*: Span ## The ICC profile, unchecked.

  Wrapper* = object
    ## What stands around the codestream. A recorded box has its content as a span. Its
    ## offset is 0 when the box is missing.
    form*: J2kWrapper
    brand*: uint32
      ## The file type box's own brand, its four bytes as a number: 'jp2 ' is 0x6A703220.
      ## 0 for a bare codestream and when the box was not read.
    codestream*: Span
    cut*: bool
      ## The data ends before the jp2c box does. Always false for a bare codestream and for
      ## a box that runs to the end of the file: there only the codestream's reader can tell.
    header*: ImageHeader
    colour*: Colour
    bitDepths*: Span ## bpcc
    palette*: Span ## pclr
    componentMap*: Span ## cmap
    channelDefinitions*: Span ## cdef
    resolution*: Span ## res, a box that holds others

func recorded*(span: Span): bool {.inline, raises: [].} =
  ## Whether a box's content was recorded. No content starts at offset 0, where the
  ## signature box stands.
  span.offset > 0

func declaredLen(box: Box): uint64 =
  ## The length of the content by the box's header, also where the data ends before it.
  uint64(box.content.len) + box.missing

func understood(colour: Colour): bool =
  colour.kind == ckProfile or
    (colour.kind == ckEnumerated and colour.number in 16'u32 .. 18'u32)

func beginsLike(data, start: openArray[byte]): bool =
  ## Whether `data` agrees with `start` as far as both go.
  result = true
  for i in 0 ..< min(data.len, start.len):
    if data[i] != start[i]:
      return false

proc nextBox(
    cursor: var BoxCursor, data: openArray[byte], budget: var Budget, box: var Box
): J2kStatus {.raises: [].} =
  ## Gives the next box with `j2Ok`, also one that the data cuts: `box.missing` tells.
  ## `j2CutData` means that no box is left.
  var done = false
  result = cursor.next(data, budget, box, done)
  if done:
    result = j2CutData
  elif result == j2CutData:
    result = j2Ok

proc readFileType(
    data: openArray[byte], box: Box, budget: var Budget, wrapper: var Wrapper
): J2kStatus {.raises: [].} =
  # T.800 I.5.2: ftyp follows the signature at once. It holds the brand, a version that a
  # reader ignores, and the compatibility list, four bytes each.
  const
    BrandIndex = 0
    VersionIndex = 1
  let len = box.declaredLen
  if box.kind != FileTypeBox or len < 8 or len mod 4 != 0:
    result = j2BadBox
  else:
    let words = box.content.len div 4
    result = budget.charge(costWork, words)
    if result == j2Ok:
      var reader: Cursor
      discard initCursor(data, box.content.offset, box.content.len, reader)
      var jp2, jpx = false
      for i in 0 ..< words:
        var word = 0'u32
        discard reader.readU32(data, word) # `words` of them lie within the content.
        if i == BrandIndex:
          wrapper.brand = word
        if i != VersionIndex:
          jp2 = jp2 or word == Jp2Brand
          jpx = jpx or word == JpxBrand
      if jp2:
        wrapper.form = j2wJp2
      if box.missing > 0:
        result = j2CutData
      elif not jp2:
        result = j2UnsupportedFeature
        if jpx:
          wrapper.form = j2wJpx

proc readImageHeader(
    data: openArray[byte], box: Box, header: var ImageHeader
): J2kStatus {.raises: [].} =
  # T.800 I.5.3.1. The values are not judged: the codestream has its own, and those count.
  let shortOfData = box.toEnd and box.declaredLen < ImageHeaderLen
  if box.kind != ImageHeaderBox or
      (box.declaredLen != ImageHeaderLen and not shortOfData):
    result = j2BadBox
  elif box.missing > 0 or shortOfData:
    result = j2CutData
  else:
    var reader: Cursor
    var height, width = 0'u32
    var components = 0'u16
    var bpc, compression, colourUnknown = 0'u8
    # None of these can fail: the content is whole and as long as the fields.
    discard initCursor(data, box.content.offset, box.content.len, reader)
    discard reader.readU32(data, height)
    discard reader.readU32(data, width)
    discard reader.readU16(data, components)
    discard reader.readU8(data, bpc)
    discard reader.readU8(data, compression)
    discard reader.readU8(data, colourUnknown)
    header = ImageHeader(
      height: int64(height),
      width: int64(width),
      components: int64(components),
      bpc: bpc,
      compression: compression,
      colourUnknown: colourUnknown != 0,
    )
    result = j2Ok

proc readColour(
    data: openArray[byte], content: Span, colour: var Colour
): J2kStatus {.raises: [].} =
  ## Reads the content of a whole colr box. One with an unknown method leaves `colour` alone,
  ## whatever else it holds (T.800 Table I.9).
  var reader: Cursor
  var meth = 0'u8
  discard initCursor(data, content.offset, content.len, reader)
  result = reader.readU8(data, meth)
  if result == j2Ok:
    case meth
    of EnumeratedMethod:
      var number = 0'u32
      result = reader.skip(ColourFieldsLen - 1)
      if result == j2Ok:
        result = reader.readU32(data, number)
      if result == j2Ok:
        colour = Colour(kind: ckEnumerated, number: number)
    of ProfileMethod:
      if content.len > ColourFieldsLen:
        let profile = Span(
          offset: content.offset + ColourFieldsLen, len: content.len - ColourFieldsLen
        )
        colour = Colour(kind: ckProfile, profile: profile)
      else:
        result = j2BadBox
    else:
      discard
  if result == j2CutData:
    result = j2BadBox # The box is whole, so its own length is too small for its fields.

proc chooseColour(
    data: openArray[byte], content: Span, colour: var Colour
): J2kStatus {.raises: [].} =
  ## Keeps the first colour we understand, or else the first enumerated number. T.800
  ## I.5.3.3 has a reader ignore all colour boxes after the first; a JPX file read as JP2
  ## may put a colour of Part 2 there, before one that we understand.
  result = j2Ok
  if not colour.understood:
    var candidate: Colour
    result = readColour(data, content, candidate)
    if candidate.understood or colour.kind == ckNone:
      colour = candidate

func recordOnce(span: var Span, content: Span) =
  if not span.recorded:
    span = content

proc recordChild(
    data: openArray[byte], box: Box, wrapper: var Wrapper
): J2kStatus {.raises: [].} =
  ## Takes over one box that follows ihdr. A cut one is left out.
  result = j2Ok
  if box.missing > 0:
    result = j2CutData
  else:
    case box.kind
    of ColourBox:
      result = chooseColour(data, box.content, wrapper.colour)
      if result == j2BadBox and box.toEnd:
        result = j2CutData # Nothing says that the file holds all of it.
    of BitDepthsBox:
      wrapper.bitDepths.recordOnce(box.content)
    of PaletteBox:
      wrapper.palette.recordOnce(box.content)
    of ComponentMapBox:
      wrapper.componentMap.recordOnce(box.content)
    of ChannelDefinitionsBox:
      wrapper.channelDefinitions.recordOnce(box.content)
    of ResolutionBox:
      wrapper.resolution.recordOnce(box.content)
    else:
      discard # T.800 I.8, and I.5.3.1 for another ihdr.

proc readHeaderBoxes(
    data: openArray[byte], parent: Box, budget: var Budget, wrapper: var Wrapper
): J2kStatus {.raises: [].} =
  ## Reads the children of jp2h, of which ihdr is the first (T.800 I.5.3).
  var cursor: BoxCursor
  var box: Box
  var imageHeaderRead = false
  result = initBoxCursor(data, parent, cursor)
  while result == j2Ok:
    result = cursor.nextBox(data, budget, box)
    if result == j2Ok:
      if imageHeaderRead:
        result = recordChild(data, box, wrapper)
      else:
        result = readImageHeader(data, box, wrapper.header)
        imageHeaderRead = true
  if result == j2CutData and parent.missing == 0:
    # Nothing is cut inside a whole parent: its children have simply ended. One that runs to
    # the end of the file ends the walk over the file too, which then finds no codestream.
    if imageHeaderRead:
      result = j2Ok
    elif not parent.toEnd:
      result = j2BadBox

proc walkBoxes(
    data: openArray[byte],
    cursor: var BoxCursor,
    budget: var Budget,
    wrapper: var Wrapper,
): J2kStatus {.raises: [].} =
  ## Walks the boxes that follow ftyp, up to the first codestream.
  result = j2Ok
  var box: Box
  var headerRead, found = false
  while result == j2Ok and not found:
    result = cursor.nextBox(data, budget, box)
    if result == j2Ok:
      case box.kind
      of HeaderBox:
        if not headerRead:
          result = readHeaderBoxes(data, box, budget, wrapper)
          headerRead = true
      of CodestreamBox:
        # T.800 I.5.4: never before jp2h, and only the first one counts.
        if headerRead:
          wrapper.codestream = box.content
          wrapper.cut = box.missing > 0
          found = true
        else:
          result = j2BadBox
      else:
        discard # T.800 I.8: a box we do not know is passed over.

proc readBoxes(
    data: openArray[byte], budget: var Budget, wrapper: var Wrapper
): J2kStatus {.raises: [].} =
  ## Reads a JP2 file, or one of another brand. The signature has been compared already.
  var cursor: BoxCursor
  var box: Box
  result = initBoxCursor(data, cursor)
  if result == j2Ok:
    result = cursor.nextBox(data, budget, box)
  if result == j2Ok:
    result = cursor.nextBox(data, budget, box)
  if result == j2Ok:
    result = readFileType(data, box, budget, wrapper)
  if result == j2Ok:
    result = walkBoxes(data, cursor, budget, wrapper)
  elif result == j2UnsupportedFeature:
    # Walked all the same, so that the picture is told (D10). The brand stays the reason,
    # whatever the walk meets, except a limit of the caller (D14).
    if walkBoxes(data, cursor, budget, wrapper) == j2LimitReached:
      result = j2LimitReached
    wrapper.codestream = Span()
    wrapper.cut = false

proc unwrap*(
    data: openArray[byte], budget: var Budget, wrapper: var Wrapper
): J2kStatus {.raises: [].} =
  ## Finds the codestream in `data` and fills `wrapper` anew. Costs one unit of work a box
  ## and one for each four bytes of the content of the file type box. A bare codestream costs
  ## nothing.
  ##
  ## - `j2Ok`: `wrapper.codestream` is set, and `wrapper.cut` if the data ends inside its box.
  ##   The codestream may be short or empty. Its markers are not checked, nor whether it
  ##   agrees with the header boxes.
  ## - `j2NotJpeg2000`: `data` begins neither like a codestream nor like a JP2 file.
  ## - `j2CutData`: no codestream box before the data ends, or a bare codestream of fewer
  ##   than four bytes, or no data at all.
  ## - `j2LimitReached`: `budget` refuses a box or the brand list.
  ## - `j2BadBox`: a box length is not legal, or a box that is needed is too short or stands
  ##   in the wrong place.
  ## - `j2UnsupportedFeature`: the file names no compatibility with JP2. `wrapper.brand` is
  ##   its brand and `wrapper.form` is `j2wJpx` if it names JPX. The header boxes are read
  ##   as in a JP2 file, as far as they can be.
  ##
  ## On failure `wrapper` keeps what was read before it, without a codestream.
  wrapper = default(Wrapper)
  if data.beginsLike(StreamStart):
    if data.len < StreamStart.len:
      result = j2CutData
    else:
      wrapper.form = j2wCodestream
      wrapper.codestream = Span(offset: 0, len: data.len)
      result = j2Ok
  elif data.beginsLike(SignatureBox):
    result = readBoxes(data, budget, wrapper) # A cut signature is a cut box there.
  else:
    result = j2NotJpeg2000
