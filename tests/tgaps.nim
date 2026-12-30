## Checks missing tile rectangles and the pixels they cover.
## Fails to compile without J2kResult.gaps. The rectangle checks fail when any reason to skip
## a tile is removed, when empty rectangles are included, or when each gap starts a new list.
## The pixel checks fail with display clearing omitted or applied to stored output.
## `spacings` fails when a channel without a sample of the tile along one axis counts along the
## other, when only the first of the spacings paired with another counts, when the pixels before
## the picture's first sample are left out, and when a span is not cut to the output.

import std/[assertions, os, sequtils, strutils, tempfiles]
import nimJPEG2000io
import decoding
from peeking import least, siz

const
  ShortQuant = "\xFF\x5C\x00\x04\x40\x40"
  Canary = 0xA5'u8

func sampleTile(
    info: J2kInfo, channel: J2kOutputChannel, x, y: int64, reduce: int
): int =
  let scale = info.pixelSpacing shl reduce
  func along(pixel, repeats, start, length, origin, size: int64): int64 =
    let
      step = scale * repeats
      first = (start + step - 1) div step
      past = (start + length + step - 1) div step
    if first == past:
      result = -1
    else:
      let sample = clamp(pixel div repeats, first, past - 1) * step
      result = (sample - origin) div size

  let
    image = info.image
    tile = info.firstTile
    tx = along(
      info.output.x + x, channel.xRepeat, image.x, image.width, tile.x, tile.width
    )
    ty = along(
      info.output.y + y, channel.yRepeat, image.y, image.height, tile.y, tile.height
    )
  result = -1
  if tx >= 0 and ty >= 0:
    result = int(ty * info.tilesAcross + tx)

func rectangles(info: J2kInfo, lost: set[uint16], reduce: int): seq[J2kRect] =
  for tile in lost:
    var
      left = info.output.width
      top = info.output.height
      right, bottom: int64
    for y in 0 ..< info.output.height:
      for x in 0 ..< info.output.width:
        for channel in info.outputChannels:
          if info.sampleTile(channel, x, y, reduce) == int(tile):
            left = min(left, x)
            top = min(top, y)
            right = max(right, x + 1)
            bottom = max(bottom, y + 1)
    if left < right and top < bottom:
      result.add J2kRect(x: left, y: top, width: right - left, height: bottom - top)

proc expect(r: J2kResult, gaps: seq[J2kRect], status: J2kStatus) =
  doAssert r.status == status, r.describe
  doAssert r.written > 0, "no tile was written"
  doAssert r.gaps == gaps, "expected gaps " & $gaps & ", got " & $r.gaps

func omit(picture: Tiled, lost: set[uint16]): Tiled =
  result = Tiled(lead: picture.lead)
  for part in picture.parts:
    if uint16(part.tile) notin lost:
      result.parts.add part

