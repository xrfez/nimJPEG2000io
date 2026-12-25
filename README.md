# nimJPEG2000io

A JPEG 2000 decoder in plain Nim: bytes in, pixels out, for input that cannot be trusted

- Decodes JP2 files, bare codestreams, and JPX files whose first picture is one whole codestream, shown as it
  is. All from memory, with the standard library only.
- Decodes a region, or a size reduced by powers of two, in the memory of that smaller picture.
- No call raises. A result has a status, and `describe` puts it into a sentence.
- A file cannot claim its way to a large allocation: size, memory and work have limits, which you can set.

## Pixels from a file

```nim
import nimJPEG2000io

let data = readFile("photo.jp2")
let peek = peekJ2k(data.toOpenArrayByte(0, data.high))
let info = peek.info

echo info.image.width, " x ", info.image.height   # 61 x 43
echo info.components.len, " components of ", info.components[0].depth, " bits"
                                                  # 3 components of 8 bits
for space in info.colourSpaces:
  echo space.kind                                 # j2cSrgb

# A quarter of the width and height.
let options = J2kOptions(reduce: 2)
var pixels = newSeq[byte](outputSize(info, options))
let picture = decodeJ2k(data.toOpenArrayByte(0, data.high), pixels, options)

echo picture.describe                             # The operation succeeded.
echo picture.info.output.width, " x ", picture.info.output.height, ", ", picture.written, " bytes"
                                                  # 16 x 11, 528 bytes
echo pixels[0 .. 2]                               # @[0, 8, 8]
```

The pixels are rows from top to bottom without padding, the channels of a pixel side by side: R, G, B for a
colour picture. A sample of up to 8 bits takes one byte, a deeper one two, the low byte first. Colours are
not converted: `info.colourSpaces` tells what they mean.

`written` is the size of the whole output, or 0 when the buffer was not touched. A file that is cut or damaged
is decoded as far as its bytes go: `picture.ok` is then false and `picture.written` is not 0. A file that ends
behind the header of its tile gives one flat tone, with the status `j2CutData`.

A `J2kDecoder` given to each call, `decoder.decodeJ2k(data, pixels, options)`, uses its memory again. It pays only
in a program built with `-d:useMalloc` that decodes many pictures or regions of one size (up to 14 % of the time
for 2048 x 2048); with Nim's own allocator no gain was measured. Between two calls it holds up to 19 bytes for
each sample of the last picture, more for a small region.

`peek.ok` is false for a file that is damaged or cut, or uses something this library does not decode. Then
`peek.describe` says why, for example "This decoder does not support images with multiple tiles.", and
`peek.info` still holds what the headers told: check that a list has entries before you index it.

An embedded ICC profile (`space.kind` is `j2cIcc`) is not copied: `space.iccProfile` tells its `offset` and
`len` in the bytes you gave to the call.

`J2kOptions` also chooses a region, a `stop` callback, and the limits: `maxWidth`, `maxHeight`, `maxSamples`,
`maxBytes` and `maxWork`. Zero stands for the default of each.

## What is decoded

- Pictures in one tile and one tile-part, with packets in the order LRCP, as `opj_compress` writes them without
  options. Any number of quality layers, precincts of any size.
- The code-block styles RESET, vertically causal contexts, predictable termination and segmentation symbols.
- JPX files whose first picture has headers of its own.
- Any number of channels of 1 to 16 bits, signed or not, also of different depths.
- The lossless 5/3 and the lossy 9/7 wavelet, with or without the component transform, and settings of single
  components, as long as all have the same wavelet.

Everything else is refused by its name, by a peek as well: several tiles or tile-parts, other packet orders,
subsampled components, palettes, opacity channels, regions of interest, packed packet headers, SOP and EPH
markers, the code-block styles BYPASS and TERMALL, High-throughput (Part 15) and the extensions of Part 2.

See the [architecture](docs/architecture.md) for how it works inside.

## Build

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.

Without Nim on your machine: [contrib/devcontainer](contrib/devcontainer/README.md) is a small container that has
what is needed, for your editor or for Docker alone.
