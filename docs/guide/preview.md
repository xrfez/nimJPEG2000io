# A small preview, or a part of a large picture

Set `atLeast` to the minimum length you want for the preview's longer side, in pixels.

```nim
import nimJPEG2000io

var image: J2kImage
let preview = readJ2kFile("photo.jp2", image, J2kOptions(pixels: j2pRgb8, atLeast: 256))
if not preview.ok:
  echo preview.describe
```

The decoder picks the smallest available resolution that meets the request. If the original
is smaller, you get it at full size. A picture that uses a palette also stays at full size
because its reduced resolutions average palette entry numbers. Read the chosen dimensions from
`image.width` and `image.height` or from `preview.info.output`.

Give the same options to `peekJ2kFile` to find the size without decoding. For a
caller-owned buffer, pass the info from a peek with the same `atLeast` and `region`
to `outputSize`.

## An exact reduction or a region

Set `reduce` when you want a specific number of halving steps. Set `region` to select a rectangle
relative to the full picture's top left. Its units are the reference-grid points of `info.image`,
which correspond to pixels when `info.pixelSpacing` is 1. With `atLeast`, the longer side is
measured in pixels of the requested region.

```nim
import nimJPEG2000io

var image: J2kImage
let area = J2kRect(x: 20, y: 10, width: 24, height: 16)
let part = readJ2kFile("photo.jp2", image, J2kOptions(region: area, reduce: 1))
if part.written > 0:
  echo part.info.output # (x: 10, y: 5, width: 12, height: 8) for rgb53.jp2
if not part.ok:
  echo part.describe
```

## What comes out

The buffer holds only what you asked for, laid out as in [Decode a picture](decode.md).
`info.output` says which rectangle it is, in pixels of the reduced picture. Sizes are rounded so that
neighbouring regions fit together, so take them from `info.output` and do not compute them.

`mainLevels` is the upper bound on the number of halving steps. A tile or component needed by the
request may have fewer levels, and `atLeast` takes only a reduction that all of them have. A file
with 0 levels offers only full resolution.

## What it costs

A call for a region decodes the tiles whose samples it shows, and every tile inside the rectangle that
encloses those tiles, a corner included even when it supplies no sample. With spaced channels, a pixel
beside a tile edge can show a sample from the neighbouring tile. A missing tile outside those needed by
the region leaves its pixels intact and still gives `j2CutData`. If a tile needed by the region is missing,
its samples appear as zero once another tile is written, and `gaps` locates the missing tile in the region's
output. If none can be read, `written` is 0. Memory is sized for the largest usable tile needed by the
region and reserves 32 bytes per requested tile when several tiles are needed.
`info.firstTile` has the size of a tile, and `info.tilesAcross` and `info.tilesDown` count them.

## What can go wrong

- A negative `reduce` or one above the available levels gives `j2InvalidRequest`. That status also
  applies to a negative `atLeast` or a positive `atLeast` combined with nonzero `reduce`.
- The region starts outside the picture, has a negative number, or has only one of width and height 0:
  `j2InvalidRequest`. All four 0 is the whole picture. A region past the right or lower edge is cut to the
  picture.
- A region narrower or lower than `info.pixelSpacing` times 2 to the power of `reduce` can hold no pixel:
  the status is `j2Ok`, and `outputSize` and `written` are 0. `pixelSpacing` is 1 unless every component of
  the file is spaced wider. `atLeast` never takes a reduction that leaves no pixel, so a picture or region
  that has pixels at full size keeps at least one.
- The file claims a size past `maxWidth` or `maxHeight`: refused, however small the view.
