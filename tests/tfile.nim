## Checks the file and owned-pixel calls against the caller-buffer API, including shortened
## input, reuse, limits and cancellation. The first build failed before the new calls existed.
## Seen to fail with the file or output charge, reuse or overlap check, partial or empty output,
## failure resets, regular-file checks, size preflight, or exact-read checks removed in turn.
## `peekBudget` was seen to fail with the output left out of a file peek's count,
## `storageGoesFirst` with the old pixels kept until the new are made, and the summaries with
## the converted colours told as the file's, without "from", and with "1 bits".
## The named colour checks fail without the EnumCS mappings or summary names, or if CMYK
## and CIELab are treated as RGB during display planning.
## The CIELab file and decoder checks fail when the EP values are left out of the result.
## The `readJ2kBytes` checks were seen to fail with `data = @[]`, the limit check, the
## regular-file check or the size recheck removed.

import std/[algorithm, assertions, os, strutils, tempfiles]
when defined(posix):
  import std/posix
import nimJPEG2000io
from decoding import be, box
from peeking import Signature, least, leastMemory
import nimJPEG2000io/files as fileInternals {.all.}

const Fixtures = currentSourcePath().parentDir / "fixtures"

proc precise(
    data: openArray[byte], options = J2kOptions()
): tuple[r: J2kResult, pixels: seq[byte]] =
  let peek = peekJ2k(data, options)
  if peek.status in {j2Ok, j2CutData, j2BadHeader}:
    result.pixels = newSeq[byte](outputSize(peek.info, options))
  result.r = decodeJ2k(data, result.pixels, options)
  result.pixels.setLen(result.r.written)

proc checkImage(image: J2kImage, r: J2kResult, pixels: seq[byte], name: string) =
  doAssert image.pixels == pixels, name & ": pixels differ"
  if r.ok or r.written > 0:
    doAssert image.width == r.info.output.width and image.height == r.info.output.height and
      image.channels == r.info.outputChannels.len, name & ": output layout differs"
  else:
    doAssert image == J2kImage(), name & ": stale image"

proc pictures(): seq[string] =
  for path in walkFiles(Fixtures / "*"):
    if splitFile(path).ext in [".jp2", ".j2k", ".jpf"]:
      result.add path
  result.sort()
  doAssert result.len > 0

proc fixtures(image: var J2kImage) =
  for path in pictures():
    let data = readFile(path)
    for mode in [j2pStored, j2pRgb8, j2pRgba8]:
      let
        name = path.extractFilename & " " & $mode
        options = J2kOptions(pixels: mode)
        want = precise(data.toOpenArrayByte(0, data.high), options)
        peek = peekJ2kFile(path, options)
        file = readJ2kFile(path, image, options)
      doAssert peek == peekJ2k(data.toOpenArrayByte(0, data.high), options),
        name & ": file peek differs"
      doAssert file == want.r,
        name & ": file decode differs: " & file.describe & " / " & want.r.describe
      checkImage(image, file, want.pixels, name)
      let memory = decodeJ2k(data.toOpenArrayByte(0, data.high), image, options)
      doAssert memory == want.r, name & ": memory decode differs"
      checkImage(image, memory, want.pixels, name)

proc reuse(image: var J2kImage) =
  let
    path = Fixtures / "rgb53.jp2"
    data = readFile(path)
    opts = J2kOptions(pixels: j2pRgb8)
  doAssert readJ2kFile(path, image, opts).ok
  let storage = addr image.pixels[0]
  let small = J2kOptions(pixels: j2pRgba8, reduce: 1)
  let want = precise(data.toOpenArrayByte(0, data.high), small)
  let r = decodeJ2k(data.toOpenArrayByte(0, data.high), image, small)
  doAssert r == want.r and r.ok
  checkImage(image, r, want.pixels, "smaller image")
  doAssert addr(image.pixels[0]) == storage, "smaller image replaced the allocation"
  doAssert readJ2kFile(path, image, opts).ok
  doAssert addr(image.pixels[0]) == storage, "larger image lost reusable capacity"

  let empty =
    J2kOptions(pixels: j2pRgba8, reduce: 1, region: J2kRect(x: 1, width: 1, height: 5))
  let none = precise(data.toOpenArrayByte(0, data.high), empty)
  let blank = readJ2kFile(path, image, empty)
  doAssert blank == none.r and blank.ok and blank.written == 0
  doAssert image.width == 0 and image.height == 3 and image.channels == 4 and
    image.pixels.len == 0, "an empty region lost its layout"
  doAssert readJ2kFile(path, image, opts).ok
  doAssert addr(image.pixels[0]) == storage, "empty region lost reusable capacity"
  let absent = decodeJ2k([], image)
  doAssert absent == peekJ2k([]) and image == J2kImage(),
    "empty bytes left the previous image"

