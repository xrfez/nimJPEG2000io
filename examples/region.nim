# nim r region.nim photo.jp2
## Decodes a 24 by 16 RGB region starting at (20, 10) relative to the image origin.
## The area must start inside the picture and is clipped at its edge.

import std/cmdline
import nimJPEG2000io

if paramCount() != 1:
  quit "Usage: region FILE"
var image: J2kImage
let area = J2kRect(x: 20, y: 10, width: 24, height: 16)
let picture = readJ2kFile(paramStr(1), image, J2kOptions(pixels: j2pRgb8, region: area))
if picture.written == 0:
  quit picture.describe
echo image.width,
  " x ", image.height, ", ", image.pixels.len, " RGB bytes. ", picture.describe
