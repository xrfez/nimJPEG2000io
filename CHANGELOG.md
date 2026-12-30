# Changelog

## Unreleased

- `readJ2kBytes` reads a regular file whole, and `bytes` and `text` copy what a `J2kSpan`, such
  as a colour profile, names in those bytes.

- JPM and JP3D refusals now report `j2fJpm` and `j2fJp3d`. Add the new names or an
  `else` branch to exhaustive cases over `J2kFeature`.

- CMYK (EnumCS 12) and CIELab (EnumCS 14) now report `j2cCmyk` and `j2cLab`.
  Update checks for `j2cUnknown` with either code. Add the new names or an `else`
  branch to exhaustive cases over `J2kColourKind`.

- Peek and decode expose CIELab ranges, offsets and illuminant in `J2kColourSpace.lab`.
  Each colour record counts 32 more bytes towards `maxBytes` on 64-bit builds.

- Peek and decode results give capture and display density in `J2kInfo` when the file specifies them.
- `j2pComponents` returns the codestream components, including palette entry numbers.
  `J2kInfo.pixels` identifies the layout in `outputChannels`. Add a `j2pComponents` branch
  to exhaustive cases over `J2kPixels`.

## 0.3.0 - 2026-12-30

Open images with changing packet order, regions of interest, separate packet headers or different
wavelets per component. Read a file straight into RGB or RGBA, or ask for a preview by pixel size.

When upgrading from 0.2.0, remove references to the retired `J2kFeature` names
`j2fPoc`, `j2fCoc`, `j2fRgn`, `j2fPpm` and `j2fPpt`.
If you persist enum ordinals, update them for the remaining names.
The existing calls still default to stored samples. If you set a tight `maxBytes` for requests
covering several tiles, allow another 32 bytes per tile, including when peeking. A tight
`maxWork` also needs to cover the work of finding gaps.
`$` on `J2kInfo` now gives a one-line summary; read the fields if you printed the whole object.

### Opens now

- Pictures whose packets change their order within a tile (POC) decode, with the change in the main header or in
  those of tile-parts. A reduced read consumes all packets of each such tile.
- Pictures with regions of interest (RGN, the Maxshift method) decode, with the marker in the main header or in
  that of a tile.
- Pictures whose packet headers stand apart from their packets decode, in the main header (PPM) or in those of
  tile-parts (PPT). Data that end before the last wanted packet of such a tile return `j2CutData`, including
  when they stop after the first byte of an SOP marker.
- Pictures whose components have different wavelets in one tile (COC) decode, with lossless 5/3 beside lossy
  9/7, each with its own levels and quantisation.
- All 23 ITU-T T.803 Part 1 Class 1 test streams decode within the standard's tolerances, 15 with no
  difference in the samples that the standard compares.

### Changed

- Load a regular file with `readJ2kFile`, inspect its headers with `peekJ2kFile`, or decode bytes in
  memory into a reusable `J2kImage`. Both file calls can return `j2IoFailed` and count the file,
  workspace and output against `maxBytes`. Decoding from memory into a `J2kImage` counts the
  workspace and output.
- Choose a preview with `J2kOptions.atLeast`, the minimum length of its longer side in pixels.
  Pass info from a peek with the same `atLeast` and `region` to `outputSize`.
- Set `J2kOptions.pixels` to `j2pRgb8` or `j2pRgba8` for packed 8-bit pixels ready to display.
  Peek describes the display layout, with the file's channel count in `info.storedChannels`, or
  reports `j2fDisplayChannels` for an unsupported colour or opacity layout. Peek again with
  `j2pStored` to size stored output. `maxSamples` uses the larger of the stored and requested
  sample counts, and `maxBytes` includes any stored-pixel buffer needed for conversion.
- `J2kResult.gaps` locates tiles that were missing, skipped or never reached, in pixels relative
  to the output's top left. RGB clears these rectangles to black and RGBA clears them to
  transparent, including where a repeated sample crosses a tile seam. Check the status for damage
  within a tile that was written.
