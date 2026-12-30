## Leaving the checked conversion as a no-op fails testScaling. Dropping the input or output
## size checks fails testSpans. Ignoring association, sign, chroma centring, or opacity fails
## testLayouts, testScaling, testSycc, or testOpacity respectively. testRefusals exercises
## ambiguous channel meanings and layouts. testFixtures converts decoded interleaved rows.
## Rejecting association 65535 fails testLayouts. Changing 1.402 to 1.403 or rounding
## sYCC colours before undoing premultiplication fails testSycc.
## Defaulting the file bytes fails the static check. Copying an unnamed fourth byte
## or writing alpha 254 fails testLayouts. Assuming the wrong stored stride or
## copying premultiplied RGB fails testOpacity. So does copying a fourth byte of fewer than
## 8 bits as it is: opacity 1 of 1 bit is 255. Skipping the final RGBA byte fails
## testSpans. Treating packed sYCC as RGB fails testSycc. Ignoring the ICC profile
## length or signature offset fails testIcc.
## Treating CMYK as having three display colours fails testRefusals on the three-channel layout.

import std/[assertions, math, os, strutils]
import nimJPEG2000io
import nimJPEG2000io/display

const Canary = 0xA5'u8

static:
  var plan: DisplayPlan
  var feature: J2kFeature
  doAssert not compiles(
    planDisplay(info = J2kInfo(), form = displayRgb, plan = plan, feature = feature)
  ), "planDisplay must require the file bytes"

func channel(index, association: int, kind = j2chColour): J2kChannel =
  J2kChannel(index: index, kind: kind, association: uint16(association))

func layout(depths: openArray[int], signs: set[uint8] = {}, kind = j2cGrey): J2kInfo =
  result.wrapper = j2wJp2
  result.colourSpaces = @[J2kColourSpace(kind: kind)]
  for i, depth in depths:
    let width =
      if depth <= 8:
        1
      elif depth <= 16:
        2
      elif depth <= 32:
        4
      else:
        8
    result.outputChannels.add J2kOutputChannel(
      depth: depth, signed: uint8(i) in signs, bytes: width, offset: result.pixelStride
    )
    result.pixelStride += width
    result.channels.add channel(i, i + 1)

