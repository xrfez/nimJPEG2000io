# nim r --path:src examples/thumbnail.nim tests/fixtures/example-preview.jp2
## Writes the smallest available RGB preview with a longer side of at least 256 pixels.
## A smaller source is written at full size.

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
writeFile("thumbnail.ppm", ppm)
echo image.width, " x ", image.height, " written to thumbnail.ppm. ", picture.describe
