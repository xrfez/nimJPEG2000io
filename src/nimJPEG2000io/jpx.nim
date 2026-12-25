## Judges the header boxes that a JPX file has beside jp2h: whether the picture that every
## reader of JPX has to show, the first layer made of the first codestream (T.801 M.9.2), can
## be given as a JP2 file's is, and which of their boxes stand in place of jp2h's.

import ./[boxes, budget, source, types]

const
  JpxUnsupportedFeatures* = {j2fJpx}
    ## What a file that names JPX and not JP2 is refused as when its first picture is not such
    ## a plain one. `unwrap` tells it by `j2UnsupportedFeature` with the form `j2wJpx`.

  # Types of the boxes that a header box may hold (T.800 Table I.2 and T.801 Table M.13).
  ImageHeaderBox* = 0x6968_6472'u32 ## 'ihdr'
  BitDepthsBox* = 0x6270_6363'u32 ## 'bpcc'
  ColourBox* = 0x636F_6C72'u32 ## 'colr'
  PaletteBox* = 0x7063_6C72'u32 ## 'pclr'
  ComponentMapBox* = 0x636D_6170'u32 ## 'cmap'
  ChannelDefinitionsBox* = 0x6364_6566'u32 ## 'cdef'
  ResolutionBox* = 0x7265_7320'u32 ## 'res '
  PixelFormatBox* = 0x7078_666D'u32 ## 'pxfm', which jp2h may hold too (T.801 M.11.7.8).
  ColourGroupBox* = 0x6367_7270'u32 ## 'cgrp'
  OpacityBox* = 0x6F70_6374'u32 ## 'opct'
  RegistrationBox = 0x6372_6567'u32 # 'creg'
  CrossReferenceBox* = 0x6372_6566'u32 ## 'cref'
  # And of the header boxes that stand beside jp2h.
  StreamHeaderBox* = 0x6A70_6368'u32 ## 'jpch'
  LayerHeaderBox* = 0x6A70_6C68'u32 ## 'jplh'

  LastOpacity* = 0'u8
    ## The type of an opct box (T.801 Table M.33) that makes the last channel opacity.
  LastPremultipliedOpacity* = 1'u8 ## And the one that makes it premultiplied opacity.

  GridLen = 4 # Of creg: XS and YS (T.801 Table M.35).
  RegistrationLen = 6 # For each codestream: its number, its scale and its offset.
  KindLen = 4 # A box type, which cref begins with.
  FormatLen = 4 # Of pxfm for each channel: its number and its format.
  IntegerFormat = 0'u16 # T.801 Table M.35bis.

func setsChannels*(kind: uint32): bool =
  ## Whether a box of this type says which channels the picture has, and what they hold.
  kind in [PaletteBox, ComponentMapBox, ChannelDefinitionsBox, OpacityBox]

func setsLook(kind: uint32): bool =
  kind.setsChannels or kind in [ColourGroupBox, ColourBox]

func replaces*(kind, header: uint32): bool =
  ## Whether a box of this type, in a header box of type `header` (jpch or jplh), stands in
  ## place of what jp2h says of the same (T.801 M.5.2.1, M.11.6 and M.11.7).
  if header == StreamHeaderBox:
    kind in [ImageHeaderBox, BitDepthsBox, PaletteBox, ComponentMapBox]
  else:
    kind in [ColourGroupBox, ChannelDefinitionsBox, OpacityBox, ResolutionBox]

func referredKind*(data: openArray[byte], content: Span): uint32 =
  ## The type of the box that a cref box stands for (T.801 M.11.4), or 0 if `content`, which
  ## may be cut, is too short to tell.
  result = 0
  var reader: Cursor
  if initCursor(data, content.offset, content.len, reader) == j2Ok:
    discard reader.readU32(data, result) # A short one leaves 0.

func ofShortBox*(status: J2kStatus, box: Box): J2kStatus =
  ## The status of a box that may be too short for its fields. One that runs to the end of the
  ## file is cut then: nothing says that the file holds all of it.
  if status == j2BadBox and box.toEnd: j2CutData else: status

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
  ## Judges the type of the box that a cref box stands for. That box is not looked up, so
  ## one that could change the picture counts as one that does.
  if content.len < KindLen:
    result = j2BadBox
  else:
    result = j2Ok
    let kind = data.referredKind(content)
    if kind.setsLook or kind in [ImageHeaderBox, RegistrationBox, PixelFormatBox]:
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

proc readOpacity*(
    data: openArray[byte], content: Span, plain: var bool
): J2kStatus {.raises: [].} =
  ## Reads the type of a whole opct box (T.801 M.11.7.6). Opacity by a channel is told with the
  ## channels. A chroma key, which makes one colour transparent, sets `plain` to false, and so
  ## does a type that is not defined. A box without a type is `j2BadBox`.
  var reader: Cursor
  var kind = 0'u8
  discard initCursor(data, content.offset, content.len, reader)
  result = reader.readU8(data, kind)
  if result == j2CutData:
    result = j2BadBox
  else:
    plain = plain and kind in [LastOpacity, LastPremultipliedOpacity]

proc judge*(
    data: openArray[byte], box: Box, budget: var Budget, plain: var bool
): J2kStatus {.raises: [].} =
  ## Judges a box of the first jplh or jpch that does not stand in place of one of jp2h's. Sets
  ## `plain` to false if it makes the first picture one that a JP2 file could not hold, and
  ## otherwise leaves it as it is:
  ##
  ## - colours, a palette, a component mapping, channel definitions or opacity in the header
  ##   that is not the place for them (T.801 M.11.6 and M.11.7), whole or cut;
  ## - a layer that is not made of the first codestream alone;
  ## - samples that are not integers;
  ## - a cross-reference that stands for a box that could change the picture.
  ##
  ## Costs one unit of work for each channel of a pixel format box.
  ##
  ## - `j2Ok`: judged. A box that is cut is passed over if nothing in it could have made the
  ##   picture another: it is not a creg or pxfm box, and not a cref box whose type is lost.
  ## - `j2CutData`: the end of the file cuts a box that could, or one that runs to the end of
  ##   the file is too short for its fields.
  ## - `j2BadBox`: too short for its fields.
  ## - `j2LimitReached`: `budget` refuses the channels.
  result = j2Ok
  if box.kind.setsLook:
    plain = false
  elif box.missing > 0 and box.kind in [RegistrationBox, PixelFormatBox]:
    result = j2CutData
  elif box.missing == 0 or box.kind == CrossReferenceBox:
    case box.kind
    of RegistrationBox:
      result = readRegistration(data, box.content, plain)
    of CrossReferenceBox:
      result = readCrossReference(data, box.content, plain)
    of PixelFormatBox:
      result = readPixelFormats(data, box.content, budget, plain)
    else:
      discard
        # A label, metadata, or what the other header or the codestream says itself.
    if result == j2BadBox and box.missing > 0:
      result = j2CutData
    else:
      result = result.ofShortBox(box)
