# nim r untrusted.nim photo.jp2
## Decodes a file nobody trusts, with a size limit and a deadline, and says what it lacks.
## A step that has begun is finished, so the call can end a little after the deadline.

import std/[cmdline, monotimes, times]
import nimJPEG2000io

if paramCount() != 1:
  quit "Usage: untrusted FILE"
let deadline = getMonoTime() + initDuration(seconds = 5)
# maxSamples is the largest picture this program wants: 12 megapixels in RGB. maxBytes and
# maxWork stay at their defaults, 1 GiB and 2^32, which are bounds already.
let options = J2kOptions(
  pixels: j2pRgb8,
  maxSamples: 36_000_000,
  stop: proc(): bool {.gcsafe, raises: [].} =
    getMonoTime() >= deadline,
)
var image: J2kImage
let picture = readJ2kFile(paramStr(1), image, options)
if picture.written == 0:
  quit picture.describe
echo picture.describe, " ", picture.written, " RGB bytes."
for gap in picture.gaps:
  echo "missing: ", gap.width, " x ", gap.height, " pixels at ", gap.x, ", ", gap.y
if picture.info.incomplete:
  echo "Some parts of the picture have less detail."
