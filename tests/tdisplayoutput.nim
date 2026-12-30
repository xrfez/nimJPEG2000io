## Checks display pixels through peek, outputSize and both decoders.
## With display planning bypassed, the grey fixture reports one stored channel.
## The missing-tile and stop checks fail if zero stored bytes are converted as ordinary samples.
## The spaced RGB fixture fails if packed RGB bypasses clearing missing tiles.
## The profile's memory fails if its values are converted by way of a second buffer.
## Limits told behind the faults a decode goes on behind fail limitsBeforeFaults, and colours
## looked at before the samples are counted fail refusals.
## Refusals, sample and memory bounds, and output sizing fail when their checks are bypassed.

import std/[assertions, sequtils, strutils]
import nimJPEG2000io
import channelmodel, decoding, refpics
from peeking import least, Signature

const Canary = 0xA5'u8

type Picture = object
  name: string
  order: array[3, int]
  alpha: int
  sycc, premultiplied: bool

func wrapped(data: string, width, height: int, colour: string): seq[byte] =
  let header = box("ihdr", be(height, 4) & be(width, 4) & "\x00\x03\x07\x07\x00\x00")
  toBytes(
    Signature & box("ftyp", "jp2 " & be(0, 4) & "jp2 ") &
      box("jp2h", header & box("colr", colour)) & box("jp2c", data)
  )

func asSycc(data: string, width, height: int): seq[byte] =
  wrapped(data, width, height, "\x01\x00\x00" & be(18, 4))

func ceiling(n, d: int): int =
  (n + d - 1) div d

func sampleAt(r: Reference, planes: seq[seq[int]], c, x, y: int): int =
  let
    layout = r.layout[c]
    (width, height) = r.channelSize(c)
    column = clamp(x div layout.dx - ceiling(r.x, layout.dx), 0, width - 1)
    row = clamp(y div layout.dy - ceiling(r.y, layout.dy), 0, height - 1)
    bias =
      if layout.signed:
        1 shl (layout.depth - 1)
      else:
        0
  planes[c][row * width + column] + bias

func roundByte(value: float64): byte =
  byte(clamp(value + 0.5, 0.0, 255.0))

func displayReference(
    p: Picture, r: Reference, raw: seq[seq[int]], area: J2kRect, rgba: bool
): seq[byte] =
  result = @[]
  for y in int(area.y) ..< int(area.y + area.height):
    for x in int(area.x) ..< int(area.x + area.width):
      let alpha =
        if p.alpha == -1:
          255
        else:
          r.sampleAt(raw, p.alpha, x, y)
      if p.sycc:
        let
          luma = float64(r.sampleAt(raw, 0, x, y))
          cb = float64(r.sampleAt(raw, 1, x, y) - 128)
          cr = float64(r.sampleAt(raw, 2, x, y) - 128)
          red = luma + 1.402 * cr
          blue = luma + 1.772 * cb
          green = (luma - 0.299 * red - 0.114 * blue) / 0.587
        result.add [roundByte(red), roundByte(green), roundByte(blue)]
      else:
        for c in p.order:
          let
            code = r.sampleAt(raw, c, x, y)
            top = (1 shl r.layout[c].depth) - 1
          if p.premultiplied and rgba:
            result.add(
              if alpha == 0:
                0'u8
              else:
                roundByte(255.0 * float64(code) / float64(alpha))
            )
          else:
            result.add byte((255 * code + top div 2) div top)
      if rgba:
        result.add byte(alpha)

proc checkLayout(info, stored: J2kInfo, count: int) =
  doAssert info.pixelStride == count and info.outputChannels.len == count and
    info.channels.len == count, "peek must describe packed display rows"
  doAssert stored.storedChannels == 0 and
    info.storedChannels == stored.outputChannels.len, "the file's own channel count"
  for i, sample in info.outputChannels:
    doAssert sample ==
      J2kOutputChannel(offset: i, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1),
      "display samples are unsigned bytes without repeats"
    let wanted =
      if i < 3:
        J2kChannel(index: i, kind: j2chColour, association: uint16(i + 1))
      else:
        J2kChannel(index: 3, kind: j2chOpacity)
    doAssert info.channels[i] == wanted, "display channel definitions"
  doAssert info.components == stored.components and
    info.colourSpaces == stored.colourSpaces and
    info.paletteEntries == stored.paletteEntries, "source metadata"

