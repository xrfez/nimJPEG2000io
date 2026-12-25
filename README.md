# nimJPEG2000io

A JPEG 2000 decoder in plain Nim: bytes in, pixels out, for input that cannot be trusted.

Use it when a Nim program gets a JPEG 2000 file from somewhere else, such as a scan or a picture out of a PDF.

- No C library and no package to add: the standard library only.
- No call raises, on any input. A result has a status, and `describe` puts it into a sentence.
- Size, samples, memory and work have limits, which you can set. A file cannot claim its way past them.
- Decodes a region, or a size reduced by powers of two, without first making the whole picture.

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

doAssert picture.info.output.width == 61 and picture.info.output.height == 43
doAssert picture.written == 61 * 43 * 3 # R, G, B for each pixel, row after row
```

[Decode a picture](docs/guide/decode.md) says how the pixels lie in the buffer. Colours are not converted.

## What is decoded

- JP2 files, bare codestreams, and JPX files whose first picture is one whole codestream with headers of
  its own, shown as it is.
- Pictures in one tile and one tile-part, with packets in the order LRCP, as `opj_compress` writes them
  without options. Any number of quality layers, precincts of any size.
- Samples of 1 to 16 bits, signed or not, also of different depths in one picture.
- The lossless 5/3 and the lossy 9/7 wavelet, with or without the component transform, and settings of single
  components, as long as all have the same wavelet.
- The code-block styles RESET, vertically causal contexts, predictable termination and segmentation symbols.

The words for the parts of a file (tile, quality layer, precinct, packet order, code-block) are in
[Words of the file](docs/limits.md#words-of-the-file).

## What is refused

Several tiles or tile-parts; the other packet orders and changes of the order; subsampled components;
palettes; opacity channels; channels in another order than the codestream's; regions of interest; packed
packet headers; SOP and EPH markers; the code-block styles BYPASS and TERMALL; samples of more than 16 bits;
High-throughput (Part 15); the extensions of Part 2.

A refusal names the feature, from a peek already. [What to do instead](docs/limits.md#what-it-cannot-do).

## How fast

| 2048 x 2048 RGB, user time | 5/3: here | 5/3: OpenJPEG | 9/7: here | 9/7: OpenJPEG | memory here |
|---|---|---|---|---|---|
| whole picture | 1310 ms | 1071 ms | 405 ms | 489 ms | 235 MB |
| 64 x 64 region | 68 ms | 49 ms | 30 ms | 27 ms | 0.5 MB |
| `reduce` 3 (256 x 256) | 24 ms | 20 ms | 18 ms | 18 ms | 3.7 MB |

The 9/7 file is compressed ten to one. Files with more data for each pixel cost more here: with others, OpenJPEG
was up to 1.4 times faster. One thread, Ryzen 9 3950X under load, 2026-12-25, Nim 2.4.4, GCC 12.2, OpenJPEG
2.5.0. [How it is measured](tools/bench.nim).

## Documentation

[Start here](docs/index.md): one page for each task, the statuses and limits, and the whole API.

## Working on the library

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.
Without Nim on your machine, [contrib/devcontainer](contrib/devcontainer/README.md) is a small container that
has what is needed, for your editor or for Docker alone.