proc storageGoesFirst() =
  # The allocator gives a block that was just freed to the next request of its size. The old
  # pixels are one byte too short, in a block that is as large as that of the new ones.
  let
    data = readFile(Fixtures / "rgb53.jp2")
    options = J2kOptions(pixels: j2pRgb8, region: J2kRect(width: 5, height: 4))
  var image = J2kImage(pixels: newSeq[byte](59))
  doAssert image.pixels.capacity == 59
  let storage = cast[uint](addr image.pixels[0])
  let r = decodeJ2k(data.toOpenArrayByte(0, data.high), image, options)
  doAssert r.ok and r.written == 60
  doAssert cast[uint](addr image.pixels[0]) == storage,
    "the old pixels were held while the new were made"

proc aliasedInput() =
  let data = readFile(Fixtures / "rgb53tiles.jp2")
  let want = precise(data.toOpenArrayByte(0, data.high))
  var image = J2kImage(pixels: newSeqOfCap[byte](1 + max(data.len, want.r.written)))
  image.pixels.add(0)
  for c in data:
    image.pixels.add(byte(c))
  let r = decodeJ2k(image.pixels.toOpenArray(1, image.pixels.high), image)
  doAssert r == want.r, "reused input was overwritten before later tiles were read"
  checkImage(image, r, want.pixels, "input is a slice of the old buffer")

proc limits(image: var J2kImage) =
  let
    path = Fixtures / "rgb53.jp2"
    data = readFile(path)
  for mode in [j2pStored, j2pRgb8, j2pRgba8]:
    var options = J2kOptions(pixels: mode)
    let want = precise(data.toOpenArrayByte(0, data.high), options)
    doAssert want.r.ok
    var first = 1'i64
    var last = DefaultMaxBytes
    var dst = newSeq[byte](want.r.written)
    while first < last:
      options.maxBytes = first + (last - first) div 2
      let r = decodeJ2k(data.toOpenArrayByte(0, data.high), dst, options)
      if r.ok:
        last = options.maxBytes
      else:
        first = options.maxBytes + 1
    options.maxBytes = first + dst.len
    let r = decodeJ2k(data.toOpenArrayByte(0, data.high), image, options)
    doAssert r == want.r, "exact memory budget: " & r.describe
    checkImage(image, r, want.pixels, "exact memory budget")
    dec options.maxBytes
    let short = decodeJ2k(data.toOpenArrayByte(0, data.high), image, options)
    doAssert short.status == j2LimitReached and image == J2kImage(),
      "output bytes were not charged"
    options.maxBytes = first + dst.len + data.len
    doAssert readJ2kFile(path, image, options) == want.r, "exact file budget"
    dec options.maxBytes
    let shortFile = readJ2kFile(path, image, options)
    doAssert shortFile.status == j2LimitReached and image == J2kImage(),
      "decode did not charge file bytes"

    first = 1
    last = DefaultMaxBytes
    while first < last:
      options.maxBytes = first + (last - first) div 2
      if peekJ2k(data.toOpenArrayByte(0, data.high), options).ok:
        last = options.maxBytes
      else:
        first = options.maxBytes + 1
    options.maxBytes = first + dst.len + data.len
    doAssert peekJ2kFile(path, options).ok, "exact file peek budget"
    dec options.maxBytes
    doAssert peekJ2kFile(path, options).status == j2LimitReached,
      "file peek did not charge the file and the output"
  doAssert peekJ2kFile(path, J2kOptions(maxBytes: data.len)).status == j2LimitReached,
    "a zero remaining budget became the default"
  doAssert peekJ2kFile(path, J2kOptions(maxBytes: -1)).status == j2InvalidRequest

