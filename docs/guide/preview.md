# A small preview, or a part of a large picture

`reduce` halves the width and height that many times. `region` picks a rectangle, given in pixels of the
full picture, from its top left corner; when `info.pixelSpacing` is above 1, in the points of `info.image`
instead. Both work together, and neither needs the whole picture in memory.
When `info.paletteEntries` is above 0, decode at full size and scale the colours yourself because
`reduce` averages palette entry numbers.
The comments show what the program prints when `photo.jp2` is `tests/fixtures/rgb53.jp2`.

```nim
import nimJPEG2000io

let data = readFile("photo.jp2")
let peek = peekJ2k(data.toOpenArrayByte(0, data.high)) # the headers only

# Keep palette pictures at full size. Otherwise reduce while the next width is at least 16.
var reduce = 0
while peek.info.paletteEntries == 0 and reduce < int(peek.info.mainLevels) and
    peekJ2k(data.toOpenArrayByte(0, data.high),
      J2kOptions(reduce: reduce + 1)).info.output.width >= 16:
  inc reduce
let options = J2kOptions(reduce: reduce)
var smallPixels = newSeq[byte](outputSize(peek.info, options))
let small = decodeJ2k(data.toOpenArrayByte(0, data.high), smallPixels, options)
if small.written == 0:
  quit small.describe # no picture
if not small.ok:
  echo "Only part of the picture: ", small.describe
echo small.info.output # (x: 0, y: 0, width: 16, height: 11)

# A part: 24 x 16 pixels from column 20, row 10, at half the size if there is no palette.
let area = J2kRect(x: 20, y: 10, width: 24, height: 16)
let partOptions = J2kOptions(region: area, reduce: (if peek.info.paletteEntries > 0: 0 else: 1))
var partPixels = newSeq[byte](outputSize(peek.info, partOptions))
let part = decodeJ2k(data.toOpenArrayByte(0, data.high), partPixels, partOptions)
if part.written == 0:
  quit part.describe
echo part.info.output # (x: 10, y: 5, width: 12, height: 8)
```

## What comes out

The buffer holds only what you asked for, laid out as in [Decode a picture](decode.md).
`info.output` says which rectangle it is, in pixels of the reduced picture. Sizes are rounded so that
neighbouring regions fit together, so take them from `info.output` and do not compute them.

`mainLevels` is how often the file lets you halve the picture: 5 for that file, so `reduce` 5 gives 2 by 2
pixels. A file with 0 levels gives its full size only. For a smaller picture of such a file, scale it
yourself.

## What it costs

A call for a region decodes the tiles whose samples it shows, and every tile inside the rectangle that
encloses those tiles, a corner included even when it supplies no sample. With spaced channels, a pixel
beside a tile edge can show a sample from the neighbouring tile. A missing tile outside those needed by
the region leaves its pixels intact and still gives `j2CutData`. If a tile needed by the region is missing,
its samples appear as zero once another tile is written. If none can be read, `written` is 0.
Memory is sized for the largest usable tile needed by the region.
`info.firstTile` has the size of a tile, and `info.tilesAcross` and `info.tilesDown` count them.

## What can go wrong

- `reduce` is above `mainLevels`, or negative: `j2InvalidRequest`.
- The region starts outside the picture, has a negative number, or has only one of width and height 0:
  `j2InvalidRequest`. All four 0 is the whole picture. A region past the right or lower edge is cut to the
  picture.
- A region narrower or lower than `info.pixelSpacing` times 2 to the power of `reduce` can hold no pixel:
  the status is `j2Ok`, and `outputSize` and `written` are 0. `pixelSpacing` is 1 unless every component of
  the file is spaced wider.
- The file claims a size past `maxWidth` or `maxHeight`: refused, however small the view.
