# nimJPEG2000io

A JPEG 2000 decoder in plain Nim: bytes in, pixels out, for input that cannot be trusted.

Use it when a Nim program gets a JPEG 2000 file from somewhere else, such as a scan or a picture out of a PDF.

- No C library and no package to add: the standard library only.
- No call raises, on any input. A result has a status, and `describe` puts it into a sentence.
- Size, samples, memory and work have limits, which you can set. A file cannot claim its way past them.
- Decodes a region, or a size reduced by powers of two, without first making the whole picture.
- Reports the palette entry count in `info.paletteEntries` so previews can avoid averaging palette indices.

It does not write JPEG 2000, and it decodes only part of the standard so far: see below.

## Install

With Atlas:

    atlas use https://github.com/xrfez/nimJPEG2000io

With Nimble:

    nimble install https://github.com/xrfez/nimJPEG2000io

Nim 2.4.2 or newer.

## Pixels from a file

```nim
import nimJPEG2000io

let data = readFile("photo.jp2")
let peek = peekJ2k(data.toOpenArrayByte(0, data.high)) # reads the headers only

var pixels = newSeq[byte](outputSize(peek.info))
let picture = decodeJ2k(data.toOpenArrayByte(0, data.high), pixels)
if picture.written == 0:
  quit picture.describe # no picture
if not picture.ok:
  echo "Only part of the picture: ", picture.describe
elif picture.info.incomplete:
  echo "The whole picture, but less sharp: the file was made smaller by leaving detail out"

let size = picture.info.output
echo size.width, " x ", size.height, " pixels in ", picture.written, " bytes"
# tests/fixtures/rgb53.jp2 as photo.jp2: 61 x 43 pixels in 7869 bytes
```

Build with `-d:release`: a debug build takes about seven times as long. On a processor with AVX2 (Intel since
2013, AMD since 2017) add `--passC:-march=x86-64-v3`. `-d:danger` is faster still, but takes out Nim's own
checks, which are a second net for files you do not trust.

[Decode a picture](docs/guide/decode.md) says how the pixels lie in the buffer. Colours are not converted.

## What is decoded

- JP2 files, bare codestreams, and JPX files whose first picture is one whole codestream with headers of
  its own, shown as it is.
- Pictures in one tile or in many, in any number of tile-parts, with packets in LRCP, RLCP, RPCL,
  PCRL or CPRL order. Any number of quality layers, precincts of any size, and the markers SOP and EPH
  between the packets.
- When a tile has invalid coding settings, `j2BadHeader` can come with a partial picture. The bad tile
  is zero wherever its samples would appear if another tile can be decoded.
- Samples of 1 to 38 bits, signed or unsigned, with mixed depths in one picture.
  [Sample storage](docs/guide/decode.md#what-comes-out) gives the byte widths and order.
- The lossless 5/3 and the lossy 9/7 wavelet, with or without the component transform, and settings of single
  components, as long as all have the same wavelet.
- Every code-block style of Part 1: BYPASS, RESET, TERMALL, vertically causal contexts, predictable
  termination and segmentation symbols, alone or together.
- Components at different spacings, as colour at half size (4:2:0, 4:2:2): each sample is repeated over its
  pixels, not smoothed. [Colour at half size](docs/guide/decode.md#colour-at-half-size) says how to get the
  stored samples back.
- Palettes, components mapped to channels, colours in another order than R, G, B, and opacity, straight or
  premultiplied. The channels come out as the file has them, nothing moved or blended, and `info.channels`
  says [which is which](docs/guide/decode.md#which-channel-is-which).

The words for the parts of a file (tile, tile-part, quality layer, precinct, packet order, code-block) are in
[Words of the file](docs/limits.md#words-of-the-file).

## What is refused

Changes of packet order (POC) are refused, along with regions of interest,
packed packet headers, High-throughput (Part 15), and the extensions of Part 2.

A refusal names the feature, from a peek already. [What to do instead](docs/limits.md#what-it-cannot-do).

## How fast

| 2048 x 2048 RGB, user time | 5/3: here | 5/3: OpenJPEG | 9/7: here | 9/7: OpenJPEG | memory here |
|---|---|---|---|---|---|
| whole picture | 1748 ms | 1151 ms | 499 ms | 494 ms | 235 MB |
| 64 x 64 region | 87 ms | 48 ms | 34 ms | 22 ms | 0.5 MB |
| `reduce` 3 (256 x 256) | 30 ms | 20 ms | 27 ms | 18 ms | 3.7 MB |

Built with `-d:release --passC:-march=x86-64-v3`. With `-d:danger` for `-d:release`, the whole pictures took
1458 and 435 ms. A time is that of a whole program, which reads the file and writes a PPM. The memory leaves
out the file and the caller's buffer. A picture in tiles takes the memory of its largest tile: this one in 64
tiles of 256 x 256 needs 3.8 MB, in about the same time. The 9/7 file is compressed ten to one; lossless and
lightly compressed files cost more here than in OpenJPEG. One thread, Ryzen 9 3950X under load, 2026-12-25,
Nim 2.4.4, GCC 12.2, OpenJPEG 2.5.0. [How it is measured](tools/bench.nim).

## Documentation

[Start here](docs/index.md): one page for each task, the statuses and limits, and the whole API.

## Working on the library

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.
Without Nim on your machine, [contrib/devcontainer](contrib/devcontainer/README.md) is a small container that
has what is needed, for your editor or for Docker alone.
