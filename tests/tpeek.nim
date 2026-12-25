## Checks `peekJ2k` and `outputSize`: the worked example of T.800 J.10, every reference picture
## against its manifest line, prefixes, made-up claims, bad requests, limits, and which fault is
## told when there are several.
## Without the calls it does not compile. Seen to fail with each of these taken out of the entry
## module alone: that the first failure stays; a feature told only with a refusal; each charge of a
## list; the place of a profile, and that no byte of it is charged; the depth and the sign of a
## palette's column; the refusals of the
## pixels and the tiles, and that the layout's comes before the pixels'; the status
## of a bad channel box, of the plan, of a negative limit, of cut tile-parts and of a cut box; that
## cut and bad tile-parts wait for the others; that a reduction above the levels leaves no output,
## and is not valid for a tile with more of them; either brand of a motion file and the name of a
## JPX one; and in `outputSize` the sample limit, the bound on the levels, either sum of the image's
## edges and the status of the plan. Also with the tiles across and down swapped, with the channels'
## list charged twice by the entry module, and with no memory for the layout in `outputSize`.
## `spacedPictures` was seen to fail with `pixelSpacing` not filled, with `outputSize` planning on
## the reference grid, and with the plan's output left there; `inventedInfo` with a stand-in that
## takes a spacing of 0 for 1.
## The regions of interest: seen to fail with the refusal of a shift taken out of
## `layout.tileComponent`, and with a shift of 0 refused there too.
## The High-throughput styles: seen to fail with their bit read only behind a CAP.
## The levels of a refused header: seen to fail with `coding.finish` clearing the header whole.
## And with one of the block styles that are read refused by the passes, or one of the others let
## through by the packets.
## The pictures with palettes, channel definitions and opacity: seen to fail, with the name of the
## file, with one of these refused again in channels.nim; and, in a copy of the manifest, with two meanings of rgb53bgr.jp2 swapped, with the opacity of rgb53alpha.jp2 called
## premultiplied, and with the depth or the sign of a channel of pal53depths.jp2 changed. Also
## with a component's depth in `J2kInfo` taken from the channel of its number.
## `memoryOfOtherChannels` was seen to fail with the copy of the output's channels in `J2kInfo`
## charged by the number of components.

import std/[assertions, sequtils, strutils, tables]
import nimJPEG2000io
import
  nimJPEG2000io/
    [budget, channels, coding, grid, jp2, layout, markers, parts, pixels, tile]
import refpics

const
  # T.800 J.10: 1 by 9 samples, one level of the 5/3 wavelet.
  Example =
    "\xFF\x4F\xFF\x51\x00\x29\x00\x00\x00\x00\x00\x01\x00\x00\x00\x09" &
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x09" &
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x07\x01\x01\xFF\x5C\x00" &
    "\x07\x40\x40\x48\x48\x50\xFF\x52\x00\x0C\x00\x00\x00\x01\x00\x01" &
    "\x04\x04\x00\x01\xFF\x90\x00\x0A\x00\x00\x00\x00\x00\x1E\x00\x01" &
    "\xFF\x93\xC7\xD4\x0C\x01\x8F\x0D\xC8\x75\x5D\xC0\x7C\x21\x80\x0F" &
    "\xB1\x76\xFF\xD9"
  SotAt = 0o104
  Quantisation = "\xFF\x5C\x00\x07\x40\x40\x48\x48\x50"
  Coding = "\xFF\x52\x00\x0C\x00\x00\x00\x01\x00\x01\x04\x04\x00\x01"
  Signature = "\x00\x00\x00\x0CjP  \x0D\x0A\x87\x0A"
  Unspecified = 65535'u16

func be(value: int64, width: int): string =
  result = ""
  for i in countdown(width - 1, 0):
    result.add char((value shr (i * 8)) and 0xFF)

func box(kind, content: string): string =
  be(8 + content.len, 4) & kind & content