proc mosaics() =
  let
    picture = mosaic(newSeqWith(6, tkPlain), 3)
    full = picture.toBytes
    info = peekJ2k(full).info
  for lost in [{0'u16}, {1'u16}, {2'u16}, {3'u16}, {4'u16}, {5'u16}, {1'u16, 2'u16}]:
    picture.omit(lost).toBytes.decode.r.expect(info.rectangles(lost, 0), j2CutData)
  var
    prefix = picture.lead
    lost = {0'u16 .. 5'u16}
  for part in picture.parts:
    prefix.add part.segment
    lost.excl uint16(part.tile)
    let status = if lost == {}: j2Ok else: j2CutData
    prefix.toBytes.decode.r.expect(info.rectangles(lost, 0), status)
  let bad = picture.withHeader(2, ShortQuant)
  bad.toBytes.decode.r.expect(info.rectangles({2'u16}, 0), j2BadHeader)
  var headerOnly = bad
  headerOnly.parts[0].packets = ""
  headerOnly.toBytes.decode.r.expect(info.rectangles({2'u16}, 0), j2BadHeader)
  doAssert picture.omit({0'u16 .. 5'u16}).toBytes.decode.r.gaps.len == 0
  doAssert peekJ2k(bad.toBytes).gaps.len == 0
  let single = mosaic([tkPlain], 1)
  let part = single.parts[0]
  let header = part.segment[0 ..< part.segment.len - part.packets.len]
  (single.lead & header).toBytes.decode.r.expect(@[], j2CutData)

proc interrupted() =
  let
    whole = mosaic(newSeqWith(6, tkPlain), 3)
    data = whole.withHeader(2, ShortQuant).omit({1'u16}).toBytes
    peek = peekJ2k(data)
    gaps = peek.info.rectangles({1'u16 .. 5'u16}, 0)
  var
    decoder: J2kDecoder
    asked, stopAt: int
    options = J2kOptions(
      stop: proc(): bool {.gcsafe, raises: [].} =
        inc asked
        result = asked == stopAt
    )
    dst = newSeqWith(outputSize(peek.info) + 1, Canary)
    stopped = false
  for at in 1 .. 64:
    asked = 0
    stopAt = at
    let r = decoder.decodeJ2k(data, dst, options)
    doAssert r.status == j2Stopped and asked == at
    if r.written > 0:
      r.expect(gaps, j2Stopped)
      stopped = true
      break
    doAssert r.gaps.len == 0 and dst.allIt(it == Canary)
  doAssert stopped and dst[^1] == Canary
  let limit = least(
    proc(n: int64): bool =
      decoder.decodeJ2k(data, dst, J2kOptions(maxWork: n)).written > 0
  )
  decoder.decodeJ2k(data, dst, J2kOptions(maxWork: limit)).expect(gaps, j2LimitReached)
  let next = decoder.decodeJ2k(whole.toBytes, dst)
  doAssert next.ok and next.written > 0 and next.gaps.len == 0

proc checkColour(
    full, missing: seq[byte], lost: set[uint16], options: J2kOptions, reduce: int
) =
  let
    original = full.decode(options)
    partial = missing.decode(options)
    info = original.r.info
    gaps = info.rectangles(lost, reduce)
  doAssert original.r.ok and original.r.gaps.len == 0
  var stored = original.pixels
  for y in 0 ..< info.output.height:
    for x in 0 ..< info.output.width:
      for channel in info.outputChannels:
        let tile = info.sampleTile(channel, x, y, reduce)
        if tile >= 0 and uint16(tile) in lost:
          let at = (y * info.output.width + x) * info.pixelStride + channel.offset
          for i in at ..< at + channel.bytes:
            stored[int(i)] = 0
  doAssert partial.pixels == stored,
    "stored channels zero only their own missing samples"
  partial.r.expect(gaps, j2CutData)
  for mode in [j2pRgb8, j2pRgba8]:
    var
      display = options
      image: J2kImage
    display.pixels = mode
    var expected = full.decode(display).pixels
    let r = decodeJ2k(missing, image, display)
    let stride = r.info.pixelStride
    for gap in gaps:
      for y in gap.y ..< gap.y + gap.height:
        let first = (y * info.output.width + gap.x) * stride
        for i in first ..< first + gap.width * stride:
          expected[int(i)] = 0
    doAssert image.pixels == expected,
      "display pixels must clear exactly the gap rectangles"
    r.expect(gaps, j2CutData)

proc colour() =
  let
    picture = tiled("rgb53sub2x2tiles.j2k")
    full = picture.toBytes
  for part in picture.parts:
    let lost = {uint16(part.tile)}
    full.checkColour(picture.omit(lost).toBytes, lost, J2kOptions(), 0)
  let
    lost = {3'u16}
    missing = picture.omit(lost).toBytes
    half = peekJ2k(full, J2kOptions(reduce: 1)).info.output
  full.checkColour(missing, lost, J2kOptions(reduce: 1), 1)
  full.checkColour(missing, lost, J2kOptions(atLeast: max(half.width, half.height)), 1)
  full.checkColour(
    missing, lost, J2kOptions(region: J2kRect(x: 10, y: 9, width: 22, height: 16)), 0
  )

proc tilesWithoutPixels() =
  let
    lead = siz(3, 2, @[Grey8], tileWidth = 1) & Quant & Coding
    picture = Tiled(lead: lead, parts: @[TilePart(tile: 0, count: 1, packets: "\0")])
    options = J2kOptions(reduce: 1)
    r = picture.toBytes.decode(options).r
  # Tile 1 lies between two output columns. Tile 2 has the other column.
  r.expect(@[J2kRect(x: 1, width: 1, height: 1)], j2CutData)

func grid(
    x, y, width, height, tileX, tileY, side: int, spacings: openArray[(int, int)]
): string =
  ## The main header of a picture without wavelets, `width` by `height` points from (x, y) on.
  result =
    "\xFF\x4F\xFF\x51" & be(38 + 3 * spacings.len, 2) & be(0, 2) & be(x + width, 4) &
    be(y + height, 4) & be(x, 4) & be(y, 4) & be(side, 4) & be(side, 4) & be(tileX, 4) &
    be(tileY, 4) & be(spacings.len, 2)
  for (dx, dy) in spacings:
    result.add "\x07" & char(dx) & char(dy)
  result.add ShortQuant & "\xFF\x52\x00\x0C\x00\x00\x00\x01\x00\x00\x04\x04\x00\x01"

proc spacings() =
  ## Small tiles, so that many hold no sample of some channel along one axis or both.
  const Far = (1 shl 32) - 18 # The picture ends where coordinates do.
  const Mixes = [
    @[(1, 1), (5, 1), (1, 7)],
    @[(3, 5), (5, 3)],
    @[(2, 2), (2, 6), (6, 2), (6, 6), (2, 2)],
    @[(4, 1), (1, 4), (3, 3), (4, 3)],
    @[(9, 2), (2, 9), (9, 9), (7, 1)],
  ]
  var checked = 0
  for mix in Mixes:
    for (x, y, tileX, tileY) in [
      (0, 0, 0, 0), (4, 3, 2, 3), (7, 1, 6, 0), (Far, 3, Far - 1, 3)
    ]:
      for side in [2, 3, 5]:
        let
          lead = grid(x, y, 17, 14, tileX, tileY, side, mix)
          packets = repeat('\0', mix.len)
        for region in [J2kRect(), J2kRect(x: 5, y: 2, width: 8, height: 9)]:
          let
            options = J2kOptions(region: region)
            count = lead.toBytes.peekJ2k(options).info
            tiles = int(count.tilesAcross * count.tilesDown)
          for present in [0, tiles div 2, tiles - 1]:
            let
              picture = Tiled(
                lead: lead,
                parts: @[TilePart(tile: present, count: 1, packets: packets)],
              )
              r = picture.toBytes.decode(options).r
            var lost: set[uint16]
            for tile in 0 ..< tiles:
              if tile != present:
                lost.incl uint16(tile)
            if r.written > 0:
              r.expect(r.info.rectangles(lost, 0), j2CutData)
              inc checked
  doAssert checked > 100, "pictures with gaps: " & $checked

proc fromFile() =
  let
    picture = tiled("rgb53sub2x2tiles.j2k")
    data = picture.omit({3'u16}).toBytes
    options = J2kOptions(pixels: j2pRgba8, reduce: 1)
    folder = createTempDir("gaps-", "")
    path = folder / "missing.j2k"
  defer:
    removeDir(folder)
  writeFile(path, data.mapIt(char(it)).join)
  var direct, fromDisk: J2kImage
  let expected = decodeJ2k(data, direct, options)
  doAssert expected.gaps.len == 1
  doAssert readJ2kFile(path, fromDisk, options) == expected and fromDisk == direct
  doAssert peekJ2kFile(path, options).gaps.len == 0

mosaics()
interrupted()
colour()
tilesWithoutPixels()
spacings()
fromFile()
