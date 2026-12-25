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
  FragmentTableBox = 0x6674_626C'u32 # 'ftbl', of JPX (T.801 Table M.13).

  Jp2Brand = 0x6A70_3220'u32 # 'jp2 '
  JpxBrand = 0x6A70_7820'u32 # 'jpx '

  ImageHeaderLen = 14 # T.800 I.5.3.1: 22 bytes with the box's header.
  Jpeg2000Compression = 7'u8 # T.801 Table M.19.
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
      ## T.801 Table M.25 defines others, such as 12 for CMYK. Any number is passed on as it is.
    profile*: Span ## The ICC profile, unchecked.

  ColourSpec* = object
    ## One colour box of the picture, as a walk over all of them gives it.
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
    ## A walk over the colour boxes of a picture. One that was never started is over.
    boxes: BoxCursor
    allMethods: bool # Gives a box also when its method is not known.
    cut: bool # The data ends inside the box that holds them.

  Wrapper* = object
    ## What stands around the codestream. A recorded box has its content as a span. Its
    ## offset is 0 when the box is missing.
    ##
    ## In a JPX file a box in the header of the first codestream (jpch) or of the first layer
    ## (jplh) stands in place of the one of its type in jp2h, which holds the defaults (T.801
    ## M.5.2.1). What counts for the first picture is recorded here, wherever it stood.
    form*: J2kWrapper
    brand*: uint32
      ## The file type box's own brand, its four bytes as a number: 'jp2 ' is 0x6A703220.
      ## 0 for a bare codestream and when the box was not read.
    codestream*: Span
    cut*: bool
      ## The data ends before the jp2c box does, or behind it inside the header of the first
      ## layer or codestream of a JPX file, or while one of them is unmet inside another box
      ## or inside the header of any box. Its colours, depths, channels or resolution may
      ## then have been others than are recorded here, and that layer may have been made of
      ## another codestream. Always false for a bare codestream. Nothing tells that
      ## a jp2c box is cut which runs to the end of the file (only the codestream's reader
      ## can), nor that such a header would have followed when not even its type is there.
    colourBox*: Box
      ## The box that holds the colours, which `initColourCursor` starts from: jp2h, once its
      ## first child was read, or the colour group (cgrp) of the first layer.
    header*: ImageHeader
    colour*: Colour
      ## The first colour that we understand, or else the first number. `initColourCursor`
      ## starts a walk over all of them.
    bitDepths*: Span ## bpcc
    palette*: Span ## pclr
    componentMap*: Span ## cmap
    channelDefinitions*: Span ## cdef. Missing beside `opacity`, which makes it void.
    opacity*: Span
      ## opct of the first layer of a JPX file: a short way to say that the last channel is
      ## opacity and the others are colours.
    resolution*: Span
      ## res, a box that holds others. Not told: one that a cross-reference stands for.

  OwnHeader = object ## What the first jpch or jplh says itself.
    met: bool
    cut: bool # The data ends inside it.
    needed: bool # And there inside a box that the picture cannot be told without.
    resolutionElsewhere: bool
      # A cref box stands for its res box, which is not looked up.
    boxes: Wrapper # Its boxes, recorded as those of jp2h are.

  JpxWalk = object ## What a walk over a JPX file has met so far.
    header, codestream: bool # The first jp2h and jp2c.
    stream, layer: OwnHeader # The first jpch and jplh.
    plain: bool # The first picture can be given as a JP2 file's is.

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

func isJpeg2000(header: ImageHeader): bool =
  header.compression == Jpeg2000Compression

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
  ## Takes over one box of a header box. A cut one is left out. In a JPX file, samples that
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
    result = result.ofShortBox(box)

proc readHeaderBoxes(
    data: openArray[byte],
    parent: Box,
    budget: var Budget,
    wrapper: var Wrapper,
    plain: var bool,
): J2kStatus {.raises: [].} =
  ## Reads the children of jp2h, of which ihdr is the first (T.800 I.5.3). A JPX file may have
  ## its ihdr elsewhere (T.801 M.11.5.1): `wrapper.header` stays zero then. Samples that are
  ## not integers set `plain` to false there. In other files `plain` stays as it is.
  var cursor: BoxCursor
  var box: Box
  var firstChildSeen = false
  let jpx = wrapper.form == j2wJpx
  result = initBoxCursor(data, parent, cursor)
  while result == j2Ok:
    result = cursor.nextBox(data, budget, box)
    if result == j2Ok:
      if firstChildSeen or (jpx and box.kind != ImageHeaderBox):
        result = recordChild(data, box, budget, wrapper, plain)
      else:
        result = readImageHeader(data, box, wrapper.header)
      if result == j2Ok and not firstChildSeen:
        wrapper.colourBox = parent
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

