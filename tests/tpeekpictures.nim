## Checks `peekJ2k` and `outputSize` on pictures: every reference picture against its manifest
## line, with the table of those that are refused, and the levels, layers, colours, channels,
## regions and spacings of them.
## Seen to fail with each of these taken out of the entry module alone: that a reduction above the
## levels leaves no output, and is not valid for a tile with more of them. Also with the tiles
## across and down swapped, and with one of the block styles that are read refused by the passes,
## or one of the others let through by the packets.
## The pictures with palettes, channel definitions and opacity: seen to fail, with the name of the
## file, with one of these refused again in channels.nim; and, in a copy of the manifest, with two
## meanings of rgb53bgr.jp2 swapped, with the opacity of rgb53alpha.jp2 called premultiplied, and
## with the depth or the sign of a channel of pal53depths.jp2 changed. Also with a component's
## depth in `J2kInfo` taken from the channel of its number. `spacedPictures` was seen to fail with
## `pixelSpacing` not filled, with `outputSize` planning on the reference grid, and with the
## plan's output left there.
## Palette counts fail to compile without the field and fail when it is left at zero.
## Reporting the palette unconditionally makes the unused palette case fail.

import std/[assertions, math, sequtils, strutils, tables]
import nimJPEG2000io
import decoding except file, stream
import peeking, refpics

const Refused = {
  # What stands in the way of each reference picture that cannot be decoded.
  # Of the block styles only the bypass and TERMALL do, also in a picture that has others too.
  "rgb53cprl": j2fCprl,
  "rgb97cprl": j2fCprl,
  "rgb53tpc": j2fCprl,
  "rgb53poc2": j2fPoc,
  "rgb53poc3": j2fPoc,
  "rgb53pocmain": j2fPoc,
  "grey53bypass": j2fBypass,
  "grey53bypass64": j2fBypass,
  "grey53bypasslayers": j2fBypass,
  "grey53bypasstermall": j2fBypass,
  "grey53allstyles": j2fBypass,
  "grey53allstyles64": j2fBypass,
  "grey53termall": j2fTermAll,
  "grey53termalllayers": j2fTermAll,
  "grey53termallcausal": j2fTermAll,
  "grey53termallpterm": j2fTermAll,
  "grey53resettermall": j2fTermAll,
  "grey53sop": j2fSop,
  "grey53eph": j2fEph,
  "grey53sopeph": j2fSop,
  "grey53sopephtiles": j2fSop,
  "grey53ppm": j2fPpm,
  "grey53ppt": j2fPpt,
  "grey53pptsplit": j2fPpt,
  "grey53pptparts": j2fPpt,
  "grey53pptsop": j2fPpt,
  "grey53roi": j2fRgn,
  "grey53roitile": j2fRgn,
  "grey53roiwholecomponent": j2fRgn,
  "rgb53roi": j2fRgn,
}.toTable

func has(name: string, parts: openArray[string]): bool =
  result = false
  for part in parts:
    result = result or part in name

func levelsOf(r: Reference): int64 =
  ## The levels that tools/fixtures.py and tools/fixtures_opj.py ask for. Pillow gives a tiny
  ## picture fewer than the five it gives the others. Those whose line has meanings have two.
  if r.file.has(["level0", "size1x1", "size1x9", "size17x1", "allstyles64"]):
    0
  elif r.file.has(["size2x2"]):
    1
  elif r.meaning.len > 0 or r.file.endsWith(".j2k") and not r.file.has(["raw"]) or
      r.file.has(["thin", "tiles", "offset", "lrcp", "rlcp", "rpcl", "pcrl", "cprl"]):
    2
  else:
    5

func layersOf(r: Reference): int64 =
  if r.file.has(["rgb53layers", "rgb97layers"]):
    3
  elif r.file.has(
    [
      "lrcp", "rlcp", "rpcl", "pcrl", "cprl", "mixed", "tpl", "onetpr", "poc", "layers",
      "ppm", "ppt", "sopeph",
    ]
  ):
    2
  else:
    1

func colourOf(r: Reference): seq[J2kColourKind] =
  if r.file.endsWith(".j2k"):
    @[]
  elif r.file.startsWith("grey") or r.file == "pal53grey.jp2":
    @[j2cGrey]
  else:
    @[j2cSrgb]

func refusalOf(name: string): J2kFeature =
  ## `j2fUnspecified` for a picture that can be decoded.
  Refused.getOrDefault(name, j2fUnspecified)

