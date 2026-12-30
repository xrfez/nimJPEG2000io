## Checks the codestream component layout from memory and files.
## Fails to compile without j2pComponents and J2kInfo.pixels. Fails when the wrapper
## layout is kept, box validation is skipped, or outputSize uses another layout's channels.
## The memory check fails when the temporary box lists remain charged after validation.

import std/[assertions, os, sequtils, strutils, tempfiles]
import nimJPEG2000io
import decoding
from peeking import least

const
  Palette = box("pclr", "\0\2\1\7\x11\x22")
  Mapping = box("cmap", "\0\0\1\0")

proc codestream(file: string): seq[byte] =
  let at = file.find("jp2c")
  doAssert at >= 0
  file[at + 4 .. ^1].toBytes

proc check(
    decoder: var J2kDecoder,
    data, bare: seq[byte],
    entries: int,
    options = J2kOptions(pixels: j2pComponents),
) =
  var stored = options
  stored.pixels = j2pStored
  if entries > 0:
    stored.atLeast = 0
  let
    expected = bare.decode(stored)
    peek = peekJ2k(data, options)
    precise = decoder.decode(data, options)
  var image: J2kImage
  let easy = decodeJ2k(data, image, options)
  doAssert peek.status == expected.r.status, peek.describe
  doAssert peek.info.pixels == j2pComponents, "peek reports components"
  doAssert peek.info.paletteEntries == entries, "palette metadata retained"
  doAssert peek.info.storedChannels == 0
  doAssert peek.info.channels == expected.r.info.channels,
    "unspecified component definitions"
  doAssert peek.info.outputChannels == expected.r.info.outputChannels,
    "one channel per component"
  doAssert peek.info.output == expected.r.info.output and
    peek.info.pixelStride == expected.r.info.pixelStride
  doAssert peek.gaps.len == 0 and peek.written == 0
  doAssert outputSize(peek.info, options) == expected.r.written
  doAssert precise.r == easy and precise.pixels == expected.pixels, "codestream samples"
  doAssert image.pixels == expected.pixels and image.channels == peek.info.components.len
  doAssert easy.gaps == expected.r.gaps, "gaps for the component layout"

block palettes:
  var decoder: J2kDecoder
  for (name, entries) in [
    ("pal53grey.jp2", 64),
    ("pal53rgb.jp2", 200),
    ("pal53direct.jp2", 16),
    ("jpx53palette.jpf", 48),
    ("grey53.jp2", 0),
    ("rgba53.jp2", 0),
  ]:
    let file = fixture(name)
    let bare = file.mapIt(char(it)).join.codestream
    decoder.check(file, bare, entries)
    decoder.check(file, bare, entries, J2kOptions(pixels: j2pComponents, atLeast: 1))
    decoder.check(
      file,
      bare,
      entries,
      J2kOptions(
        pixels: j2pComponents,
        region: J2kRect(x: 1, y: 2, width: 9, height: 8),
        reduce: 1,
      ),
    )
    discard decoder.decode(file)

block unusedAndOpacity:
  # Map component 1 through two palette columns and component 0 directly. Component 2
  # has no channel. The opacity definition describes mapped channel 2.
  let
    bare = stream([Grey8, "\x88\1\1", "\x06\1\1"], "\0\0\0\0\0\0")
    boxes =
      box("pclr", "\0\2\2\7\7\x11\x22\x33\x44") & box(
        "cmap", "\0\1\1\0\0\0\0\0\0\1\1\1"
      ) & box("cdef", "\0\1\0\2\0\1\0\0")
    file = file(bare, boxes).toBytes
    mapped = peekJ2k(file)
  doAssert mapped.ok and mapped.info.channels.anyIt(it.kind == j2chOpacity)
  var decoder: J2kDecoder
  decoder.check(file, bare.toBytes, 2)

