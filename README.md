# nimJPEG2000io

Decode JPEG 2000 scans, maps and images extracted from PDFs into pixels for your Nim program.

- Plain Nim. The standard library is the only dependency, so there is no C library to install.
- Size, samples, decoder memory and work are limited by default; set your own limits for untrusted
  files. The decoder returns a status you can read with `describe`. See
  [decoding untrusted files](docs/guide/untrusted.md).
- Decode a region or a smaller preview without first making the whole picture.
- Whole-image decoding beat OpenJPEG on the measured lossless and lossy files with Nim's
  runtime checks enabled. See [the benchmark](#how-fast).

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

Build with `-d:release` for speed with Nim's runtime checks enabled. On a processor with AVX2
(most Intel since 2013, AMD since 2017) add `--passC:-march=x86-64-v3`. `-d:danger` disables Nim's runtime checks.

[Decode a picture](docs/guide/decode.md) says how the pixels lie in the buffer. Colours are not converted.

## What is decoded

- JP2 files, bare codestreams, and JPX files whose first picture is one whole codestream with headers of
  its own, shown as it is.
- Pictures in one tile or in many, in any number of tile-parts, with packets in LRCP, RLCP, RPCL,
  PCRL or CPRL order, which can change within a tile (POC). Any number of quality layers, precincts of any
  size, and the markers SOP and EPH between the packets.
- When a tile has invalid coding settings, `j2BadHeader` can come with a partial picture. The bad tile
  is zero wherever its samples would appear if another tile can be decoded.
- Samples of 1 to 38 bits, signed or unsigned, with mixed depths in one picture.
  [Sample storage](docs/guide/decode.md#what-comes-out) gives the byte widths and order.
- The lossless 5/3 and the lossy 9/7 wavelet, with or without the component transform, and settings of single
  components, as long as all have the same wavelet.
- Every code-block style of Part 1: BYPASS, RESET, TERMALL, vertically causal contexts, predictable
  termination and segmentation symbols, alone or together.
- Regions of interest (RGN, the Maxshift method), of the whole picture, one component or one tile. They come out
  like the rest of the picture.
- Components at different spacings, as colour at half size (4:2:0, 4:2:2): each sample is repeated over its
  pixels. [Colour at half size](docs/guide/decode.md#colour-at-half-size) says how to get the
  stored samples back.
- Palettes, components mapped to channels, colours in another order than R, G, B, and opacity, straight or
  premultiplied. The channels come out as the file has them, nothing moved or blended, and `info.channels`
  says [which is which](docs/guide/decode.md#which-channel-is-which).

The words for the parts of a file (tile, tile-part, quality layer, precinct, packet order, code-block) are in
[Words of the file](docs/limits.md#words-of-the-file).

## What is refused

The decoder refuses packed packet headers (PPM, PPT), mixed wavelets within a tile, Part 2 coding
extensions, Motion JPEG 2000 (Part 3), High-throughput JPEG 2000 (Part 15), and JPX files outside the
first-picture subset above.

`peekJ2k` names unsupported features it finds in the headers. See [limits and alternatives](docs/limits.md#what-it-cannot-do)
for writing JPEG 2000 and other operations outside the decoder's scope.

## How fast

On this picture, a whole decode with `-d:release` and Nim's runtime checks enabled takes about four
fifths of OpenJPEG's time for lossless 5/3 and two thirds for lossy 9/7 compressed ten to one.

| 2048 x 2048 RGB, user time | 5/3: here | 5/3: OpenJPEG | 9/7: here | 9/7: OpenJPEG | memory here |
|---|---|---|---|---|---|
| whole picture | 941 ms | 1156 ms | 335 ms | 488 ms | 235 MB |
| 64 x 64 region | 46 ms | 50 ms | 25 ms | 26 ms | 0.5 MB |
| `reduce` 3 (256 x 256) | 15 ms | 21 ms | 16 ms | 20 ms | 3.7 MB |

Built with `-d:release --passC:-march=x86-64-v3`. With `-d:danger`, whole decodes took 927 ms (5/3)
and 306 ms (9/7). Each time is the best of seven runs and includes reading the file and writing
a PPM. Memory is the smallest accepted `maxBytes`, excluding the file and the caller's buffer.
A picture in tiles takes the memory of its largest tile.
Measured on 2026-12-30 at commit `7cacc89`, on one thread of a Ryzen 9 3950X under load, using
Nim 2.4.4, GCC 12.2 and OpenJPEG 2.5.0. [Benchmark source](tools/bench.nim).

## Documentation

[Start here](docs/index.md): one page for each task, the statuses and limits, and the whole API.

## Working on the library

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.
Without Nim on your machine, [contrib/devcontainer](contrib/devcontainer/README.md) is a small container that
has what is needed, for your editor or for Docker alone.
