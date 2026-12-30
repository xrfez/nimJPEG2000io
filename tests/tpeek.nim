## Checks `peekJ2k` and `outputSize`: the worked example of T.800 J.10, prefixes, bad requests,
## what the boxes tell, and which fault is told when there are several. tpeekpictures.nim checks
## the reference pictures, tpeeklimits.nim made-up claims and limits.
## Without the calls it does not compile. Seen to fail with each of these taken out of the entry
## module alone: that the first failure stays; a feature told only with a refusal; the place of a
## profile, and that no byte of it is charged; the depth and the sign of a palette's column; the
## refusals of the pixels and the tiles, and that the layout's comes before the pixels'; the status
## of a bad channel box, of the plan, of a negative limit, of cut tile-parts and of a cut box; that
## cut and bad tile-parts wait for the others; either brand of a motion file and the name of a JPX
## one; and in `outputSize` the bound on the levels, either sum of the image's edges and the status
## of the plan. Also with no memory for the layout in `outputSize`.
## `inventedInfo` was seen to fail with a stand-in that takes a spacing of 0 for 1.
## The regions of interest: seen to fail with a shift refused in `layout.tileComponent`.
## The High-throughput styles: seen to fail with their bit read only behind a CAP.
## The levels of a refused header: seen to fail with `coding.finish` clearing the header whole.
## Density checks fail without the resolution read in `readWrapper`, without the bounds on
## the pair, or without recording the work limit from the resolution read.
## The JPM refusal gives an unspecified feature without the JPM brand dispatch.
## `partTenHint` was seen to fail with the Part 10 bit refused without the bit of Rsiz.
## Lab checks fail without EP propagation, the EnumCS and length checks, or the checks
## for Lab and available channel definitions. The defaults fail without the colour,
## signedness or saturation checks.

import std/[assertions, importutils, options, os, strutils, tempfiles]
import nimJPEG2000io
import nimJPEG2000io as entry {.all.}
import nimJPEG2000io/[budget, jp2]
import decoding except file, stream
import peeking, refpics

proc workedExample() =
  for (data, wrapper) in {Example: j2wCodestream, file(): j2wJp2}:
    let r = data.expect(j2Ok)
    let info = r.info
    doAssert info.image == J2kRect(width: 1, height: 9) and info.output == info.image
    doAssert info.firstTile == J2kRect(width: 1, height: 9)
    doAssert info.tilesAcross == 1 and info.tilesDown == 1
    doAssert info.components == @[J2kComponent(depth: 8, xSpacing: 1, ySpacing: 1)]
    doAssert info.mainLevels == 1 and info.mainLayers == 1
    doAssert info.wrapper == wrapper
    doAssert info.outputChannels ==
      @[J2kOutputChannel(depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1)]
    doAssert info.pixelStride == 1 and not info.incomplete
    doAssert r.marker == 0 and r.box == 0
    doAssert outputSize(info) == 9
    let half = J2kOptions(reduce: 1)
    doAssert data.peek(half).info.output == J2kRect(width: 1, height: 5)
    doAssert outputSize(info, half) == 5, "options the peek did not have"
    if wrapper == j2wJp2:
      doAssert info.colourSpaces == @[J2kColourSpace(kind: j2cGrey, enumCs: 17)]
      doAssert info.channels == @[J2kChannel(kind: j2chColour, association: 1)]
    else:
      doAssert info.colourSpaces.len == 0
      doAssert info.channels ==
        @[J2kChannel(kind: j2chUnspecified, association: Unspecified)]

proc badRequests() =
  let data = file()
  let info = data.peek.info
  var bad = @[J2kOptions(reduce: 2), J2kOptions(reduce: -1), J2kOptions(reduce: 33)]
  bad.add J2kOptions(reduce: high(int))
  for region in [
    J2kRect(x: -1, width: 1, height: 1),
    J2kRect(y: -1, width: 1, height: 1),
    J2kRect(width: 0, height: 5),
    J2kRect(width: 1, height: 0),
    J2kRect(width: -1, height: 1),
    J2kRect(x: 1, width: 1, height: 1),
    J2kRect(y: 9, width: 1, height: 1),
    J2kRect(x: low(int64), y: low(int64), width: low(int64), height: low(int64)),
  ]:
    bad.add J2kOptions(region: region)
  for options in bad:
    let r = data.expect(j2InvalidRequest, options = options)
    doAssert outputSize(info, options) == 0
    doAssert r.info.output == J2kRect(), "nothing comes of it"
    # The picture is told all the same, so that a better request can be made.
    doAssert outputSize(r.info) == 9 and r.info.channels.len == 1
  for options in [
    J2kOptions(maxWidth: -1),
    J2kOptions(maxHeight: -1),
    J2kOptions(maxSamples: -1),
    J2kOptions(maxBytes: -1),
    J2kOptions(maxWork: -1),
  ]:
    doAssert data.expect(j2InvalidRequest, options = options).info == J2kInfo()
    doAssert outputSize(info, options) == 0

