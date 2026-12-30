## Checks preview sizes and pixels against the explicit reductions on reference pictures,
## regions, tiles and components. Before the option existed, constructing it failed to compile.
## Removing the request checks, palette rule, size test, test for a side without a pixel, level
## bounds, tile-range refresh, usable-tile check or reuse of the peek rectangle each made a
## comparison fail, as did ending the search at the first reduction that a tile refuses.

import std/[algorithm, assertions, os, strutils]
import nimJPEG2000io
from decoding import Coding, Grey8, TilePart, Tiled, segment, toBytes
from peeking import least, siz
import refpics

const
  NoLevels = Coding[0 .. 8] & "\x00" & Coding[10 ..^ 1]
  TwoLevels = Coding[0 .. 8] & "\x02" & Coding[10 ..^ 1]
  Quant = "\xFF\x5C\x00\x0A\x40\x48\x48\x50\x48\x48\x50\x48"
  Coc = "\xFF\x53\x00\x09\x01\x00\x01\x04\x04\x00\x01"

type Reduction = object
  reduce: int
  peek: J2kResult

func longer(info: J2kInfo): int =
  int(max(info.output.width, info.output.height))

func hasPixels(info: J2kInfo): bool =
  info.output.width > 0 and info.output.height > 0

proc reductions(data: openArray[byte], options: J2kOptions): seq[Reduction] =
  ## Every reduction that the request can have. A tile can refuse one and not the next.
  let whole = peekJ2k(data, options)
  if whole.ok:
    result.add Reduction(peek: whole)
    if whole.info.paletteEntries == 0:
      var exact = options
      for reduce in 1 .. int(whole.info.mainLevels):
        exact.reduce = reduce
        let peek = peekJ2k(data, exact)
        if peek.ok:
          result.add Reduction(reduce: reduce, peek: peek)

proc compare(
    data: openArray[byte], name: string, options = J2kOptions(), path = ""
): int {.discardable.} =
  let sizes = reductions(data, options)
  result = sizes.len
  if sizes.len == 0:
    let refused = peekJ2k(data, options)
    var preview = options
    for wish in [
      0,
      1,
      7,
      refused.info.longer div 2,
      refused.info.longer,
      refused.info.longer + 1,
      high(int),
    ]:
      preview.atLeast = wish
      let peek = peekJ2k(data, preview)
      doAssert peek.status == refused.status and peek.feature == refused.feature, name
  else:
    var wishes = @[0, 1, 7, sizes[0].peek.info.longer div 2, high(int)]
    for size in sizes:
      wishes.add [size.peek.info.longer, size.peek.info.longer + 1]
    for wish in wishes:
      var chosen = sizes[0]
      if wish > 0:
        for size in sizes:
          if size.peek.info.longer >= wish and size.peek.info.hasPixels:
            chosen = size
      var exact = options
      exact.reduce = chosen.reduce
      var preview = options
      preview.atLeast = wish
      let label = name & ", atLeast " & $wish & ", reduce " & $chosen.reduce
      let peek = peekJ2k(data, preview)
      doAssert peek == chosen.peek, label & ": preview headers differ"
      let bytes = outputSize(chosen.peek.info, exact)
      doAssert outputSize(peek.info, preview) == bytes, label & ": outputSize differs"
      var
        expected, actual: J2kImage
        decoder: J2kDecoder
        dst = newSeq[byte](bytes)
      let decoded = decodeJ2k(data, expected, exact)
      doAssert decoded.ok and decoded.info == peek.info,
        label & ": decode headers differ"
      doAssert decodeJ2k(data, actual, preview) == decoded and actual == expected,
        label & ": owned preview differs"
      doAssert decodeJ2k(decoder, data, dst, preview) == decoded and
        dst == expected.pixels, label & ": caller-buffer preview differs"
      doAssert decodeJ2k(data, dst, preview) == decoded and dst == expected.pixels,
        label & ": caller-buffer preview without a decoder differs"
      if path.len > 0:
        doAssert peekJ2kFile(path, preview) == peek,
          label & ": file preview headers differ"
        doAssert readJ2kFile(path, actual, preview) == decoded and actual == expected,
          label & ": file preview differs"

proc thinRegions(data: openArray[byte], path: string) =
  ## The longer side alone would allow reductions that leave the shorter one without a pixel.
  for (region, atLeast, width, height) in [
    (J2kRect(x: 5, width: 3, height: 41), 8, 1'i64, 21'i64),
    (J2kRect(y: 5, width: 61, height: 1), 16, 61'i64, 1'i64),
    (J2kRect(y: 1, width: 7, height: 1), 1, 7'i64, 1'i64),
  ]:
    let output = peekJ2k(data, J2kOptions(region: region, atLeast: atLeast)).info.output
    doAssert output.width == width and output.height == height,
      $region & ", atLeast " & $atLeast & " gives " & $output
    compare(data, "thin region " & $region, J2kOptions(region: region), path)

