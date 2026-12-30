# nim r thumbnail.nim photo.jp2
## Writes the smallest available RGB preview with a longer side of at least 256 pixels.
## Smaller sources and pictures with a palette stay at full size.
## Writes thumbnail.ppm in the current directory, overwriting any existing file.

import std/cmdline
import nimJPEG2000io

if paramCount() != 1:
  quit "Usage: thumbnail FILE"
var image: J2kImage
let picture = readJ2kFile(paramStr(1), image, J2kOptions(pixels: j2pRgb8, atLeast: 256))
if picture.written == 0:
  quit picture.describe
var ppm = "P6\n" & $image.width & " " & $image.height & "\n255\n"
for sample in image.pixels:
  ppm.add char(sample)
try:
  writeFile("thumbnail.ppm", ppm)
except IOError:
  quit "Cannot write thumbnail.ppm"
echo image.width, " x ", image.height, " written to thumbnail.ppm. ", picture.describe