proc checkFixture(decoder: var J2kDecoder, p: Picture, reduce = 0, region = J2kRect()) =
  let
    r = reference(p.name, reduce)
    raw = r.sampleBytes.planes(r)
    original = r.fileBytes
    data =
      if p.sycc:
        let source = original.toText
        let stream = if p.name.endsWith(".j2k"): source else: source.codestream
        asSycc(stream, r.width, r.height)
      else:
        original
    stored = peekJ2k(data, J2kOptions(region: region, reduce: reduce))
  for pixels in [j2pRgb8, j2pRgba8]:
    let
      count = if pixels == j2pRgb8: 3 else: 4
      options = J2kOptions(pixels: pixels, region: region, reduce: reduce)
      peek = peekJ2k(data, options)
      expected = p.displayReference(r, raw, peek.info.output, pixels == j2pRgba8)
    doAssert peek.ok, p.name & ": " & peek.describe
    checkLayout(peek.info, stored.info, count)
    doAssert outputSize(peek.info, options) == expected.len and
      outputSize(stored.info, options) == expected.len,
      "display size from either layout"
    doAssert outputSize(peek.info) == 0, "stored size needs a stored peek"
    let got = decoder.decode(data, options)
    doAssert got.r.ok and got.r.info == peek.info, p.name & ": " & got.r.describe
    doAssert got.r.written == expected.len, "reported byte count"
    doAssert got.pixels == expected,
      "display samples from " & p.name & " " & $options.pixels

proc fixtures() =
  var decoder: J2kDecoder
  for name in [
    "grey53.jp2", "grey53u1.j2k", "grey53u10.j2k", "grey16bit53.jp2", "grey53s10.j2k"
  ]:
    decoder.checkFixture(Picture(name: name, alpha: -1))
  for name in ["rgb53.jp2", "rgb53raw.j2k", "rgb53tiles.jp2"]:
    decoder.checkFixture(Picture(name: name, order: [0, 1, 2], alpha: -1))
  for name in ["rgb53bgr.jp2", "pal53bgr.jp2"]:
    decoder.checkFixture(Picture(name: name, order: [2, 1, 0], alpha: -1))
  decoder.checkFixture(Picture(name: "greyalpha53.jp2", alpha: 1))
  decoder.checkFixture(Picture(name: "jpx53opacity.jpf", order: [0, 1, 2], alpha: 3))
  decoder.checkFixture(
    Picture(
      name: "rgb53premultiplied.jp2", order: [0, 1, 2], alpha: 3, premultiplied: true
    )
  )
  decoder.checkFixture(Picture(name: "rgb53.jp2", alpha: -1, sycc: true))
  let spaced = Picture(name: "rgb53sub2x2tiles.j2k", alpha: -1, sycc: true)
  decoder.checkFixture(spaced)
  let region = J2kRect(x: 3, y: 4, width: 20, height: 19)
  decoder.checkFixture(spaced, 1, region)
  decoder.checkFixture(
    Picture(name: "rgb53tiles.jp2", order: [0, 1, 2], alpha: -1), 1, region
  )

proc leastBytes(data: seq[byte], pixels: J2kPixels, forDecode: bool): int64 =
  least(
    proc(memory: int64): bool =
      let options = J2kOptions(pixels: pixels, maxBytes: memory)
      if forDecode:
        data.decode(options).r.ok
      else:
        peekJ2k(data, options).ok
  )

