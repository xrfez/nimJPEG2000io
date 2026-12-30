# Decode a picture to pixels

## Pixels to show

```nim
import nimJPEG2000io

var image: J2kImage
let picture = readJ2kFile("photo.jp2", image, J2kOptions(pixels: j2pRgb8))
if not picture.ok:
  echo picture.describe
if picture.written > 0:
  echo image.width, " x ", image.height, ", ", image.pixels.len, " bytes" # 61 x 43, 7869 bytes
```

`image.width` and `image.height` describe the requested output. `image.pixels` keeps any partial
picture. A failure with `written` zero clears the image. A successful empty region keeps its
layout with zero pixel bytes. Reuse the same `image` when loading more pictures to reuse its storage.
It keeps the storage of the largest one until you assign `J2kImage()`.
Use `decodeJ2k(data, image, options)` when you already have the bytes, or `peekJ2kFile(path, options)`
when you only need the headers. `echo picture.info` tells in one line what was read:
`JP2, 61 x 43 pixels, RGB of 8 bits, sRGB`. These calls return a status and raise no exceptions.

The [standalone decoding examples](../../examples/) exit with status 1 when no pixels
are available. When decoding yields a partial picture, they keep it and report the
decoder's status.

Request `j2pRgb8` for three bytes per pixel in red, green, blue order, or `j2pRgba8` for a
fourth byte of straight opacity. The rows are tightly packed, from top to bottom.

## Decode into your own buffer

When you supply the output buffer, `peekJ2k` and `outputSize` give its size. The same options
apply to either decode call.

```nim
import nimJPEG2000io

let data = readFile("photo.jp2")
let options = J2kOptions(pixels: j2pRgba8)
let peek = peekJ2k(data.toOpenArrayByte(0, data.high), options) # reads the headers only

var pixels = newSeq[byte](outputSize(peek.info, options))
let picture = decodeJ2k(data.toOpenArrayByte(0, data.high), pixels, options)
if picture.written == 0:
  quit picture.describe # no picture
if not picture.ok:
  echo "Only part of the picture: ", picture.describe
elif picture.info.incomplete:
  echo "The whole picture, but less sharp: the file was made smaller by leaving detail out"
```

Grey becomes three equal colour bytes. Signed and wider samples are scaled to 0 through 255,
and sYCC is converted to RGB. For 8-bit sYCC, a few exact half steps can round one value lower.
An embedded ICC profile is reported in `info.colourSpaces`. Its colour management is left to
the caller. Peek and decode report CMYK (EnumCS 12) as `j2cCmyk` and CIELab (EnumCS 14)
as `j2cLab` in `info.colourSpaces[0].kind`. The original code is in `enumCs`.
RGB and RGBA requests for these colour spaces report `j2fDisplayChannels`.
Use `j2pStored` for the stored channels or `j2pComponents` for the codestream components.

RGBA makes a pixel fully opaque when the file gives no opacity and straightens colours
stored with premultiplied opacity. RGB drops opacity and keeps the colour values at their
stored opacity. RGB and RGBA fill the rectangles in `picture.gaps` with black or transparent
black, respectively. Check `picture.ok` and `picture.info.incomplete` to decide how to show the result.

With `j2pRgb8`, a picture stored as red, green and blue of 8 bits goes directly into the caller's
buffer, with or without an ICC profile. Any other picture is converted, which uses
a separate buffer for the stored pixels in the requested region and size. It counts toward
`maxBytes`, including during a peek. `maxSamples` must cover both the stored and display layouts.

## What comes out

With the default `j2pStored`, the output follows the file's channel mapping and looks up any
palette. `image.channels` counts channels per pixel. `picture.info.pixelStride` gives the byte
count per pixel. `picture.info.pixels` identifies the layout described by `outputChannels`.

For CIELab, `picture.info.colourSpaces[0].lab` gives the ranges, offsets and illuminant.
In `picture.info.channels`, the `j2chColour` associations 1, 2 and 3 identify L\*, a\*
and b\*. For each stored channel, use its depth from `outputChannels` and its range and
offset from `lab` to calculate `(sample - offset) * range / (2^depth - 1)`. If the channel
is `signed`, which is rare, it is `(sample - offset / 2) * range / (2^(depth - 1) - 1)`. Use
floating-point arithmetic so that samples below the offset produce negative values.

