# Decode a picture to pixels

The program reads `photo.jp2`, asks what it holds, and decodes it. The comments show what it prints when that
is `tests/fixtures/rgb53.jp2`.

```nim
import nimJPEG2000io

proc sample(pixels: openArray[byte], at: int, channel: J2kOutputChannel): int =
  ## The sample that starts at byte `at`: low byte first, two's complement when signed.
  for i in 0 ..< int(channel.bytes):
    result = result or (int(pixels[at + i]) shl (8 * i))
  let bits = 8 * int(channel.bytes)
  if channel.signed and (result and (1 shl (bits - 1))) != 0:
    result -= 1 shl bits

let data = readFile("photo.jp2")
let peek = peekJ2k(data.toOpenArrayByte(0, data.high))
var pixels = newSeq[byte](outputSize(peek.info))
let picture = decodeJ2k(data.toOpenArrayByte(0, data.high), pixels)
if picture.written == 0:
  quit picture.describe
if not picture.ok:
  echo "Only part of the picture: ", picture.describe

let info = picture.info
echo info.output.width, " x ", info.output.height # 61 x 43
echo info.outputChannels.len, " channels, ", info.pixelStride, " bytes a pixel" # 3 channels, 3 bytes a pixel
for space in info.colourSpaces:
  echo space.kind # j2cSrgb

# The pixel in column x of row y, here the middle one. Rows run from top to bottom without padding.
let x = int(info.output.width) div 2
let y = int(info.output.height) div 2
let at = (y * int(info.output.width) + x) * int(info.pixelStride)
for channel in info.outputChannels:
  echo sample(pixels, at + int(channel.offset), channel)
```

## What comes out

`pixels` holds rows from top to bottom, and in each pixel the channels side by side, in the order of
`info.outputChannels`: for the file above R, G and B. Each channel says its `offset` in a pixel, its `depth` in bits,
whether it is `signed`, and how many `bytes` it takes. A sample of up to 8 bits takes one byte, a deeper one
two. Values are those of the file: a 12-bit sample runs from 0 to 4095, not to 65535.

`info.colourSpaces` says what the channels mean. It is empty for a bare codestream. For an ICC profile
(`j2cIcc`), `iccProfile.offset` and `iccProfile.len` say where the profile stands in the bytes you gave.

`info.channels` says which channel is a colour and which is opacity.

## Colour at half size

Many files keep the colour at a coarser grid than the brightness: half as many samples across (4:2:2), or
across and down (4:2:0). You still get a value of every channel in every pixel: a sample is repeated, unchanged,
over the pixels it covers. Nothing is smoothed, so colour edges look blocky when you zoom in. A channel's
`xRepeat` and `yRepeat` say over how many pixels across and down; both are 1 when each pixel has a sample of
its own.

To get a channel's stored samples alone, take the pixels where the position counted from the picture's
origin is a multiple of both. They are the samples of the file, and the pixels to their right and below
repeat them.

```nim fragment
let output = info.output
for y in 0 ..< int(output.height):
  if (int(output.y) + y) mod int(channel.yRepeat) == 0:
    for x in 0 ..< int(output.width):
      if (int(output.x) + x) mod int(channel.xRepeat) == 0:
        stored.add sample(pixels, (y * int(output.width) + x) * int(info.pixelStride) +
          int(channel.offset), channel)
```

When every component has the coarser grid, the picture itself is smaller: `info.pixelSpacing` is above 1,
and `info.output` counts pixels, not the points of `info.image`.

Look at `info.colourSpaces` before you show such a picture: it is often `j2cSycc`. The three channels are then
brightness and two colour differences, not R, G and B, and they are not converted: convert them yourself.

## Eight bits for a screen

To show a sample as 8 bits, whatever its depth: add `2^(depth-1)` when it is `signed`, then multiply by 255
and divide by `2^depth - 1`. A 12-bit sample of 4095 gives 255, and a signed 16-bit sample of -32768 gives 0.

## What can go wrong

- The file uses something that is not decoded: `written` is 0, and `describe` names it.
  `peek.ok` is false already, and `peek.info` holds what the headers told. Check that a list has entries
  before you index it.
- The file is cut or damaged: see [A file you do not trust](untrusted.md).
- The picture passes `maxWidth`, `maxHeight` or `maxSamples`: `outputSize` is 0. For `maxBytes` or `maxWork`
  the size is not 0, and `written` is 0. See [limits](../limits.md#what-a-hostile-file-can-cost).
- Every status: [the table](../limits.md#statuses).