func maxSample(depth: int): int64 =
  (1'i64 shl depth) - 1

proc appendSample(dst: var seq[byte], value: int64, width: int) =
  for k in 0 ..< width:
    dst.add byte((value shr (8 * k)) and 255)

func rounded(value: float64): byte =
  byte(floor(clamp(value, 0.0, 255.0) + 0.5))

func scaled(code: int64, depth: int): byte =
  let top = maxSample(depth)
  if depth <= 24:
    result = rounded(float64(code) / float64(top) * 255.0)
  else:
    let numerator = code * 255
    let fraction = numerator mod top
    result = byte(numerator div top + ord(fraction * 2 > top))

proc convert(
    info: J2kInfo,
    form: DisplayForm,
    src: openArray[byte],
    count: int,
    data: openArray[byte] = [],
): seq[byte] =
  var plan: DisplayPlan
  var feature: J2kFeature
  let status = planDisplay(info, data, form, plan, feature)
  doAssert status == j2Ok,
    "Picture was refused: " & describe(J2kResult(status: status, feature: feature))
  doAssert feature == j2fUnspecified
  result = newSeq[byte](count * (3 + ord(form == displayRgba)))
  doAssert convertDisplay(plan, src, result, count) == j2Ok

proc testScaling() =
  for depth in [1, 2, 7, 8, 10, 12, 16, 17, 24, 31, 32, 38]:
    let top = maxSample(depth)
    var codes: seq[int64] = @[]
    if depth <= 12:
      for code in 0 .. top:
        codes.add code
    else:
      codes = @[0'i64, 1, top div 2, top div 2 + 1, top - 1, top]
      for step in 1 .. 255:
        let below = (2 * step - 1) * top div 510
        codes.add below
        codes.add below + 1
    for signed in [false, true]:
      let info = layout([depth], (if signed: {0'u8} else: {}))
      var src: seq[byte] = @[]
      for code in codes:
        src.appendSample(
          code - (if signed: (top + 1) div 2 else: 0), int(info.pixelStride)
        )
      let got = convert(info, displayRgb, src, codes.len)
      for i, code in codes:
        let expected = scaled(code, depth)
        doAssert got.toOpenArray(3 * i, 3 * i + 2) == [expected, expected, expected],
          "Grey scale at " & $depth & " bits, signed " & $signed & ", code " & $code

proc testLayouts() =
  var bgr = layout([8, 8, 8], kind = j2cSrgb)
  bgr.channels = @[channel(2, 1), channel(0, 3), channel(1, 2)]
  doAssert convert(bgr, displayRgba, [30'u8, 20, 10], 1) == @[10'u8, 20, 30, 255],
    "RGB comes from associations"
  var wideBgr = layout([16, 16, 16], kind = j2cSrgb)
  wideBgr.channels = bgr.channels
  doAssert convert(wideBgr, displayRgb, [0xFF'u8, 0, 1, 200, 128, 3], 1) ==
    @[3'u8, 199, 1], "RGB16 also follows associations and little-endian order"
  bgr.channels.add channel(2, 1)
  doAssert convert(bgr, displayRgb, [30'u8, 20, 10], 1) == @[10'u8, 20, 30]
  bgr.channels.add channel(0, 65535)
  for form in DisplayForm:
    let expected =
      if form == displayRgb:
        @[10'u8, 20, 30]
      else:
        @[10'u8, 20, 30, 255]
    doAssert convert(bgr, form, [30'u8, 20, 10], 1) == expected,
      "A colour definition without an association claims no colour"
  for count in 1 .. 4:
    var bare = layout([8, 8, 8, 8].toOpenArray(0, count - 1))
    bare.wrapper = j2wCodestream
    bare.colourSpaces.setLen(0)
    for c in bare.channels.mitems:
      c.kind = j2chUnspecified
      c.association = high(uint16)
    let expected =
      if count < 3:
        @[7'u8, 7, 7, 255]
      else:
        @[7'u8, 8, 9, 255]
    doAssert convert(bare, displayRgba, [7'u8, 8, 9, 10], 1) == expected,
      "Only bare codestreams use unnamed channels, without inferred opacity"

proc testOpacity() =
  var binary = layout([8, 8, 8, 1], kind = j2cSrgb)
  binary.channels[3] = channel(3, 0, j2chOpacity)
  doAssert convert(binary, displayRgba, [10'u8, 20, 30, 1], 1) == @[10'u8, 20, 30, 255],
    "One-bit opacity scales to the full byte"
  var padded = layout([8, 8, 8, 8], kind = j2cSrgb)
  padded.channels.setLen(3)
  doAssert convert(padded, displayRgba, [10'u8, 20, 30, 40], 1) == @[10'u8, 20, 30, 255],
    "An unnamed fourth byte does not supply opacity"
  padded.channels.add channel(3, 0, j2chPremultipliedOpacity)
  doAssert convert(padded, displayRgba, [10'u8, 20, 30, 40], 1) == @[
    64'u8, 128, 191, 40
  ], "Packed premultiplied colours still need straightening"
  padded.channels.setLen(3)
  padded.pixelStride = 5
  let pixels = [10'u8, 20, 30, 40, 50, 60, 70, 80, 90, 100]
  doAssert convert(padded, displayRgba, pixels, 2) ==
    @[10'u8, 20, 30, 255, 60, 70, 80, 255], "RGB advances by the stored stride"
  padded.channels.add channel(3, 0, j2chOpacity)
  doAssert convert(padded, displayRgba, pixels, 2) ==
    @[10'u8, 20, 30, 40, 60, 70, 80, 90], "RGBA advances by the stored stride"
  # A 16-bit alpha comes before B of 24 bits, G of 38 bits and signed R of 10 bits.
  var info = layout([16, 24, 38, 10], {3'u8}, j2cSrgb)
  info.channels =
    @[channel(0, 0, j2chOpacity), channel(1, 3), channel(2, 2), channel(3, 1)]
  var src: seq[byte] = @[]
  var stored, straight, premult: seq[byte] = @[]
  for alpha in [0'i64, 1, 127, 16448, 32768, 65535]:
    src.appendSample(alpha, 2)
    let codes = [1'i64, 0x1FAB23FF0'i64, 257'i64]
    for i, depth in [24, 38, 10]:
      let bias = if depth == 10: 512 else: 0
      src.appendSample(codes[i] - bias, int(info.outputChannels[i + 1].bytes))
    for i in countdown(2, 0):
      let depth = [24, 38, 10][i]
      let sample = scaled(codes[i], depth)
      stored.add sample
      straight.add sample
      premult.add(
        if alpha == 0:
          0'u8
        else:
          rounded(float64(codes[i] * 65535) / float64(maxSample(depth) * alpha) * 255)
      )
    straight.add scaled(alpha, 16)
    premult.add scaled(alpha, 16)
  let count = straight.len div 4
  doAssert convert(info, displayRgba, src, count) == straight,
    "Straight opacity is passed through"
  info.channels[0].kind = j2chPremultipliedOpacity
  doAssert convert(info, displayRgb, src, count) == stored,
    "RGB keeps premultiplied colours"
  doAssert convert(info, displayRgba, src, count) == premult,
    "RGBA undoes premultiplication"
  var deep = layout([38, 38])
  deep.channels[1] = channel(1, 0, j2chPremultipliedOpacity)
  const Alpha = (1'i64 shl 38) - 2
  src.setLen(0)
  for code in [Alpha div 2 - 1, Alpha div 2, Alpha div 2 + 1]:
    src.appendSample(code, 8)
    src.appendSample(Alpha, 8)
  doAssert convert(deep, displayRgba, src, 3) ==
    @[127'u8, 127, 127, 255, 128, 128, 128, 255, 128, 128, 128, 255],
    "Wide premultiplied values round once, including ties"

func syccReference(y, cb, cr: float64): array[3, byte] =
  let r = y + cr * (2 - 2 * 0.299)
  let b = y + cb * (2 - 2 * 0.114)
  let g = (y - 0.299 * r - 0.114 * b) / 0.587
  [rounded(r), rounded(g), rounded(b)]

proc testSycc() =
  const Denominator = 587_000
  let info = layout([8, 8, 8], kind = j2cSycc)
  doAssert convert(info, displayRgba, [2'u8, 129, 129], 1) == @[3'u8, 1, 4, 255],
    "Packed sYCC still needs colour conversion"
  var
    src: seq[byte] = @[]
    originals, expected: seq[array[3, byte]] = @[]
    ties: seq[set[range[0 .. 2]]] = @[]
  for i in 0 .. 51:
    for j in 0 .. 51:
      for k in 0 .. 51:
        let r = float64(i * 5)
        let g = float64(j * 5)
        let b = float64(k * 5)
        let y = 0.299 * r + 0.587 * g + 0.114 * b
        let y8 = rounded(y)
        let cb = rounded(128 + (b - y) / (2 - 2 * 0.114))
        let cr = rounded(128 + (r - y) / (2 - 2 * 0.299))
        src.add [y8, cb, cr]
        originals.add [byte(r), byte(g), byte(b)]
        # Compute the inverse as exact fractions to identify exact half steps.
        let red = 1000 * int(y8) + 1402 * (int(cr) - 128)
        let blue = 1000 * int(y8) + 1772 * (int(cb) - 128)
        let green = 1_000_000 * int(y8) - 299 * red - 114 * blue
        var inverse: array[3, byte]
        var halves: set[range[0 .. 2]]
        for c, numerator in [587 * red, green, 587 * blue]:
          let clipped = clamp(numerator, 0, 255 * Denominator)
          inverse[c] = byte((clipped + Denominator div 2) div Denominator)
          if clipped mod Denominator == Denominator div 2:
            halves.incl c
        expected.add inverse
        ties.add halves
  let got = convert(info, displayRgb, src, originals.len)
  for i, pixel in originals:
    for c in 0 .. 2:
      let value = got[3 * i + c]
      doAssert value == expected[i][c] or
        (c in ties[i] and int(value) + 1 == int(expected[i][c])),
        "sYCC cube disagrees with inverse"
      doAssert abs(int(value) - int(pixel[c])) <= 1,
        "sYCC cube exceeds round trip tolerance"
      if pixel[0] == pixel[1] and pixel[1] == pixel[2]:
        doAssert value == pixel[c], "Neutral sYCC stays grey"

  let mixed = layout([12, 17, 38], {0'u8, 1}, j2cSycc)
  for (y, cb, cr) in [
    (123'i64, -5252'i64, -0x18_1234_5678'i64),
    (-1292'i64, 3821'i64, 0x08_7654_3210'i64),
    (373'i64, 0'i64, 0'i64),
  ]:
    var pixel: seq[byte] = @[]
    pixel.appendSample(y, 2)
    pixel.appendSample(cb, 4)
    pixel.appendSample(cr + (1'i64 shl 37), 8)
    let expected = syccReference(
      float64(y + 2048) * 255 / 4095,
      float64(cb) * 255 / 131071,
      float64(cr) * 255 / float64(maxSample(38)),
    )
    doAssert convert(mixed, displayRgb, pixel, 1) == @expected,
      "sYCC uses chroma signs and individual depths before rounding"

  var opacity = layout([8, 8, 8, 8], kind = j2cSycc)
  opacity.channels[3] = channel(3, 0, j2chPremultipliedOpacity)
  let srcWithAlpha = [40'u8, 128, 128, 0, 40, 128, 128, 100]
  doAssert convert(opacity, displayRgb, srcWithAlpha, 2) == @[40'u8, 40, 40, 40, 40, 40]
  doAssert convert(opacity, displayRgba, srcWithAlpha, 2) ==
    @[0'u8, 0, 0, 0, 102, 102, 102, 100], "RGBA undoes sYCC premultiplication"
  doAssert convert(opacity, displayRgba, [2'u8, 129, 129, 8], 1) == @[
    108'u8, 30, 120, 8
  ], "sYCC rounds the colours after dividing by opacity"

proc testSpans() =
  var straightRgba = layout([8, 8, 8, 8], kind = j2cSrgb)
  straightRgba.channels[3] = channel(3, 0, j2chOpacity)
  for info in [
    layout([8]),
    layout([16]),
    layout([8, 8, 8], kind = j2cSrgb),
    layout([16, 16, 16], kind = j2cSrgb),
    straightRgba,
  ]:
    let stride = int(info.pixelStride)
    for form in DisplayForm:
      let outStride = 3 + ord(form == displayRgba)
      var plan: DisplayPlan
      var feature: J2kFeature
      doAssert planDisplay(info, [], form, plan, feature) == j2Ok
      for count in [0, 1, 2, 63, 64, 65]:
        var src = newSeq[byte]((count + 2) * stride)
        var dst = newSeq[byte]((count + 2) * outStride)
        var want = newSeq[byte](dst.len)
        for i in 0 ..< dst.len:
          dst[i] = Canary
          want[i] = Canary
        for x in 1 .. count:
          for c, ch in info.outputChannels:
            let at = x * stride + int(ch.offset)
            let word = (x * 1701 + c * 119) mod (1 shl int(ch.depth))
            src[at] = byte(word and 255)
            if ch.bytes == 2:
              src[at + 1] = byte(word shr 8)
            let value = scaled(word, int(ch.depth))
            if info.outputChannels.len == 1:
              for k in 0 .. 2:
                want[x * outStride + k] = value
            elif c < outStride:
              want[x * outStride + c] = value
          if outStride == 4 and info.outputChannels.len < 4:
            want[x * outStride + 3] = 255
        doAssert convertDisplay(
          plan,
          src.toOpenArray(stride, src.high),
          dst.toOpenArray(outStride, dst.high),
          count,
        ) == j2Ok
        doAssert dst == want, "Only pixels in the requested part of the row are written"

      var dst = [Canary, Canary, Canary, Canary]
      let src = newSeq[byte](2 * stride)
      doAssert convertDisplay(plan, src, dst, -1) == j2InvalidRequest, "Negative count"
      doAssert convertDisplay(plan, src.toOpenArray(0, stride - 2), dst, 1) ==
        j2InvalidRequest, "A short input is rejected before reading"
      doAssert convertDisplay(plan, src, dst.toOpenArray(0, outStride - 2), 1) ==
        j2BufferTooSmall, "A short output is rejected before writing"
      doAssert dst == [Canary, Canary, Canary, Canary],
        "Refused rows leave the output alone"
  var dst: seq[byte] = @[]
  doAssert convertDisplay(DisplayPlan(), [], dst, 0) == j2InvalidRequest, "Missing plan"
  var plan: DisplayPlan
  var feature: J2kFeature
  doAssert planDisplay(layout([8]), [], displayRgb, plan, feature) == j2Ok
  doAssert convertDisplay(plan, [], dst, 0) == j2Ok

proc testRefusals() =
  var plan: DisplayPlan
  var feature: J2kFeature
  proc refused(info: J2kInfo, message: string, data: openArray[byte] = []) =
    for form in DisplayForm:
      doAssert planDisplay(layout([8]), [], form, plan, feature) == j2Ok
      doAssert planDisplay(info, data, form, plan, feature) == j2UnsupportedFeature,
        message
      doAssert feature == j2fDisplayChannels and feature in DisplayUnsupportedFeatures
      doAssert describe(J2kResult(status: j2UnsupportedFeature, feature: feature)) ==
        "This decoder does not support this colour or opacity layout for RGB or RGBA output."
      var dst: seq[byte] = @[]
      doAssert convertDisplay(plan, [], dst, 0) == j2InvalidRequest

  refused(layout([8, 8, 8], kind = j2cUnknown), "Unrecognised enumerated colour space")
  refused(layout([8, 8, 8, 8], kind = j2cCmyk), "CMYK")
  refused(layout([8, 8, 8], kind = j2cCmyk), "CMYK with three colour channels")
  refused(layout([8, 8, 8], kind = j2cLab), "CIELab")
  var bare = layout([8, 8, 8, 8, 8])
  bare.wrapper = j2wCodestream
  bare.colourSpaces.setLen(0)
  for c in bare.channels.mitems:
    c.kind = j2chUnspecified
  refused(bare, "Too many unnamed channels")
  bare.wrapper = j2wJp2
  bare.outputChannels.setLen(3)
  refused(bare, "Only the bare codestream has a fallback")
  var rgb = layout([8, 8, 8], kind = j2cSrgb)
  rgb.channels.setLen(2)
  refused(rgb, "One named colour is missing")
  rgb.channels.add channel(2, 3)
  rgb.channels.add channel(0, 3)
  refused(rgb, "Two channels claim the same colour")
  rgb.channels[^1] = channel(0, 4)
  refused(rgb, "Too many named colours")
  rgb.channels[^1] = channel(0, 0)
  refused(rgb, "Colour association starts at one")
  rgb.channels.setLen(3)
  rgb.channels[2] = channel(3, 3)
  refused(rgb, "The named channel is outside the pixel")
  rgb.channels[2] = channel(2, 3)
  var unnamed = rgb
  unnamed.colourSpaces = @[]
  refused(unnamed, "Wrapped channels need a colour declaration")
  rgb.channels.add channel(0, 1, j2chOpacity)
  refused(rgb, "Opacity belongs to one colour")
  rgb.channels[^1] = channel(0, 0, j2chOpacity)
  rgb.channels.add rgb.channels[^1]
  doAssert convert(rgb, displayRgba, [7'u8, 8, 9], 1) == @[7'u8, 8, 9, 7],
    "Repeated identical definitions name one opacity channel"
  rgb.channels[^1] = channel(1, 0, j2chOpacity)
  refused(rgb, "Several opacity channels")
  rgb.channels[^1] = channel(0, 0, j2chPremultipliedOpacity)
  refused(rgb, "Conflicting opacity definitions")
  rgb.channels.setLen(3)
  rgb.outputChannels[2].offset = 3
  refused(rgb, "Sample would cross the pixel boundary")
  rgb.outputChannels[2].offset = 2
  rgb.outputChannels[2].depth = 9
  refused(rgb, "Depth exceeds available bits")
  rgb.outputChannels[2].depth = 0
  refused(rgb, "Depth zero")
  rgb.outputChannels[2].depth = 39
  rgb.outputChannels[2].bytes = 8
  rgb.pixelStride = 10
  refused(rgb, "Depth exceeds 38 bits")
  rgb.outputChannels[2].depth = 8
  rgb.outputChannels[2].bytes = 3
  refused(rgb, "Invalid storage width")
  rgb.outputChannels[2].bytes = 0
  rgb.channels[2] = channel(2, 0, j2chOpacity)
  rgb.colourSpaces[0].kind = j2cGrey
  rgb.channels.delete(1)
  doAssert planDisplay(rgb, [], displayRgba, plan, feature) == j2UnsupportedFeature,
    "RGBA requires a readable opacity sample"
  rgb.pixelStride = 0
  doAssert planDisplay(rgb, [], displayRgb, plan, feature) == j2InvalidRequest,
    "Invalid pixel stride"

proc testIcc() =
  var rgb = layout([8, 8, 8], kind = j2cIcc)
  rgb.colourSpaces[0].iccProfile = J2kSpan(offset: 1, len: 20)
  var file: array[21, byte]
  var plan: DisplayPlan
  var feature: J2kFeature
  for signature in ["RGB ", "Lab ", "CMYK", "XYZ "]:
    for i, c in signature:
      file[17 + i] = byte(c)
    if signature == "RGB ":
      doAssert convert(rgb, displayRgb, [23'u8, 89, 157], 1, file) == @[23'u8, 89, 157]
    else:
      doAssert planDisplay(rgb, file, displayRgb, plan, feature) == j2UnsupportedFeature,
        "Only RGB and grey ICC data spaces can be used as stored"
  var grey = layout([8], kind = j2cIcc)
  grey.colourSpaces = rgb.colourSpaces
  for i, c in "GRAY":
    file[17 + i] = byte(c)
  doAssert convert(grey, displayRgb, [21'u8], 1, file) == @[21'u8, 21, 21]
  doAssert planDisplay(grey, [], displayRgb, plan, feature) == j2UnsupportedFeature,
    "Missing ICC bytes"
  grey.colourSpaces[0].iccProfile.len = 19
  doAssert planDisplay(grey, file, displayRgb, plan, feature) == j2UnsupportedFeature,
    "ICC signature must lie inside the profile"

proc testFixtures() =
  const FixtureDir = currentSourcePath().parentDir / "fixtures"
  for (name, extension, stride, order, alpha) in [
    ("pal53bgr", ".jp2", 3, [2, 1, 0], -1),
    ("greyalpha53", ".jp2", 2, [0, 0, 0], 1),
    ("jpx53opacity", ".jpf", 4, [0, 1, 2], 3),
    ("rgb53bgr", ".jp2", 3, [2, 1, 0], -1),
    ("grey53s10", ".j2k", 2, [0, 0, 0], -1),
    ("rgb53premultiplied", ".jp2", 4, [0, 1, 2], 3),
    ("rgb53", ".jp2", 3, [0, 1, 2], -1),
  ]:
    var file = readFile(FixtureDir / (name & extension))
    let raw = readFile(FixtureDir / (name & ".r0.raw"))
    let sycc = name == "rgb53"
    if sycc:
      # Retag the fixture as sYCC without touching its codestream or its reference samples.
      let colr = file.find("colr")
      doAssert colr >= 0 and file[colr + 4 .. colr + 10] == "\1\0\0\0\0\0\x10"
      file[colr + 10] = '\x12'
    template data(): untyped =
      file.toOpenArrayByte(0, file.high)

    let peek = peekJ2k(data)
    doAssert peek.ok and outputSize(peek.info) == raw.len, name & ": " & peek.describe
    var stored = newSeq[byte](raw.len)
    let decoded = decodeJ2k(data, stored)
    doAssert decoded.ok and decoded.info.pixelStride == stride,
      name & ": " & decoded.describe
    doAssert stored == @raw.toOpenArrayByte(0, raw.high), "Stored fixture " & name
    let width = int(decoded.info.output.width)
    for form in DisplayForm:
      for row in 0 ..< int(decoded.info.output.height):
        let start = row * width * stride
        let got = convert(
          decoded.info,
          form,
          stored.toOpenArray(start, start + width * stride - 1),
          width,
        )
        var expected: seq[byte] = @[]
        for at in countup(start, start + (width - 1) * stride, stride):
          let opacity =
            if alpha < 0:
              255
            else:
              ord(raw[at + alpha])
          if sycc:
            expected.add syccReference(
              float64(ord(raw[at])),
              float64(ord(raw[at + 1]) - 128),
              float64(ord(raw[at + 2]) - 128),
            )
          else:
            for i in order:
              let sample = ord(raw[at + i])
              expected.add(
                if name == "grey53s10":
                  scaled(int64((sample + 256 * ord(raw[at + 1])) xor 512) and 1023, 10)
                elif name == "rgb53premultiplied" and form == displayRgba:
                  if opacity == 0:
                    0'u8
                  else:
                    rounded(255 * float64(sample) / float64(opacity))
                else:
                  byte(sample)
              )
          if form == displayRgba:
            expected.add byte(opacity)
        doAssert got == expected,
          "Converted fixture " & name & " row " & $row & " " & $form

testScaling()
testLayouts()
testOpacity()
testSycc()
testSpans()
testRefusals()
testIcc()
testFixtures()