proc refusals() =
  let source = fixture("rgb53.jp2").toText.codestream
  let profile = wrapped(source, 61, 43, "\x02\x00\x00" & repeat('\0', 16) & "RGB ")
  let profiled = profile.decode(J2kOptions(pixels: j2pRgb8))
  doAssert profiled.r.ok and profiled.r.info.colourSpaces[0].kind == j2cIcc and
    profiled.pixels == reference("rgb53.jp2", 0).sampleBytes, "RGB profile is reported"
  for forDecode in [false, true]:
    doAssert profile.leastBytes(j2pRgb8, forDecode) ==
      profile.leastBytes(j2pStored, forDecode), "RGB with a profile needs no scratch"
  for signature in ["CMYK", "Lab "]:
    let
      data = wrapped(source, 61, 43, "\x02\x00\x00" & repeat('\0', 16) & signature)
      stored = data.decode
    doAssert stored.r.ok and stored.pixels == reference("rgb53.jp2", 0).sampleBytes
    for pixels in [j2pRgb8, j2pRgba8]:
      let options = J2kOptions(pixels: pixels)
      let peek = peekJ2k(data, options)
      doAssert peek.status == j2UnsupportedFeature and peek.feature == j2fDisplayChannels,
        "unsupported profile colour space"
      doAssert peek.info == stored.r.info,
        "a refused layout keeps the stored description"
      doAssert data.decode(options).r == peek
      let limited = peekJ2k(data, J2kOptions(pixels: pixels, maxSamples: 1))
      doAssert limited.status == j2LimitReached, "the stored sample limit comes first"
      if pixels == j2pRgba8:
        # One sample a pixel more than the file has: only the layout asked for passes the limit.
        let short = J2kOptions(pixels: pixels, maxSamples: 61 * 43 * 4 - 1)
        doAssert peekJ2k(data, short).status == j2LimitReached and
          data.decode(short).r.status == j2LimitReached,
          "too many samples come before colours that cannot be shown"
        let enough = J2kOptions(pixels: pixels, maxSamples: 61 * 43 * 4)
        doAssert peekJ2k(data, enough).feature == j2fDisplayChannels,
          "exact sample limit"
      let cut = data[0 ..< data.len - 2]
      let cutStored = peekJ2k(cut)
      doAssert cutStored.status == j2CutData and peekJ2k(cut, options) == cutStored,
        "an existing header fault comes first"
      doAssert cut.decode(options).r.written == 0,
        "an unsupported layout cannot be written"

func mosaicRgb(picture: Tiled): Tiled =
  ## Three independent copies of each tile's two packets, ordered by resolution.
  result = picture
  result.lead = picture.lead[0 ..< 42] & Grey8.repeat(3) & picture.lead[45 .. ^1]
  result.lead[5] = char(47)
  result.lead[41] = char(3)
  for part in result.parts.mitems:
    part.packets = part.packets[0 ..< 4].repeat(3) & part.packets[4 .. ^1].repeat(3)

proc missingAndCut() =
  let grey = mosaic([tkPlain, tkPlain, tkPlain, tkPlain], 2)
  for signed in [false, true]:
    var picture = if signed: grey else: grey.mosaicRgb
    if signed:
      picture.lead[42] = char(0x87)
    func file(p: Tiled, signed: bool): seq[byte] =
      if signed:
        p.toBytes
      else:
        asSycc(p.toBytes.toText, 4, 4)
    var
      missing = picture
      short = picture
      bad = picture
    missing.parts.delete(1)
    let low = if signed: 4 else: 12
    short.parts[1].packets.setLen(low)
    bad.parts[1].header = "\xFF\x5C\x00\x04\x40\x40"
    for pixels in [j2pRgb8, j2pRgba8]:
      let
        options = J2kOptions(pixels: pixels)
        full = picture.file(signed).decode(options)
        cut = picture.file(signed)
        past = cut.toText.find("\xFF\x90", cut.toText.find("\xFF\x90") + 2)
      doAssert full.r.ok and full.tileCount == 4
      let gone = missing.file(signed).decode(options)
      doAssert gone.r.status == j2CutData and gone.r.written == full.r.written
      doAssert gone.pixels == full.withoutTiles(1 .. 1),
        "missing tile is black or transparent"
      let damaged = bad.file(signed).decode(options)
      doAssert damaged.r.status == j2BadHeader and
        damaged.pixels == full.withoutTiles(1 .. 1),
        "skipped tile is black or transparent"
      let cutInTile = cut[0 ..< past + 15].decode(options)
      doAssert cutInTile.r.status == j2CutData and cutInTile.r.written == full.r.written
      doAssert cutInTile.ofTile(0) == full.ofTile(0) and
        cutInTile.ofTile(2).allIt(it == 0) and cutInTile.ofTile(3).allIt(it == 0),
        "unreached tiles after a cut"
      let shortened = short.file(signed).decode(options)
      doAssert shortened.r.ok and shortened.r.info.incomplete,
        "legal shortening survives conversion"