func siz(
    width, height: int64, components: seq[string], tileWidth = width, rsiz = 0
): string =
  ## SOC and SIZ. A component is its three bytes: depth, spacing across and down.
  "\xFF\x4F\xFF\x51" & be(38 + 3 * components.len, 2) & be(rsiz, 2) & be(width, 4) &
    be(height, 4) & be(0, 8) & be(tileWidth, 4) & be(height, 4) & be(0, 8) &
    be(components.len, 2) & components.join

const
  Grey8 = "\x07\x01\x01"
  Deep = "\x10\x01\x01" ## 17 bits, which are refused.
  Header = box("ihdr", be(9, 4) & be(1, 4) & "\x00\x01\x07\x07\x00\x00")
  GreyColour = box("colr", "\x01\x00\x00" & be(17, 4))
  Tile = Example[SotAt .. ^1] ## The one tile-part of J.10, and EOC.

func stream(start: string): string =
  ## A picture of the coding of J.10 behind another SOC and SIZ.
  start & Quantisation & Coding & Tile

func file(
    boxes = GreyColour, codestream = Example, brand = "jp2 ", header = Header
): string =
  Signature & box("ftyp", brand & be(0, 4) & brand) & box("jp2h", header & boxes) &
    box("jp2c", codestream)

proc peek(data: string, options = J2kOptions()): J2kResult =
  result = peekJ2k(data.toOpenArrayByte(0, data.high), options)
  doAssert result.written == 0, "a peek writes nothing"
  doAssert (result.status == j2UnsupportedFeature) or result.feature == j2fUnspecified

proc expect(
    data: string, status: J2kStatus, feature = j2fUnspecified, options = J2kOptions()
): J2kResult {.discardable.} =
  result = data.peek(options)
  doAssert result.status == status and result.feature == feature,
    $result.status & " (" & $result.feature & ") instead of " & $status

proc least(isEnough: proc(memory: int64): bool): int64 =
  ## The smallest memory that is enough.
  var short = 0'i64
  result = 1'i64 shl 28
  while result - short > 1:
    let middle = (short + result) div 2
    if isEnough(middle):
      result = middle
    else:
      short = middle

proc leastMemory(data: string): int64 =
  ## The smallest `maxBytes` that is no limit for a peek at `data`.
  least(
    proc(memory: int64): bool =
      data.peek(J2kOptions(maxBytes: memory)).status != j2LimitReached
  )

proc listsAndTile(data: string, memory: int64): J2kStatus =
  ## Whether `memory` holds what a decode has when its tile starts: the lists of the headers, those of `J2kInfo` and the layout's, and then the memory of the tile.
  var
    budget: Budget
    wrapper: Wrapper
    canvas: Canvas
    styles: CodingSet
    header: MainHeader
    index: PartIndex
    channels: Channels
    request: Plan
    format: PixelFormat
    feature: J2kFeature
  template bytes(): untyped =
    data.toOpenArrayByte(0, data.high)

  template step(call: untyped) =
    if result == j2Ok:
      result = call

  result = initBudget(memory, DefaultMaxWork, DefaultMaxSamples, budget)
  step unwrap(bytes, budget, wrapper)
  step readMainHeader(bytes, wrapper.codestream, budget, canvas, styles, header)
  step readParts(bytes, wrapper.codestream, canvas, header, budget, styles, index)
  step readChannels(bytes, wrapper, canvas, budget, channels)
  let colours = if wrapper.colour.kind == ckNone: 0 else: 1
  step budget.charge(
    costMemory,
    canvas.components.len * sizeof(J2kComponent) +
      channels.sources.len * sizeof(J2kOutputChannel) + colours * sizeof(J2kColourSpace),
  )
  step plan(canvas, styles, J2kOptions(), budget, request, feature)
  step pixelFormat(
    request.output, canvas.components, channels.sources, request.pixelSpacing, budget,
    format,
  )
  step checkTiles(canvas, styles, request, format, channels, budget, feature)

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

