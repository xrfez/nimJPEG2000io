## Judges the header boxes that a JPX file has beside jp2h: whether the picture that every
## reader of JPX has to show, the first layer made of the first codestream (T.801 M.9.2), is
## the one that jp2h describes.

import ./[boxes, budget, source, types]

const
  JpxUnsupportedFeatures* = {j2fJpx}
    ## What a file that names JPX and not JP2 is refused as when its first picture is not such
    ## a plain one. `unwrap` tells it by `j2UnsupportedFeature` with the form `j2wJpx`.
  Jpeg2000Compression* = 7'u8
    ## The compression type of an image header (T.801 Table M.19).

  # Types of the boxes that a header box may hold (T.800 Table I.2 and T.801 Table M.13).
  ImageHeaderBox* = 0x6968_6472'u32 ## 'ihdr'
  BitDepthsBox* = 0x6270_6363'u32 ## 'bpcc'
  ColourBox* = 0x636F_6C72'u32 ## 'colr'
  PaletteBox* = 0x7063_6C72'u32 ## 'pclr'
  ComponentMapBox* = 0x636D_6170'u32 ## 'cmap'
  ChannelDefinitionsBox* = 0x6364_6566'u32 ## 'cdef'
  ResolutionBox* = 0x7265_7320'u32 ## 'res '
  PixelFormatBox* = 0x7078_666D'u32 ## 'pxfm', which jp2h may hold too (T.801 M.11.7.8).
  ColourGroupBox = 0x6367_7270'u32 # 'cgrp'
  OpacityBox = 0x6F70_6374'u32 # 'opct'
  RegistrationBox = 0x6372_6567'u32 # 'creg'
  CrossReferenceBox = 0x6372_6566'u32 # 'cref'

  ImageHeaderLen* = 14 ## Bytes of the content of ihdr (T.800 I.5.3.1).
  CompressionAt = 11 # Of a byte in the content of ihdr, after HEIGHT, WIDTH, NC and BPC.
  GridLen = 4 # Of creg: XS and YS (T.801 Table M.35).
  RegistrationLen = 6 # For each codestream: its number, its scale and its offset.
  FormatLen = 4 # Of pxfm for each channel: its number and its format.
  IntegerFormat = 0'u16 # T.801 Table M.35bis.

func setsLook(kind: uint32): bool =
  ## Whether a box of this type replaces colours or channels that jp2h gives.
  kind in [
    ColourGroupBox, ColourBox, PaletteBox, ComponentMapBox, ChannelDefinitionsBox,
    OpacityBox,
  ]

proc readRegistration(
    data: openArray[byte], content: Span, plain: var bool
): J2kStatus {.raises: [].} =
  ## Reads a whole creg box: the layer must be made of codestream 0 alone. Its scale and
  ## offset only place it on the layer's grid.
  let listed = content.len - GridLen
  if listed < RegistrationLen or listed mod RegistrationLen != 0:
    result = j2BadBox
  else:
    var reader: Cursor
    var number = 0'u16
    discard initCursor(data, content.offset + GridLen, listed, reader)
    result = reader.readU16(data, number)
    plain = plain and listed == RegistrationLen and number == 0

proc readCrossReference(
    data: openArray[byte], content: Span, plain: var bool
): J2kStatus {.raises: [].} =
  ## Reads the type of the box that a whole cref box stands for (T.801 M.11.4). That box is
  ## not looked up, so one that could change the picture counts as one that does.
  var reader: Cursor
  var kind = 0'u32
  discard initCursor(data, content.offset, content.len, reader)
  result = reader.readU32(data, kind)
  if result == j2CutData:
    result = j2BadBox
  elif kind.setsLook or kind in [ImageHeaderBox, RegistrationBox, PixelFormatBox]:
    plain = false

proc readPixelFormats*(
    data: openArray[byte], content: Span, budget: var Budget, plain: var bool
): J2kStatus {.raises: [].} =
  ## Reads the content of a whole pxfm box (T.801 M.11.7.8), for one unit of work a channel.
  ## Sets `plain` to false if the samples of any channel are not the integers they seem.
  ## A box too short for its channels is `j2BadBox`.
  var reader: Cursor
  var channels = 0'u16
  discard initCursor(data, content.offset, content.len, reader)
  result = reader.readU16(data, channels)
  if result == j2CutData or reader.remaining < int64(channels) * FormatLen:
    result = j2BadBox
  else:
    result = budget.charge(costWork, int64(channels))
    if result == j2Ok:
      for _ in 0 ..< int(channels):
        var channel, format = 0'u16
        # They lie within the content.
        discard reader.readU16(data, channel)
        discard reader.readU16(data, format)
        plain = plain and format == IntegerFormat

proc readCompression(
    data: openArray[byte], content: Span, plain: var bool
): J2kStatus {.raises: [].} =
  ## Reads a whole ihdr box.
  if content.len != ImageHeaderLen:
    result = j2BadBox
  else:
    result = j2Ok
    plain = plain and data[int(content.offset) + CompressionAt] == Jpeg2000Compression

proc judge(
    data: openArray[byte], box: Box, budget: var Budget, plain: var bool
): J2kStatus {.raises: [].} =
  ## Takes one box of a header box into account. A cut one counts by its type alone, and one
  ## that runs to the end of the file is cut when it is too short.
  result = j2Ok
  if box.kind.setsLook:
    plain = false
  elif box.missing == 0:
    case box.kind
    of RegistrationBox:
      result = readRegistration(data, box.content, plain)
    of CrossReferenceBox:
      result = readCrossReference(data, box.content, plain)
    of PixelFormatBox:
      result = readPixelFormats(data, box.content, budget, plain)
    of ImageHeaderBox:
      result = readCompression(data, box.content, plain)
    else:
      discard # A label, metadata, a resolution, or what the codestream says itself.
    if result == j2BadBox and box.toEnd:
      result = j2CutData # Nothing says that the file holds all of it.

proc readOwnHeader*(
    data: openArray[byte], header: Box, budget: var Budget, plain: var bool
): J2kStatus {.raises: [].} =
  ## Reads the header box of the first layer (jplh) or of the first codestream (jpch). Sets
  ## `plain` to false if it makes the first picture another one than jp2h and the first
  ## codestream give, and otherwise leaves it as it is:
  ##
  ## - colours, a palette, a component mapping, channel definitions or opacity of its own;
  ## - a layer that is not made of the first codestream alone;
  ## - samples that are not integers, or another compression than JPEG 2000;
  ## - a cross-reference that stands for a box of one of these sorts.
  ##
  ## Costs one unit of work a box, and one for each channel of a pixel format box.
  ##
  ## - `j2Ok`: read.
  ## - `j2CutData`: the data ends inside it. What it holds before the cut was read.
  ## - `j2BadBox`: the length of a box in it is not legal, or too short for its fields.
  ## - `j2LimitReached`: `budget` refuses a box.
  var
    cursor: BoxCursor
    box: Box
    done = false
  result = initBoxCursor(data, header, cursor)
  while result == j2Ok and not done:
    result = cursor.next(data, budget, box, done)
    if result in {j2Ok, j2CutData} and not done:
      let status = judge(data, box, budget, plain)
      if status != j2Ok:
        result = status
  if result == j2Ok and header.missing > 0:
    result = j2CutData # Right behind one of its boxes, or before the first.
