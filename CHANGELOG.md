# Changelog

## Unreleased

- Pictures with the code-block styles BYPASS and TERMALL decode, alone or with the other styles.
  `j2fBypass` and `j2fTermAll` are gone from `J2kFeature`.
- Pictures with SOP and EPH markers between their packets decode. A marker that is wrong, or an EPH that is
  missing, ends its tile with `j2BadPacket`. `j2fSop` and `j2fEph` are gone from `J2kFeature`.
- Samples of 17 to 32 bits decode as four little-endian bytes, and samples of 33 to 38 bits
  decode as eight. Signed samples are sign-extended and unsigned samples are zero-extended.
  `j2fSampleDepth` has been removed from `J2kFeature`.
- A file that was made smaller by leaving detail out is no longer called cut. The picture is whole
  but less sharp: the status is `j2Ok`, and `info.incomplete` is true.
- Pictures with packets in CPRL order decode, including tiles split into parts by component.
  A reduced read consumes all packets of each requested tile. `j2fCprl` is gone from `J2kFeature`.
- Pictures with packets in PCRL order decode. A reduced read consumes all packets of each requested
  tile. `j2fPcrl` is removed from `J2kFeature`.
- Pictures with packets in RPCL order decode. A reduced read stops after the highest wanted
  resolution. `j2fRpcl` is gone from `J2kFeature`.
- Pictures with packets in RLCP order decode. At a reduced size all layers of the wanted resolutions
  are read before any higher resolution. `j2fRlcp` is gone from `J2kFeature`.
- `peekJ2k` and `decodeJ2k` report the number of palette entries used by the output channels in
  `info.paletteEntries`.
- Pictures with a palette, with components mapped to channels, with colours in another order than R, G, B and
  with opacity decode. The channels come out in the file's order, nothing is moved, multiplied or divided, and
  `info.channels` tells [which channel is which](docs/guide/decode.md#which-channel-is-which). A program that
  took the first three channels for R, G and B has to look there now.
- `j2fPalette`, `j2fComponentMapping`, `j2fChannelDefinition`, `j2fOpacity` and `j2fPremultipliedOpacity` are
  gone from `J2kFeature`: no picture is refused for them any more.
- Pictures whose components have different spacings decode, such as colour at half size (4:2:0, 4:2:2).
  Each sample is repeated, unchanged, over the pixels it covers; nothing is smoothed.
  `J2kOutputChannel.xRepeat` and `yRepeat` tell over how many, across and down: [colour at half
  size](docs/guide/decode.md#colour-at-half-size).
- When all components are spaced wider than the points of the file, `info.output` is the smaller picture:
  16 by 16 points with every component at 2 by 2 are 8 by 8 pixels. `info.pixelSpacing` tells the points
  from one pixel to the next; `info.image` and `region` stay in points.
- `j2fSubsampling` is gone from `J2kFeature`: no picture is refused for its spacings any more.
- Pictures whose tile is split into several tile-parts decode. When a part is missing, damaged or out of
  order, the picture is made from the parts before it.
- A tile with invalid coding settings is skipped. Other tiles can still be shown with `j2BadHeader`, whatever
  else is missing or damaged, and the skipped tile's samples are zero in the output.
- Pictures of several tiles decode, each tile with levels, a wavelet and steps of its own if it has them. The
  memory is that of the largest tile, and a region costs only the tiles it touches. A tile that is missing is
  zero in every channel, with the status `j2CutData`.
- `written` can be the size of the output after `j2Stopped` and `j2LimitReached` too: when at least one of
  several tiles was written before. The tiles that were not reached are zero.
- Several tiles decode with components at different spacings too, such as 4:2:0. A sample beside the seam of
  two tiles covers pixels behind it, so the zeros of a missing tile can end at another pixel in each channel.
- `j2fMultipleTiles` is gone from `J2kFeature`: no picture is refused for its tiles any more.
- `peekJ2k` asks `stop` too, between two tiles, and can end with `j2Stopped`. `info` then holds what the headers
  told.
- `maxWork` counts more for each component of each tile, so that many tiny tiles cannot keep a peek busy for
  minutes: some 250 to 13,000 units, depending on levels and precincts. A picture of one tile with three
  components and five levels takes 1,656 units more in a peek, and 2,631 in a decode.
- `j2fMultipleTileParts` is gone from `J2kFeature`: no picture is refused for its tile-parts any more.
- A build with `-d:release` decodes a picture of 640 by 640 pixels in three colours with 19 % fewer instructions
  when it is lossless (5/3), and 12 % fewer when it is lossy (9/7). What used to be checked at every
  coefficient is now checked once for each block, before it is decoded.

## 0.1.0 - 2026-12-25

The first release: a JPEG 2000 decoder in plain Nim, with no C library and no package to add.

What it does:

- Reads JP2 files, bare codestreams and the first picture of many JPX files:
  [what is decoded](README.md#what-is-decoded).
- Tells size, channels, colour space and any refusal from the headers, before you allocate anything.
- Decodes into your buffer: the whole picture, a region, or a size reduced by powers of two.
- Raises nothing, on any input: a status says what happened, and `describe` puts it into a sentence.
- Holds a file to limits on size, samples, memory and work, and can be stopped from outside.

What it refuses, each by name: [the list](README.md#what-is-refused). It does not write JPEG 2000 and
does not convert colours: [what to do instead](docs/limits.md#what-it-cannot-do).

Pages: [decode a picture](docs/guide/decode.md), [a preview or a part](docs/guide/preview.md),
[a file you do not trust](docs/guide/untrusted.md), [limits and statuses](docs/limits.md),
[the API](docs/api.md).
