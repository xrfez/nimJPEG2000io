## What the tests of `decodeJ2k` share: the worked example of T.800 J.10, small streams made from
## its packets, and a decode that checks what every call promises about the caller's buffer.
## The tests of `peekJ2k` use the example and the byte helpers too, through peeking.nim.

import std/[assertions, sequtils, strutils]
import nimJPEG2000io
import refpics

const
  Lead = "\xFF\x4F\xFF\x51"
  Quant* = "\xFF\x5C\x00\x07\x40\x40\x48\x48\x50" ## QCD of J.10: two guard bits.
  Coding* = "\xFF\x52\x00\x0C\x00\x00\x00\x01\x00\x01\x04\x04\x00\x01"
    ## COD of J.10: one layer, no component transform, one level of the 5/3 wavelet.
  LowPacket* = "\xC7\xD4\x0C\x01\x8F\x0D\xC8\x75\x5D" ## Resolution 0 of J.10.
  HighPacket* = "\xC0\x7C\x21\x80\x0F\xB1\x76" ## Resolution 1.
  Grey8* = "\x07\x01\x01" ## Depth and sign, and the spacing across and down.
  Eoc = "\xFF\xD9"
  Tail = 7 ## Bytes of a buffer past the output.

func be*(value: int64, width: int): string =
  result = ""
  for i in countdown(width - 1, 0):
    result.add char((value shr (i * 8)) and 0xFF)

func stream*(
    components: openArray[string], packets: string, settings = Quant & Coding
): string =
  ## A picture of 1 by 9 in one tile and one tile-part.
  Lead & be(38 + 3 * components.len, 2) & be(0, 2) & be(1, 4) & be(9, 4) & be(0, 8) &
    be(1, 4) & be(9, 4) & be(0, 8) & be(components.len, 2) & components.join & settings &
    "\xFF\x90\x00\x0A\x00\x00" & be(14 + packets.len, 4) & "\x00\x01\xFF\x93" & packets &
    Eoc

const Example* = stream([Grey8], LowPacket & HighPacket) ## J.10, byte for byte.

func box*(kind, content: string): string =
  be(8 + content.len, 4) & kind & content

const
  Signature = "\x00\x00\x00\x0CjP  \x0D\x0A\x87\x0A"
  GreyColour = box("colr", "\x01\x00\x00" & be(17, 4))

func imageHeader(height: int): string =
  ## Of a grey picture 1 wide.
  box("ihdr", be(height, 4) & be(1, 4) & "\x00\x01\x07\x07\x00\x00")

func start(brand: string): string =
  Signature & box("ftyp", brand & be(0, 4) & brand)

func file*(codestream: string, boxes = ""): string =
  ## A grey JP2 file of 1 by 9, with more boxes in its header. The size of another codestream
  ## counts in place of that.
  start("jp2 ") & box("jp2h", imageHeader(9) & GreyColour & boxes) &
    box("jp2c", codestream)

func ownHeaders*(codestream: string): seq[string] =
  ## Grey JPX files of 1 by 9 whose first codestream and first layer have a header of their own:
  ## both before the codestream, one behind it, and both behind it. In the first three jp2h has
  ## another image header, and in the others none.
  let
    stream = box("jp2c", codestream)
    own = box("jpch", imageHeader(9))
    layer = box("jplh", box("cgrp", GreyColour))
  result = @[]
  for common in [imageHeader(5) & GreyColour, GreyColour]:
    let lead = start("jpx ") & box("jp2h", common)
    result.add lead & own & layer & stream
    result.add lead & layer & stream & own
    result.add lead & stream & own & layer

func toBytes*(data: string): seq[byte] =
  @(data.toOpenArrayByte(0, data.high))

proc fixture*(name: string): seq[byte] =
  reference(name, 0).fileBytes

func highThroughput*(data: var seq[byte]) =
  ## Sets the bit of High-throughput blocks in the style that the COD of the main header gives, so
  ## that the picture is refused by name when its tiles are judged.
  const StyleAt = 12 # Behind the marker and in COD.
  for at in 0 ..< data.len - StyleAt:
    if data[at] == 0xFF and data[at + 1] == 0x52:
      data[at + StyleAt] = data[at + StyleAt] or 0x40
      return
  doAssert false, "no COD"