proc told(info: J2kInfo): array[11, int64] =
  ## How much of each thing is known.
  var profile = 0'i64
  for space in info.colourSpaces:
    profile += space.iccProfile.len
  [
    info.image.width * info.image.height,
    info.tilesAcross * info.tilesDown,
    info.components.len,
    info.mainLevels,
    info.mainLayers,
    info.colourSpaces.len + profile,
    info.channels.len,
    info.outputChannels.len,
    info.output.width * info.output.height,
    int64(ord(info.wrapper != j2wUnknown)),
    info.pixelSpacing,
  ]

proc prefixes() =
  for (name, feature) in {
    "grey53size2x2.jp2": j2fUnspecified,
    "rgb97raw.j2k": j2fUnspecified,
    "greyalpha53.jp2": j2fUnspecified,
    "pal53bgr.jp2": j2fUnspecified,
    "grey53s1.j2k": j2fHighThroughput,
  }:
    var data = reference(name, 0).fileBytes
    if feature == j2fHighThroughput:
      data.highThroughput
    var before = J2kInfo().told
    for length in 0 .. data.len:
      let r = peekJ2k(data.toOpenArray(0, length - 1))
      let now = r.info.told
      for i in 0 .. now.high:
        doAssert now[i] >= before[i], name & " cut at " & $length & ", told " & $i
      before = now
      if feature == j2fUnspecified:
        doAssert r.status == j2CutData or length >= data.len - 2,
          name & " cut at " & $length & ": " & r.describe
      else:
        doAssert r.status == j2CutData or r.feature == feature, r.describe
    doAssert before == peekJ2k(data).info.told
    doAssert before[8] > 0

func profiled(icc: string): string =
  file(box("colr", "\x02\x00\x00" & icc))

proc profiles() =
  let
    icc = "\x00\x01\x02" & repeat('\x07', 300)
    small = icc.profiled
    space = small.expect(j2Ok).info.colourSpaces[0]
    place = space.iccProfile
  doAssert space.kind == j2cIcc and space.enumCs == 0
  doAssert small[int(place.offset) ..< int(place.offset + place.len)] == icc
  # A file cut inside the profile has none, as its place would lie outside the bytes.
  for length in 0 .. small.len:
    for told in small[0 ..< length].peek.info.colourSpaces:
      doAssert told.iccProfile == place and place.offset + place.len <= length
  # The place takes no more memory for a long profile: only its record is charged.
  let least = small.leastMemory
  let long = repeat('\x07', 1 shl 20).profiled
  let r = long.expect(j2Ok, options = J2kOptions(maxBytes: least))
  doAssert r.info.colourSpaces[0].iccProfile.len == 1 shl 20
  doAssert least - file("").leastMemory == sizeof(J2kColourSpace)
  # Without room for the record there is no colour.
  let none = small.expect(j2LimitReached, options = J2kOptions(maxBytes: 1))
  doAssert none.info.colourSpaces.len == 0

proc colours() =
  for brand in ["jp2 ", "jpx "]:
    for (number, kind) in {
      12: j2cCmyk, 14: j2cLab, 16: j2cSrgb, 17: j2cGrey, 18: j2cSycc, 999: j2cUnknown
    }:
      let colr = box("colr", "\x01\x00\x00" & be(number, 4))
      let info = file(colr, brand = brand).expect(j2Ok).info
      let lab =
        if kind == j2cLab:
          J2kLab(rangeL: 100, rangeA: 170, rangeB: 200, illuminant: 0x00443530)
        else:
          J2kLab()
      doAssert info.colourSpaces ==
        @[J2kColourSpace(kind: kind, enumCs: uint32(number), lab: lab)],
        brand & " EnumCS " & $number
  doAssert file("").expect(j2Ok).info.colourSpaces.len == 0

func labColour(parameters = ""): string =
  box("colr", "\x01\x00\x00" & be(14, 4) & parameters)

func labDefaults(a, b: uint32): J2kLab =
  J2kLab(
    rangeL: 100,
    rangeA: 170,
    offsetA: a,
    rangeB: 200,
    offsetB: b,
    illuminant: 0x00443530,
  )

