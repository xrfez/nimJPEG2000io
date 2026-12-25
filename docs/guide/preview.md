# A small preview, or a part of a large picture

`reduce` halves the width and height that many times. `region` picks a rectangle, given in pixels of the
full picture, from its top left corner. Both work together, and neither needs the whole picture in memory.

```nim
import nimJPEG2000io

let data = readFile("photo.jp2")
let peek = peekJ2k(data.toOpenArrayByte(0, data.high))
if not peek.ok:
  quit peek.describe

# One decoder for both calls, to use its memory again.
var decoder: J2kDecoder

proc view(options: J2kOptions): (J2kResult, seq[byte]) =
  var pixels = newSeq[byte](outputSize(peek.info, options))
  let picture =
    decoder.decodeJ2k(data.toOpenArrayByte(0, data.high), pixels, options)
  (picture, pixels)

# The preview: the smallest size that is at least 16 pixels wide.
var reduce = 0
while reduce < int(peek.info.mainLevels) and
    (peek.info.image.width shr (reduce + 1)) >= 16:
  inc reduce
let (small, smallPixels) = view(J2kOptions(reduce: reduce))
doAssert small.ok, small.describe
doAssert small.info.output.width == 31 and small.info.output.height == 22
doAssert smallPixels.len == 31 * 22 * 3

# A part: 24 x 16 pixels from column 20, row 10, at half the size.
let area = J2kRect(x: 20, y: 10, width: 24, height: 16)
let (part, partPixels) = view(J2kOptions(region: area, reduce: 1))
doAssert part.ok, part.describe
doAssert part.info.output == J2kRect(x: 10, y: 5, width: 12, height: 8)
doAssert partPixels.len == 12 * 8 * 3
```

## What comes out

The buffer holds only what you asked for, laid out as in [Decode a picture](decode.md).
`info.output` says which rectangle it is, in pixels of the reduced picture. Sizes are rounded so that
neighbouring regions fit together, so take them from `info.output` and do not compute them.

## What can go wrong

- `reduce` is above `mainLevels`, or negative: `j2InvalidRequest`.
- The region starts outside the picture, has a negative number, or has only one of width and height 0:
  `j2InvalidRequest`. All four 0 is the whole picture. A region past the right or lower edge is cut to the
  picture.
- A region narrower or lower than 2 to the power of `reduce` can hold no pixel: the status is `j2Ok`, and
  `outputSize` and `written` are 0.
- The file claims a size past `maxWidth` or `maxHeight`: refused, however small the view.