type
  TilePart* = object ## One tile-part of a picture taken apart.
    tile*, number*, count*: int ## As SOT gives them (T.800 A.4.2).
    header*: string ## What stands between SOT and SOD.
    packets*: string

  Tiled* = object
    ## A picture as its main header and its tile-parts, in the order of the file.
    lead*: string
    parts*: seq[TilePart]

func withHeader*(picture: Tiled, part: int, header: string): Tiled =
  result = picture
  result.parts[part].header = header

func segment*(part: TilePart): string =
  const Sized = 14 ## SOT and SOD.
  "\xFF\x90\x00\x0A" & be(part.tile, 2) &
    be(Sized + part.header.len + part.packets.len, 4) & be(part.number, 1) &
    be(part.count, 1) & part.header & "\xFF\x93" & part.packets

func toBytes*(picture: Tiled): seq[byte] =
  var data = picture.lead
  for part in picture.parts:
    data.add part.segment
  toBytes(data & Eoc)

func number(data: string, at, width: int): int =
  result = 0
  for i in at ..< at + width:
    result = result shl 8 or ord(data[i])

proc tiled*(name: string): Tiled =
  ## Takes the bare codestream of a reference picture apart. Its tile-parts have no headers.
  let data = fixture(name).mapIt(char(it)).join
  var at = data.find("\xFF\x90")
  result = Tiled(lead: data[data.find(Lead) ..< at])
  while data[at + 1] == '\x90':
    let length = data.number(at + 6, 4)
    doAssert data[at + 12 .. at + 13] == "\xFF\x93", name
    result.parts.add TilePart(
      tile: data.number(at + 4, 2),
      number: data.number(at + 10, 1),
      count: data.number(at + 11, 1),
      packets: data[at + 14 ..< at + length],
    )
    at += length
  doAssert data[at .. ^1] == Eoc, name

type TileKind* = enum ## The settings that a tile of a mosaic is coded with.
  tkPlain ## One level of the 5/3 wavelet.
  tkFlat ## No level.
  tkDeep ## Two levels.
  tkLossy ## One level of the 9/7 wavelet.

const
  LowBand = "\xC0\x74\x10\x03" ## Resolution 0 of grey53size2x2.jp2.
  HighBands = "\xC0\xF9\x00\xC0\x10\xC0\x08\x40\x04\x07\x03" ## Resolution 1.
  Side* = 2 ## Of a tile of a mosaic, across and down.

func settings(kind: TileKind): string =
  ## COD and QCD.
  const Lead = "\xFF\x52\x00\x0C\x00\x00\x00\x01\x00" # Up to the levels.
  case kind
  of tkPlain:
    Lead & "\x01\x04\x04\x00\x01" & "\xFF\x5C\x00\x07\x40\x40\x48\x48\x50"
  of tkFlat:
    Lead & "\x00\x04\x04\x00\x01" & "\xFF\x5C\x00\x04\x40\x40"
  of tkDeep:
    Lead & "\x02\x04\x04\x00\x01" & "\xFF\x5C\x00\x0A\x40\x40\x48\x48\x50\x48\x48\x50"
  of tkLossy:
    Lead & "\x01\x04\x04\x00\x00" &
      "\xFF\x5C\x00\x0B\x42\x40\x00\x48\x00\x48\x00\x50\x00"

func packets(kind: TileKind): string =
  case kind
  of tkPlain, tkLossy:
    LowBand & HighBands
  of tkFlat:
    LowBand
  of tkDeep:
    # Of a single sample the middle resolution has no block.
    LowBand & "\x80" & HighBands

