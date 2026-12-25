## Finds the codestream in a bare stream, a JP2 file or a JPX file whose first picture is a
## plain one, and records what the header boxes say about the picture. Spans are byte ranges
## within the caller's buffer.

import ./[boxes, budget, jpx, source, types]

const
  SignatureBox =
    [0x00'u8, 0x00, 0x00, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A]
    # T.800 I.5.1 fixes all 12 bytes.
  StreamStart = [0xFF'u8, 0x4F, 0xFF, 0x51] # SOC, and SIZ right after it (T.800 A.5.1).

  # Types of the boxes at the top level (T.800 Table I.2). jpx.nim has those inside a header.
  FileTypeBox = 0x6674_7970'u32 # 'ftyp'
  HeaderBox = 0x6A70_3268'u32 # 'jp2h'
  CodestreamBox = 0x6A70_3263'u32 # 'jp2c'
  # And of JPX (T.801 Table M.13).
  FragmentTableBox = 0x6674_626C'u32 # 'ftbl'
  StreamHeaderBox = 0x6A70_6368'u32 # 'jpch'
  LayerHeaderBox = 0x6A70_6C68'u32 # 'jplh'

  Jp2Brand = 0x6A70_3220'u32 # 'jp2 '
  JpxBrand = 0x6A70_7820'u32 # 'jpx '

  EnumeratedMethod = 1'u8 # T.800 Table I.9.
  ProfileMethod = 2'u8
  AnyProfileMethod = 3'u8 # T.801 Table M.22.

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

  ColourSpec* = object
    ## One colour box of the header, as a walk over all of them gives it.
    meth*: uint8
      ## How the box names the colour space: 1 by a number, 2 by an ICC profile of the
      ## restricted sort that T.800 knows, 3 by any ICC profile (T.801 Table M.22). Of a box
      ## with another method nothing else is given.
    precedence*: int8 ## The box to prefer has the highest. A JP2 file should have 0.
    approximation*: uint8
      ## How close the box comes to the true colours: 1 exact, 2 very good, 3 reasonable,
      ## 4 poor. A JP2 file should have 0.
    colour*: Colour

  ColourCursor* = object
    ## A walk over the colour boxes of a header. One that was never started is over.
    boxes: BoxCursor
    allMethods: bool # Gives a box also when its method is not known.
    cut: bool # The data ends inside the header, so colours may be lost.

  Wrapper* = object
    ## What stands around the codestream. A recorded box has its content as a span. Its
    ## offset is 0 when the box is missing.
    form*: J2kWrapper
    brand*: uint32
      ## The file type box's own brand, its four bytes as a number: 'jp2 ' is 0x6A703220.
      ## 0 for a bare codestream and when the box was not read.
    codestream*: Span
    cut*: bool
      ## The data ends before the jp2c box does, or behind it inside the header of the first
      ## layer or codestream of a JPX file, which may have said something else about the
      ## picture than is recorded here. Always false for a bare codestream. Nothing tells that
      ## a jp2c box is cut which runs to the end of the file (only the codestream's reader
      ## can), nor that such a header would have followed when not even its type is there.
    headerBox*: Box
      ## jp2h, which `initColourCursor` starts from. Zero until its first child was read.
    header*: ImageHeader
    colour*: Colour
      ## The first colour that we understand, or else the first number. `initColourCursor`
      ## starts a walk over all of them.
    bitDepths*: Span ## bpcc
    palette*: Span ## pclr
    componentMap*: Span ## cmap
    channelDefinitions*: Span ## cdef
    resolution*: Span ## res, a box that holds others

  JpxWalk = object ## What a walk over a JPX file has met so far.
    header, codestream, streamHeader, layerHeader: bool
      # The first jp2h, jp2c, jpch and jplh.
    plain: bool # The first picture is the one that jp2h and the first jp2c give.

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
      elif not jp2 and jpx:
        wrapper.form = j2wJpx
      elif not jp2:
        result = j2UnsupportedFeature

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
    data: openArray[byte], content: Span, anyProfile: bool, spec: var ColourSpec
): J2kStatus {.raises: [].} =
  ## Reads the content of a whole colr box anew into `spec`. One with an unknown method gives
  ## the method alone, whatever else it holds (T.800 Table I.9). Method 3 is known only with
  ## `anyProfile`. A box too short for its fields is `j2BadBox`, and gives no colour.
  var reader: Cursor
  spec = ColourSpec()
  discard initCursor(data, content.offset, content.len, reader)
  result = reader.readU8(data, spec.meth)
  if result == j2Ok and (
    spec.meth in [EnumeratedMethod, ProfileMethod] or
    (anyProfile and spec.meth == AnyProfileMethod)
  ):
    var precedence = 0'u8
    result = reader.readU8(data, precedence)
    spec.precedence = cast[int8](precedence) # Two's complement.
    if result == j2Ok:
      result = reader.readU8(data, spec.approximation)
    if result == j2Ok and spec.meth == EnumeratedMethod:
      var number = 0'u32
      result = reader.readU32(data, number)
      if result == j2Ok:
        spec.colour = Colour(kind: ckEnumerated, number: number)
    elif result == j2Ok and reader.remaining > 0:
      spec.colour = Colour(kind: ckProfile)
      result = reader.take(reader.remaining, spec.colour.profile)
    else:
      result = j2BadBox
  if result == j2CutData:
    result = j2BadBox # The box is whole, so its own length is too small for its fields.

proc chooseColour(
    data: openArray[byte], content: Span, wrapper: var Wrapper
): J2kStatus {.raises: [].} =
  ## Keeps the first colour we understand, or else the first enumerated number. T.800
  ## I.5.3.3 has a reader ignore all colour boxes after the first; a JPX file read as JP2
  ## may put a colour of Part 2 there, before one that we understand.
  result = j2Ok
  if not wrapper.colour.understood:
    var candidate: ColourSpec
    result = readColour(data, content, wrapper.form == j2wJpx, candidate)
    if candidate.colour.understood or wrapper.colour.kind == ckNone:
      wrapper.colour = candidate.colour

func recordOnce(span: var Span, content: Span) =
  if not span.recorded:
    span = content

proc recordChild(
    data: openArray[byte],
    box: Box,
    budget: var Budget,
    wrapper: var Wrapper,
    plain: var bool,
): J2kStatus {.raises: [].} =
  ## Takes over one box that follows ihdr. A cut one is left out. In a JPX file, samples that
  ## are not integers set `plain` to false.
  result = j2Ok
  if box.missing > 0:
    result = j2CutData
  else:
    case box.kind
    of ColourBox:
      result = chooseColour(data, box.content, wrapper)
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
    of PixelFormatBox:
      if wrapper.form == j2wJpx:
        result = readPixelFormats(data, box.content, budget, plain)
    else:
      discard # T.800 I.8, and I.5.3.1 for another ihdr.
    if result == j2BadBox and box.toEnd:
      result = j2CutData # Nothing says that the file holds all of it.

proc readHeaderBoxes(
    data: openArray[byte],
    parent: Box,
    budget: var Budget,
    wrapper: var Wrapper,
    plain: var bool,
): J2kStatus {.raises: [].} =
  ## Reads the children of jp2h, of which ihdr is the first (T.800 I.5.3). A JPX file may have
  ## its ihdr elsewhere (T.801 M.11.5.1), or name another compression in it: that sets `plain`
  ## to false. In other files `plain` stays as it is.
  var cursor: BoxCursor
  var box: Box
  var firstChildSeen = false
  let jpx = wrapper.form == j2wJpx
  result = initBoxCursor(data, parent, cursor)
  while result == j2Ok:
    result = cursor.nextBox(data, budget, box)
    if result == j2Ok:
      if firstChildSeen:
        result = recordChild(data, box, budget, wrapper, plain)
      elif jpx and box.kind != ImageHeaderBox:
        plain = false
        result = recordChild(data, box, budget, wrapper, plain)
      else:
        result = readImageHeader(data, box, wrapper.header)
        if jpx and result == j2Ok and wrapper.header.compression != Jpeg2000Compression:
          plain = false
      if result == j2Ok and not firstChildSeen:
        wrapper.headerBox = parent
      firstChildSeen = true
  if result == j2CutData and parent.missing == 0:
    # Nothing is cut inside a whole parent: its children have simply ended. One that runs to
    # the end of the file ends the walk over the file too, which then finds no codestream.
    if firstChildSeen:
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
  var plain = true # Never read: only a JPX file can say otherwise.
  while result == j2Ok and not found:
    result = cursor.nextBox(data, budget, box)
    if result == j2Ok:
      case box.kind
      of HeaderBox:
        if not headerRead:
          result = readHeaderBoxes(data, box, budget, wrapper, plain)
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

proc readOwn(
    data: openArray[byte],
    header: Box,
    budget: var Budget,
    wrapper: var Wrapper,
    walk: var JpxWalk,
): J2kStatus {.raises: [].} =
  ## Reads the first jpch or jplh. One that is cut is no fault of the picture, but told. The
  ## end of the file follows it, so before the codestream the walk ends without one.
  result = readOwnHeader(data, header, budget, walk.plain)
  if result == j2CutData:
    wrapper.cut = true
    result = j2Ok

proc visitJpxBox(
    data: openArray[byte],
    box: Box,
    budget: var Budget,
    wrapper: var Wrapper,
    walk: var JpxWalk,
): J2kStatus {.raises: [].} =
  ## Takes one box of the top level into account. Of each sort only the first one counts:
  ## header boxes are numbered as the layers and codestreams are (T.801 M.11.6 and M.11.7).
  result = j2Ok
  case box.kind
  of HeaderBox:
    if not walk.header:
      walk.header = true
      result = readHeaderBoxes(data, box, budget, wrapper, walk.plain)
  of FragmentTableBox:
    if not walk.codestream:
      walk.plain = false # It is the first codestream (T.801 M.5.1.3).
  of CodestreamBox:
    if not walk.codestream:
      walk.codestream = true
      wrapper.codestream = box.content
      wrapper.cut = box.missing > 0
      if not walk.header:
        walk.plain = false # Legal (T.801 M.11.5), but not for a basic reader (M.9.2.7).
  of StreamHeaderBox:
    if not walk.streamHeader:
      walk.streamHeader = true
      result = readOwn(data, box, budget, wrapper, walk)
  of LayerHeaderBox:
    if not walk.layerHeader:
      walk.layerHeader = true
      result = readOwn(data, box, budget, wrapper, walk)
  else:
    discard # Reader requirements too: the codestream's own markers tell what it needs.

proc walkJpx(
    data: openArray[byte],
    cursor: var BoxCursor,
    budget: var Budget,
    wrapper: var Wrapper,
): J2kStatus {.raises: [].} =
  ## Walks the boxes that follow ftyp in a JPX file until all that describe the first picture
  ## are read. Those of its layer and its codestream may follow the codestream.
  result = j2Ok
  var box: Box
  var walk = JpxWalk(plain: true)
  var going = true
  while result == j2Ok and going:
    result = cursor.nextBox(data, budget, box)
    if result == j2Ok:
      result = visitJpxBox(data, box, budget, wrapper, walk)
      going =
        not (walk.header and walk.codestream and walk.streamHeader and walk.layerHeader)
    elif walk.codestream and result != j2LimitReached:
      # As in a JP2 file, a fault behind the codestream is none of the picture.
      result = j2Ok
      going = false
  if not walk.plain and result != j2LimitReached:
    result = j2UnsupportedFeature # Whatever else is wrong, as for another brand.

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
    if wrapper.form == j2wJpx:
      result = walkJpx(data, cursor, budget, wrapper)
    else:
      result = walkBoxes(data, cursor, budget, wrapper)
  elif result == j2UnsupportedFeature:
    # Walked all the same, so that the picture is told (D10). The brand stays the reason,
    # whatever the walk meets, except a limit of the caller (D14).
    if walkBoxes(data, cursor, budget, wrapper) == j2LimitReached:
      result = j2LimitReached
  if result != j2Ok:
    wrapper.codestream = Span()
    wrapper.cut = false

proc unwrap*(
    data: openArray[byte], budget: var Budget, wrapper: var Wrapper
): J2kStatus {.raises: [].} =
  ## Finds the codestream in `data` and fills `wrapper` anew. Costs one unit of work a box,
  ## one for each four bytes of the content of the file type box, and in a JPX file one for
  ## each channel of a pixel format box. A bare codestream costs nothing. The walk ends at
  ## the codestream, in a JPX file at the last of the boxes that describe its first picture,
  ## or at the end of the file if one of them is missing.
  ##
  ## A JPX file is read when its first picture can be given as a JP2 file's is: the first
  ## codestream in the file, with the header, colour and channels of the jp2h box before it
  ## (T.801 M.9.2). What it says of later layers and codestreams is not judged. If the file
  ## ends before the header of its first layer or codestream, nothing tells whether one is
  ## lost.
  ##
  ## - `j2Ok`: `wrapper.codestream` is set, and `wrapper.cut` if the data ends inside its box
  ##   or inside such a header behind it.
  ##   The codestream may be short or empty. Its markers are not checked, nor whether it
  ##   agrees with the header boxes.
  ## - `j2NotJpeg2000`: `data` begins neither like a codestream nor like a JP2 file.
  ## - `j2CutData`: no codestream box before the data ends, or a bare codestream of fewer
  ##   than four bytes, or no data at all.
  ## - `j2LimitReached`: `budget` refuses a box or the brand list.
  ## - `j2BadBox`: a box length is not legal, or a box that is needed is too short or stands
  ##   in the wrong place.
  ## - `j2UnsupportedFeature`: the file names neither JP2 nor JPX, `wrapper.brand` is its brand
  ##   and `wrapper.form` is `j2wUnknown`. Or the form is `j2wJpx`, and the first picture needs
  ##   more of JPX (`j2fJpx`): its codestream is in fragments, not JPEG 2000 or without a jp2h
  ##   box before it that starts with ihdr, its layer has other codestreams, or its layer or
  ##   its codestream has colours, channels, opacity or a sample format of its own
  ##   (`readOwnHeader`). The header boxes are read all the same, as far as they can be.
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

proc initColourCursor*(
    data: openArray[byte], wrapper: Wrapper, cursor: var ColourCursor
): J2kStatus {.raises: [].} =
  ## Starts a walk over the colour boxes of the jp2h box that `unwrap` found in the same
  ## `data`, whatever status it gave. Without such a box the walk is over at once.
  ## `j2InvalidRequest` and `j2CutData` are for a `wrapper` that is not of this `data`.
  cursor =
    ColourCursor(allMethods: wrapper.form == j2wJpx, cut: wrapper.headerBox.missing > 0)
  result = initBoxCursor(data, wrapper.headerBox, cursor.boxes)

proc next*(
    cursor: var ColourCursor,
    data: openArray[byte],
    budget: var Budget,
    spec: var ColourSpec,
    done: var bool,
): J2kStatus {.raises: [].} =
  ## Gives the next colour box of the header, in the file's order. Pass the same `data`
  ## throughout. Costs one unit of work for each box of the header on the way, and no memory.
  ##
  ## Boxes with the methods 1 to 3 are given for every file, others for a JPX file only (T.800
  ## Table I.9 has a reader of JP2 ignore them). A box too short for its fields is passed over.
  ##
  ## - `j2Ok`: `spec` is a colour, or `done` is true and the walk is over.
  ## - `j2CutData`: the data ends inside the header, so there may have been more colours. A
  ##   box that is cut itself is not given.
  ## - `j2BadBox`: a box length is not legal.
  ## - `j2LimitReached`: `budget` refuses a box. The walk stands before that box and can go on
  ##   with another budget.
  ##
  ## The faults end the walk: `done` is true, and a further call gives `j2Ok` and no colour.
  ## `spec` changes only when a colour is given. No status of a walk is the picture's:
  ## `unwrap` tells that.
  var
    box: Box
    found = false
  result = j2Ok
  done = false
  while result == j2Ok and not found and not done:
    result = cursor.boxes.next(data, budget, box, done)
    if result == j2Ok and not done and box.kind == ColourBox:
      var candidate: ColourSpec
      if readColour(data, box.content, anyProfile = true, candidate) == j2Ok:
        found = cursor.allMethods or candidate.colour.kind != ckNone
        if found:
          spec = candidate
      elif box.toEnd:
        result = j2CutData # Nothing says that the file holds all of it.
  if done and result == j2Ok and cursor.cut:
    result = j2CutData
  if result notin {j2Ok, j2LimitReached}:
    cursor = ColourCursor()
    done = true
