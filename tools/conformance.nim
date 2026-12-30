## Checks JPEG 2000 Class 1 Profile-0 and Profile-1 streams against T.803 reference components.
##
##   nim c -d:release -r tools/conformance.nim <folder>
##
## The tool only reads the folder. It fetches nothing and writes nothing. Get the pictures
## once from https://github.com/uclouvain/openjpeg-data at
## 39524bd3a601d90ed8e0177559400d23945f96a9, sparse paths input/conformance and
## baseline/conformance. When a named stream or reference is missing, the tool prints the
## five chained git commands for a new or empty folder, quoted for a POSIX shell (Git Bash
## on Windows). For an occupied path, it suggests a fresh sibling so the commands preserve
## the original folder and its origin.
## A folder of another commit is judged as it is. The COPYRIGHT notice is
## input/conformance/COPYRIGHT. The pictures are for testing conformance alone.
## Each decode runs in its own process. Peak live image buffers are bounded by 3 GiB of
## decoder workspace plus 256 MiB each for the stream, output, and one reference.
## Process and allocator overhead are outside these bounds.

import std/[algorithm, monotimes, os, osproc, strutils, times]
import nimJPEG2000io

type
  Limits = tuple[width, height, peak: int64, mse: float64]
  Pgx = object
    width, height, depth: int64
    signed, little: bool
    bytes: int
    data: seq[byte]

  # Child exit codes. `passed` outside the 23 also means not decoded or not judged.
  # `refused` is allowed unless the stream is in Expected.
  Verdict = enum
    passed = 0
    failed = 1
    refused = 2