func sizComponents(file: seq[byte]): seq[J2kComponent] =
  ## The components as the SIZ of the codestream in `file` gives them (T.800 A.5.1), read here
  ## without the library.
  const
    Csiz = 40 # Bytes behind the start of SOC.
    First = Csiz + 2 # Ssiz, XRsiz and YRsiz of each component follow.
  let start = file.mapIt(char(it)).join.find("\xFF\x4F\xFF\x51")
  doAssert start >= 0, "no codestream"
  let count = int(file[start + Csiz]) * 256 + int(file[start + Csiz + 1])
  result = @[]
  for c in 0 ..< count:
    let at = start + First + 3 * c
    result.add J2kComponent(
      depth: int64(file[at] and 0x7F) + 1,
      signed: file[at] > 0x7F,
      xSpacing: int64(file[at + 1]),
      ySpacing: int64(file[at + 2]),
    )

proc checkComponents(info: J2kInfo, r: Reference, hasPalette: bool) =
  ## Depths, signs and spacings. The manifest gives those of the channels, which are the
  ## components of every picture without a palette.
  if hasPalette:
    let own = r.fileBytes.sizComponents
    doAssert info.components == own, r.file & ": " & $info.components & ", not " & $own
  else:
    doAssert info.components.len == r.channels, r.file
    for c, layout in r.layout:
      let expected = J2kComponent(
        depth: layout.depth,
        signed: layout.signed,
        xSpacing: layout.dx,
        ySpacing: layout.dy,
      )
      doAssert info.components[c] == expected, r.file & ", component " & $c

proc checkChannels(info: J2kInfo, r: Reference) =
  ## What the channels mean, where the manifest says it, and that the output has their depths
  ## and signs, also of a picture that is refused.
  const Kinds: array[MeaningKind, J2kChannelKind] = [
    mColour: j2chColour,
    mOpacity: j2chOpacity,
    mPremultiplied: j2chPremultipliedOpacity,
    mUnspecified: j2chUnspecified,
  ]
  doAssert info.channels.len == r.channels, r.file
  for c, meaning in r.meaning:
    let expected = J2kChannel(
      index: c, kind: Kinds[meaning.kind], association: uint16(meaning.association)
    )
    let told = info.channels.filterIt(it.index == c)
    doAssert told == @[expected], r.file & ", channel " & $c & ": " & $told
  doAssert info.outputChannels.len == r.channels, r.file
  var offset = 0'i64
  for c, layout in r.layout:
    let bytes = if layout.depth <= 8: 1 else: 2
    let expected = J2kOutputChannel(
      offset: offset,
      depth: layout.depth,
      signed: layout.signed,
      bytes: bytes,
      xRepeat: layout.dx div info.pixelSpacing,
      yRepeat: layout.dy div info.pixelSpacing,
    )
    let told = info.outputChannels[c]
    doAssert told == expected, r.file & ", channel " & $c & ": " & $told
    offset += bytes
  doAssert info.pixelStride == offset, r.file