proc readColourGroup(
    data: openArray[byte],
    group: Box,
    budget: var Budget,
    own: var Wrapper,
    plain: var bool,
): J2kStatus {.raises: [].} =
  ## Records a cgrp box and chooses among its colours as among those of jp2h (T.801 M.11.7.1).
  ## The box counts also when it is cut: the colours were not jp2h's, whatever they were.
  var
    cursor: BoxCursor
    box: Box
    done = false
  own.colourBox = group
  result = initBoxCursor(data, group, cursor)
  while result == j2Ok and not done:
    result = cursor.next(data, budget, box, done)
    if result == j2Ok and not done and box.kind == ColourBox:
      result = recordChild(data, box, budget, own, plain)

proc readOwnBox(
    data: openArray[byte],
    header: uint32,
    box: Box,
    budget: var Budget,
    own: var OwnHeader,
    plain: var bool,
): J2kStatus {.raises: [].} =
  ## Takes one box of the first jpch or jplh, whose type is `header`, into account. `j2CutData`
  ## is for one that is not whole. Of each type only the first one counts.
  result = j2Ok
  if box.kind == ImageHeaderBox:
    if own.boxes.header == ImageHeader():
      result = readImageHeader(data, box, own.boxes.header)
      if result == j2Ok:
        # T.801 M.11.7 puts no ihdr in a jplh. One there with another compression is in
        # error, and is counted against the picture all the same.
        plain = plain and own.boxes.header.isJpeg2000
    if result == j2CutData and header == StreamHeaderBox:
      own.needed = true # Its compression type is lost.
  elif not box.kind.replaces(header):
    result = judge(data, box, budget, plain)
    if result == j2CutData:
      own.needed = true
    if box.kind == CrossReferenceBox and data.referredKind(box.content) == ResolutionBox:
      own.resolutionElsewhere = true
  elif box.kind == ColourGroupBox:
    if not own.boxes.colourBox.content.recorded:
      result = readColourGroup(data, box, budget, own.boxes, plain)
  else:
    if box.kind != OpacityBox:
      result = recordChild(data, box, budget, own.boxes, plain)
    elif box.missing > 0:
      result = j2CutData
    elif not own.boxes.opacity.recorded:
      own.boxes.opacity = box.content
      result = readOpacity(data, box.content, plain).ofShortBox(box)
    if result == j2CutData and box.kind.setsChannels:
      own.needed = true

proc readOwnHeader(
    data: openArray[byte],
    header: Box,
    budget: var Budget,
    own: var OwnHeader,
    plain: var bool,
): J2kStatus {.raises: [].} =
  ## Reads the first jpch or jplh into `own`. Sets `plain` to false if it makes the first
  ## picture one that a JP2 file could not hold. One that is cut is `j2Ok`: `own.cut` tells.
  var
    cursor: BoxCursor
    box: Box
    done = false
  own = OwnHeader(met: true, boxes: Wrapper(form: j2wJpx))
  result = initBoxCursor(data, header, cursor)
  while result == j2Ok and not done:
    result = cursor.next(data, budget, box, done)
    if result in {j2Ok, j2CutData} and not done:
      let status = readOwnBox(data, header.kind, box, budget, own, plain)
      if status != j2Ok:
        result = status
  own.cut = result == j2CutData or header.missing > 0
  if result == j2CutData:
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
    if not walk.stream.met:
      result = readOwnHeader(data, box, budget, walk.stream, walk.plain)
  of LayerHeaderBox:
    if not walk.layer.met:
      result = readOwnHeader(data, box, budget, walk.layer, walk.plain)
  else:
    discard # Reader requirements too: the codestream's own markers tell what it needs.

func replace(span: var Span, own: Span) =
  if own.recorded:
    span = own

func replaceBoxes(wrapper: var Wrapper, own: Wrapper) =
  ## Puts the boxes that a layer or a codestream has itself in place of jp2h's, box type by
  ## box type (T.801 M.5.2.1).
  if own.colourBox.content.recorded:
    wrapper.colourBox = own.colourBox
    wrapper.colour = own.colour
  wrapper.bitDepths.replace(own.bitDepths)
  wrapper.palette.replace(own.palette)
  wrapper.componentMap.replace(own.componentMap)
  wrapper.channelDefinitions.replace(own.channelDefinitions)
  wrapper.resolution.replace(own.resolution)
  if own.opacity.recorded:
    wrapper.opacity = own.opacity
    wrapper.channelDefinitions = Span() # T.801 M.11.7: no cdef counts beside opct.

func halfPalette(walk: JpxWalk, wrapper: Wrapper): bool =
  ## Whether the data ends where it may have taken the pclr or the cmap box of the picture,
  ## which go together (T.800 I.5.3.5): inside the first jpch, or before one was met. Judged
  ## here because `readChannels` cannot know of a cut.
  let
    own = walk.stream.boxes
    half = wrapper.palette.recorded != wrapper.componentMap.recorded
    # A cut jpch's own box of one kind must not be paired with jp2h's of the other.
    halfOwn = own.palette.recorded != own.componentMap.recorded
  result = (walk.stream.cut and (half or halfOwn)) or (not walk.stream.met and half)