func mosaic*(kinds: openArray[TileKind], across: int, main = tkPlain): Tiled =
  ## A grey picture of `Side` by `Side` tiles, `across` of them in a row. One that is not coded as
  ## the main header says has the settings in its own. A deep one is sound where both its indices
  ## are even.
  let
    width = Side * across
    height = Side * (kinds.len div across)
  result = Tiled(
    lead:
      Lead & be(41, 2) & be(0, 2) & be(width, 4) & be(height, 4) & be(0, 8) & be(
        Side, 4
      ) & be(Side, 4) & be(0, 8) & be(1, 2) & Grey8 & main.settings
  )
  for i, kind in kinds:
    result.parts.add TilePart(
      tile: i,
      count: 1,
      header: if kind == main: "" else: kind.settings,
      packets: kind.packets,
    )

type Decoded* = object
  r*: J2kResult
  pixels*: seq[byte] ## The bytes that were written.

func tileCount*(got: Decoded): int =
  int(got.r.info.tilesAcross * got.r.info.tilesDown)

func ofTile*(got: Decoded, tile: int, reduce = 0): seq[byte] =
  ## The pixels of one tile, which lie where T.800 B-3 puts it.
  func cut(first, size, index, start, len: int64): Slice[int64] =
    ## Positions in the output along one axis.
    let
      scale = 1'i64 shl reduce
      low = (first + index * size + scale - 1) div scale
      high = (first + (index + 1) * size + scale - 1) div scale
    max(low, start) - start .. min(high, start + len) - start - 1

  let
    info = got.r.info
    (first, output) = (info.firstTile, info.output)
    columns =
      cut(first.x, first.width, tile mod info.tilesAcross, output.x, output.width)
    rows =
      cut(first.y, first.height, tile div info.tilesAcross, output.y, output.height)
  result = @[]
  for y in rows:
    for x in columns:
      let at = (y * output.width + x) * info.pixelStride
      result.add got.pixels[int(at) ..< int(at + info.pixelStride)]

func tileShown(
    info: J2kInfo, channel: J2kOutputChannel, x, y: int64, reduce: int
): int64 =
  ## The number of the tile that holds the sample which `channel` shows in the pixel at column `x`
  ## and row `y` of the output. A sample lies in the tile of its own point (T.800 B-7 and B-12).
  func along(pixel, repeats, image, first, size: int64): int64 =
    let scale = info.pixelSpacing shl reduce
    var own = pixel - pixel mod repeats
    if own * scale < image:
      own += repeats # Before the first sample of the picture, which is shown there.
    (own * scale - first) div size

  let (image, first) = (info.image, info.firstTile)
  along(info.output.y + y, channel.yRepeat, image.y, first.y, first.height) *
    info.tilesAcross +
    along(info.output.x + x, channel.xRepeat, image.x, first.x, first.width)

func withoutTiles*(got: Decoded, lost: Slice[int], reduce = 0): seq[byte] =
  ## The pixels with zero in each channel where it shows a sample of the tiles `lost`.
  let info = got.r.info
  result = got.pixels
  for y in 0 ..< info.output.height:
    for x in 0 ..< info.output.width:
      for channel in info.outputChannels:
        if info.tileShown(channel, x, y, reduce) in lost.a.int64 .. lost.b.int64:
          let at = (y * info.output.width + x) * info.pixelStride + channel.offset
          for part in at ..< at + channel.bytes:
            result[int(part)] = 0

func isBlack*(pixels: openArray[byte]): bool =
  pixels.allIt(it == 0)

proc decodeInto(
    decoder: var J2kDecoder,
    data: openArray[byte],
    options: J2kOptions,
    size: int,
    fill: byte,
): Decoded =
  ## Decodes into a buffer of `size` bytes and a tail, all `fill`, and checks the bytes that were
  ## not written.
  var dst = newSeqWith(size + Tail, fill)
  result.r = decoder.decodeJ2k(data, dst.toOpenArray(0, size + Tail - 1), options)
  let written = result.r.written
  doAssert written == 0 or written == size, "a part of the output"
  for i in written ..< dst.len:
    doAssert dst[i] == fill, "changed at " & $i & " after " & $result.r.status
  result.pixels = dst[0 ..< written]