proc packetBytes(data: string): int64 =
  ## What a decode needs beyond its peek: the lists that grow with the packets, which no
  ## header shows.
  const Most = 1 shl 16 # A decode that has enough is slow, so none is tried with more.
  let peek = data.leastMemory
  var dst = newSeq[byte](outputSize(peekJ2k(data.toOpenArrayByte(0, data.high)).info))
  result =
    least(
      proc(memory: int64): bool =
        memory >= peek + Most or (
          memory >= peek and
          decodeJ2k(
            data.toOpenArrayByte(0, data.high), dst, J2kOptions(maxBytes: memory)
          ).status != j2LimitReached
        )
    ) - peek
  doAssert result < Most, "a fixture has longer lists: raise Most"

proc peekBudget(path: string, image: var J2kImage) =
  ## The least `maxBytes` of a file peek beside that of the decode of the same file.
  let packets = packetBytes(readFile(path))
  for mode in J2kPixels:
    var options = J2kOptions(pixels: mode)
    let
      name = path.extractFilename & " " & $mode
      peek = least(
        proc(memory: int64): bool =
          options.maxBytes = memory
          peekJ2kFile(path, options).status != j2LimitReached
      )
    options.maxBytes = peek
    # A picture that is refused has no packets read.
    if peekJ2kFile(path, options).status != j2UnsupportedFeature:
      options.maxBytes += packets
    doAssert readJ2kFile(path, image, options).status != j2LimitReached,
      name & ": a file peek counts less than the headers show"
    dec options.maxBytes
    doAssert readJ2kFile(path, image, options).status == j2LimitReached,
      name & ": a file peek counts more than the headers show"