const Refused = {
  # What stands in the way of each reference picture that cannot be decoded.
  # Of the block styles only the bypass and TERMALL do, also in a picture that has others too.
  "rgb53thin": j2fMultipleTiles,
  "rgb97thin": j2fMultipleTiles,
  "rgb53tiles": j2fMultipleTiles,
  "rgb97tiles": j2fMultipleTiles,
  "grey53offset": j2fMultipleTiles,
  "grey97offset": j2fMultipleTiles,
  "rgb53lrcp": j2fMultipleTiles,
  "rgb97lrcp": j2fMultipleTiles,
  "rgb53rlcp": j2fMultipleTiles,
  "rgb97rlcp": j2fMultipleTiles,
  "rgb53rpcl": j2fMultipleTiles,
  "rgb97rpcl": j2fMultipleTiles,
  "rgb53pcrl": j2fMultipleTiles,
  "rgb97pcrl": j2fMultipleTiles,
  "rgb53cprl": j2fMultipleTiles,
  "rgb97cprl": j2fMultipleTiles,
  "rgb53tpr": j2fMultipleTiles,
  "rgb53tpl": j2fMultipleTiles,
  "rgb53tpc": j2fMultipleTiles,
  "rgb53tpturns": j2fMultipleTiles,
  "rgb53poc2": j2fMultipleTiles,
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
  "grey53sopephtiles": j2fMultipleTiles,
  "grey53ppm": j2fMultipleTiles,
  "grey53ppt": j2fMultipleTiles,
  "grey53pptsplit": j2fPpt,
  "grey53pptparts": j2fMultipleTiles,
  "grey53pptsop": j2fMultipleTiles,
  "grey53roi": j2fRgn,
  "grey53roitile": j2fMultipleTiles,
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
  var unseen = Refused
  var whole = 0
  for r in references():
    let
      options = J2kOptions(reduce: r.reduction)
      name = r.file.rsplit('.', 1)[0]
      peek = peekJ2k(r.fileBytes, options)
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
    let spacing = if name == "rgb53all2x2": 2 else: 1
    let width = (r.width + spacing - 1) div spacing
    let height = (r.height + spacing - 1) div spacing
    doAssert info.pixelSpacing == spacing, r.file
    doAssert info.output.width == width and info.output.height == height, r.file
    if r.reduction == 0:
      doAssert info.image.width == r.width and info.image.height == r.height, r.file
    info.checkComponents(
      r, hasPalette = name.startsWith("pal") or name.endsWith("palette")
    )
    info.checkChannels(r)
    doAssert info.mainLevels == r.levelsOf and info.mainLayers == r.layersOf, r.file
    var colours: seq[J2kColourKind]
    for space in info.colourSpaces:
      colours.add space.kind
    doAssert colours == r.colourOf, r.file
    let size = outputSize(info, options)
    doAssert size == width * height * info.pixelStride, r.file
    if not name.has(["sub", "all2x2", "mixed", "depths"]):
      # Those have other bytes in the manifest: planes of their own size, or 16 bits for all.
      doAssert size == r.byteLen, r.file
  doAssert unseen.len == 0, "not in the manifest: " & $unseen
  doAssert whole > 60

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
  doAssert most.feature == j2fMultipleTiles and most.info.output.width == 15
  let past = peekJ2k(data, J2kOptions(reduce: 3))
  doAssert past.feature == j2fMultipleTiles, "the picture is refused all the same"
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
    "grey53sop.j2k": j2fSop,
  }:
    let data = reference(name, 0).fileBytes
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

