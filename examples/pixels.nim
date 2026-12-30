# nim r pixels.nim photo.jp2
## Decodes a JPEG 2000 file into packed RGB bytes.

import std/cmdline
import nimJPEG2000io

if paramCount() != 1:
  quit "Usage: pixels FILE"
var image: J2kImage
let picture = readJ2kFile(paramStr(1), image, J2kOptions(pixels: j2pRgb8))
if picture.written == 0:
  quit picture.describe
echo image.width,
  " x ", image.height, ", ", image.pixels.len, " RGB bytes. ", picture.describe