proc fileErrors(folder: string, image: var J2kImage) =
  let
    good = Fixtures / "rgb53.jp2"
    cut = folder / "cut.jp2"
    data = readFile(good)
    short = data[0 ..< data.len - 20]
  writeFile(cut, short)
  let
    want = precise(short.toOpenArrayByte(0, short.high))
    got = readJ2kFile(cut, image)
  doAssert got == want.r and got.status == j2CutData and got.written > 0,
    "cut picture was lost"
  checkImage(image, got, want.pixels, "cut picture")
  var read: seq[byte]
  doAssert readJ2kBytes(cut, read) == j2Ok and data.startsWith(cast[string](read)) and
    read.len == short.len, "a cut file was not read whole"
  writeFile(cut, "")
  doAssert peekJ2kFile(cut) == peekJ2k([]), "empty file peek differs from empty bytes"
  doAssert readJ2kFile(cut, image) == precise([]).r and image == J2kImage(),
    "empty file decode differs from empty bytes"
  doAssert readJ2kBytes(cut, read) == j2Ok and read.len == 0, "empty file was not read"
  for options in [J2kOptions(maxBytes: -1), J2kOptions(maxWork: -1)]:
    read = @[1'u8]
    doAssert readJ2kBytes(good, read, options) == j2InvalidRequest and read.len == 0,
      "a negative limit read the file"
  when defined(linux):
    # A file of /proc says that it is empty and then gives bytes, as one that grew.
    read = @[1'u8]
    doAssert readJ2kBytes("/proc/self/status", read) == j2IoFailed and read.len == 0,
      "a file that changed size was read"

  var bad = @[folder / "missing.jp2", folder, good & '\0' & ".jp2"]
  when defined(posix):
    let pipe = folder / "pipe.jp2"
    doAssert mkfifo(pipe.cstring, Mode(0o600)) == 0
    bad.add pipe
    bad.add "/dev/null"
    if geteuid() != 0:
      let unreadable = folder / "unreadable.jp2"
      writeFile(unreadable, data)
      setFilePermissions(unreadable, {})
      bad.add unreadable
    let huge = folder / "huge.jp2"
    let fd = posix.open(huge.cstring, O_CREAT or O_WRONLY, Mode(0o600))
    doAssert fd >= 0
    const LargeSize =
      when sizeof(int) >= 8:
        5'i64 shl 30
      else:
        DefaultMaxBytes + 1
    doAssert ftruncate(fd, Off(LargeSize)) == 0
    doAssert posix.close(fd) == 0
    doAssert peekJ2kFile(huge).status == j2LimitReached,
      "sparse file exceeded the budget before reading"
    doAssert readJ2kFile(huge, image).status == j2LimitReached and image == J2kImage()
    var kept = @[1'u8]
    doAssert readJ2kBytes(huge, kept) == j2LimitReached and kept.len == 0,
      "a failed read left bytes"
  for path in bad:
    doAssert readJ2kFile(good, image).ok
    let peek = peekJ2kFile(path)
    let file = readJ2kFile(path, image)
    doAssert peek.status == j2IoFailed, path & ": file peek did not report I/O failure"
    doAssert file == peek and image == J2kImage(),
      path & ": file decode left a stale image"
    doAssert file.describe == "The image data could not be read."
    var kept = @[1'u8]
    doAssert readJ2kBytes(path, kept) == j2IoFailed and kept.len == 0,
      path & ": a failed read left bytes"

proc changedFile(folder: string) =
  # Give the reader a stale size snapshot without relying on when another process writes.
  let path = folder / "changed.jp2"
  writeFile(path, "abcd")
  let previous = @[byte 1, 2, 3]
  var data = previous
  doAssert fileInternals.readJ2kBytes(path, data, J2kOptions(maxBytes: 3)) ==
    j2LimitReached and data.len == 0, "over-budget file reached the read"
  doAssert readJ2kBytes(path, data, J2kOptions(maxBytes: 4)) == j2Ok and data.len == 4,
    "a file at the limit was refused"
  data = previous
  for size in [3, 5]:
    let file = open(path)
    defer:
      close(file)
    doAssert fileInternals.readSized(file, size, data) == j2IoFailed and data == previous,
      "file size changed from " & $size & " to 4"
  block:
    let file = open(path)
    defer:
      close(file)
    file.setFilePos(1)
    doAssert fileInternals.readSized(file, 4, data) == j2IoFailed and data == previous,
      "a short read passed the size recheck"
  block:
    let file = open(path, fmWrite)
    defer:
      close(file)
    doAssert fileInternals.readSized(file, 1, data) == j2IoFailed and data == previous,
      "read error escaped"
  when defined(linux):
    for (expected, size, message) in [
      (4, 4, "extra buffered bytes passed the size recheck"),
      (5, 1, "size changed despite a full buffered read"),
    ]:
      writeFile(path, "abcdef")
      let cached = open(path)
      defer:
        close(cached)
      doAssert cached.readChar() == 'a'
      let fd = posix.open(path.cstring, O_WRONLY)
      doAssert fd >= 0 and ftruncate(fd, Off(size)) == 0
      discard posix.close(fd)
      doAssert fileInternals.readSized(cached, expected, data) == j2IoFailed and
        data == previous, message

proc savedProfile() =
  ## The bytes of a path, decoded, and the profile that the result names in them.
  const Profiled =
    currentSourcePath().parentDir / "fuzz" / "seeds" / "fcalls" / "grey53profile.jp2"
  var
    data: seq[byte]
    image: J2kImage
  doAssert readJ2kBytes(Profiled, data) == j2Ok and
    cast[string](data) == readFile(Profiled)
  let picture = decodeJ2k(data, image)
  doAssert picture.ok, picture.describe
  let
    span = picture.info.colourSpaces[0].iccProfile
    profile = data.bytes(span)
  # An ICC profile starts with its own size and has "acsp" at byte 36.
  doAssert profile.len == 132 and profile[0 .. 3] == @[0'u8, 0, 0, 132] and
    data.text(J2kSpan(offset: span.offset + 36, len: 4)) == "acsp"

proc stop(image: var J2kImage) =
  let path = Fixtures / "rgb53tiles.jp2"
  let data = readFile(path)
  var asked, at: int
  let options = J2kOptions(
    pixels: j2pRgba8,
    stop: proc(): bool {.gcsafe, raises: [].} =
      inc asked
      asked == at,
  )
  discard precise(data.toOpenArrayByte(0, data.high), options)
  let questions = asked
  var kept = false
  for n in [1, questions]:
    at = n
    asked = 0
    var dst = newSeq[byte](
      outputSize(peekJ2k(data.toOpenArrayByte(0, data.high)).info, options)
    )
    let want = decodeJ2k(data.toOpenArrayByte(0, data.high), dst, options)
    dst.setLen(want.written)
    doAssert want.status == j2Stopped
    asked = 0
    let got = readJ2kFile(path, image, options)
    doAssert got == want and asked == at, "file decode asked stop differently"
    checkImage(image, got, dst, "stopped file decode")
    asked = 0
    let memory = decodeJ2k(data.toOpenArrayByte(0, data.high), image, options)
    doAssert memory == want and asked == at, "memory decode asked stop differently"
    checkImage(image, memory, dst, "stopped memory decode")
    kept = kept or got.written > 0
  doAssert kept, "the late stop needs to keep a partial picture"

proc summaries() =
  doAssert $peekJ2kFile(Fixtures / "rgb53.jp2").info ==
    "JP2, 61 x 43 pixels, 3 channels of 8 bits, sRGB"
  doAssert $peekJ2kFile(Fixtures / "grey53s10.j2k").info ==
    "Codestream, 31 x 23 pixels, 1 channel of 10 bits, unknown colour space"
  doAssert $peekJ2kFile(Fixtures / "grey53u1.j2k").info ==
    "Codestream, 31 x 22 pixels, 1 channel of 1 bit, unknown colour space"
  doAssert ($peekJ2kFile(Fixtures / "jpx53colour.jpf").info).startsWith("JPX, ")
  let path = Fixtures / "rgb53.jp2"
  let refused = peekJ2kFile(path, J2kOptions(maxWidth: 1))
  doAssert refused.status == j2LimitReached and
    $refused.info == "JP2, 61 x 43 pixels, 3 channels of 8 bits, sRGB"
  doAssert $J2kInfo() ==
    "Unknown format, unknown size, unknown channels, unknown colour space"
  var info = peekJ2kFile(path).info
  for (kind, name) in [
    (j2cUnknown, "unknown colour space"),
    (j2cSrgb, "sRGB"),
    (j2cGrey, "greyscale"),
    (j2cSycc, "sYCC"),
    (j2cIcc, "ICC profile"),
  ]:
    info.colourSpaces = @[J2kColourSpace(kind: kind)]
    doAssert $info == "JP2, 61 x 43 pixels, 3 channels of 8 bits, " & name
  info.outputChannels[0].depth = 12
  doAssert $info == "JP2, 61 x 43 pixels, 3 channels of mixed depths, ICC profile"

proc displaySummaries() =
  let
    data = readFile(Fixtures / "rgb53.jp2")
    colr = data.find("colr")
  # The last byte is the number of the colour space: 16 is sRGB, 18 is sYCC.
  doAssert colr >= 0 and data[colr + 4 .. colr + 10] == "\1\0\0\0\0\0\x10"
  var sycc = data
  sycc[colr + 10] = '\x12'
  let profile =
    Signature & box("ftyp", "jp2 \0\0\0\0jp2 ") &
    box(
      "jp2h",
      box("ihdr", be(43, 4) & be(61, 4) & "\0\3\7\7\0\0") &
        box("colr", "\2\0\0" & repeat('\0', 16) & "RGB "),
    ) & box("jp2c", readFile(Fixtures / "rgb53raw.j2k"))
  for (bytes, mode, line) in [
    (data, j2pRgb8, "JP2, 61 x 43 pixels, RGB of 8 bits, sRGB"),
    (data, j2pRgba8, "JP2, 61 x 43 pixels, RGBA of 8 bits, sRGB"),
    (sycc, j2pStored, "JP2, 61 x 43 pixels, 3 channels of 8 bits, sYCC"),
    (sycc, j2pRgb8, "JP2, 61 x 43 pixels, RGB of 8 bits, from sYCC"),
    (sycc, j2pRgba8, "JP2, 61 x 43 pixels, RGBA of 8 bits, from sYCC"),
    (profile, j2pRgb8, "JP2, 61 x 43 pixels, RGB of 8 bits, ICC profile"),
    (
      readFile(Fixtures / "grey53.jp2"),
      j2pRgb8,
      "JP2, 61 x 43 pixels, RGB of 8 bits, from greyscale",
    ),
    (
      readFile(Fixtures / "rgb53raw.j2k"),
      j2pRgb8,
      "Codestream, 61 x 43 pixels, RGB of 8 bits, unknown colour space",
    ),
  ]:
    let peek = peekJ2k(bytes.toOpenArrayByte(0, bytes.high), J2kOptions(pixels: mode))
    doAssert peek.ok and $peek.info == line, $peek.info & " instead of " & line

proc namedColours(folder: string, image: var J2kImage) =
  let path = folder / "colour.jp2"
  var decoder: J2kDecoder
  for (fixture, number, kind, lab, name) in [
    (
      "rgb53.jp2",
      14'u32,
      j2cLab,
      J2kLab(
        rangeL: 101,
        offsetL: 1,
        rangeA: 171,
        offsetA: 2,
        rangeB: 201,
        offsetB: 3,
        illuminant: 0x00443635,
      ),
      "CIELab with EP",
    ),
    (
      "rgb53.jp2",
      14'u32,
      j2cLab,
      J2kLab(
        rangeL: 100,
        rangeA: 170,
        offsetA: 128,
        rangeB: 200,
        offsetB: 96,
        illuminant: 0x00443530,
      ),
      "CIELab",
    ),
    ("rgb53alpha.jp2", 12'u32, j2cCmyk, J2kLab(), "CMYK"),
  ]:
    let original = readFile(Fixtures / fixture)
    var data = original
    let at = data.find("colr") + 10
    doAssert data[at - 6 .. at] == "\1\0\0\0\0\0\x10"
    data[at] = char(number)
    if name == "CIELab with EP":
      let header = data.find("jp2h") - 4
      let colr = at - 14
      let length = int(uint8(data[header + 3]))
      doAssert data[header .. header + 2] == "\0\0\0" and
        data[colr .. colr + 3] == be(15, 4)
      data[header .. header + 3] = be(length + 28, 4)
      data[colr .. colr + 3] = be(15 + 28, 4)
      data.insert(
        be(101, 4) & be(1, 4) & be(171, 4) & be(2, 4) & be(201, 4) & be(3, 4) &
          be(0x00443635, 4),
        at + 1,
      )
    writeFile(path, data)
    template bytes(): untyped =
      data.toOpenArrayByte(0, data.high)

    for mode in J2kPixels:
      let options = J2kOptions(pixels: mode)
      let peek = peekJ2k(bytes, options)
      let label = name & " in " & $mode
      let colour = peek.info.colourSpaces[0]
      doAssert colour.kind == kind and colour.enumCs == number, label & ": wrong colour"
      doAssert colour.lab == lab, label & ": wrong Lab parameters"
      doAssert ($peek.info).endsWith(if kind == j2cLab: ", CIELab" else: ", CMYK"),
        label & ": wrong summary"
      doAssert peekJ2kFile(path, options) == peek, label & ": file peek differs"
      let memory = precise(bytes, options)
      var dst = newSeq[byte](memory.pixels.len)
      doAssert decoder.decodeJ2k(bytes, dst, options) == memory.r and
        dst == memory.pixels
      doAssert decodeJ2k(bytes, image, options) == memory.r
      doAssert image.pixels == memory.pixels
      doAssert readJ2kFile(path, image, options) == memory.r
      doAssert image.pixels == memory.pixels
      if mode in {j2pRgb8, j2pRgba8}:
        doAssert peek.status == j2UnsupportedFeature and
          peek.feature == j2fDisplayChannels, label & ": display accepted"
        doAssert memory.r == peek
      else:
        let reference = precise(original.toOpenArrayByte(0, original.high), options)
        doAssert peek.ok and memory.r.ok and memory.r.info == peek.info
        doAssert reference.r.ok and memory.pixels == reference.pixels,
          label & ": samples differ"

proc main*() =
  let folder = createTempDir("file-", "")
  defer:
    removeDir(folder)
  var image: J2kImage
  fixtures(image)
  reuse(image)
  when not defined(useMalloc): # AddressSanitizer holds back what was freed.
    storageGoesFirst()
  aliasedInput()
  limits(image)
  for path in pictures():
    peekBudget(path, image)
  changedFile(folder)
  fileErrors(folder, image)
  stop(image)
  summaries()
  displaySummaries()
  namedColours(folder, image)
  savedProfile()

when isMainModule:
  main()
