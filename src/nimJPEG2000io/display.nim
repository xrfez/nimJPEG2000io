## Converts a span of stored JPEG 2000 pixels to packed RGB or straight RGBA.

import ./[jp2, types]

const DisplayUnsupportedFeatures* = {j2fDisplayChannels}
  ## What `planDisplay` refuses: colours or opacity that need more than this conversion.

type
  DisplayForm* = enum
    ## Byte order and number of bytes per converted pixel.
    displayRgb
    displayRgba

  DisplaySample = object
    offset, width: int
    maximum, signBit: int64

  DisplayKernel = enum
    dkGeneral
    dkRgb8
    dkRgb8ToRgba
    dkRgba8
    dkGrey8
    dkRgb16
    dkGrey16

  DisplayPlan* = object ## Layout and colour interpretation fixed once for a picture.
    colours: array[3, DisplaySample]
    opacity: DisplaySample
    storedStride, displayStride: int
    sycc, premultiplied: bool
    kernel: DisplayKernel

func sampleFormat(channel: J2kOutputChannel, stride: int64): DisplaySample =
  if channel.bytes in [1'i64, 2, 4, 8] and channel.depth in 1 .. 38 and
      channel.depth <= 8 * channel.bytes and
      channel.offset in 0 .. stride - channel.bytes:
    let half = 1'i64 shl (channel.depth - 1)
    result = DisplaySample(
      offset: int(channel.offset),
      width: int(channel.bytes),
      maximum: 2 * half - 1,
      signBit: (if channel.signed: half else: 0),
    )

func colourCount(info: J2kInfo, data: openArray[byte]): int =
  if info.colourSpaces.len > 0:
    let space = info.colourSpaces[0]
    case space.kind
    of j2cGrey:
      result = 1
    of j2cSrgb, j2cSycc:
      result = 3
    of j2cIcc:
      case profileColourSpace(data, space.iccProfile)
      of 0x4752_4159'u32: # 'GRAY'
        result = 1
      of 0x5247_4220'u32: # 'RGB '
        result = 3
      else:
        discard
    of j2cUnknown, j2cCmyk, j2cLab:
      discard
  elif info.wrapper == j2wCodestream:
    case info.outputChannels.len
    of 1, 2:
      result = 1
    of 3, 4:
      result = 3
    else:
      discard

func kernelFor(plan: DisplayPlan): DisplayKernel =
  const
    Byte0 = DisplaySample(width: 1, maximum: 255)
    Byte1 = DisplaySample(offset: 1, width: 1, maximum: 255)
    Byte2 = DisplaySample(offset: 2, width: 1, maximum: 255)
    Byte3 = DisplaySample(offset: 3, width: 1, maximum: 255)
    Word0 = DisplaySample(width: 2, maximum: 65535)
    Word1 = DisplaySample(offset: 2, width: 2, maximum: 65535)
    Word2 = DisplaySample(offset: 4, width: 2, maximum: 65535)
  if plan.displayStride == 3 and not plan.sycc:
    case plan.storedStride
    of 1:
      if plan.colours == [Byte0, Byte0, Byte0]:
        result = dkGrey8
    of 2:
      if plan.colours == [Word0, Word0, Word0]:
        result = dkGrey16
    of 3:
      if plan.colours == [Byte0, Byte1, Byte2]:
        result = dkRgb8
    of 6:
      if plan.colours == [Word0, Word1, Word2]:
        result = dkRgb16
    else:
      discard
  elif not plan.sycc and plan.colours == [Byte0, Byte1, Byte2]:
    # The three-byte output was handled above. Only straight RGBA can be copied.
    case plan.storedStride
    of 3:
      if plan.opacity.width == 0:
        result = dkRgb8ToRgba
    of 4:
      if plan.opacity == Byte3 and not plan.premultiplied:
        result = dkRgba8
    else:
      discard

proc planDisplay*(
    info: J2kInfo,
    data: openArray[byte],
    form: DisplayForm,
    plan: var DisplayPlan,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Plans conversion from the stored layout. Pass the original file bytes as `data`
  ## when `info` describes an ICC profile. Other pictures can use an empty view.
  ## RGB and grey profile values are used as stored. On failure, clears `plan` and
  ## names an unsupported layout in `feature`, one of `DisplayUnsupportedFeatures`.
  plan = DisplayPlan()
  feature = j2fDisplayChannels
  let count = colourCount(info, data)
  if count == 0:
    result = j2UnsupportedFeature
  elif info.pixelStride notin 1'i64 .. int64(high(int)):
    feature = j2fUnspecified
    result = j2InvalidRequest
  else:
    var indices = [-1, -1, -1]
    var opacity = -1
    var premultiplied = false
    for channel in info.channels:
      # A colour with no particular association claims nothing (T.800 Table I.17).
      if channel.kind != j2chUnspecified and
          not (channel.kind == j2chColour and channel.association == high(uint16)):
        if channel.index notin 0 ..< info.outputChannels.len:
          return j2UnsupportedFeature
        let index = int(channel.index)
        case channel.kind
        of j2chColour:
          if int(channel.association) notin 1 .. count:
            return j2UnsupportedFeature
          let colour = int(channel.association) - 1
          if indices[colour] notin [-1, index]:
            return j2UnsupportedFeature
          indices[colour] = index
        of j2chOpacity, j2chPremultipliedOpacity:
          let multiplied = channel.kind == j2chPremultipliedOpacity
          if channel.association != 0 or
              (opacity != -1 and (opacity != index or premultiplied != multiplied)):
            return j2UnsupportedFeature
          opacity = index
          premultiplied = multiplied
        of j2chUnspecified:
          discard
    if info.wrapper == j2wCodestream and info.colourSpaces.len == 0 and
        indices == [-1, -1, -1] and opacity == -1:
      indices = [0, 1, 2]
    if count == 1:
      indices = [indices[0], indices[0], indices[0]]
    if -1 in indices:
      result = j2UnsupportedFeature
    else:
      var made = DisplayPlan(
        storedStride: int(info.pixelStride),
        displayStride: 3 + ord(form == displayRgba),
        sycc: info.colourSpaces.len > 0 and info.colourSpaces[0].kind == j2cSycc,
        premultiplied: form == displayRgba and premultiplied,
      )
      for i, index in indices:
        made.colours[i] = sampleFormat(info.outputChannels[index], info.pixelStride)
        if made.colours[i].width == 0:
          return j2UnsupportedFeature
      if form == displayRgba and opacity != -1:
        made.opacity = sampleFormat(info.outputChannels[opacity], info.pixelStride)
        if made.opacity.width == 0:
          return j2UnsupportedFeature
      made.kernel = kernelFor(made)
      plan = made
      feature = j2fUnspecified
      result = j2Ok

func directRgb*(plan: DisplayPlan): bool {.raises: [].} =
  ## Whether the stored bytes already are the requested RGB, as nothing would change them. The
  ## values of an RGB profile are taken as they are.
  plan.kernel == dkRgb8

func code(src: openArray[byte], pixel: int, s: DisplaySample): int64 {.inline.} =
  let at = pixel + s.offset
  var word = 0'i64
  for i in 0 ..< s.width:
    word = word or (int64(src[at + i]) shl (8 * i))
  # Flipping the sign bit adds the signed bias after discarding sign extension.
  (word and s.maximum) xor s.signBit

func scaled(code, maximum: int64): byte {.inline.} =
  byte((code * 255 + maximum div 2) div maximum)

func clipRounded(value: float64): byte {.inline.} =
  byte(int(clamp(value, 0.0, 255.0) + 0.5))

func ycc(
    src: openArray[byte], pixel: int, colours: array[3, DisplaySample]
): array[3, float64] {.inline.} =
  # T.800 I.5.3.3 and IEC 61966-2-1 Amd. 1. Work in 8-bit units without rounding
  # any input. Chroma has zero at mid-code for both signed and unsigned storage.
  let
    y = float64(code(src, pixel, colours[0])) * (255.0 / float64(colours[0].maximum))
    cb =
      float64(code(src, pixel, colours[1]) - (colours[1].maximum div 2 + 1)) *
      (255.0 / float64(colours[1].maximum))
    cr =
      float64(code(src, pixel, colours[2]) - (colours[2].maximum div 2 + 1)) *
      (255.0 / float64(colours[2].maximum))
  [
    y + 1.402 * cr,
    y - (0.114 * 1.772 / 0.587) * cb - (0.299 * 1.402 / 0.587) * cr,
    y + 1.772 * cb,
  ]

func product(a, b: uint64): tuple[upper, lower: uint64] {.inline.} =
  # Products here are at most 85 bits. Keep the lower limb in base 2^32.
  const Mask = 0xFFFF_FFFF'u64
  let lowProduct = (a and Mask) * (b and Mask)
  let upper =
    ((a shr 32) * (b shr 32) shl 32) + (a shr 32) * (b and Mask) +
    (a and Mask) * (b shr 32) + (lowProduct shr 32)
  (upper, lowProduct and Mask)

func unpremultiply(code, maximum, opacity, opacityMax: int64): byte {.inline.} =
  # Once the approximate quotient places the result within one integer, compare
  # to its half step exactly. The products of 38-bit ranges do not fit in int64.
  let numerator = uint64(code * 255)
  let guess = uint64(
    clamp(
      float64(numerator) * float64(opacityMax) / (float64(maximum) * float64(opacity)),
      0.0,
      254.0,
    )
  )
  let up =
    product(2 * numerator, uint64(opacityMax)) >=
    product((2 * guess + 1) * uint64(maximum), uint64(opacity))
  byte(guess + uint64(up))

proc convertPixels(
    plan: DisplayPlan, src: openArray[byte], dst: var openArray[byte], count: int
) =
  var at, outAt: int
  for _ in 0 ..< count:
    let alpha =
      if plan.opacity.width != 0:
        code(src, at, plan.opacity)
      else:
        0'i64
    if plan.sycc:
      let colour = ycc(src, at, plan.colours)
      let factor =
        if not plan.premultiplied:
          1.0
        elif alpha == 0:
          0.0
        else:
          float64(plan.opacity.maximum) / float64(alpha)
      for c in 0 .. 2:
        dst[outAt + c] = clipRounded(colour[c] * factor)
    elif plan.premultiplied:
      for c in 0 .. 2:
        let s = plan.colours[c]
        dst[outAt + c] =
          if alpha == 0:
            0'u8
          else:
            unpremultiply(code(src, at, s), s.maximum, alpha, plan.opacity.maximum)
    else:
      for c in 0 .. 2:
        let s = plan.colours[c]
        dst[outAt + c] = scaled(code(src, at, s), s.maximum)
    if plan.displayStride == 4:
      dst[outAt + 3] =
        if plan.opacity.width == 0:
          255'u8
        else:
          scaled(alpha, plan.opacity.maximum)
    at += plan.storedStride
    outAt += plan.displayStride

proc convertPacked(
    src: openArray[byte],
    dst: var openArray[byte],
    count: int,
    kernel: static DisplayKernel,
) =
  # The planner fixes the channel offsets and convertDisplay proves both extents.
  {.push boundChecks: off, overflowChecks: off.}
  when kernel == dkRgb8:
    for i in 0 ..< 3 * count:
      dst[i] = src[i]
  elif kernel == dkRgb8ToRgba:
    for i in 0 ..< count:
      dst[4 * i] = src[3 * i]
      dst[4 * i + 1] = src[3 * i + 1]
      dst[4 * i + 2] = src[3 * i + 2]
      dst[4 * i + 3] = 255
  elif kernel == dkRgba8:
    for i in 0 ..< 4 * count:
      dst[i] = src[i]
  elif kernel == dkRgb16:
    for i in 0 ..< 3 * count:
      let word = int(src[2 * i]) + 256 * int(src[2 * i + 1])
      dst[i] = byte((word + 128) div 257)
  else:
    for i in 0 ..< count:
      let grey =
        when kernel == dkGrey8:
          src[i]
        else:
          let word = int(src[2 * i]) + 256 * int(src[2 * i + 1])
          byte((word + 128) div 257)
      dst[3 * i] = grey
      dst[3 * i + 1] = grey
      dst[3 * i + 2] = grey
  {.pop.}

proc convertDisplay*(
    plan: DisplayPlan, src: openArray[byte], dst: var openArray[byte], count: int
): J2kStatus {.raises: [].} =
  ## Converts `count` pixels starting at the first byte of each view. The views may start
  ## inside their rows and must not overlap. A short input or invalid plan or count gives
  ## `j2InvalidRequest`. A short output gives `j2BufferTooSmall`. Neither writes to `dst`.
  if count < 0 or plan.displayStride == 0:
    result = j2InvalidRequest
  elif count > src.len div plan.storedStride:
    result = j2InvalidRequest
  elif count > dst.len div plan.displayStride:
    result = j2BufferTooSmall
  else:
    case plan.kernel
    of dkGeneral:
      convertPixels(plan, src, dst, count)
    of dkRgb8:
      convertPacked(src, dst, count, dkRgb8)
    of dkRgb8ToRgba:
      convertPacked(src, dst, count, dkRgb8ToRgba)
    of dkRgba8:
      convertPacked(src, dst, count, dkRgba8)
    of dkGrey8:
      convertPacked(src, dst, count, dkGrey8)
    of dkRgb16:
      convertPacked(src, dst, count, dkRgb16)
    of dkGrey16:
      convertPacked(src, dst, count, dkGrey16)
    result = j2Ok