proc mixedLevels() =
  let tiled =
    Tiled(
      lead: siz(32, 16, @[Grey8], tileWidth = 16) & TwoLevels & Quant,
      parts: @[
        TilePart(tile: 0, count: 1, header: Coding, packets: repeat("\0", 2)),
        TilePart(tile: 1, count: 1, packets: repeat("\0", 3)),
      ],
    ).toBytes
  doAssert compare(tiled, "tile with fewer levels") == 2
  let right = J2kOptions(region: J2kRect(x: 16, width: 16, height: 16))
  doAssert compare(tiled, "region in the deeper tile", right) == 3
  let spaced =
    Tiled(
      lead: siz(24, 16, @[Grey8, "\x07\x02\x01"], tileWidth = 12) & TwoLevels & Quant,
      parts: @[
        TilePart(tile: 0, count: 1, header: Coding, packets: repeat("\0", 4)),
        TilePart(tile: 1, count: 1, packets: repeat("\0", 6)),
      ],
    ).toBytes
  let edge = J2kOptions(region: J2kRect(x: 12, width: 12, height: 16))
  doAssert compare(
    spaced, "region that reaches a shallower tile at the next step", edge
  ) == 2
  let refusedStep =
    Tiled(
      lead: siz(28, 8, @[Grey8, "\x07\x02\x01"], tileWidth = 14) & TwoLevels & Quant,
      parts: @[
        TilePart(tile: 0, count: 1, header: NoLevels, packets: repeat("\0", 2)),
        TilePart(tile: 1, count: 1, packets: repeat("\0", 6)),
      ],
    ).toBytes
  # Halved once, the first pixel shows a spaced sample of the left tile. Halved twice, none does.
  let past = J2kOptions(region: J2kRect(x: 14, width: 14, height: 8))
  doAssert not peekJ2k(refusedStep, J2kOptions(region: past.region, reduce: 1)).ok
  doAssert compare(refusedStep, "step past one that a tile refuses", past) == 2
  let components =
    Tiled(
      lead: siz(32, 16, @[Grey8, Grey8, Grey8]) & TwoLevels & Quant & Coc,
      parts: @[TilePart(count: 1, packets: repeat("\0", 8))],
    ).toBytes
  doAssert compare(components, "component with fewer levels") == 2
  let deeper =
    Tiled(
      lead: siz(32, 16, @[Grey8]) & Coding & Quant,
      parts: @[TilePart(count: 1, header: TwoLevels, packets: repeat("\0", 3))],
    ).toBytes
  doAssert compare(deeper, "tile with more levels than the main header") == 2

proc unavailableTiles() =
  const ShortQuant = "\xFF\x5C\x00\x04\x40\x40"
  let missing =
    Tiled(
      lead: siz(32, 16, @[Grey8, Grey8], tileWidth = 16) & TwoLevels & Quant & Coc,
      parts: @[TilePart(count: 1, header: TwoLevels, packets: repeat("\0", 6))],
    ).toBytes
  let reduced = peekJ2k(missing, J2kOptions(reduce: 2))
  doAssert reduced.status == j2CutData and reduced.info.output.width == 8
  doAssert peekJ2k(missing, J2kOptions(atLeast: 1)) == reduced,
    "missing tile settings must not limit the preview"
  let sot = TilePart(count: 1).segment[0 .. 11]
  let cut = (siz(32, 16, @[Grey8, Grey8]) & TwoLevels & Quant & Coc & sot).toBytes
  let fallback = peekJ2k(cut, J2kOptions(reduce: 1))
  doAssert fallback.status == j2CutData and fallback.info.output.width == 16
  doAssert peekJ2k(cut, J2kOptions(atLeast: 1)) == fallback,
    "the only tile uses the main settings when its header is cut"
  let damaged =
    Tiled(
      lead: siz(32, 16, @[Grey8], tileWidth = 16) & TwoLevels & Quant,
      parts: @[
        TilePart(tile: 0, count: 1, header: ShortQuant, packets: repeat("\0", 3)),
        TilePart(tile: 1, count: 1, packets: repeat("\0", 3)),
      ],
    ).toBytes
  let partial = peekJ2k(damaged, J2kOptions(reduce: 2))
  doAssert partial.status == j2BadHeader and partial.info.output.width == 8
  doAssert peekJ2k(damaged, J2kOptions(atLeast: 1)) == partial,
    "a tile with damaged settings must leave the rest of the preview usable"

