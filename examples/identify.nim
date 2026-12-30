# nim r identify.nim photo.jp2
## Says what a JPEG 2000 file is, from its headers.

import std/cmdline
import nimJPEG2000io

if paramCount() != 1:
  quit "Usage: identify FILE"
let picture = peekJ2kFile(paramStr(1))
# A cut or refused file may still have told something before the fault.
if picture.info != J2kInfo():
  echo picture.info
if not picture.ok:
  quit picture.describe