- On the one picture that the [benchmark](https://github.com/xrfez/nimJPEG2000io/blob/v0.3.0/README.md#how-fast) generates, decoding the whole picture takes
  about as long as in 0.2.0.

## 0.2.0 - 2026-12-30

Open more JPEG 2000 images, including tiled scans, images with palettes or opacity, and samples up to
38 bits. On the same 2048 × 2048 RGB benchmark, whole-image decodes took 46% less time for lossless 5/3
and 33% less for lossy 9/7 than in 0.1.0. See the [benchmark](https://github.com/xrfez/nimJPEG2000io/blob/v0.2.0/README.md#how-fast).

When upgrading from 0.1.0, remove references to the retired `J2kFeature` names listed below and
use `info.channels` to find the order of colours and opacity in the decoded pixels.

### Opens now

- Pictures with the code-block styles BYPASS and TERMALL decode, alone or with the other styles.
- Pictures with SOP and EPH markers between their packets decode. An invalid marker or a missing
  EPH ends its tile with `j2BadPacket`.
- Samples of 17 to 32 bits decode as four little-endian bytes, and samples of 33 to 38 bits
  decode as eight. Signed samples are sign-extended and unsigned samples are zero-extended.
- RLCP, RPCL, PCRL and CPRL packet orders decode, including CPRL tiles split into parts by component.
  A reduced read in RLCP order reads all layers of the wanted resolutions before any higher
  resolution. In RPCL order it stops after the highest wanted resolution. In PCRL and CPRL order
  it consumes all packets of each requested tile.
- Pictures with palettes, component-to-channel mappings, explicit channel definitions and opacity,
  including premultiplied opacity, decode. The output keeps the file's channel order and opacity
  representation. See [which channel is which](https://github.com/xrfez/nimJPEG2000io/blob/v0.2.0/docs/guide/decode.md#which-channel-is-which).
- Components at different spacings decode, including 4:2:0 and 4:2:2 colour. Each sample is repeated
  unchanged over the pixels it covers. `J2kOutputChannel.xRepeat` and `yRepeat` give the horizontal and
  vertical repeat counts. See [colour at half size](https://github.com/xrfez/nimJPEG2000io/blob/v0.2.0/docs/guide/decode.md#colour-at-half-size).
- Pictures with multiple tiles or tile-parts decode. Each tile can have its own wavelet, levels and
  quantisation steps. Tile decoding uses the memory of the largest tile and works only on tiles the
  requested region touches. A missing, damaged or out-of-order tile-part leaves a picture made from
  the preceding parts of that tile.

### Changed

- These names have been removed from `J2kFeature` because the corresponding features decode:
  `j2fMultipleTiles`, `j2fMultipleTileParts`, `j2fSampleDepth`, `j2fSubsampling`, `j2fRlcp`, `j2fRpcl`,
  `j2fPcrl`, `j2fCprl`, `j2fBypass`, `j2fTermAll`, `j2fSop`, `j2fEph`, `j2fPalette`,
  `j2fComponentMapping`, `j2fChannelDefinition`, `j2fOpacity` and `j2fPremultipliedOpacity`.
  `j2fDisplayChannels` is new; no call returns it yet.
- A file made smaller by leaving out detail can produce a whole picture with reduced detail,
  status `j2Ok` and `info.incomplete` set to true.
- `peekJ2k` and `decodeJ2k` report the number of palette entries used by output channels in
  `info.paletteEntries`.
- When the spacings of all components share a divisor above 1, `info.output` gives the smaller
  picture. For example, 16 by 16 points with every component spaced 2 by 2 gives 8 by 8 pixels.
  `info.pixelSpacing` gives the distance between pixels in points. `info.image` and `region` use points.
- A missing tile gives zeros and can return `j2CutData`. An invalid tile is skipped and gives
  `j2BadHeader` even if another tile is missing or damaged. When another tile was decoded, both
  missing and skipped tiles give zeros wherever their samples would appear. With subsampling, the
  zero-filled area can end at a different pixel in each channel.
- If at least one tile was written before `j2Stopped` or `j2LimitReached`, `written` can be the full
  output size. Tiles that were not reached give zeros.
- `peekJ2k` now calls `stop` between tiles. If it returns `j2Stopped`, `info` holds what the headers told.
- `maxWork` charges about 250 to 13,000 additional work units per tile component, depending on levels
  and precincts, to bound the cost of checking many tiny tiles. A single tile with three components
  and five levels takes 1,659 more units in a peek and 2,634 more in a decode.

### Faster

- With `-d:release`, whole-image decoding on the 2048 × 2048 RGB benchmark went from 1,748 to 941 ms
  for lossless 5/3 and from 499 to 335 ms for lossy 9/7.
- Checking coefficients once per code-block before decoding reduced instruction counts in a
  `-d:release` build by 19% for lossless 5/3 and 12% for lossy 9/7 on a 640 × 640 RGB picture.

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