proc hugeClaims() =
  # In little memory, so nothing is made for the samples or components a file only claims.
  let little = J2kOptions(maxBytes: 20_000)
  let side = (1'i64 shl 32) - 1
  let huge = siz(side, side, @[Grey8]).stream
  doAssert huge.len < 101
  let r = huge.expect(j2LimitReached, options = little)
  doAssert r.info.image == J2kRect(width: side, height: side)
  doAssert r.info.output == r.info.image and outputSize(r.info) == 0
  # A limit can be raised, but 2^64 bytes are beyond any number here.
  let most = J2kOptions(maxSamples: high(int64), maxBytes: high(int64))
  huge.expect(j2LimitReached, options = most)
  doAssert outputSize(r.info, most) == 0
  # The size of one corner of it is no trouble.
  let corner = J2kOptions(region: J2kRect(x: side - 5, y: 7, width: 9, height: 4))
  doAssert outputSize(r.info, corner) == 5 * 4
  # 16384 components, of which the bytes are missing.
  let many =
    "\xFF\x4F\xFF\x51" & be(38 + 3 * 16384, 2) & Example[6 .. 39] & be(16384, 2)
  doAssert many.len < 100
  many.expect(j2CutData, options = little)
  file(
    codestream = many,
    header = box("ihdr", be(side, 4) & be(side, 4) & "\x40\x00\x07\x07\x00\x00"),
  )
    .expect(j2CutData, options = little)
  # All there, they are told and refused.
  var components: seq[string]
  for _ in 0 ..< 16384:
    components.add Deep
  let whole = siz(1, 9, components).stream
  doAssert whole.expect(j2UnsupportedFeature, j2fSampleDepth).info.pixelStride ==
    4 * 16384
  whole.expect(j2LimitReached, options = little)

proc listsAreCharged() =
  ## The least memory for a peek at many components is what its lists take, where a refusal
  ## keeps the memory of a decode out of it.
  const Count = 2000
  var components: seq[string]
  for _ in 0 ..< Count:
    components.add Deep
  let data = siz(1, 9, components).stream
  let enough = data.leastMemory
  data.expect(
    j2UnsupportedFeature, j2fSampleDepth, options = J2kOptions(maxBytes: enough)
  )
  # Kept: the canvas, the sources and the layout. Copied for the caller: the components, the
  # channels and the output's channels.
  let lists =
    Count * (
      sizeof(Component) + sizeof(ChannelSource) + sizeof(J2kComponent) +
      sizeof(J2kChannel) + 2 * sizeof(J2kOutputChannel)
    )
  doAssert enough in lists .. lists + 1000, $enough & " instead of " & $lists

proc tileIsAddedToTheLists() =
  ## Nothing else is still held when the memory of the tile is tried: not the list that the
  ## layout of the pixels was made from.
  for count in [1, 3, 200]:
    var components: seq[string]
    for _ in 0 ..< count:
      components.add Grey8
    let data = siz(1, 9, components).stream
    let needed = least(
      proc(memory: int64): bool =
        data.listsAndTile(memory) == j2Ok
    )
    doAssert data.leastMemory == needed, $count & " components"

proc memoryOfOtherChannels() =
  ## The same of files whose channels are not their components: the lists are as long as the
  ## channels are many, and the palette stays where it is.
  func text(data: seq[byte]): string =
    data.mapIt(char(it)).join
  let mapped = file(box("cmap", repeat("\0\0\0\0", 200)))
  for (name, file) in {
    "200 of one component": mapped,
    "pal53rgb.jp2": reference("pal53rgb.jp2", 0).fileBytes.text,
    "pal53depths.jp2": reference("pal53depths.jp2", 0).fileBytes.text,
    "pal53direct.jp2": reference("pal53direct.jp2", 0).fileBytes.text,
    "rgb53alpha.jp2": reference("rgb53alpha.jp2", 0).fileBytes.text,
  }:
    let data = file # For the closure.
    let needed = least(
      proc(memory: int64): bool =
        data.listsAndTile(memory) == j2Ok
    )
    doAssert data.leastMemory == needed, name

proc memoryOfASample() =
  ## The doc of `maxBytes` gives 16 to 19 bytes. This picture has one level.
  let data = siz(1000, 1000, @[Grey8, Grey8, Grey8]).stream
  let bytes = data.leastMemory
  doAssert bytes in 16 * 3_000_000'i64 .. 19 * 3_000_000'i64, $bytes

proc limits() =
  for options in [
    J2kOptions(maxHeight: 8),
    J2kOptions(maxSamples: 8),
    J2kOptions(maxBytes: 1),
    J2kOptions(maxWork: 1),
  ]:
    file().expect(j2LimitReached, options = options)
  file().expect(j2Ok, options = J2kOptions(maxWidth: 1, maxHeight: 9, maxSamples: 9))
  let info = file().peek.info
  for options in [J2kOptions(maxHeight: 8), J2kOptions(maxSamples: 8)]:
    doAssert outputSize(info, options) == 0, "no pixels come of it"
  # The memory of the decode counts: the headers alone take far less than its block buffers.
  let r = file().expect(j2LimitReached, options = J2kOptions(maxBytes: 50_000))
  doAssert r.info.outputChannels.len == 1
  file().expect(j2Ok, options = J2kOptions(maxBytes: 150_000))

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
  for (number, kind) in {16: j2cSrgb, 17: j2cGrey, 18: j2cSycc, 12: j2cUnknown}:
    let info = file(box("colr", "\x01\x00\x00" & be(number, 4))).peek.info
    doAssert info.colourSpaces == @[J2kColourSpace(kind: kind, enumCs: uint32(number))]
  doAssert file("").expect(j2Ok).info.colourSpaces.len == 0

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
  # A column that is deeper than what is written, though the component is not.
  let deep = box("pclr", "\x00\x01\x03\x07\x10\x07" & "\1\2\3\4\5")
  file(GreyColour & deep & mapping).expect(j2UnsupportedFeature, j2fSampleDepth)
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

proc orderOfFaults() =
  let tiled = siz(2, 9, @[Grey8], tileWidth = 1)
  let opacity = box("cdef", be(1, 2) & be(0, 2) & be(1, 2) & be(0, 2))
  # A marker that is refused comes before all that is found out later, and is named.
  let dco = "\xFF\x70\x00\x03\x00"
  let refusedMarker = siz(1, 9, @[Deep, Deep]) & dco & Quantisation & Coding & Tile
  let r = refusedMarker.expect(
    j2UnsupportedFeature, j2fPart2AnnexB, options = J2kOptions(reduce: 9)
  )
  doAssert r.marker == 0xFF70
  # So does a change of the packet order come before a reduction and what the pixels refuse,
  # but the plan that refuses it knows no marker.
  let poc = "\xFF\x5F\x00\x09\x00\x00\x00\x01\x02\x01\x00"
  let changed = siz(1, 9, @[Deep, Deep]) & poc & Quantisation & Coding & Tile
  let c = changed.expect(j2UnsupportedFeature, j2fPoc, options = J2kOptions(reduce: 9))
  doAssert c.marker == 0
  # The settings of a single component are read, and stand in nobody's way.
  let coc = "\xFF\x53\x00\x09\x00\x00\x01\x04\x04\x00\x01"
  (siz(1, 9, @[Grey8]) & coc & Quantisation & Coding & Tile).expect(j2Ok)
  # A main header refused at its end, for a second COC, still tells the levels of its COD.
  let twice = siz(1, 9, @[Grey8]) & coc & coc & Quantisation & Coding & Tile
  doAssert twice.expect(j2BadHeader).info.mainLevels == 1
  # A component with the other wavelet does: it is refused by name, or not legal where the
  # component transform takes it.
  let unlike =
    "\xFF\x53\x00\x09\x01\x00\x01\x04\x04\x00\x00" & "\xFF\x5D\x00\x0C\x01\x42" &
    repeat("\x48\x00", 4)
  (siz(1, 9, @[Grey8, Grey8]) & Quantisation & Coding & unlike & Tile).expect(
    j2UnsupportedFeature, j2fCoc
  )
  let three = siz(1, 9, @[Grey8, Grey8, Grey8]) & Quantisation
  (three & Coding & unlike & Tile).expect(j2UnsupportedFeature, j2fCoc)
  (three & Coding[0 .. 7] & "\x01" & Coding[9 .. ^1] & unlike & Tile).expect(
    j2BadHeader
  )
  # Layout, pixels, output, tiles.
  let two = siz(2, 9, @[Deep], tileWidth = 1).stream
  file(opacity, two).expect(j2UnsupportedFeature, j2fMultipleTiles)
  let deep = siz(1, 9, @[Deep]).stream
  file(opacity, deep).expect(j2UnsupportedFeature, j2fSampleDepth)
  let transformed = Coding[0 .. 7] & "\x01" & Coding[9 .. ^1]
  (siz(1, 9, @[Deep]) & Quantisation & transformed & Tile).expect(
    j2UnsupportedFeature, j2fSampleDepth
  )
  let layered = Coding[0 .. 6] & "\x02" & transformed[8 .. ^1]
  (siz(1, 9, @[Grey8]) & Quantisation & layered & Tile).expect(j2BadHeader)
  let onlyLayers = Coding[0 .. 6] & "\x02" & Coding[8 .. ^1]
  (siz(1, 9, @[Grey8]) & Quantisation & onlyLayers & Tile).expect(j2Ok)
  # A box that cannot be read stops more than a feature does.
  file(box("cdef", "\x00"), two).expect(j2BadBox)
  # A request that is not valid comes before what is not built.
  deep.expect(j2InvalidRequest, options = J2kOptions(reduce: 2))
  # Cut data and a fault behind the first tile-part are told when nothing else is in the way.
  let cut = Example[0 .. ^9]
  let half = cut.expect(j2CutData)
  doAssert outputSize(half.info) == 9 and half.info.output.height == 9
  deep[0 .. ^9].expect(j2UnsupportedFeature, j2fSampleDepth)
  cut.expect(j2InvalidRequest, options = J2kOptions(reduce: 2))
  let junk = (Example[0 .. ^3] & "junk").expect(j2BadHeader)
  doAssert outputSize(junk.info) == 9
  (deep[0 .. ^3] & "junk").expect(j2UnsupportedFeature, j2fSampleDepth)
  tiled.stream.expect(j2UnsupportedFeature, j2fMultipleTiles)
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
  ## A shift is refused wherever its RGN stands; the four reference pictures with regions are
  ## held to the same by `referencePictures`.
  let start = siz(1, 9, @[Grey8, Grey8, Grey8])
  for shift in [0, 7]:
    for data in [
      start & rgn(1, shift) & Quantisation & Coding & Tile,
      start & Quantisation & Coding & tileWith(rgn(1, shift)),
    ]:
      if shift == 0:
        data.expect(j2Ok)
      else:
        data.expect(j2UnsupportedFeature, j2fRgn)

proc packedHeaders() =
  ## Packet headers in PPM or PPT are refused by the plan, which knows no marker.
  let start = siz(1, 9, @[Grey8]) & Coding & Quantisation
  let ppm = "\xFF\x60" & be(8, 2) & "\x00" & be(1, 4) & "\xC7"
  # Also when the bytes of a count are missing: they may only cost a part of the picture.
  for packed in [ppm, "\xFF\x60" & be(7, 2) & "\x00" & be(1, 4)]:
    let r = (start & packed & Tile).expect(j2UnsupportedFeature, j2fPpm)
    doAssert r.marker == 0 and r.info.output.height == 9
  doAssert (start & ppm & ppm & Tile).expect(j2BadHeader).marker == 0xFF60
  let tile = tileWith("\xFF\x61" & be(4, 2) & "\x00\xC7")
  doAssert (start & tile).expect(j2UnsupportedFeature, j2fPpt).marker == 0
  # Both are bad in the tile-part, which is told when nothing else is in the way.
  (start & ppm & tile).expect(j2UnsupportedFeature, j2fPpm)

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
      cod(style) & Quantisation & Tile,
      Quantisation & Coding & coc(style) & Tile,
      Quantisation & Coding & tileWith(cod(style)),
      Quantisation & Coding & tileWith(coc(style)),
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
  (start & cod(0x40) & Quantisation & tileWith(Coding)).expect(j2Ok)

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
    doAssert outputSize(made) == 0

proc main*() =
  workedExample()
  referencePictures()
  tilesOfAGrid()
  offsets()
  moreThanTheLevels()
  regions()
  spacedPictures()
  badRequests()
  prefixes()
  hugeClaims()
  listsAreCharged()
  tileIsAddedToTheLists()
  memoryOfOtherChannels()
  memoryOfASample()
  limits()
  profiles()
  colours()
  paletteColumns()
  channelLists()
  brands()
  jpxFiles()
  codestreamWins()
  shortStreams()
  orderOfFaults()
  regionsOfInterest()
  packedHeaders()
  highThroughputStyles()
  inventedInfo()

when isMainModule:
  main()
