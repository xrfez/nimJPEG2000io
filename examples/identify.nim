# nim r --path:src examples/identify.nim tests/fixtures/rgb53.jp2
## Reads the JPEG 2000 headers for the container, dimensions and component count.

import std/cmdline
import nimJPEG2000io

if paramCount() != 1:
  quit "Usage: identify FILE"
let picture = peekJ2kFile(paramStr(1))
if not picture.ok:
  quit picture.describe
let info = picture.info
echo info.wrapper,
  ", ", info.output.width, " x ", info.output.height, ", ", info.components.len,
  " components"