For example, with the unsigned 8-bit defaults, samples 255, 128 and 96 give
L\* = `(255 - 0) * 100 / 255 = 100`, a\* = `(128 - 128) * 170 / 255 = 0`, and
b\* = `(96 - 96) * 200 / 255 = 0`, with illuminant D50.

The program reads `photo.jp2`, asks what it holds, and decodes it. The comments show what it prints when that
is `tests/fixtures/rgb53.jp2`.

```nim
import nimJPEG2000io

proc sample(pixels: openArray[byte], at: int, channel: J2kOutputChannel): int64 =
  ## The sample that starts at byte `at`: low byte first, two's complement when signed.
  let last = int(channel.bytes) - 1
  if channel.signed and pixels[at + last] >= 128:
    result = -1
  for i in countdown(last, 0):
    result = (result shl 8) or int64(pixels[at + i])

let data = readFile("photo.jp2")
let peek = peekJ2k(data.toOpenArrayByte(0, data.high))
var pixels = newSeq[byte](outputSize(peek.info))
let picture = decodeJ2k(data.toOpenArrayByte(0, data.high), pixels)
if picture.written == 0:
  quit picture.describe
if not picture.ok:
  echo "Only part of the picture: ", picture.describe
elif picture.info.incomplete:
  echo "The whole picture, but less sharp: the file was made smaller by leaving detail out"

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

A program can make a file smaller by leaving detail out. That is no fault: `ok` is true, and
`info.incomplete` is true too. The picture is whole, but less sharp, in all of it or in some places.
That is for tiles with their packet headers in their packets. One whose headers stand apart
(PPM or PPT) and whose data end before the last wanted packet is `j2CutData`.
A peek reads only headers and always reports `incomplete` false.

`pixels` holds rows from top to bottom, and in each pixel the channels side by side, in the order of
`info.outputChannels`: for the file above R, G and B. Each channel says its `offset` in a pixel, its `depth` in bits,
whether it is `signed`, and how many `bytes` it takes. Samples through 8 bits take one byte, those through
16 bits take two, those through 32 bits take four, and those through 38 bits take eight. Multi-byte samples are little-endian. Signed
samples are sign-extended and unsigned samples are zero-extended. An unsigned 12-bit sample runs
from 0 to 4095.

When the result has an empty `info.outputChannels` list, `info.pixelStride` is zero.

`info.colourSpaces` says what the channels mean. It is empty for a bare codestream. For an ICC profile
(`j2cIcc`), `iccProfile.offset` and `iccProfile.len` say where the profile stands in the bytes you gave.
[Save the profile](#save-a-colour-profile) shows how to copy it, also when you have a path.

## Save a colour profile

A span such as `iccProfile` names a place in the file. `readJ2kBytes` reads a file whole,
`decodeJ2k` takes those bytes, and `data.bytes(span)` copies the place out of them. `data.text(span)`
gives it as a string. Both give nothing for a span that does not lie within `data`.

The comment shows what the program prints for a file with a profile of 132 bytes.

```nim
import nimJPEG2000io

var data: seq[byte]
let status = readJ2kBytes("profiled.jp2", data)
if status != j2Ok:
  quit status.describe
var image: J2kImage
let picture = decodeJ2k(data, image)
if picture.written == 0:
  quit picture.describe
let spaces = picture.info.colourSpaces
if spaces.len > 0 and spaces[0].kind == j2cIcc:
  writeFile("profile.icc", data.bytes(spaces[0].iccProfile))
  echo spaces[0].iccProfile.len, " bytes" # 132 bytes
else:
  echo "This picture has no colour profile. Nothing was written."
```

## Size on paper

`captureDensity` gives the original scan or photograph density in reference-grid points per metre.
Divide the source dimensions by the respective densities to get metres at any reduction. Divide
again by 0.0254 metres per inch to get inches.

```nim
import nimJPEG2000io

let picture = peekJ2kFile("photo.jp2")
let density = picture.info.captureDensity
if picture.ok and density.x > 0:
  let width = float64(picture.info.image.width) / density.x / 0.0254
  let height = float64(picture.info.image.height) / density.y / 0.0254
  echo width, " × ", height, " inches"
```

`displayDensity` is the file's suggested density for showing the picture. Each pair is zero on
both axes if either value is missing or outside 1e-12 through 1e12 points per metre.

## Which channel is which

`info.channels` says what each channel holds: `index` is its place in `info.outputChannels`, `kind` says
whether it is a colour or opacity, and `association` gives the number of the colour. A file can store its
channels in any order, such as B, G, R, and they come out in that order. In an sRGB picture the colours 1, 2
and 3 are R, G and B:

```nim fragment
var places = [-1, -1, -1] # of R, G and B in `info.outputChannels`
for channel in info.channels:
  if channel.kind == j2chColour and channel.association in 1'u16 .. 3'u16:
    places[int(channel.association) - 1] = int(channel.index)