const
  MaxBytes = 3'i64 shl 30
  BufferLimit = 256'i64 shl 20
  CorpusUrl = "https://github.com/uclouvain/openjpeg-data"
  CorpusCommit = "39524bd3a601d90ed8e0177559400d23945f96a9"
  InputDir = "input" / "conformance"
    ## Streams and their COPYRIGHT notice, under the folder given to the tool.
  BaselineDir = "baseline" / "conformance"
    ## Reference pictures, under the folder given to the tool.
  ShownMissing = 5
  StreamNames = [
    "p0_01", "p0_02", "p0_03", "p0_04", "p0_05", "p0_06", "p0_07", "p0_08", "p0_09",
    "p0_10", "p0_11", "p0_12", "p0_13", "p0_14", "p0_15", "p0_16", "p1_01", "p1_02",
    "p1_03", "p1_04", "p1_05", "p1_06", "p1_07",
  ]
  # Keep in step with PassingStreams in tests/tconformance.nim.
  Expected = [
    "p0_01", "p0_02", "p0_03", "p0_04", "p0_07", "p0_08", "p0_09", "p0_10", "p0_11",
    "p0_12", "p0_13", "p0_14", "p0_15", "p0_16", "p1_01", "p1_04", "p1_07",
  ]
  Tolerances = block:
    let components = [
      # T.803 Table C.6
      ("p0_01", (128'i64, 128'i64, 0'i64, 0.0)),
      ("p0_02", (64'i64, 126'i64, 0'i64, 0.0)),
      ("p0_03", (256'i64, 256'i64, 0'i64, 0.0)),
      ("p0_04", (640'i64, 480'i64, 5'i64, 0.776)),
      ("p0_04", (640'i64, 480'i64, 4'i64, 0.626)),
      ("p0_04", (640'i64, 480'i64, 6'i64, 1.070)),
      ("p0_05", (1024'i64, 1024'i64, 2'i64, 0.302)),
      ("p0_05", (1024'i64, 1024'i64, 2'i64, 0.307)),
      ("p0_05", (512'i64, 512'i64, 2'i64, 0.269)),
      ("p0_05", (512'i64, 512'i64, 0'i64, 0.0)),
      ("p0_06", (513'i64, 129'i64, 635'i64, 11287.0)),
      ("p0_06", (257'i64, 129'i64, 403'i64, 6124.0)),
      ("p0_06", (513'i64, 65'i64, 378'i64, 3968.0)),
      ("p0_06", (257'i64, 65'i64, 0'i64, 0.0)),
      ("p0_07", (2048'i64, 2048'i64, 0'i64, 0.0)),
      ("p0_07", (2048'i64, 2048'i64, 0'i64, 0.0)),
      ("p0_07", (2048'i64, 2048'i64, 0'i64, 0.0)),
      ("p0_08", (257'i64, 1536'i64, 0'i64, 0.0)),
      ("p0_08", (257'i64, 1536'i64, 0'i64, 0.0)),
      ("p0_08", (257'i64, 1536'i64, 0'i64, 0.0)),
      ("p0_09", (17'i64, 37'i64, 0'i64, 0.0)),
      ("p0_10", (64'i64, 64'i64, 0'i64, 0.0)),
      ("p0_10", (64'i64, 64'i64, 0'i64, 0.0)),
      ("p0_10", (64'i64, 64'i64, 0'i64, 0.0)),
      ("p0_11", (128'i64, 1'i64, 0'i64, 0.0)),
      ("p0_12", (3'i64, 5'i64, 0'i64, 0.0)),
      ("p0_13", (1'i64, 1'i64, 0'i64, 0.0)),
      ("p0_13", (1'i64, 1'i64, 0'i64, 0.0)),
      ("p0_13", (1'i64, 1'i64, 0'i64, 0.0)),
      ("p0_13", (1'i64, 1'i64, 0'i64, 0.0)),
      # The first reference PGX header gives 49 by 49, correcting the table's 49 by 149.
      ("p0_14", (49'i64, 49'i64, 0'i64, 0.0)),
      ("p0_14", (49'i64, 49'i64, 0'i64, 0.0)),
      ("p0_14", (49'i64, 49'i64, 0'i64, 0.0)),
      ("p0_15", (256'i64, 256'i64, 0'i64, 0.0)),
      ("p0_16", (128'i64, 128'i64, 0'i64, 0.0)),
      # T.803 Table C.7
      ("p1_01", (61'i64, 99'i64, 0'i64, 0.0)),
      ("p1_02", (640'i64, 480'i64, 5'i64, 0.765)),
      ("p1_02", (640'i64, 480'i64, 4'i64, 0.616)),
      ("p1_02", (640'i64, 480'i64, 6'i64, 1.051)),
      ("p1_03", (1024'i64, 1024'i64, 2'i64, 0.300)),
      ("p1_03", (1024'i64, 1024'i64, 2'i64, 0.210)),
      ("p1_03", (512'i64, 512'i64, 1'i64, 0.200)),
      ("p1_03", (512'i64, 512'i64, 0'i64, 0.0)),
      ("p1_04", (1024'i64, 1024'i64, 624'i64, 3080.0)),
      ("p1_05", (512'i64, 512'i64, 40'i64, 8.458)),
      ("p1_05", (512'i64, 512'i64, 40'i64, 9.716)),
      ("p1_05", (512'i64, 512'i64, 40'i64, 10.154)),
      ("p1_06", (12'i64, 12'i64, 2'i64, 0.600)),
      ("p1_06", (12'i64, 12'i64, 2'i64, 0.600)),
      ("p1_06", (12'i64, 12'i64, 2'i64, 0.600)),
      ("p1_07", (2'i64, 12'i64, 0'i64, 0.0)),
      ("p1_07", (8'i64, 12'i64, 0'i64, 0.0)),
    ]
    var byStream: array[StreamNames.len, seq[Limits]]
    for (name, limit) in components:
      byStream[StreamNames.find(name)].add limit
    byStream

proc readPayload(file: File, size: int): seq[byte] =
  result = newSeq[byte](size)
  if (size > 0 and file.readBytes(result, 0, size) != size) or not file.endOfFile:
    raise newException(IOError, "file length changed while reading")

func decimal(field: string): int64 =
  if field.len == 0 or not field.allCharsInSet({'0' .. '9'}):
    raise newException(ValueError, "invalid PGX number")
  result = parseBiggestInt(field)

proc readPgx(path: string): Pgx =
  let file = open(path)
  defer:
    file.close()
  var header = ""
  var ended = false
  for _ in 0 ..< 128:
    let ch = file.readChar()
    if ch == '\n':
      ended = true
      break
    header.add ch
  var fields = header.splitWhitespace()
  if not ended or fields.len notin {5, 6} or fields[0] != "PG" or
      fields[1] notin ["ML", "LM"]:
    raise newException(ValueError, "invalid PGX header")
  if fields.len == 6:
    if fields[2] notin ["+", "-"]:
      raise newException(ValueError, "invalid PGX sign")
    fields[2].add fields[3]
    fields.delete(3)
  result.signed = fields[2].startsWith('-')
  let depthText =
    if fields[2][0] in {'+', '-'}:
      fields[2].substr(1)
    else:
      fields[2]
  let depth = decimal(depthText)
  let width = decimal(fields[3])
  let height = decimal(fields[4])
  if depth notin 1 .. 16:
    raise newException(ValueError, "PGX depth must be 1 to 16")
  result.bytes = (int(depth) + 7) div 8
  if width <= 0 or height <= 0 or width > BufferLimit div result.bytes div height:
    raise newException(ValueError, "invalid or oversized PGX dimensions")
  let size = width * height * result.bytes
  if file.getFileSize() - file.getFilePos() != size:
    raise newException(ValueError, "wrong PGX payload length")
  result.width = width
  result.height = height
  result.depth = depth
  result.little = fields[1] == "LM"
  result.data = readPayload(file, int(size))

func sample(
    data: openArray[byte], offset, bytes, depth: int, signed, little: bool
): int64 =
  let raw =
    if bytes == 1:
      int64(data[offset])
    elif little:
      int64(data[offset]) or (int64(data[offset + 1]) shl 8)
    else:
      (int64(data[offset]) shl 8) or int64(data[offset + 1])
  let span = 1'i64 shl depth
  result = raw and (span - 1)
  if signed and result >= span div 2:
    result -= span

func firstSample(origin, repeat: int64): int64 =
  (repeat - origin mod repeat) mod repeat

proc compare(
    pixels: openArray[byte],
    info: J2kInfo,
    component: int,
    reference: Pgx,
    limit: Limits,
): tuple[peak: int64, mse: float64] =
  let channel = info.outputChannels[component]
  let area = info.output
  let x = firstSample(area.x, channel.xRepeat)
  let y = firstSample(area.y, channel.yRepeat)
  if reference.width != limit.width or reference.height != limit.height or
      reference.depth != channel.depth or reference.signed != channel.signed or
      x + (limit.width - 1) * channel.xRepeat >= area.width or
      y + (limit.height - 1) * channel.yRepeat >= area.height:
    raise newException(
      ValueError, "reference shape, depth or sign disagrees with the output/table"
    )
  # T.803 B.2.3.1.6–7: sample the component grid and keep its upper-left rectangle.
  var squared = 0'i64
  var at = 0
  for row in 0 ..< limit.height:
    let start =
      ((y + row * channel.yRepeat) * area.width + x) * info.pixelStride + channel.offset
    for col in 0 ..< limit.width:
      let
        offset = int(start + col * channel.xRepeat * info.pixelStride)
        # Stored width, sign from its top bit: masking to depth would hide a high bit.
        actual = sample(
          pixels,
          offset,
          int(channel.bytes),
          int(channel.bytes) * 8,
          channel.signed,
          true,
        )
        wanted = sample(
          reference.data,
          at,
          reference.bytes,
          int(reference.depth),
          reference.signed,
          reference.little,
        )
        error = abs(actual - wanted)
      result.peak = max(result.peak, error)
      squared += error * error
      at += reference.bytes
  result.mse = float64(squared) / float64(limit.width * limit.height)

func within(peak: int64, mse: float64, limit: Limits): bool =
  peak <= limit.peak and mse <= limit.mse

proc run(
    program, dir: string, args: openArray[string]
): tuple[output: string, code: int] =
  let child = startProcess(
    program, workingDir = dir, args = args, options = {poUsePath, poStdErrToStdOut}
  )
  defer:
    child.close()
  # Not `readAll`: on Windows it ends at the first short read of a pipe.
  let (lines, code) = child.readLines()
  result = (lines.join("\n").strip(), code)

proc referencePath(dir, name: string, component, reduce: int): string =
  let stem = dir / BaselineDir / ("c1" & name)
  result = stem & "_" & $component & ".pgx"
  if reduce != 0 and not fileExists(result):
    result = stem & "r" & $reduce & "_" & $component & ".pgx"

proc judge(
    dir, name: string, index, reduce: int, pixels: openArray[byte], info: J2kInfo
): tuple[status: string, code: Verdict] =
  if info.outputChannels.len < Tolerances[index].len:
    result = ("fail: missing output components", failed)
  else:
    var metrics = ""
    for component, limit in Tolerances[index]:
      try:
        let pgx = readPgx(referencePath(dir, name, component, reduce))
        let (peak, mse) = compare(pixels, info, component, pgx, limit)
        if not within(peak, mse, limit):
          result.code = failed
        metrics.add " | c" & $component & " peak " & $peak & "/" & $limit.peak & " MSE " &
          $mse & "/" & $limit.mse
      except CatchableError as error:
        result.code = failed
        metrics.add " | c" & $component & " " & error.msg
    result.status = (if result.code == passed: "pass" else: "fail") & metrics

func decodeStatus(r: J2kResult, index: int): tuple[status: string, code: Verdict] =
  if r.status == j2UnsupportedFeature:
    ("refused: " & $r.feature, refused)
  elif index < 0:
    (r.describe, passed)
  else:
    ("fail: " & r.describe, failed)

proc outputBuffer(size: int): seq[byte] =
  if size <= 0 or size.int64 > BufferLimit:
    raise newException(IOError, "output is empty or exceeds the output buffer limit")
  result = newSeq[byte](size)

proc checkPicture(dir, file: string, index: int): tuple[status: string, code: Verdict] =
  let source = open(file)
  defer:
    source.close()
  let length = source.getFileSize()
  if length > BufferLimit:
    raise newException(IOError, "stream exceeds the input buffer limit")
  let
    data = readPayload(source, int(length))
    # T.803 Table C.6 skips the highest resolution of p0_08.
    options = J2kOptions(
      maxBytes: MaxBytes, reduce: (if file.splitFile.name == "p0_08": 1 else: 0)
    )
    peeked = peekJ2k(data, options)
  if not peeked.ok:
    result = decodeStatus(peeked, index)
  else:
    let size = outputSize(peeked.info, options)
    var pixels = outputBuffer(size)
    let decoded = decodeJ2k(data, pixels, options)
    if not decoded.ok:
      result = decodeStatus(decoded, index)
    elif index < 0:
      result = ("decoded", passed)
    else:
      result =
        judge(dir, StreamNames[index], index, options.reduce, pixels, decoded.info)

proc row(dir, name, file: string, index: int): Verdict =
  let started = getMonoTime()
  var status = ""
  try:
    if file.len == 0:
      status = "fail: missing stream"
      result = failed
    else:
      let ran = run(getAppFilename(), "", ["--decode", dir, file])
      status = ran.output
      if ran.code notin {ord(passed), ord(failed), ord(refused)} or status.len == 0:
        status = "fail: decoder child exited with code " & $ran.code
        result = failed
      else:
        result = Verdict(ran.code)
        if result == refused and name in Expected:
          status.add " (expected pass)"
          result = failed
  except CatchableError as error:
    status = "fail: " & error.msg
    result = failed
  let time =
    if index < 0:
      " | " & $(getMonoTime() - started).inMilliseconds & " ms"
    else:
      ""
  echo name, " | ", status.replace('\r', ' ').replace('\n', ' '), time

proc corpusPathOccupied(path: string, allowEmpty = false): bool =
  try:
    let info = getFileInfo(path, followSymlink = false)
    result = true
    if allowEmpty and info.kind == pcDir:
      for _ in walkDir(path, checkDir = true):
        return true
      result = false
  except OSError:
    # A directory we found but could not list still counts as occupied.
    discard

iterator streamPaths(input: string): string =
  for path in walkDirRec(input, yieldFilter = {pcFile, pcLinkToFile}):
    if path.splitFile.ext.toLowerAscii in [".j2k", ".j2c", ".jp2"] and fileExists(path):
      yield path

proc reportMissing(dir: string): bool =
  ## True when a named stream or reference is not in `dir`. Prints the count, the first
  ## names and the commands that fetch the pinned corpus into a new or empty folder.
  var missing: seq[string] = @[]
  var present: array[StreamNames.len, bool]
  let input = dir / InputDir
  if dirExists(input):
    for path in streamPaths(input):
      let index = StreamNames.find(path.splitFile.name)
      if index >= 0:
        present[index] = true
  for index, name in StreamNames:
    if not present[index]:
      missing.add InputDir.replace('\\', '/') & "/" & name
    # p0_08 is judged one resolution down, the same reduction checkPicture uses.
    let reduce = if name == "p0_08": 1 else: 0
    for component in 0 ..< Tolerances[index].len:
      let path = referencePath(dir, name, component, reduce)
      if not fileExists(path):
        missing.add BaselineDir.replace('\\', '/') & "/" & path.extractFilename
  if missing.len == 0:
    result = false
  else:
    var line = $missing.len & " missing:"
    for i in 0 ..< min(missing.len, ShownMissing):
      line.add (if i == 0: " " else: ", ")
      line.add missing[i]
    if missing.len > ShownMissing:
      line.add ", ..."
    echo line
    var destination = dir
    if corpusPathOccupied(dir, allowEmpty = true):
      let stem = dir.normalizedPath & "-corpus"
      destination = stem
      var suffix = 2
      while corpusPathOccupied(destination):
        destination = stem & "-" & $suffix
        inc suffix
      echo "To get them, run these commands in a POSIX shell (Git Bash on Windows) with a new " &
        "folder. In your own repository, these commands would change its origin and files."
    else:
      echo "To get them, run these commands in a POSIX shell (Git Bash on Windows) " &
        "with a new or empty folder."
    let
      folder = quoteShellPosix(destination)
      inputRel = InputDir.replace('\\', '/')
      baselineRel = BaselineDir.replace('\\', '/')
    echo "git init ", folder, " &&"
    echo "git -C ", folder, " config remote.origin.url ", CorpusUrl, " &&"
    echo "git -C ", folder, " sparse-checkout set ", inputRel, " ", baselineRel, " &&"
    echo "git -C ",
      folder, " fetch --depth=1 --filter=blob:none --no-tags origin ", CorpusCommit,
      " &&"
    echo "git -C ", folder, " checkout --detach ", CorpusCommit
    result = true

proc table(dir: string): int =
  # A named file that is not there is not a corpus: say so before any decode, and write nothing.
  if reportMissing(dir):
    result = 1
  else:
    var passes = 0
    try:
      echo "Copyright notice: ", dir / InputDir / "COPYRIGHT"
      echo "Stream | Class 1 result (measured/allowed), first path per named stream"
      var files: seq[string]
      for path in streamPaths(dir / InputDir):
        files.add path
      files.sort()
      for index, name in StreamNames:
        var file = ""
        for path in files:
          if path.splitFile.name == name:
            file = path
            break
        case row(dir, name, file, index)
        of passed:
          inc passes
        of failed:
          result = 1
        of refused:
          discard
      for file in files:
        if file.splitFile.name notin StreamNames and
            row(dir, file.extractFilename, file, -1) == failed:
          result = 1
    except CatchableError as error:
      echo "fail: ", error.msg
      result = 1
    echo passes, " of ", StreamNames.len

proc main(args: seq[string]): int =
  if args.len == 3 and args[0] == "--decode":
    try:
      let (status, code) =
        checkPicture(args[1], args[2], StreamNames.find(args[2].splitFile.name))
      echo status
      result = ord(code)
    except CatchableError as error:
      echo "fail: ", error.msg
      result = 1
  elif args.len == 1:
    result = table(absolutePath(args[0]))
  else:
    echo "Usage: conformance <folder>   (only read; missing files are named)"
    result = 1

when isMainModule and not declared(ConformanceTest):
  quit main(commandLineParams())
