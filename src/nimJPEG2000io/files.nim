## Reads a regular file whole, within the byte limit of the options, and tells how that went.

import std/[os, syncio]
when defined(posix):
  import std/posix
import ./types

proc openRegular(path: string, file: var File, size: var int64): bool =
  if '\0' notin path:
    when defined(posix):
      # Open without waiting for a writer if the path leads to a FIFO.
      let fd = posix.open(path.cstring, O_RDONLY or O_NONBLOCK or O_CLOEXEC)
      if fd >= 0:
        var info: Stat
        if fstat(fd, info) == 0 and S_ISREG(info.st_mode):
          if open(file, fd):
            size = int64(info.st_size)
            result = true
        if not result:
          discard posix.close(fd)
    else:
      if fileExists(path) and open(file, path):
        try:
          let info = getFileInfo(file)
          if info.kind == pcFile:
            size = info.size
            result = true
        except IOError, OSError:
          discard
        if not result:
          close(file)

proc readSized(file: File, size: int, data: var string): J2kStatus =
  var bytes = newStringUninit(size)
  try:
    let got =
      if size == 0:
        0
      else:
        file.readBuffer(addr bytes[0], size)
    var extra: char
    if got == size and file.readBuffer(addr extra, 1) == 0 and
        getFileInfo(file).size == size:
      data = move(bytes)
      result = j2Ok
    else:
      result = j2IoFailed
  except IOError, OSError:
    result = j2IoFailed

proc loadFile*(path: string, options: J2kOptions, data: var string): J2kStatus =
  var limits: J2kLimits
  result = limitsInForce(options, limits)
  if result == j2Ok:
    var
      file: File
      size: int64
    if not openRegular(path, file, size):
      result = j2IoFailed
    else:
      defer:
        close(file)
      # The string also needs its terminating byte.
      if size > min(limits.maxBytes, int64(high(int)) - 1):
        result = j2LimitReached
      else:
        result = readSized(file, int(size), data)