if -1 in places:
  quit "This picture does not name three colours."
for place in places:
  let channel = info.outputChannels[place]
  echo sample(pixels, at + int(channel.offset), channel)
```

A grey picture has colour 1 alone. A bare codestream names nothing: every `kind` is `j2chUnspecified`, and
what the channels mean, you have to know.

## Palette entry numbers

Use `j2pComponents` when you supply the colour table yourself, for example with an `/Indexed`
colour space in a PDF. The output gives one channel per codestream component in codestream
order. The file's palette, channel mapping and opacity definitions only affect the stored and
display layouts. `info.paletteEntries` still reports the number of entries in the file's
palette. The samples of a missing tile are zero, the same as entry 0: when `written` is above zero but the
picture is not `ok`, leave out the rectangles in `picture.gaps`. Keep `reduce` at zero when reading indices. `atLeast` keeps palette pictures at full
resolution as well.

This example reads the first entry number in an unsigned, single-component picture of up to 8
bits, such as `tests/fixtures/pal53rgb.jp2`.

```nim
import nimJPEG2000io

var image: J2kImage
let picture = readJ2kFile("indexed.jp2", image, J2kOptions(pixels: j2pComponents))
if picture.written == 0:
  quit picture.describe
if image.channels != 1:
  quit "Expected one codestream component"
let channel = picture.info.outputChannels[0]
if channel.signed or channel.depth > 8:
  quit "Expected one unsigned component of up to 8 bits"
echo int(image.pixels[0]) # First palette entry number
```

Wider or signed indices use the same byte widths, little-endian order and sign extension as
stored samples. Apply the bounds of your own colour table before looking up an entry.

## Opacity

A channel of kind `j2chOpacity` or `j2chPremultipliedOpacity` says how opaque a pixel is, from 0 for not at
all to `2^depth - 1` for fully. It is usually the last channel, but look at `index`. Its `association` says
what it belongs to: 0 is the whole picture, and any other number up to 65534 the colour of that number alone.
One channel can have several rows in `info.channels`, one for each colour it belongs to.

Stored output keeps the file's opacity samples and channel definitions. To show the picture over a
background, scale the opacity `a` to a number from 0 to 1 and use the formula for its channel kind.

- `j2chOpacity`: the colours are stored as they are. A pixel is `colour * a + background * (1 - a)`.
- `j2chPremultipliedOpacity`: the colours are already multiplied by `a`. A pixel is
  `colour + background * (1 - a)`.

## Colour at half size

Many files keep the colour at a coarser grid than the brightness: half as many samples across (4:2:2), or
across and down (4:2:0). In stored output each sample is repeated unchanged over the pixels it covers,
so colour edges look blocky when you zoom in. A channel's
`xRepeat` and `yRepeat` say over how many pixels across and down; both are 1 when each pixel has a sample of
its own.

With `j2pStored` or `j2pComponents`, take the pixels whose absolute output positions are multiples of the channel's
repeat counts. Add the column to `info.output.x` and the row to `info.output.y` to get those positions.
The pixels to their right and below repeat the stored samples.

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

A picture with colour at half size often declares `j2cSycc` in `info.colourSpaces`. With stored
output its channels are brightness and two colour differences. Ask for display pixels to convert them.

## Eight bits for a screen

To show a sample as 8 bits, whatever its depth: add `2^(depth-1)` when it is `signed`, then multiply by 255
and divide by `2^depth - 1`. A 12-bit sample of 4095 gives 255, and a signed 16-bit sample of -32768 gives 0.

## What can go wrong

- The file uses something that is not decoded: `written` is 0, and `describe` names it.
  `peek.ok` is false already, and `peek.info` holds what the headers told. Check that a list has entries
  before you index it.
- The file is cut or damaged: see [A file you do not trust](untrusted.md).
- The picture passes `maxWidth`, `maxHeight` or `maxSamples`: `outputSize` is 0. For `maxBytes` or `maxWork`
  the size is not 0, and `written` is 0 unless one of several tiles was decoded before. See
  [limits](../limits.md#what-a-hostile-file-can-cost).
- Every status: [the table](../limits.md#statuses).