func inBits*(got: Decoded, bits: int): seq[byte] =
  ## The pixels as the reference files keep them: every channel in `bits` bits, though the
  ## decoder gives each channel as many bytes as its own depth needs.
  let info = got.r.info
  result = @[]
  for pixel in countup(0, got.pixels.len - 1, max(1, info.pixelStride)):
    for channel in info.outputChannels:
      let last = pixel + channel.offset + channel.bytes - 1
      for at in pixel + channel.offset .. last:
        result.add got.pixels[at]
      if bits == 16 and channel.bytes == 1:
        result.add if channel.signed and got.pixels[last] >= 0x80: 0xFF else: 0x00

func sampleBytes(
    got: Decoded, x, y: int64, channel: J2kOutputChannel, bits: int
): seq[byte] =
  ## The sample of `channel` in the pixel at column `x` and row `y`, in `bits` bits.
  let info = got.r.info
  let first = (y * info.output.width + x) * info.pixelStride + channel.offset
  result = got.pixels[first ..< first + channel.bytes]
  if bits == 16 and channel.bytes == 1:
    result.add if channel.signed and result[0] >= 0x80: 0xFF else: 0x00

func storedSamples*(got: Decoded, bits: int): seq[byte] =
  ## The samples at their own pixels, each channel in rows of its own and one channel after the
  ## other, as the reference files keep a picture with channels not spaced 1x1: in every
  ## `xRepeat`-th column and `yRepeat`-th row, counted from 0 on the output grid.
  let output = got.r.info.output
  result = @[]
  for channel in got.r.info.outputChannels:
    for y in 0 ..< output.height:
      if (output.y + y) mod channel.yRepeat == 0:
        for x in 0 ..< output.width:
          if (output.x + x) mod channel.xRepeat == 0:
            result.add got.sampleBytes(x, y, channel, bits)

func repeatsItsSamples*(got: Decoded): bool =
  ## Whether every pixel of a whole picture shows the sample at the pixel where that sample stands
  ## itself: the last one at or before it in both directions, or the first of the picture.
  func own(at, start, repeats: int64): int64 =
    result = at + start - (at + start) mod repeats - start
    if result < 0:
      result += repeats

  let output = got.r.info.output
  result = true
  for channel in got.r.info.outputChannels:
    for y in 0 ..< output.height:
      for x in 0 ..< output.width:
        let own = (own(x, output.x, channel.xRepeat), own(y, output.y, channel.yRepeat))
        if got.sampleBytes(x, y, channel, 8) !=
            got.sampleBytes(own[0], own[1], channel, 8):
          return false

proc decode*(
    decoder: var J2kDecoder, data: openArray[byte], options = J2kOptions()
): Decoded =
  ## Decodes twice, into buffers filled with A5 and 5A, and expects the same of both: the whole
  ## output, or both buffers as they were. The second time without a used decoder. Holds the
  ## result to that of a peek.
  var asks = options
  asks.stop = nil
  let peek = peekJ2k(data, asks)
  let size = outputSize(peek.info, asks)
  result = decoder.decodeInto(data, options, size, 0xA5)
  var fresh: J2kDecoder
  let again = fresh.decodeInto(data, options, size, 0x5A)
  let r = result.r
  doAssert r == again.r, "another result for another buffer"
  doAssert result.pixels == again.pixels, "bytes that are older than the call"
  # The peek reads no packets.
  var info = r.info
  info.incomplete = false
  doAssert info == peek.info
  if peek.status notin {j2Ok, j2CutData, j2BadHeader}:
    doAssert r == peek and r.written == 0, $r.status & " instead of " & $peek.status
  elif not peek.ok:
    doAssert r.status in {peek.status, j2Stopped, j2LimitReached}
  if r.ok:
    doAssert peek.ok and r.written == size
  if r.status in {j2Stopped, j2LimitReached} and
      r.info.tilesAcross * r.info.tilesDown <= 1:
    doAssert r.written == 0, "what ends a decode comes before its last tile is written"
  doAssert r.status == j2UnsupportedFeature or r.feature == j2fUnspecified

proc decode*(data: openArray[byte], options = J2kOptions()): Decoded =
  var decoder: J2kDecoder
  decoder.decode(data, options)
