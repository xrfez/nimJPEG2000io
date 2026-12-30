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

proc readSized(file: File, size: int, data: var seq[byte]): J2kStatus =
  var bytes = newSeqUninit[byte](size)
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

proc readJ2kBytes*(
    path: string, data: var seq[byte], options = J2kOptions()
): J2kStatus {.raises: [].} =
  ## Reads a regular file whole, for `decodeJ2k` and every `J2kSpan`. `maxBytes` bounds its
  ## size: a larger file returns `j2LimitReached`, and a negative limit in `options` returns
  ## `j2InvalidRequest`. An open or read failure, a non-regular file, or a change in size while
  ## reading returns `j2IoFailed`. `data` is empty after a failure. Later calls do not count
  ## these bytes.
  data = @[]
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
      # The seq also holds its capacity, beside the bytes.
      if size > min(limits.maxBytes, int64(high(int) - sizeof(int))):
        result = j2LimitReached
      else:
        result = readSized(file, int(size), data)
