# nim r memory.nim photo.jp2
## Decodes bytes already in memory, such as the body of a download, into packed RGB.

import std/cmdline
import nimJPEG2000io

if paramCount() != 1:
  quit "Usage: memory FILE"
let data =
  try:
    readFile(paramStr(1))
  except IOError:
    quit "Cannot read " & paramStr(1)
var image: J2kImage
let picture =
  decodeJ2k(data.toOpenArrayByte(0, data.high), image, J2kOptions(pixels: j2pRgb8))
if picture.written == 0:
  quit picture.describe
echo image.width,
  " x ", image.height, ", ", image.pixels.len, " RGB bytes. ", picture.describe