proc labNumbers() =
  const
    Parameters =
      be(101, 4) & be(4, 4) & be(171, 4) & be(80, 4) & be(201, 4) &
      be(0xFFFF_FFFF'i64, 4) & be(0x4354_1D4C, 4)
    Given = J2kLab(
      rangeL: 101,
      offsetL: 4,
      rangeA: 171,
      offsetA: 80,
      rangeB: 201,
      offsetB: high(uint32),
      illuminant: 0x4354_1D4C,
    )
  let
    start = siz(1, 9, @[Grey8, Grey8, Grey8])
    stream = start.stream
  for (payload, expected, label) in [
    (Parameters, Given, "all seven numbers"),
    (Parameters & "extra", Given, "trailing bytes"),
    (Parameters[0 ..< 27], labDefaults(128, 96), "short EP field"),
    (repeat('\0', 28), J2kLab(), "explicit zeros"),
    ("", labDefaults(128, 96), "8-bit defaults"),
  ]:
    let info = file(labColour(payload), stream).expect(j2Ok).info
    doAssert info.colourSpaces[0].lab == expected, label

  let own = box("jplh", box("cgrp", labColour(Parameters)))
  let jpx = file(GreyColour, stream, brand = "jpx ") & own
  doAssert jpx.expect(j2Ok).info.colourSpaces[0].lab == Given, "JPX layer colour"
  doAssert file(labColour(Parameters) & GreyColour, stream)
    .expect(j2Ok).info.colourSpaces[0].kind == j2cGrey, "choice of colour boxes"
  let other = box("colr", "\x01\x00\x00" & be(12, 4) & Parameters)
  doAssert file(other, stream).expect(j2Ok).info.colourSpaces[0].lab == J2kLab(),
    "parameters only apply to Lab"
  var budget: Budget
  discard initBudget(1_000_000, 1_000_000, 1_000_000, budget)
  let data = file(other, stream).toBytes
  var wrapper: Wrapper
  doAssert unwrap(data, budget, wrapper) == j2Ok
  doAssert wrapper.colour == Colour(kind: ckEnumerated, number: 12),
    "non-Lab colour box carries no Lab parameters"
  let layer = jpx.toBytes
  doAssert unwrap(layer, budget, wrapper) == j2Ok
  var
    cursor: ColourCursor
    spec: ColourSpec
    done: bool
  doAssert initColourCursor(layer, wrapper, cursor) == j2Ok
  doAssert cursor.next(layer, budget, spec, done) == j2Ok and not done
  doAssert spec.colour.lab == some(Given), "JPX colour cursor"

  let refused = file(labColour(Parameters), stream, brand = "jpm ").expect(
      j2UnsupportedFeature, j2fJpm
    )
  doAssert refused.info.colourSpaces[0].lab == J2kLab(), "refused before channels"
  let cut = file(labColour(), start).expect(j2CutData)
  doAssert cut.info.colourSpaces[0].lab == labDefaults(128, 96), "cut after SIZ"
  let unread = file(labColour(Parameters), start[0 .. 4]).expect(j2CutData)
  doAssert unread.info.colourSpaces[0].lab == J2kLab(), "cut before channels"
  let invalid =
    file(labColour(Parameters) & box("cdef", "\0\0"), stream).expect(j2BadBox)
  doAssert invalid.info.colourSpaces[0].lab == J2kLab(), "unread channel definitions"

proc labDepths() =
  for (a, b, expected, label) in [
    (15, 15, labDefaults(32768, 24576), "16-bit defaults"),
    (0x87, 0x8F, labDefaults(0, 0), "signed defaults"),
    (7, 15, labDefaults(128, 24576), "different channel depths"),
    (31, 32, labDefaults(0x8000_0000'u32, 0xC000_0000'u32), "largest fitting offsets"),
    (32, 33, labDefaults(high(uint32), high(uint32)), "offsets saturate at uint32"),
    (0, 0, labDefaults(1, 0), "one-bit b* rounds down"),
    (1, 1, labDefaults(2, 1), "two-bit b* rounds down"),
    (2, 2, labDefaults(4, 3), "three-bit b* is integral"),
  ]:
    let stream =
      siz(1, 9, @[char(a) & "\1\1", char(a) & "\1\1", char(b) & "\1\1"]).stream
    let info = file(labColour(), stream).expect(j2Ok).info
    doAssert info.colourSpaces[0].lab == expected, label

  let palette = box("pclr", "\0\1\3\7\x0F\x87" & "\0\0\0\0")
  let mapping = box("cmap", "\0\0\1\0" & "\0\0\1\1" & "\0\0\1\2")
  let definitions =
    box("cdef", "\0\3" & "\0\1\0\0\0\3" & "\0\0\0\2\0\2" & "\0\2\0\0\0\2")
  let data = file(labColour() & palette & mapping & definitions)
  doAssert data.expect(j2Ok).info.colourSpaces[0].lab == labDefaults(0, 24576),
    "colour associations use palette precision and skip opacity"
  let opts = J2kOptions(pixels: j2pComponents)
  doAssert data.expect(j2Ok, options = opts).info.colourSpaces[0].lab ==
    labDefaults(0, 24576), "component output keeps stored colour parameters"

  let stream = siz(1, 9, @[Grey8, "\x0F\1\1", Grey8]).stream
  let repeated = box("cdef", "\0\3" & "\0\1\0\0\0\2" & "\0\0\0\0\0\2" & "\0\2\0\0\0\3")
  doAssert file(labColour() & repeated, stream, brand = "jpx ")
    .expect(j2Ok).info.colourSpaces[0].lab == labDefaults(32768, 96),
    "first JPX definition of a colour"

proc paletteColumns() =
  # Two entries of three columns: 8 bits, 12 bits signed, 8 bits.
  let palette = box("pclr", "\x00\x02\x03\x07\x8B\x07" & "\1\2\3\4\5\6\7\8")
  let mapping = box("cmap", "\0\0\1\0" & "\0\0\1\1" & "\0\0\1\2")
  let info = file(GreyColour & palette & mapping).expect(j2Ok).info
  doAssert info.components.len == 1 and info.channels.len == 3
  doAssert info.outputChannels ==
    @[
      J2kOutputChannel(offset: 0, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1),
      J2kOutputChannel(
        offset: 1, depth: 12, signed: true, bytes: 2, xRepeat: 1, yRepeat: 1
      ),
      J2kOutputChannel(offset: 3, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1),
    ]
  doAssert info.pixelStride == 4 and outputSize(info) == 36
  # A 20-bit column occupies three file bytes and four in the output.
  let wide = box("pclr", "\x00\x01\x03\x07\x93\x07" & "\1\2\3\4\5")
  let wideInfo = file(GreyColour & wide & mapping).expect(j2Ok).info
  doAssert wideInfo.pixelStride == 6 and outputSize(wideInfo) == 54
  doAssert wideInfo.outputChannels[1].bytes == 4 and
    wideInfo.outputChannels[2].offset == 5
  let deep = box("pclr", "\x00\x01\x03\x07\x1F\x07" & "\1\2\3\4\5\6")
  file(GreyColour & deep & mapping).expect(j2Ok)
  # A mapping without a palette: the one component for two channels.
  let twice = box("cmap", "\0\0\0\0" & "\0\0\0\0")
  let mapped = file(GreyColour & twice).expect(j2Ok).info
  doAssert mapped.components.len == 1
  doAssert mapped.outputChannels ==
    @[
      J2kOutputChannel(offset: 0, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1),
      J2kOutputChannel(offset: 1, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1),
    ]
  doAssert mapped.pixelStride == 2 and outputSize(mapped) == 18

proc channelLists() =
  ## The rows of `info.channels` name the output's channels by their number, in the file's order.
  func row(index: int, kind: J2kChannelKind, association = 0): J2kChannel =
    J2kChannel(index: index, kind: kind, association: uint16(association))
  func colour(index, number: int): J2kChannel =
    row(index, j2chColour, number)

  for (name, channels) in {
    "rgb53bgr.jp2": @[colour(0, 3), colour(1, 2), colour(2, 1)],
    "pal53bgr.jp2": @[colour(0, 3), colour(1, 2), colour(2, 1)],
    "rgb53alpha.jp2": @[colour(0, 1), colour(1, 2), colour(2, 3), row(3, j2chOpacity)],
    "rgb53premultiplied.jp2":
      @[colour(0, 1), colour(1, 2), colour(2, 3), row(3, j2chPremultipliedOpacity)],
    "greyalpha53.jp2": @[colour(0, 1), row(1, j2chOpacity)],
  }:
    let r = peekJ2k(reference(name, 0).fileBytes)
    doAssert r.ok and r.info.channels == channels, name & ": " & $r.info.channels
  # Opacity of one colour, told first. The channel without a row gets one.
  let rows = be(2, 2) & be(1, 2) & be(2, 2) & be(1, 2) & be(0, 2) & be(0, 2) & be(1, 2)
  let three = siz(1, 9, @[Grey8, Grey8, Grey8]).stream
  doAssert file(box("cdef", rows), three).expect(j2Ok).info.channels ==
    @[
      row(1, j2chPremultipliedOpacity, 1),
      colour(0, 1),
      row(2, j2chUnspecified, int(Unspecified)),
    ]

proc brands() =
  for (brand, feature, wrapper) in [
    ("mjp2", j2fMotionJpeg2000, j2wUnknown),
    ("mj2s", j2fMotionJpeg2000, j2wUnknown),
    ("jph ", j2fHighThroughput, j2wUnknown),
    ("abcd", j2fUnspecified, j2wUnknown),
  ]:
    let info = file(brand = brand).expect(j2UnsupportedFeature, feature).info
    doAssert info.wrapper == wrapper
    doAssert info.image == J2kRect(width: 1, height: 9), "the wrapper tells the size"
    doAssert info.pixelSpacing == 0 and info.output == J2kRect(), "but not the pixels"
    doAssert info.colourSpaces.len == 1 and info.components.len == 0
    doAssert outputSize(info) == 0, "without the channels no size can be said"
    # Cut behind the brand, it is cut, not refused.
    file(brand = brand)[0 .. 25].expect(j2CutData)

proc namedRefusals() =
  let folder = createTempDir("refusal-", "")
  defer:
    removeDir(folder)
  let
    path = folder / "picture.jp2"
    jpm = file(brand = "jpm ")
    ftyp = box("ftyp", "jpm " & be(0, 4) & "jpm ")
    start = siz(1, 9, @[Grey8])
    cap = "\xFF\x50\x00\x08" & be(0x0040_0000, 4) & be(0, 2)
    nsi =
      "\xFF\x54\x00\x15" & be(3, 2) & be(2, 4) & be(0, 4) & be(2, 4) & be(0, 4) & "\1"
  for (compatible, wrapper) in [("jp2 ", j2wJp2), ("jpx ", j2wJpx)]:
    let data = jpm.replace(ftyp, box("ftyp", "jpm " & be(0, 4) & "jpm " & compatible))
    doAssert data.expect(j2Ok).info.wrapper == wrapper
  discard jpm[0 .. 25].expect(j2CutData)
  var
    image: J2kImage
    decoder: J2kDecoder
    pixels: seq[byte]
  for (data, marker, feature, name) in [
    (jpm, 0, j2fJpm, "the JPM document format (Part 6)"),
    (
      (siz(1, 9, @[Grey8], rsiz = 0x4000) & cap).stream,
      0xFF50,
      j2fJp3d,
      "JPEG 2000 in three dimensions (JP3D, Part 10)",
    ),
    (
      file(codestream = (start & nsi).stream),
      0xFF54,
      j2fJp3d,
      "JPEG 2000 in three dimensions (JP3D, Part 10)",
    ),
  ]:
    let peek = data.peek
    doAssert peek.status == j2UnsupportedFeature, name & ": " & $peek.status
    doAssert peek.feature == feature, name & ": wrong feature"
    doAssert uint16(marker) == peek.marker, name & ": wrong marker"
    doAssert peek.describe == "This decoder does not support " & name & ".",
      peek.describe
    template bytes(): untyped =
      data.toOpenArrayByte(0, data.high)

    doAssert decoder.decodeJ2k(bytes, pixels) == peek
    doAssert decodeJ2k(bytes, pixels) == peek
    doAssert decodeJ2k(bytes, image) == peek
    writeFile(path, data)
    doAssert peekJ2kFile(path) == peek
    doAssert readJ2kFile(path, image) == peek

proc partTenHint() =
  # T.800 A.5.2: without the bit of Rsiz the CAP only asks readers to try, so a flat picture
  # decodes. With Part 15 as well it is told as High-throughput here, and as JP3D where Rsiz
  # announces CAP.
  const Samples = @[101'u8, 103, 104, 105, 96, 97, 96, 102, 109]
  let start = siz(1, 9, @[Grey8])
  let hint = (start & "\xFF\x50\x00\x08" & be(0x0040_0000, 4) & be(0, 2)).stream
  let peek = hint.peek
  doAssert peek.status == j2Ok, $peek.status
  let got = hint.toOpenArrayByte(0, hint.high).decode
  doAssert got.r.status == j2Ok, $got.r.status
  doAssert got.pixels == Samples, $got.pixels
  let both = (start & "\xFF\x50\x00\x0A" & be(0x0042_0000, 4) & be(0, 4)).stream
  let named = both.peek
  doAssert named.status == j2UnsupportedFeature and named.feature == j2fHighThroughput,
    $named.status
  doAssert both.toOpenArrayByte(0, both.high).decode.r == named

proc jpxFiles() =
  let plain = file(brand = "jpx ")
  let info = plain.expect(j2Ok).info
  doAssert info.wrapper == j2wJpx and info.image == J2kRect(width: 1, height: 9)
  # A layer's colour has its place in a colour group.
  (plain & box("jplh", box("cgrp", GreyColour))).expect(j2Ok)
  let layered = plain & box("jplh", GreyColour)
  let refused = layered.expect(j2UnsupportedFeature, j2fJpx).info
  doAssert refused.wrapper == j2wJpx and refused.components.len == 0
  doAssert refused.image == J2kRect(width: 1, height: 9), "the wrapper tells the size"
  doAssert outputSize(refused) == 0
  plain[0 .. 25].expect(j2CutData)

func resolution(kind: string, x, y: int, xExponent = 0, yExponent = 0): string =
  box(
    kind,
    be(y, 2) & be(1, 2) & be(x, 2) & be(1, 2) & be(yExponent, 1) & be(xExponent, 1),
  )

const
  Capture = resolution("resc", 2, 3, 4, 4)
  Display = resolution("resd", 4, 5)
  Layered =
    file(GreyColour & box("res ", Capture), brand = "jpx ") &
    box("jplh", box("res ", Display))
  Refused = file(GreyColour & box("res ", Capture), brand = "mjp2")
  CaptureDensity = J2kDensity(x: 20_000, y: 30_000)
  DisplayDensity = J2kDensity(x: 4, y: 5)

func withResolution(content: string): string =
  file(GreyColour & box("res ", content))

proc densities() =
  let
    plain = file()
    both = withResolution(Capture & Display)
  for (data, capture, display) in [
    (both, CaptureDensity, DisplayDensity),
    (withResolution(Capture), CaptureDensity, J2kDensity()),
    (withResolution(Display), J2kDensity(), DisplayDensity),
    (plain, J2kDensity(), J2kDensity()),
    (Example, J2kDensity(), J2kDensity()),
    (Layered, J2kDensity(), DisplayDensity),
  ]:
    let info = data.expect(j2Ok).info
    doAssert info.captureDensity == capture, "capture density"
    doAssert info.displayDensity == display, "display density"
  var info = both.expect(j2Ok).info
  info.captureDensity = J2kDensity()
  info.displayDensity = J2kDensity()
  doAssert info == plain.expect(j2Ok).info
  doAssert both.leastMemory == plain.leastMemory

  doAssert Refused.expect(j2UnsupportedFeature, j2fMotionJpeg2000).info.captureDensity ==
    CaptureDensity
  let reduced = both.expect(j2Ok, options = J2kOptions(reduce: 1)).info
  doAssert reduced.captureDensity == CaptureDensity and
    reduced.displayDensity == DisplayDensity

proc densityBounds() =
  for invalid in [
    resolution("resc", 0, 1),
    resolution("resc", 1, 0),
    resolution("resc", 1, 1, -128),
    resolution("resc", 1, 1, 0, -20),
    resolution("resc", 1, 1, 0, 127),
    resolution("resc", 2, 1, 12),
    box("resc", Capture[8 .. ^2]),
  ]:
    let info = withResolution(invalid & Display).expect(j2Ok).info
    doAssert info.captureDensity == J2kDensity(), "unusable capture density"
    doAssert info.displayDensity == DisplayDensity

  let edges = withResolution(resolution("resc", 1, 1, -12, 12)).expect(j2Ok).info
  doAssert edges.captureDensity == J2kDensity(x: 1e-12, y: 1e12)
  let badLength = withResolution(Capture & be(7, 4) & "resd").expect(j2Ok).info
  doAssert badLength.captureDensity == CaptureDensity
  doAssert badLength.displayDensity == J2kDensity()

proc densityWork() =
  let data = withResolution(Capture & Display)
  let wrapperWork = least(
    proc(work: int64): bool =
      var
        budget: Budget
        wrapper: Wrapper
      doAssert initBudget(DefaultMaxBytes, work, DefaultMaxSamples, budget) == j2Ok
      unwrap(data.toOpenArrayByte(0, data.high), budget, wrapper) == j2Ok
  )
  # Check the wrapper directly because the main header would also exhaust this work limit.
  privateAccess(entry.Prepared)
  var
    made: entry.Prepared
    wrapper: J2kResult
  let work = wrapperWork + 1
  doAssert initBudget(DefaultMaxBytes, work, DefaultMaxSamples, made.budget) == j2Ok
  entry.readWrapper(made, data.toOpenArrayByte(0, data.high), wrapper)
  doAssert wrapper.status == j2LimitReached, "work limit in the resolution box"

  let limited = data.expect(j2LimitReached, options = J2kOptions(maxWork: work))
  doAssert limited.info.captureDensity == CaptureDensity
  doAssert limited.info.displayDensity == J2kDensity()

proc densityDecodes() =
  let folder = createTempDir("density-", "")
  defer:
    removeDir(folder)
  let path = folder / "picture.jp2"
  var
    decoder: J2kDecoder
    image: J2kImage
  for data in [withResolution(Capture & Display), file(), Example, Layered, Refused]:
    let peek = data.peek()
    var pixels = newSeq[byte](outputSize(peek.info))
    let reused = decoder.decodeJ2k(data.toOpenArrayByte(0, data.high), pixels)
    doAssert reused.status == peek.status and reused.feature == peek.feature
    doAssert reused.info == peek.info
    let single = decodeJ2k(data.toOpenArrayByte(0, data.high), pixels)
    doAssert single == reused
    let owned = decodeJ2k(data.toOpenArrayByte(0, data.high), image)
    doAssert owned == reused and image.pixels == pixels
    writeFile(path, data)
    doAssert peekJ2kFile(path) == peek
    doAssert readJ2kFile(path, image) == owned and image.pixels == pixels

proc codestreamWins() =
  let other = box("ihdr", be(77, 4) & be(55, 4) & "\x00\x03\x0F\x07\x00\x00")
  let info = file(header = other).expect(j2Ok).info
  doAssert info.image == J2kRect(width: 1, height: 9) and info.components.len == 1
  doAssert info.components[0].depth == 8

proc shortStreams() =
  "".expect(j2CutData)
  "\xFF".expect(j2CutData)
  Example[0 .. 4].expect(j2CutData)
  file(codestream = "").expect(j2CutData)
  "GIF89a".expect(j2NotJpeg2000)
  # The size is there, but not how the tiles are coded.
  let sized = Example[0 .. 50].expect(j2CutData).info
  doAssert sized.image.height == 9 and sized.output == J2kRect()

proc orderOfFaults() =
  let tiled = siz(2, 9, @[Grey8], tileWidth = 1)
  let opacity = box("cdef", be(1, 2) & be(0, 2) & be(1, 2) & be(0, 2))
  # A marker that is refused comes before all that is found out later, and is named.
  let dco = "\xFF\x70\x00\x03\x00"
  let refusedMarker = siz(1, 9, @[Deep, Deep]) & dco & Quant & Coding & Tile
  let r = refusedMarker.expect(
    j2UnsupportedFeature, j2fPart2AnnexB, options = J2kOptions(reduce: 9)
  )
  doAssert r.marker == 0xFF70
  # So do settings that no component can have come before a reduction, but the tiles that they are
  # found with know no marker. One quantisation step is too few for a level.
  let oneStep = "\xFF\x5C\x00\x04\x40\x40"
  let short = siz(1, 9, @[Deep, Deep]) & oneStep & Coding & Tile
  doAssert short.expect(j2BadHeader, options = J2kOptions(reduce: 9)).marker == 0
  # The settings of a single component are read, and stand in nobody's way.
  let coc = "\xFF\x53\x00\x09\x00\x00\x01\x04\x04\x00\x01"
  (siz(1, 9, @[Grey8]) & coc & Quant & Coding & Tile).expect(j2Ok)
  # A main header refused at its end, for a second COC, still tells the levels of its COD.
  let twice = siz(1, 9, @[Grey8]) & coc & coc & Quant & Coding & Tile
  doAssert twice.expect(j2BadHeader).info.mainLevels == 1
  # One that is not decoded yet does, and is named.
  let throughput = "\xFF\x53\x00\x09\x01\x00\x01\x04\x04\x40\x01"
  (siz(1, 9, @[Grey8, Grey8]) & Quant & Coding & throughput & Tile).expect(
    j2UnsupportedFeature, j2fHighThroughput
  )
  # The other wavelet is not legal where the component transform takes it.
  let unlike =
    "\xFF\x53\x00\x09\x01\x00\x01\x04\x04\x00\x00" & "\xFF\x5D\x00\x0C\x01\x42" &
    repeat("\x48\x00", 4)
  let three = siz(1, 9, @[Grey8, Grey8, Grey8]) & Quant
  (three & Coding & unlike & Tile).expect(j2Ok)
  (three & Coding[0 .. 7] & "\x01" & Coding[9 .. ^1] & unlike & Tile).expect(
    j2BadHeader
  )
  # Pixels, output, tiles, and last that there are several.
  let two = siz(2, 9, @[Deep], tileWidth = 1).stream
  file(opacity, two).expect(j2CutData)
  let deep = siz(1, 9, @[Deep]).stream
  file(opacity, deep).expect(j2Ok)
  let transformed = Coding[0 .. 7] & "\x01" & Coding[9 .. ^1]
  (siz(1, 9, @[Deep]) & Quant & transformed & Tile).expect(j2BadHeader)
  let layered = Coding[0 .. 6] & "\x02" & transformed[8 .. ^1]
  (siz(1, 9, @[Grey8]) & Quant & layered & Tile).expect(j2BadHeader)
  let onlyLayers = Coding[0 .. 6] & "\x02" & Coding[8 .. ^1]
  (siz(1, 9, @[Grey8]) & Quant & onlyLayers & Tile).expect(j2Ok)
  # A box that cannot be read stops more than a feature does.
  file(box("cdef", "\x00"), two).expect(j2BadBox)
  # A request that is not valid comes before what is not built.
  deep.expect(j2InvalidRequest, options = J2kOptions(reduce: 2))
  # Cut data and a fault behind the first tile-part are told when nothing else is in the way.
  let cut = Example[0 .. ^9]
  let half = cut.expect(j2CutData)
  doAssert outputSize(half.info) == 9 and half.info.output.height == 9
  deep[0 .. ^9].expect(j2CutData)
  cut.expect(j2InvalidRequest, options = J2kOptions(reduce: 2))
  let junk = (Example[0 .. ^3] & "junk").expect(j2BadHeader)
  doAssert outputSize(junk.info) == 9
  (deep[0 .. ^3] & "junk").expect(j2BadHeader)
  # The second tile is not there. That comes last too, also beside a spaced channel.
  tiled.stream.expect(j2CutData)
  siz(2, 9, @[Grey8, "\x07\x02\x01"], tileWidth = 1).stream.expect(j2CutData)
  # The codestream is whole, but its box claims more than the file holds.
  let whole = file()
  let at = whole.rfind("jp2c") - 4
  (whole[0 ..< at] & be(500, 4) & whole[at + 4 .. ^1]).expect(j2CutData)

func rgn(component, shift: int): string =
  "\xFF\x5E\x00\x05" & char(component) & "\x00" & char(shift)

func tileWith(header: string): string =
  ## `Tile` with `header` between its SOT and SOD, and a length that counts it.
  const SotLen = 12
  Tile[0 ..< 6] & be(Tile.len - 2 + header.len, 4) & Tile[10 ..< SotLen] & header &
    Tile[SotLen .. ^1]

proc regionsOfInterest() =
  ## No shift is refused, wherever its RGN stands. The samples of pictures with regions are checked
  ## in tdecode.nim and tpacketregions.nim.
  let start = siz(1, 9, @[Grey8, Grey8, Grey8])
  for shift in [0, 7, 255]:
    for data in [
      start & rgn(1, shift) & Quant & Coding & Tile,
      start & Quant & Coding & tileWith(rgn(1, shift)),
    ]:
      data.expect(j2Ok)

proc packedHeaders() =
  ## Packet headers in PPM or PPT stand in nobody's way. A peek does not look into them.
  let start = siz(1, 9, @[Grey8]) & Coding & Quant
  let ppm = "\xFF\x60" & be(8, 2) & "\x00" & be(1, 4) & "\xC7"
  doAssert (start & ppm & Tile).expect(j2Ok).info.output.height == 9
  # When the bytes of a count are missing, a part of the picture is.
  let r = (start & "\xFF\x60" & be(7, 2) & "\x00" & be(1, 4) & Tile).expect(j2CutData)
  doAssert r.info.output.height == 9
  doAssert (start & ppm & ppm & Tile).expect(j2BadHeader).marker == 0xFF60
  let tile = tileWith("\xFF\x61" & be(4, 2) & "\x00\xC7")
  (start & tile).expect(j2Ok)
  # Both are bad in the tile-part.
  doAssert (start & ppm & tile).expect(j2BadHeader).marker == 0xFF61

proc highThroughputStyles() =
  ## A block style with the bit of High-throughput blocks is refused also when no CAP announces
  ## them, wherever it stands, for all three components or for one.
  const
    StyleAt = 12 # Behind the marker and in COD.
    Cap = "\xFF\x50\x00\x08\x00\x02\x00\x00\x00\x00" ## Part 15 and its one Ccap.
  let start = siz(1, 9, @[Grey8, Grey8, Grey8])

  func cod(style: int): string =
    result = Coding
    result[StyleAt] = char(style)

  func coc(style: int): string =
    "\xFF\x53\x00\x09\x01\x00\x01\x04\x04" & char(style) & "\x01"

  # 0x80 alone has no meaning in T.800, and the decoder passes over it.
  for (style, refused) in {0x00: false, 0x40: true, 0xC0: true, 0x80: false}:
    for place, headers in [
      cod(style) & Quant & Tile,
      Quant & Coding & coc(style) & Tile,
      Quant & Coding & tileWith(cod(style)),
      Quant & Coding & tileWith(coc(style)),
    ]:
      if refused:
        let r = (start & headers).expect(j2UnsupportedFeature, j2fHighThroughput)
        doAssert r.marker == 0, "place " & $place
        # With CAP the main header refuses it under the same name, and knows the marker.
        let told =
          (start & Cap & headers).expect(j2UnsupportedFeature, j2fHighThroughput)
        doAssert told.marker == 0xFF50, "place " & $place
      else:
        (start & headers).expect(j2Ok)
  # What counts is the style that a component ends up with.
  (start & cod(0x40) & Quant & tileWith(Coding)).expect(j2Ok)

proc inventedInfo() =
  ## `outputSize` takes what a program hands it.
  let info = file().peek.info
  doAssert outputSize(J2kInfo()) == 0
  for bad in [
    J2kRect(x: high(int64), width: 1, height: 1),
    J2kRect(y: high(int64), width: 1, height: high(int64)),
    J2kRect(x: -5, width: 10, height: 1),
    J2kRect(width: low(int64), height: 1),
  ]:
    var made = info
    made.image = bad
    doAssert outputSize(made) == 0
  for levels in [-1'i64, 33, high(int64), low(int64)]:
    var made = info
    made.mainLevels = levels
    doAssert outputSize(made) == 0
  for spacing in [0'i64, -1, 256, high(int64), low(int64)]:
    var made = info
    made.pixelSpacing = spacing
    doAssert outputSize(made) == 0
  for depth in [0'i64, -3, 39, high(int64)]:
    var made = info
    made.outputChannels[0].depth = depth
    for pixels in [j2pStored, j2pRgb8, j2pRgba8]:
      doAssert outputSize(made, J2kOptions(pixels: pixels)) == 0,
        $pixels & " of " & $depth
    made.components[0].depth = depth
    doAssert outputSize(made, J2kOptions(pixels: j2pComponents)) == 0
  for count in [-1'i64, low(int64)]:
    var made = info
    made.pixels = j2pRgb8
    made.storedChannels = count
    for pixels in [j2pStored, j2pRgb8, j2pRgba8]:
      doAssert outputSize(made, J2kOptions(pixels: pixels)) == 0,
        $pixels & " of " & $count

proc main*() =
  workedExample()
  badRequests()
  prefixes()
  profiles()
  labNumbers()
  labDepths()
  colours()
  paletteColumns()
  channelLists()
  brands()
  namedRefusals()
  partTenHint()
  jpxFiles()
  densities()
  densityBounds()
  densityWork()
  densityDecodes()
  codestreamWins()
  shortStreams()
  orderOfFaults()
  regionsOfInterest()
  packedHeaders()
  highThroughputStyles()
  inventedInfo()

when isMainModule:
  main()
