# nim r --path:src examples/untrusted.nim tests/fixtures/rgb53.jp2
## Decodes with resource limits and a deadline, then reports missing tiles and detail.

import std/[cmdline, monotimes, times]
import nimJPEG2000io

if paramCount() != 1:
  quit "Usage: untrusted FILE"
let deadline = getMonoTime() + initDuration(seconds = 5)
let options = J2kOptions(
  pixels: j2pRgb8,
  maxBytes: 64 * 1024 * 1024,
  maxSamples: 1_000_000,
  maxWork: 64_000_000,
  stop: proc(): bool {.gcsafe, raises: [].} =
    getMonoTime() >= deadline,
)
var image: J2kImage
let picture = readJ2kFile(paramStr(1), image, options)
echo picture.describe,
  " ", picture.written, " bytes, gaps ", picture.gaps, ", incomplete ",
  picture.info.incomplete