proc referencePictures() =
  const PaletteCounts = {
    "pal53rgb.jp2": 200'i64,
    "pal53grey.jp2": 64'i64,
    "pal53depths.jp2": 32'i64,
    "pal53index4.jp2": 10'i64,
    "pal53direct.jp2": 16'i64,
    "pal53bgr.jp2": 8'i64,
    "jpx53palette.jpf": 48'i64,
  }.toTable
  var unseen = Refused
  var whole = 0
  var decoder: J2kDecoder
  for r in references():
    let
      options = J2kOptions(reduce: r.reduction)
      name = r.file.rsplit('.', 1)[0]
      data = r.fileBytes
      peek = peekJ2k(data, options)
      info = peek.info
    let feature = name.refusalOf
    doAssert peek.feature == feature, r.file & ": " & peek.describe
    if feature == j2fUnspecified:
      doAssert peek.ok, r.file & ": " & peek.describe
      inc whole
    else:
      doAssert peek.status == j2UnsupportedFeature, r.file & ": " & peek.describe
      unseen.del name
    # The manifest gives the size on the reference grid.
    let spacing = if "all2x2" in name: 2 else: 1
    let width = ceilDiv(r.x + r.width, spacing) - ceilDiv(r.x, spacing)
    let height = ceilDiv(r.y + r.height, spacing) - ceilDiv(r.y, spacing)
    doAssert info.pixelSpacing == spacing, r.file
    doAssert info.output.width == width and info.output.height == height, r.file
    if r.reduction == 0:
      doAssert info.image.width == r.width and info.image.height == r.height, r.file
    let entries = PaletteCounts.getOrDefault(r.file)
    doAssert info.paletteEntries == entries, r.file & " peek palette entries"
    info.checkComponents(r, hasPalette = entries > 0)
    info.checkChannels(r)
    doAssert info.mainLevels == r.levelsOf and info.mainLayers == r.layersOf, r.file
    var colours: seq[J2kColourKind]
    for space in info.colourSpaces:
      colours.add space.kind
    doAssert colours == r.colourOf, r.file
    let size = outputSize(info, options)
    doAssert size == width * height * info.pixelStride, r.file
    var pixels = newSeq[byte](if entries > 0: size else: 0)
    let decoded = decoder.decodeJ2k(data, pixels, options)
    if entries > 0:
      doAssert decoded.ok, r.file & ": " & decoded.describe
    doAssert decoded.info.paletteEntries == entries, r.file & " decode palette entries"
    if not name.has(["sub", "all2x2", "mixed", "depths"]):
      # Those have other bytes in the manifest: planes of their own size, or 16 bits for all.
      doAssert size == r.byteLen, r.file
  doAssert unseen.len == 0, "not in the manifest: " & $unseen
  doAssert whole > 60

