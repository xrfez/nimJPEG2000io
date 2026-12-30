# nimJPEG2000io

Decode JPEG 2000 scans, maps and images extracted from PDFs into pixels for your Nim program.

- Plain Nim. The standard library is the only dependency, so there is no C library to install.
- On one 2048 x 2048 picture that the benchmark generates, a whole decode took about four fifths of
  OpenJPEG's time when coded lossless and two thirds when coded lossy at ten to one, with Nim's
  runtime checks on. See [How fast](#how-fast).
- Read a file into packed RGB or RGBA in one call. Decode a region or a preview sized by its
  longer side (`atLeast`) without first decoding the whole picture. In a preview, pictures with a
  palette stay at full size.
- Decodes all 23 of the standard's own Part 1 test pictures (ITU-T T.803) within its class 1
  tolerances, 15 of them with no difference in the samples that the standard compares. GitHub
  [checks this](.github/workflows/conformance.yml) every week.
- Size, samples, decoder memory and work are limited by default; set your own limits for untrusted
  files. The decoder returns a status you can read with `describe`. If only some tiles can be
  decoded, `J2kResult.gaps` locates the unwritten parts of the output. See
  [decoding untrusted files](docs/guide/untrusted.md).

## Install

With Atlas:

    atlas use https://github.com/xrfez/nimJPEG2000io

With Nimble:

    nimble install https://github.com/xrfez/nimJPEG2000io

Nim 2.4.2 or newer.

## Pixels from a file

```nim
import nimJPEG2000io

var image: J2kImage
let picture = readJ2kFile("photo.jp2", image, J2kOptions(pixels: j2pRgb8))
if not picture.ok:
  echo picture.describe
if picture.written > 0:
  echo image.width, " x ", image.height, ", ", image.pixels.len, " bytes" # 61 x 43, 7869 bytes
```

Build with `-d:release` for speed with Nim's runtime checks enabled. On a processor with AVX2
(most Intel since 2013, AMD since 2017) add `--passC:-march=x86-64-v3`. `-d:danger` disables Nim's runtime checks.

`image.pixels` holds three bytes per pixel in red, green, blue order. Use `j2pRgba8` for a
fourth byte of straight opacity, `j2pStored` for the file's channels with any palette applied,
or `j2pComponents` for the original components, including palette entry numbers.
[Decode a picture](docs/guide/decode.md#pixels-to-show).

See [examples/](examples/) for six complete programs you can copy. The decoding programs
exit with an error when there are no pixels to use.

Peek and decode results include [capture and display density](docs/guide/decode.md#size-on-paper)
when the file specifies it.

`readJ2kBytes` gives you the bytes of a file, and `bytes` and `text` copy what a span such as a
colour profile names in them: [save a colour profile](docs/guide/decode.md#save-a-colour-profile).

## What is decoded

- JP2 files, bare codestreams, and JPX files whose first picture is one whole codestream with headers of
  its own, shown as it is.
- Pictures in one tile or in many, in any number of tile-parts, with packets in LRCP, RLCP, RPCL,
  PCRL or CPRL order, which can change within a tile (POC). Any number of quality layers, precincts of any
  size, the markers SOP and EPH between the packets, and packet headers that stand apart from their packets
  (PPM, PPT).
- Samples of 1 to 38 bits, signed or unsigned, with mixed depths in one picture.
  [Sample storage](docs/guide/decode.md#what-comes-out) gives the byte widths and order.
- The lossless 5/3 and the lossy 9/7 wavelet, with or without the component transform, and settings of single
  components (COC, QCC), among them a wavelet of their own.
- Every code-block style of Part 1: BYPASS, RESET, TERMALL, vertically causal contexts, predictable
  termination and segmentation symbols, alone or together.
- Regions of interest (RGN, the Maxshift method), of the whole picture, one component or one tile. They come out
  like the rest of the picture.
- Components at different spacings, as colour at half size (4:2:0, 4:2:2). Stored output repeats
  each sample over its pixels. [Colour at half size](docs/guide/decode.md#colour-at-half-size) says how to get the
  stored samples back.
- Palettes, components mapped to channels, colours in another order than R, G, B, and opacity, straight or
  premultiplied. With stored output, `info.channels` says [which is which](docs/guide/decode.md#which-channel-is-which).

The words for the parts of a file (tile, tile-part, quality layer, precinct, packet order, code-block) are in
[Words of the file](docs/limits.md#words-of-the-file).

When a cut or damaged file gives a partial picture, `J2kResult.gaps` marks where missing or skipped
tiles would have contributed pixels. Those rectangles are black in RGB and transparent in RGBA.
Check the status for damage within tiles that were written. See
[decoding untrusted files](docs/guide/untrusted.md).

## What is refused

Every coding feature of Part 1 is decoded; no refusal names one.
The decoder refuses Part 2 coding extensions, Motion JPEG 2000 (Part 3),
JPM documents (Part 6), three-dimensional JPEG 2000 (JP3D, Part 10),
High-throughput JPEG 2000 (Part 15), and JPX files outside the first-picture subset above.
Peek and decode identify CMYK and CIELab in `info.colourSpaces`. For CIELab,
`info.colourSpaces[0].lab` gives the ranges, offsets and illuminant for interpreting
the stored samples. RGB and RGBA requests
for these colours or other unsupported layouts report `j2fDisplayChannels`.
Use `j2pStored` to read their samples.

`peekJ2k` tells of unsupported features in the headers, by name where it knows one. See [limits and alternatives](docs/limits.md#what-it-cannot-do)
for writing JPEG 2000 and other operations outside the decoder's scope.

## How fast

The benchmark generates one 2048 x 2048 RGB picture (waves of colour, discs and light noise) and
codes it twice: lossless 5/3, and lossy 9/7 compressed ten to one. Other pictures can give other
ratios. With Nim's runtime checks enabled, decoding the whole picture took about four fifths of
OpenJPEG's time for 5/3 and two thirds for 9/7. Both decoders took about the same time for the
64 x 64 region.

| 2048 x 2048 RGB, user time | 5/3: here | 5/3: OpenJPEG | 9/7: here | 9/7: OpenJPEG | memory here |
|---|---|---|---|---|---|
| whole picture | 825 ms | 1036 ms | 329 ms | 481 ms | 235 MB |
| 64 x 64 region | 46 ms | 47 ms | 25 ms | 26 ms | 0.5 MB |
| `reduce` 3 (256 x 256) | 15 ms | 21 ms | 14 ms | 19 ms | 3.7 MB |

Built with `-d:release --passC:-march=x86-64-v3`. In another release run, whole decodes took
916 ms here and 1123 ms in OpenJPEG for 5/3, and 286 ms here and 493 ms in OpenJPEG for 9/7.
With `-d:danger`, whole decodes here took 883 ms (5/3) and 303 ms (9/7).
Each time is the best of seven runs and includes reading the file and writing
a PPM. Memory is the smallest accepted `maxBytes`, excluding the file and the caller's buffer.
A picture in tiles needs workspace for its largest tile. A request of several tiles also reserves
32 bytes per tile for `J2kResult.gaps`, which locates missing tiles in the output.
Measured on 2026-12-30 at commit `0f5ff45`, on one thread of a Ryzen 9 3950X under load, using
Nim 2.4.4, GCC 12.2 and OpenJPEG 2.5.0. [Benchmark source](tools/bench.nim).

## Documentation

[Start here](docs/index.md): one page for each task, the statuses and limits, and the whole API.

## Working on the library

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Use the [conformance tool](docs/architecture.md#conformance-tool) to check the T.803 streams
against their reference images. All 23 named streams must pass. Run the Git commands it prints
in a POSIX shell (Git Bash on Windows).

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.
Without Nim on your machine, [contrib/devcontainer](contrib/devcontainer/README.md) is a small container that
has what is needed, for your editor or for Docker alone.