func judgeWhole(walk: JpxWalk, status: J2kStatus, wrapper: var Wrapper): J2kStatus =
  ## The status of a JPX file whose header boxes are all in their place in `wrapper`. `status`
  ## is the walk's own. Sets `wrapper.cut` also for a header box that is cut.
  let
    known = wrapper.header != ImageHeader()
    cut = wrapper.cut or walk.stream.cut or walk.layer.cut
    # The end of the file may have taken the ihdr that jp2h lacks.
    lost = walk.stream.cut or (cut and not walk.stream.met)
  result = status
  if status != j2LimitReached:
    if not walk.plain or (known and not wrapper.header.isJpeg2000):
      result = j2UnsupportedFeature # Whatever else is wrong, as for another brand.
    elif status == j2Ok:
      if walk.stream.needed or walk.layer.needed or (not known and lost) or
          walk.halfPalette(wrapper):
        result = j2CutData
      elif not known:
        result = j2UnsupportedFeature
      else:
        wrapper.cut = cut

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
        not (walk.header and walk.codestream and walk.stream.met and walk.layer.met)
    elif walk.codestream and result != j2LimitReached:
      # As in a JP2 file, a fault behind the codestream is none of the picture. A cut is
      # told: a header that is still unmet may have been lost in it. `box` is the last one.
      if result == j2CutData and
          (box.missing > 0 or box.content.offset + box.content.len < data.len):
        wrapper.cut = true
      result = j2Ok
      going = false
  if walk.stream.boxes.header != ImageHeader():
    wrapper.header = walk.stream.boxes.header
  wrapper.replaceBoxes(walk.stream.boxes)
  if walk.layer.resolutionElsewhere:
    wrapper.resolution = Span()
  wrapper.replaceBoxes(walk.layer.boxes)
  result = judgeWhole(walk, result, wrapper)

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
  ## codestream in the file, with the header, colour and channels that its first layer and its
  ## first codestream have themselves, or else those of the jp2h box before it (T.801 M.5.2.1
  ## and M.9.2). What the file says of later layers and codestreams is not judged. If it ends
  ## before the header of its first layer or codestream, nothing tells whether one is lost.
  ##
  ## - `j2Ok`: `wrapper.codestream` is set, and `wrapper.cut` if the data ends inside its box
  ##   or behind it as `Wrapper.cut` tells. The codestream may be short or empty. Its markers
  ##   are not checked, nor whether it agrees with the header boxes.
  ## - `j2NotJpeg2000`: `data` begins neither like a codestream nor like a JP2 file.
  ## - `j2CutData`: no codestream box before the data ends, or a bare codestream of fewer
  ##   than four bytes, or no data at all. In a JPX file also when the data ends behind the
  ##   codestream, but inside a palette, a component mapping, channel definitions or opacity
  ##   of the first picture, inside a box that could show it to need more of JPX (a creg or
  ##   pxfm box, a cref box before its type, an ihdr of jpch), where its only ihdr may have
  ##   followed, or where a pclr or cmap box may have: with one of the two and not the other.
  ## - `j2LimitReached`: `budget` refuses a box, the brand list or the channels of a pixel
  ##   format box.
  ## - `j2BadBox`: a box length is not legal, or a box that is needed is too short or stands
  ##   in the wrong place.
  ## - `j2UnsupportedFeature`: the file names neither JP2 nor JPX, `wrapper.brand` is its brand
  ##   and `wrapper.form` is `j2wUnknown`. Or the form is `j2wJpx`, and the first picture needs
  ##   more of JPX (`j2fJpx`): its codestream is in fragments, not JPEG 2000 or without a jp2h
  ##   box before it, or neither does jp2h start with an ihdr nor has jpch one. Or its layer
  ##   has other codestreams or a chroma key, its samples are not integers, or one of its
  ##   header boxes says in the wrong place, or only by a reference, how it looks (`judge`).
  ##   An integer pxfm box in jplh or jpch does not undo one of jp2h that says otherwise.
  ##   The header boxes are read all the same, as far as they can be.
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
  ## Starts a walk over the colour boxes of the picture that `unwrap` found in the same `data`,
  ## whatever status it gave: those of jp2h, or of the first layer's own colour group. Without
  ## either the walk is over at once. `j2InvalidRequest` and `j2CutData` are for a
  ## `wrapper` that is not of this `data`.
  cursor =
    ColourCursor(allMethods: wrapper.form == j2wJpx, cut: wrapper.colourBox.missing > 0)
  result = initBoxCursor(data, wrapper.colourBox, cursor.boxes)

proc next*(
    cursor: var ColourCursor,
    data: openArray[byte],
    budget: var Budget,
    spec: var ColourSpec,
    done: var bool,
): J2kStatus {.raises: [].} =
  ## Gives the next colour box of the picture, in the file's order. Pass the same `data`
  ## throughout. Costs one unit of work for each box on the way, and no memory.
  ##
  ## Boxes with the methods 1 to 3 are given for every file, others for a JPX file only (T.800
  ## Table I.9 has a reader of JP2 ignore them). A box too short for its fields is passed over.
  ##
  ## - `j2Ok`: `spec` is a colour, or `done` is true and the walk is over.
  ## - `j2CutData`: the data ends inside the box that holds the colours, so there may have been
  ##   more. A colour box that is cut itself is not given.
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