proc paletteHeaders() =
  const
    TwoEntries = box("pclr", "\0\2\1\7ab")
    ThreeEntries = box("pclr", "\0\3\1\7xyz")
    WideEntry = box("pclr", "\0\1\1\x93\xFA\xBC\xDE")
    DeepEntry = box(
      "pclr",
      "\0\1\3\x1F\xA0\x25" & "\xFE\xDC\xBA\x98" & "\xFF\0\0\0\1" & "\xDF\xFD\xFC\xFB\xFA",
    )
    DeepMapping = box("cmap", "\0\0\0\0" & "\0\0\1\0" & "\0\0\1\1" & "\0\0\1\2")
    Direct = box("cmap", "\0\0\0\0")
    Mixed = box("cmap", "\0\0\0\0\0\0\1\0")
    Common = GreyColour & TwoEntries & Mixed
    Jpx = file(Common, brand = "jpx ")
  for (label, data, count, status) in [
    ("unused", file(GreyColour & TwoEntries & Direct), 0'i64, j2Ok),
    ("missing mapping", file(GreyColour & TwoEntries), 0'i64, j2BadBox),
    ("mixed JP2", file(Common), 2'i64, j2Ok),
    ("JPX jp2h", Jpx, 2'i64, j2Ok),
    (
      "JPX jpch",
      file(GreyColour, brand = "jpx ") & box("jpch", ThreeEntries & Mixed),
      3'i64,
      j2Ok,
    ),
    ("JPX replacement", Jpx & box("jpch", ThreeEntries), 3'i64, j2Ok),
    ("20-bit column", file(GreyColour & WideEntry & Mixed), 1'i64, j2Ok),
    (
      "32-, 33- and 38-bit columns",
      file(GreyColour & DeepEntry & DeepMapping),
      1'i64,
      j2Ok,
    ),
  ]:
    let peek = data.expect(status)
    doAssert peek.info.paletteEntries == count, label & " peek palette entries"
    var pixels = newSeq[byte](outputSize(peek.info))
    let decoded = decodeJ2k(data.toOpenArrayByte(0, data.high), pixels)
    doAssert decoded.status == status and decoded.feature == j2fUnspecified,
      label & ": " & decoded.describe
    doAssert decoded.info.paletteEntries == count, label & " decode palette entries"
    if label == "20-bit column":
      doAssert peek.info.pixelStride == 5 and decoded.written == 45
      for at in countup(1, pixels.high, 5):
        doAssert pixels[at .. at + 3] == @[0xDE'u8, 0xBC, 0xFA, 0xFF]

    if label == "32-, 33- and 38-bit columns":
      # An incorrect four-byte load for the five-byte file values changes these bytes.
      const expected = [
        0x98'u8, 0xBA, 0xDC, 0xFE, 1, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFA, 0xFB, 0xFC,
        0xFD, 0x1F, 0, 0, 0,
      ]
      doAssert peek.info.pixelStride == 21 and decoded.written == 189
      for at in countup(1, pixels.high, 21):
        doAssert pixels[at .. at + 19] == @expected

  let invalid = J2kOptions(reduce: 2)
  let refused = Jpx.expect(j2InvalidRequest, options = invalid)
  doAssert refused.info.paletteEntries == 2, "refused peek palette entries"
  var empty: array[0, byte]
  let decoded = decodeJ2k(Jpx.toOpenArrayByte(0, Jpx.high), empty, invalid)
  doAssert decoded.status == j2InvalidRequest
  doAssert decoded.info.paletteEntries == 2, "refused decode palette entries"

proc tilesOfAGrid() =
  let across = siz(2, 9, @[Grey8], tileWidth = 1).stream.peek.info
  doAssert across.tilesAcross == 2 and across.tilesDown == 1

proc offsets() =
  ## The picture lies at 5, 3 on the reference grid and its tiles start at 2, 1.
  let info = peekJ2k(reference("grey53offset.jp2", 0).fileBytes).info
  doAssert info.image == J2kRect(x: 5, y: 3, width: 61, height: 43)
  doAssert info.firstTile == J2kRect(x: 2, y: 1, width: 32, height: 24)
  doAssert info.tilesAcross == 2 and info.tilesDown == 2
  doAssert info.output == info.image, "the output's position is absolute"

proc moreThanTheLevels() =
  ## No pixels come of a reduction above the levels, also when something else is refused.
  let data = reference("grey53offset.jp2", 0).fileBytes
  let most = peekJ2k(data, J2kOptions(reduce: 2))
  doAssert most.ok and most.info.output.width == 15
  let past = peekJ2k(data, J2kOptions(reduce: 3))
  doAssert past.status == j2InvalidRequest, "the request comes before the tiles"
  doAssert past.info.output == J2kRect() and past.info.pixelStride == 1
  for r in references():
    if r.reduction == 0:
      let file = r.fileBytes
      for reduce in 0 .. 6:
        let options = J2kOptions(reduce: reduce)
        let info = peekJ2k(file, options).info
        let bytes = info.output.width * info.output.height * info.pixelStride
        doAssert outputSize(info, options) == bytes, r.file & " at " & $reduce
  # A tile with a level more than the main header gives does not raise the bound.
  let own =
    "\xFF\x52\x00\x0C\x00\x00\x00\x01\x00\x02\x04\x04\x00\x01" &
    "\xFF\x5C\x00\x0A\x40\x48\x48\x50\x48\x48\x50\x48"
  let deeper =
    Example[0 ..< SotAt + 6] & be(0x1E + own.len, 4) & Example[
      SotAt + 10 ..< SotAt + 12
    ] & own & Example[SotAt + 12 .. ^1]
  deeper.expect(j2Ok, options = J2kOptions(reduce: 1))
  let r = deeper.expect(j2InvalidRequest, options = J2kOptions(reduce: 2))
  doAssert r.info.output == J2kRect() and r.info.mainLevels == 1
  # One with a level less is not valid either, and has no output, which the headers of the
  # picture alone do not tell.
  let flat =
    "\xFF\x52\x00\x0C\x00\x00\x00\x01\x00\x00\x04\x04\x00\x01" &
    "\xFF\x5C\x00\x04\x40\x40"
  let lower =
    Example[0 ..< SotAt + 6] & be(0x1E + flat.len, 4) &
    Example[SotAt + 10 ..< SotAt + 12] & flat & Example[SotAt + 12 .. ^1]
  let none = lower.expect(j2InvalidRequest, options = J2kOptions(reduce: 1))
  doAssert none.info.output == J2kRect() and none.info.mainLevels == 1
  doAssert lower.peek.info.output.height == 9

proc regions() =
  let data = reference("rgb53.jp2", 0).fileBytes
  let info = peekJ2k(data).info
  for reduce in 0 .. 5:
    for region in [
      J2kRect(),
      J2kRect(x: 20, y: 11, width: 9, height: 7),
      J2kRect(x: 60, y: 42, width: 1, height: 1),
      J2kRect(x: 1, y: 1, width: 1, height: 1),
      J2kRect(x: 50, y: 40, width: 1000, height: high(int64)),
    ]:
      let options = J2kOptions(region: region, reduce: reduce)
      let peek = peekJ2k(data, options)
      doAssert peek.ok, peek.describe
      let output = peek.info.output
      doAssert outputSize(info, options) == 3 * output.width * output.height
  let part = J2kOptions(region: J2kRect(x: 20, y: 11, width: 9, height: 7), reduce: 1)
  doAssert peekJ2k(data, part).info.output == J2kRect(x: 10, y: 6, width: 5, height: 3)
  doAssert outputSize(info, part) == 45
  # Between two points of the reduced grid.
  let none = J2kOptions(region: J2kRect(x: 1, y: 1, width: 1, height: 1), reduce: 2)
  doAssert peekJ2k(data, none).ok and outputSize(info, none) == 0

proc spacedPictures() =
  ## All components of the first picture are spaced 2 by 2, so it is shown at half the size of
  ## its reference grid, and each of its samples covers one pixel.
  let data = reference("rgb53all2x2.j2k", 0).fileBytes
  let whole = peekJ2k(data)
  let info = whole.info
  doAssert whole.ok, whole.describe
  doAssert info.image == J2kRect(width: 31, height: 23) and info.pixelSpacing == 2
  doAssert info.output == J2kRect(width: 16, height: 12)
  doAssert outputSize(info) == 16 * 12 * 3
  for channel in info.outputChannels:
    doAssert channel.xRepeat == 1 and channel.yRepeat == 1
  for reduce in 0 .. int(info.mainLevels):
    for region in [
      J2kRect(),
      J2kRect(x: 3, y: 5, width: 9, height: 7),
      J2kRect(x: 30, y: 22, width: 1, height: 1),
      J2kRect(x: 1, y: 1, width: 1, height: 1),
    ]:
      let options = J2kOptions(region: region, reduce: reduce)
      let peek = peekJ2k(data, options)
      doAssert peek.ok, peek.describe
      let output = peek.info.output
      doAssert outputSize(info, options) == 3 * output.width * output.height,
        $options.region
      doAssert outputSize(peek.info) == 16 * 12 * 3,
        "the options of the peek do not matter"
  let part = J2kOptions(region: J2kRect(x: 3, y: 5, width: 9, height: 7))
  doAssert peekJ2k(data, part).info.output == J2kRect(x: 2, y: 3, width: 4, height: 3)
  let none = J2kOptions(region: J2kRect(x: 1, y: 1, width: 1, height: 1))
  let nothing = peekJ2k(data, none).info.output
  doAssert nothing.width == 0 and nothing.height == 0

  # A decode writes it, with the same info.
  var pixels = newSeq[byte](outputSize(info))
  let decoded = decodeJ2k(data, pixels)
  doAssert decoded.ok and decoded.written == pixels.len, decoded.describe
  doAssert decoded.info == info

  # Samples are counted in pixels, the sides on the reference grid.
  let least = J2kOptions(maxSamples: 16 * 12 * 3, maxWidth: 31, maxHeight: 23)
  doAssert peekJ2k(data, least).ok
  doAssert outputSize(info, least) == 16 * 12 * 3
  for options in [
    J2kOptions(maxSamples: 16 * 12 * 3 - 1),
    J2kOptions(maxWidth: 30),
    J2kOptions(maxHeight: 22),
  ]:
    doAssert peekJ2k(data, options).status == j2LimitReached
    doAssert outputSize(info, options) == 0

  # The first component alone does not tell the spacing, nor do two of one. A channel covers
  # its component's spacing over that of the pixels.
  for (components, spacing) in {
    @["\x07\x02\x02", "\x07\x04\x04", "\x07\x04\x04"]: 2'i64,
    @["\x07\x04\x04", "\x07\x04\x04", "\x07\x02\x02"]: 2,
    @["\x07\x04\x04", "\x07\x04\x04", "\x07\x01\x01"]: 1,
    @["\x07\x02\x01", "\x07\x02\x01", "\x07\x02\x01"]: 1,
  }:
    let r = siz(16, 9, components).stream.expect(j2Ok)
    doAssert r.info.pixelSpacing == spacing
    doAssert r.info.output.width == 16 div spacing
    doAssert r.info.output.height == (9 + spacing - 1) div spacing
    for c, channel in r.info.outputChannels:
      let (dx, dy) = (int64(components[c][1]), int64(components[c][2]))
      doAssert (channel.xRepeat, channel.yRepeat) == (dx div spacing, dy div spacing),
        $components & ": " & $channel

proc main*() =
  referencePictures()
  paletteHeaders()
  tilesOfAGrid()
  offsets()
  moreThanTheLevels()
  regions()
  spacedPictures()

when isMainModule:
  main()