proc limitsBeforeFaults() =
  ## Four grey tiles of 2 by 2 pixels: 16 samples stored and 64 in RGBA.
  let whole = mosaic([tkPlain, tkPlain, tkPlain, tkPlain], 2)
  var
    missing = whole
    bad = whole
  missing.parts.delete(1)
  bad.parts[1].header = "\xFF\x5C\x00\x04\x40\x40"
  for (picture, fault) in [(missing, j2CutData), (bad, j2BadHeader)]:
    let data = picture.toBytes
    for (samples, status, written) in [(63, j2LimitReached, 0), (64, fault, 64)]:
      let options = J2kOptions(pixels: j2pRgba8, maxSamples: samples)
      doAssert peekJ2k(data, options).status == status,
        "peek of " & $fault & " at " & $samples & " samples"
      let got = data.decode(options).r
      doAssert got.status == status and got.written == written,
        "decode of " & $fault & " at " & $samples & " samples"
    proc leastFor(pixels: J2kPixels): int64 =
      least(
        proc(memory: int64): bool =
          peekJ2k(data, J2kOptions(pixels: pixels, maxBytes: memory)).status !=
            j2LimitReached
      )

    let
      needed = leastFor(j2pRgba8)
      short = J2kOptions(pixels: j2pRgba8, maxBytes: needed - 1)
    doAssert needed - leastFor(j2pStored) ==
      16 + 3 * (sizeof(J2kChannel) + sizeof(J2kOutputChannel)),
      "memory of the conversion comes before " & $fault
    doAssert data.decode(short).r.status == j2LimitReached, "decode short of memory"

proc missingSpacedRgb() =
  let
    picture = tiled("rgb53sub2x2tiles.j2k")
    options = J2kOptions(pixels: j2pRgb8)
  var repeatsIntoMissing = false
  for tile in 0 ..< picture.parts.len:
    var missing = picture
    missing.parts.delete(tile)
    let
      data = missing.toBytes
      stored = data.decode
      rgb = data.decode(options)
    if not stored.ofTile(tile).isBlack:
      repeatsIntoMissing = true
    doAssert rgb.r.status == j2CutData and rgb.ofTile(tile).isBlack,
      "spaced RGB must clear samples repeated into a missing tile"
  doAssert repeatsIntoMissing,
    "fixture must have samples that reach across a missing tile"

proc memoryLimits() =
  let data = fixture("rgb53lrcp.jp2")
  var decoder: J2kDecoder
  for forDecode in [false, true]:
    let
      stored = data.leastBytes(j2pStored, forDecode)
      rgba = data.leastBytes(j2pRgba8, forDecode)
      options = J2kOptions(pixels: j2pRgba8, maxBytes: rgba)
      bytes = 61 * 43 * 4
    doAssert data.leastBytes(j2pRgb8, forDecode) == stored,
      "packed RGB should need no scratch"
    doAssert rgba - stored == 61 * 43 * 3 + sizeof(J2kChannel) + sizeof(
      J2kOutputChannel
    ), "workspace includes the stored buffer and one more channel"
    var dst = newSeqWith(bytes + 1, Canary)
    var smaller = options
    dec smaller.maxBytes
    if forDecode:
      let got = decoder.decodeJ2k(data, dst, smaller)
      doAssert got.status == j2LimitReached and got.written == 0 and
        dst.allIt(it == Canary), "one byte below the decode budget"
      let full = decoder.decodeJ2k(data, dst, options)
      doAssert full.ok and full.written == bytes and dst[^1] == Canary,
        "exact decode budget"
      var short = newSeqWith(bytes - 1, Canary)
      let refused = decodeJ2k(data, short, options)
      doAssert refused.status == j2BufferTooSmall and refused.written == 0 and
        short.allIt(it == Canary), "one byte short in the destination"
      echo "RGBA workspace ", rgba, " bytes, stored ", stored, " bytes"
    else:
      doAssert peekJ2k(data, options).ok and
        peekJ2k(data, smaller).status == j2LimitReached,
        "one byte below the peek budget"

