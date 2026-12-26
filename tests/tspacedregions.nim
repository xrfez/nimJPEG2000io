## Checks regions of the reference pictures with spaced channels against the whole picture.
##
## Seen to fail, for rgb53sub2x2tiles, with the channels of a tile taken to cover the same pixels.

import std/[assertions, sequtils]
import nimJPEG2000io
import decoding, refpics

func isSpaced(r: Reference): bool =
  r.layout.anyIt(it.dx != 1 or it.dy != 1)

proc cropped(whole, part: Decoded): seq[byte] =
  ## The pixels of `whole` where `part` lies.
  let
    outer = whole.r.info.output
    inner = part.r.info.output
    stride = whole.r.info.pixelStride
  for y in inner.y ..< inner.y + inner.height:
    let first = ((y - outer.y) * outer.width + inner.x - outer.x) * stride
    result.add whole.pixels[int(first) ..< int(first + inner.width * stride)]

proc spacedRegions() =
  ## A part of a picture with spaced channels is the same crop of the whole at every reduction,
  ## also where it starts or ends between two samples, or between two pixels. Spacings of 2 at
  ## a reduction of up to 2 repeat after 8 points, so the parts start and end at every point of
  ## the first and last 9 rows and columns: to the end, 3 by 2 points, and from the origin.
  const Reach = 9
  var
    decoder: J2kDecoder
    compared, empty = 0
  for r in references():
    if r.reduction == 0 and r.isSpaced:
      let data = r.fileBytes
      for reduce in 0 .. 2:
        let whole = decoder.decode(data, J2kOptions(reduce: reduce))
        doAssert whole.r.ok, r.file & ": " & whole.r.describe
        for y in 0 ..< Reach:
          for x in 0 ..< Reach:
            for region in [
              J2kRect(x: x, y: y, width: r.width - x, height: r.height - y),
              J2kRect(x: x, y: y, width: 3, height: 2),
              J2kRect(width: r.width - x, height: r.height - y),
            ]:
              let part =
                decoder.decode(data, J2kOptions(reduce: reduce, region: region))
              doAssert part.r.ok and part.pixels == whole.cropped(part),
                r.file & " at " & $reduce & ": " & $region
              inc compared
              if part.pixels.len == 0:
                inc empty
  doAssert compared == 14 * 3 * 3 * Reach * Reach, $compared
  doAssert empty > 0, "No region between two pixels"

proc main() =
  spacedRegions()

when isMainModule:
  main()