proc invalidOptions(data: openArray[byte], path: string) =
  let info = peekJ2k(data).info
  for options in [
    J2kOptions(atLeast: -1),
    J2kOptions(atLeast: 7, reduce: 1),
    J2kOptions(atLeast: 7, reduce: -1),
  ]:
    var image: J2kImage
    var dst = [0xFF'u8]
    let peek = peekJ2k(data, options)
    doAssert peek.status == j2InvalidRequest and peek.info.output == J2kRect(),
      "invalid preview accepted or assigned pixels"
    doAssert decodeJ2k(data, image, options).status == j2InvalidRequest
    doAssert decodeJ2k(data, dst, options).status == j2InvalidRequest and
      dst == [0xFF'u8]
    doAssert peekJ2kFile(path, options).status == j2InvalidRequest
    doAssert readJ2kFile(path, image, options).status == j2InvalidRequest
    doAssert outputSize(info, options) == 0

proc limits(data: openArray[byte]) =
  let exact = J2kOptions(reduce: 2, pixels: j2pRgb8)
  let small = peekJ2k(data, exact)
  doAssert small.ok
  let samples = small.info.output.width * small.info.output.height * 3
  let preview =
    J2kOptions(atLeast: small.info.longer, pixels: j2pRgb8, maxSamples: samples)
  let peek = peekJ2k(data, preview)
  var image: J2kImage
  doAssert peek == small and decodeJ2k(data, image, preview).ok,
    "the preview must fit the reduced sample limit"
  doAssert outputSize(peek.info, preview) == image.pixels.len
  doAssert peekJ2k(data, J2kOptions(maxSamples: samples)).status == j2LimitReached

proc memoryAndWork(path: string) =
  var preview = J2kOptions(atLeast: 16, pixels: j2pRgb8)
  var image: J2kImage
  preview.maxBytes = least(
    proc(bytes: int64): bool =
      var options = preview
      options.maxBytes = bytes
      readJ2kFile(path, image, options).ok
  )
  let full = J2kOptions(pixels: j2pRgb8, maxBytes: preview.maxBytes)
  doAssert peekJ2kFile(path, full).status == j2LimitReached,
    "full-size memory fits the preview cap"
  doAssert peekJ2kFile(path, preview).ok
  doAssert readJ2kFile(path, image, preview).ok,
    "file preview exceeded the reduced memory cap"
  preview.maxWork = least(
    proc(work: int64): bool =
      var options = preview
      options.maxWork = work
      readJ2kFile(path, image, options).ok
  )
  doAssert readJ2kFile(path, image, preview).ok,
    "file preview exceeded the reduced work cap"
  let fullWork = J2kOptions(pixels: j2pRgb8, maxWork: preview.maxWork)
  doAssert readJ2kFile(path, image, fullWork).status == j2LimitReached,
    "full-size work fits the preview cap"

when isMainModule:
  let
    path = currentSourcePath().parentDir / "fixtures" / "rgb53.jp2"
    rgb = reference("rgb53.jp2", 0).fileBytes
    region = J2kRect(x: 3, y: 5, width: 9, height: 19)
    palette = reference("pal53direct.jp2", 0).fileBytes
  invalidOptions(rgb, path)
  doAssert peekJ2k(rgb).info.output.width == 61, "zero atLeast changed the default size"
  doAssert peekJ2k(palette, J2kOptions(reduce: 1)).ok,
    "the mixed palette can be explicitly reduced"
  compare(palette, "mixed palette")
  compare(palette, "mixed palette in RGB", J2kOptions(pixels: j2pRgb8))
  compare(rgb, "RGB file", J2kOptions(pixels: j2pRgb8), path)
  compare(rgb, "RGB region", J2kOptions(pixels: j2pRgb8, region: region), path)
  compare(
    reference("rgb53all2x2.j2k", 0).fileBytes,
    "spaced region",
    J2kOptions(region: region),
  )
  thinRegions(rgb, path)
  mixedLevels()
  unavailableTiles()
  limits(rgb)
  memoryAndWork(path)
  for reference in references():
    if reference.reduction == 0:
      compare(reference.fileBytes, reference.file)
  let wide = currentSourcePath().parentDir / "widefixtures"
  var files: seq[string]
  for path in walkFiles(wide / "*.j2k"):
    files.add path
  for path in files.sorted():
    compare(readFile(path).toBytes, path.extractFilename)