proc sampleLimitsAndSize() =
  let
    data = fixture("rgb53lrcp.jp2")
    rgba = fixture("rgba53.jp2")
  for (source, pixels) in [(data, j2pRgba8), (rgba, j2pRgb8)]:
    let enough = J2kOptions(pixels: pixels, maxSamples: 61 * 43 * 4)
    var short = enough
    dec short.maxSamples
    let peek = peekJ2k(source, enough)
    doAssert peek.ok and outputSize(peek.info, enough) > 0, "exact sample limit"
    doAssert peekJ2k(source, short).status == j2LimitReached and
      outputSize(peek.info, short) == 0 and source.decode(short).r.written == 0,
      "sample limit must cover both layouts"
  let
    rgb = peekJ2k(data, J2kOptions(pixels: j2pRgb8))
    other =
      J2kOptions(pixels: j2pRgba8, reduce: 1, region: J2kRect(width: 10, height: 12))
  doAssert outputSize(rgb.info, other) == 5 * 6 * 4,
    "different format, region and reduction"
  let
    grey = peekJ2k(fixture("grey53.jp2"), J2kOptions(pixels: j2pRgba8))
    size = grey.info.output.width * grey.info.output.height * 3
  doAssert outputSize(grey.info, J2kOptions(pixels: j2pRgb8, maxSamples: size)) == size,
    "the channels of another display format do not count"
  let noChannels =
    J2kInfo(image: J2kRect(width: 20, height: 20), pixelSpacing: 1, mainLevels: 1)
  doAssert outputSize(noChannels, other) == 0, "unread channels give no display size"
  let empty = J2kOptions(
    pixels: j2pRgba8, reduce: 1, region: J2kRect(x: 1, y: 1, width: 1, height: 1)
  )
  let peek = peekJ2k(data, empty)
  var unchanged = [Canary]
  let decoded = decodeJ2k(data, unchanged, empty)
  doAssert peek.ok and outputSize(peek.info, empty) == 0 and decoded == peek and
    unchanged == [Canary], "empty display region"

proc earlyExit() =
  let
    picture = mosaic([tkPlain, tkPlain, tkPlain, tkPlain], 2)
    data = asSycc(picture.mosaicRgb.toBytes.toText, 4, 4)
    whole = data.decode(J2kOptions(pixels: j2pRgba8))
    first = whole.withoutTiles(1 .. 3)
  var
    decoder: J2kDecoder
    asked, stopAt = 0
    stoppedAfterTile = false
    options = J2kOptions(
      pixels: j2pRgba8,
      stop: proc(): bool {.gcsafe, raises: [].} =
        inc asked
        result = asked == stopAt,
    )
  for at in 1 .. 64:
    asked = 0
    stopAt = at
    var dst = newSeqWith(whole.pixels.len, Canary)
    let got = decoder.decodeJ2k(data, dst, options)
    doAssert got.status == j2Stopped and asked == at,
      "stop is asked once at the selected point"
    if got.written == 0:
      doAssert dst.allIt(it == Canary), "a stop before the first tile leaves dst alone"
    else:
      doAssert got.written == dst.len and dst == first,
        "stop after one tile leaves only that tile"
      stoppedAfterTile = true
      break
  doAssert stoppedAfterTile, "the test reached a stop after a tile"
  let work = least(
    proc(limit: int64): bool =
      data.decode(J2kOptions(pixels: j2pRgba8, maxWork: limit)).r.written > 0
  )
  let limited = data.decode(J2kOptions(pixels: j2pRgba8, maxWork: work))
  doAssert limited.r.status == j2LimitReached and limited.pixels == first,
    "work limit after one tile leaves only that tile"
  options.stop = nil
  doAssert decoder.decode(data, options) == whole,
    "used decoder keeps no old display pixels"

fixtures()
refusals()
missingAndCut()
limitsBeforeFaults()
missingSpacedRgb()
earlyExit()
memoryLimits()
sampleLimitsAndSize()