block wideAndBare:
  let bare = fixture("grey53s10.j2k")
  let file = file(bare.mapIt(char(it)).join, Palette & Mapping).toBytes
  var decoder: J2kDecoder
  decoder.check(file, bare, 2)
  decoder.check(bare, bare, 0)
  let info = peekJ2k(file, J2kOptions(pixels: j2pComponents)).info
  doAssert info.pixelStride == 2 and info.outputChannels[0].signed

block refusals:
  for boxes in [
    Palette,
    box("pclr", "\0\2\1\7\x11") & Mapping,
    Palette & box("cmap", "\0\1\1\0"),
    Palette & Mapping & box("cdef", "\0\1\0\1\0\1\0\0"),
  ]:
    let data = file(Example, boxes).toBytes
    for pixels in J2kPixels:
      let options = J2kOptions(pixels: pixels)
      var dst = [0xA5'u8]
      let peek = peekJ2k(data, options)
      doAssert peek.status == j2BadBox, "bad channel box in " & $pixels
      doAssert decodeJ2k(data, dst, options) == peek and dst == [0xA5'u8]
  let data = fixture("rgba53.jp2")
  let denied = peekJ2k(data, J2kOptions(pixels: j2pRgb8, maxSamples: 1))
  doAssert denied.status == j2LimitReached and denied.info.pixels == j2pStored

block sizing:
  let
    data = fixture("pal53rgb.jp2")
    pixels = 17 * 13
    modes = [j2pStored, j2pRgb8, j2pRgba8, j2pComponents]
    sizes = [[3, 3, 4, 1], [0, 3, 4, 1], [0, 3, 4, 1], [0, 0, 0, 1]]
  for row, peeked in modes:
    let peek = peekJ2k(data, J2kOptions(pixels: peeked))
    doAssert peek.ok and peek.info.pixels == peeked, peek.describe
    for col, asked in modes:
      let options = J2kOptions(pixels: asked)
      doAssert outputSize(peek.info, options) == pixels * sizes[row][col],
        "size from " & $peeked & " for " & $asked
  let
    peek = peekJ2k(data, J2kOptions(pixels: j2pComponents))
    enough = J2kOptions(pixels: j2pComponents, maxSamples: pixels)
    short = J2kOptions(pixels: j2pComponents, maxSamples: pixels - 1)
  doAssert peekJ2k(data, enough).ok and outputSize(peek.info, enough) == pixels
  doAssert peekJ2k(data, short).status == j2LimitReached and
    outputSize(peek.info, short) == 0
  doAssert "1 component of 8 bits" in $peek.info, $peek.info

block validationBudget:
  let
    bare = fixture("grey53s10.j2k").mapIt(char(it)).join
    one = file(bare, Palette & Mapping).toBytes
    many = file(
      bare, Palette & Mapping & box("cdef", be(50, 2) & "\0\0\0\0\0\1".repeat(50))
    ).toBytes
    limit = least(
      proc(bytes: int64): bool =
        peekJ2k(one, J2kOptions(pixels: j2pComponents, maxBytes: bytes)).ok
    )
  doAssert peekJ2k(many, J2kOptions(pixels: j2pComponents, maxBytes: limit)).ok,
    "temporary channel lists are released after validation"

block cutFile:
  var picture = tiled("rgb53sub2x2tiles.j2k")
  picture.parts.setLen(picture.parts.len - 1)
  let
    bare = picture.toBytes
    file = file(bare.mapIt(char(it)).join, Palette & Mapping)
    data = file.toBytes
    options = J2kOptions(pixels: j2pComponents, reduce: 1)
    folder = createTempDir("components-", "")
    path = folder / "cut.jp2"
  defer:
    removeDir(folder)
  writeFile(path, file)
  var
    decoder: J2kDecoder
    fromDisk, direct: J2kImage
  decoder.check(data, bare, 2, options)
  let expected = decodeJ2k(data, direct, options)
  doAssert expected.status == j2CutData and expected.gaps.len == 1
  doAssert peekJ2kFile(path, options) == peekJ2k(data, options)
  doAssert readJ2kFile(path, fromDisk, options) == expected and fromDisk == direct
