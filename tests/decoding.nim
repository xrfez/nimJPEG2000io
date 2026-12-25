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

type Decoded* = object
  r*: J2kResult
  pixels*: seq[byte] ## The bytes that were written.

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
  ## Whether every pixel of a picture whose output starts at 0 shows the sample at the pixel
  ## where that sample stands itself: the last one at or before it in both directions.
  let output = got.r.info.output
  result = output.x == 0 and output.y == 0
  for channel in got.r.info.outputChannels:
    for y in 0 ..< output.height:
      for x in 0 ..< output.width:
        let own = (x - x mod channel.xRepeat, y - y mod channel.yRepeat)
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
  doAssert r.info == peek.info
  if peek.status notin {j2Ok, j2CutData, j2BadHeader}:
    doAssert r == peek and r.written == 0, $r.status & " instead of " & $peek.status
  elif not peek.ok:
    doAssert r.status in {peek.status, j2Stopped, j2LimitReached}
  if r.ok:
    doAssert peek.ok and r.written == size
  if r.status in {j2Stopped, j2LimitReached}:
    doAssert r.written == 0
  doAssert r.status == j2UnsupportedFeature or r.feature == j2fUnspecified

proc decode*(data: openArray[byte], options = J2kOptions()): Decoded =
  var decoder: J2kDecoder
  decoder.decode(data, options)
