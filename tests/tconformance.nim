## Exercises the conformance tool on plain folders and PGX references.
## Seen to fail with PGX header and length checks, component grid alignment, tolerances,
## resolution reduction, decoder status and expected-pass checks removed.
## Seen to fail with the 149-row p0_14 limit restored, the stored-width sample read, and
## the reference sign, width and height checks removed.
## Seen to fail with reportMissing skipped (table ended "0 of 23"), the stream check
## removed ("52 missing:"), the reference check removed ("23 missing:"), quoteShell
## removed (spaced git init not found), and a write into the folder ("empty folder changed").
## Seen to fail with the occupied-path or directory-entry check removed (half-corpus),
## the empty-directory check removed (empty), the fallback search removed (my repo-corpus-3),
## and the seven-stream list restored ("streams that must pass").
## Seen to fail with the thirteen-stream list restored, the first command unchained,
## file links excluded from the missing check or table, and the duplicate policy omitted.
## Seen to fail with a dangling stream link admitted or the POSIX shell wording removed.
## Seen to fail on Windows (under wine) with the tool read by `readAll`: one line of seven.

import std/[assertions, tempfiles]
when defined(posix):
  from std/posix import Pid, SIGTERM, kill

const ConformanceTest = true
include ../tools/conformance

const
  FixtureDir = currentSourcePath().parentDir / "fixtures"
  # SOC, the SIZ of T.800 J.10, and a DCO marker. Peek refuses it by name.
  RefusedPart2 =
    "\xFF\x4F\xFF\x51\x00\x29\x00\x00\x00\x00\x00\x01\x00\x00\x00\x09\x00\x00\x00\x00" &
    "\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x09\x00\x00\x00\x00\x00\x00\x00\x00" &
    "\x00\x01\x07\x01\x01\xFF\x70\x00\x05\x00\x00\x00"
  PassingStreams = @[
    "p0_01", "p0_02", "p0_03", "p0_04", "p0_07", "p0_08", "p0_09", "p0_10", "p0_11",
    "p0_12", "p0_13", "p0_14", "p0_15", "p0_16", "p1_01", "p1_04", "p1_07",
  ]

proc writePgx(
    path: string,
    width, height, depth: int,
    samples: openArray[int],
    sign = "+",
    order = "ML",
) =
  let file = open(path, fmWrite)
  defer:
    file.close()
  file.write "PG ", order, " ", sign, $depth, " ", $width, " ", $height, "\r\n"
  for value in samples:
    let low = char(value and 255)
    let high = char((value shr 8) and 255)
    if depth <= 8:
      file.write low
    elif order == "ML":
      file.write high, low
    else:
      file.write low, high

proc testPgx(dir: string) =
  let path = dir / "picture.pgx"
  for order in ["ML", "LM"]:
    writePgx(path, 2, 1, 12, [-2048, 765], "- ", order)
    let pgx = readPgx(path)
    doAssert pgx.width == 2 and pgx.height == 1 and pgx.depth == 12
    doAssert pgx.signed and pgx.little == (order == "LM"), "PGX sign or byte order"
    doAssert sample(pgx.data, 0, 2, 12, true, pgx.little) == -2048, "signed PGX sample"
    doAssert sample(pgx.data, 2, 2, 12, true, pgx.little) == 765, "PGX byte order"
  writePgx(path, 1, 1, 1, [1], "")
  let one = readPgx(path)
  doAssert not one.signed and one.depth == 1 and one.data == @[1'u8]
  writePgx(path, 1, 1, 16, [65535])
  let wide = readPgx(path)
  doAssert sample(wide.data, 0, 2, 16, wide.signed, wide.little) == 65535

  for bad in [
    "XX ML 8 1 1\na",
    "PG XX 8 1 1\na",
    "PG ML 8 1\na",
    "PG ML 1 2 1 1\nab",
    "PG ML ++8 1 1\na",
    "PG ML 17 1 1\nabc",
    "PG ML 8 -1 -1\na",
    "PG ML 8 0 1\n",
    "PG ML 8 268435457 1\na",
    "PG ML 8 1 2\na",
    "PG ML 8 1 1\nab",
    "PG ML 8 1 1" & repeat(' ', 123) & "\na",
  ]:
    writeFile(path, bad)
    var rejected = false
    try:
      discard readPgx(path)
    except ValueError:
      rejected = true
    doAssert rejected, "invalid PGX accepted: " & bad.escape

  let file = open(path, fmWrite)
  file.write "ab"
  file.close()
  let source = open(path)
  defer:
    source.close()
  doAssertRaises IOError:
    discard readPayload(source, 1)
  source.setFilePos(0)
  doAssertRaises IOError:
    discard readPayload(source, 3)

proc testComparison() =
  let
    limit: Limits = (2'i64, 2'i64, 1'i64, 1.0)
    info = J2kInfo(
      output: J2kRect(x: 1, y: 1, width: 5, height: 5),
      pixelStride: 2,
      outputChannels:
        @[J2kOutputChannel(offset: 1, bytes: 1, depth: 8, xRepeat: 2, yRepeat: 2)],
    )
    reference = Pgx(width: 2, height: 2, depth: 8, bytes: 1, data: @[1'u8, 3, 4, 5])
  var pixels = newSeq[byte](50)
  pixels[13] = 1
  pixels[17] = 3
  pixels[33] = 4
  pixels[37] = 6
  doAssert compare(pixels, info, 0, reference, limit) == (1'i64, 0.25), "component grid"
  pixels[37] = 7
  let (peak, mse) = compare(pixels, info, 0, reference, limit)
  doAssert (peak, mse) == (2'i64, 1.0)
  doAssert not within(peak, mse, limit), "peak above threshold"
  doAssert not within(1, 1.25, limit), "MSE above threshold"
  doAssert within(1, 1.0, limit), "inclusive thresholds"
  var wrong = reference
  wrong.depth = 7
  doAssertRaises ValueError:
    discard compare(pixels, info, 0, wrong, limit)
  var otherSign = reference
  otherSign.signed = true
  doAssertRaises ValueError:
    discard compare(pixels, info, 0, otherSign, limit)
  var otherSize = reference
  otherSize.width = 1
  otherSize.height = 2
  doAssertRaises ValueError:
    discard compare(pixels, info, 0, otherSize, limit)
  var otherHeight = reference
  otherHeight.height = 1
  doAssertRaises ValueError:
    discard compare(pixels, info, 0, otherHeight, limit)
  let
    wideLimit: Limits = (1'i64, 1'i64, 0'i64, 0.0)
    wideInfo = J2kInfo(
      output: J2kRect(width: 1, height: 1),
      pixelStride: 2,
      outputChannels:
        @[J2kOutputChannel(bytes: 2, depth: 12, signed: true, xRepeat: 1, yRepeat: 1)],
    )
    wideRef = Pgx(
      width: 1,
      height: 1,
      depth: 12,
      signed: true,
      little: true,
      bytes: 2,
      data: @[0xFF'u8, 0x0F],
    )
    highInfo = J2kInfo(
      output: J2kRect(width: 1, height: 1),
      pixelStride: 2,
      outputChannels: @[J2kOutputChannel(bytes: 2, depth: 12, xRepeat: 1, yRepeat: 1)],
    )
    highRef =
      Pgx(width: 1, height: 1, depth: 12, little: true, bytes: 2, data: @[5'u8, 0])
  var widePixels = @[0xFF'u8, 0x0F]
  let (widePeak, _) = compare(widePixels, wideInfo, 0, wideRef, wideLimit)
  doAssert widePeak != 0, "decoder sample was masked to depth"
  var highPixels = @[5'u8, 0x10]
  let (highPeak, _) = compare(highPixels, highInfo, 0, highRef, wideLimit)
  doAssert highPeak != 0, "unsigned decoder sample was masked to depth"

proc corpusListing(path: string): string =
  if fileExists(path) and not dirExists(path):
    return "F\n" & readFile(path)
  if not dirExists(path):
    return "ABSENT"
  var lines: seq[string] = @[]
  proc walk(dir, rel: string) =
    for kind, entry in walkDir(dir):
      let name =
        if rel.len == 0:
          entry.extractFilename
        else:
          rel & "/" & entry.extractFilename
      if kind == pcDir or kind == pcLinkToDir:
        lines.add "D " & name
        walk(entry, name)
      else:
        lines.add "F " & name & "\n" & readFile(entry)

  walk(path, "")
  lines.sort()
  for line in lines:
    result.add line
    result.add "\n"

proc assertIncomplete(output: string, code: int, folder, first: string, fresh = false) =
  doAssert code == 1, output
  doAssert output.startsWith(first), output
  doAssert " of 23" notin output, output
  doAssert "Stream |" notin output, output
  doAssert "Copyright notice:" notin output, output
  let quoted = quoteShellPosix(absolutePath(folder))
  let commands = @[
    "git init " & quoted & " &&",
    "git -C " & quoted & " config remote.origin.url " & CorpusUrl & " &&",
    "git -C " & quoted & " sparse-checkout set input/conformance baseline/conformance &&",
    "git -C " & quoted & " fetch --depth=1 --filter=blob:none --no-tags origin " &
      CorpusCommit & " &&",
    "git -C " & quoted & " checkout --detach " & CorpusCommit,
  ]
  let lines = output.splitLines()
  doAssert lines.len >= commands.len, output
  doAssert lines[^5 .. ^1] == commands, "commands should use " & quoted & "\n" & output
  doAssert lines.len == 7 and lines[1].startsWith("To get them, "), output
  doAssert "in a POSIX shell (Git Bash on Windows)" in lines[1], output
  if fresh:
    doAssert "change its origin and files" in lines[1], output
  else:
    doAssert "new or empty folder" in lines[1], output

proc writeNamed(dir: string) =
  createDir(dir / InputDir)
  createDir(dir / BaselineDir)
  for name in StreamNames:
    writeFile(dir / InputDir / (name & ".j2k"), "stream")
  for index, name in StreamNames:
    let reduce = if name == "p0_08": 1 else: 0
    for component in 0 ..< Tolerances[index].len:
      writeFile(referencePath(dir, name, component, reduce), "ref")

proc testOccupied(dir: string) =
  let half = dir / "half"
  createDir(half / InputDir)
  createDir(half / BaselineDir)
  writeFile(half / "keep", "user file")

  let repo = dir / "my repo"
  createDir(repo / ".git" / "objects")
  createDir(repo / ".git" / "refs")
  writeFile(repo / ".git" / "HEAD", "ref: refs/heads/main\n")
  writeFile(repo / ".git" / "config", "[remote \"origin\"]\n\turl = ../own-origin\n")
  createDir(repo & "-corpus")
  writeFile(repo & "-corpus-2", "another user file")

  let before = corpusListing(dir)
  let halfRun = run(getAppFilename(), "", [half & DirSep])
  assertIncomplete(
    halfRun.output, halfRun.code, half & "-corpus", "75 missing:", fresh = true
  )
  let repoRun = run(getAppFilename(), "", [repo])
  assertIncomplete(
    repoRun.output, repoRun.code, repo & "-corpus-3", "75 missing:", fresh = true
  )
  doAssert corpusListing(dir) == before, "occupied folders or their siblings changed"

proc testReadsOnly(dir: string) =
  let executable = getAppFilename()
  var refs = 0
  for limits in Tolerances:
    refs += limits.len
  doAssert StreamNames.len == 23 and refs == 52,
    "tables name 23 streams and 52 references"

  let missing = dir / "gone" / "corpus"
  let absent = run(executable, "", [missing])
  assertIncomplete(absent.output, absent.code, missing, "75 missing:")
  doAssert corpusListing(dir / "gone") == "ABSENT", "missing folder was created"

  let empty = dir / "empty"
  createDir(empty)
  let beforeEmpty = corpusListing(empty)
  let emptyRun = run(executable, "", [empty])
  assertIncomplete(
    emptyRun.output, emptyRun.code, empty, "75 missing: input/conformance/p0_01"
  )
  doAssert "p0_06" notin emptyRun.output, emptyRun.output
  doAssert corpusListing(empty) == beforeEmpty, "empty folder changed"

  let one = dir / "one-ref"
  writeNamed(one)
  let gone = referencePath(one, "p0_16", 0, 0)
  removeFile(gone)
  let beforeOne = corpusListing(one)
  let oneRun = run(executable, "", [one])
  assertIncomplete(
    oneRun.output,
    oneRun.code,
    one & "-corpus",
    "1 missing: baseline/conformance/c1p0_16_0.pgx",
    fresh = true,
  )
  doAssert corpusListing(one) == beforeOne, "folder with one reference missing changed"

  let spaced = dir / "my 'corpus"
  let spacedRun = run(executable, "", [spaced])
  assertIncomplete(spacedRun.output, spacedRun.code, spaced, "75 missing:")
  doAssert quoteShellPosix(spaced) != spaced, "a space was not quoted"
  doAssert corpusListing(spaced) == "ABSENT", "spaced folder was created"

  let other = dir / "not-a-folder"
  writeFile(other, "mine")
  let beforeOther = corpusListing(other)
  let otherRun = run(executable, "", [other])
  assertIncomplete(
    otherRun.output, otherRun.code, other & "-corpus", "75 missing:", fresh = true
  )
  doAssert corpusListing(other) == beforeOther, "file at the path changed"

proc testP014(dir: string) =
  let
    side = 49
    pixels = newSeq[byte](side * side)
    samples = newSeq[int](side * side)
    channel = J2kOutputChannel(bytes: 1, depth: 8, xRepeat: 1, yRepeat: 1)
    info = J2kInfo(
      output: J2kRect(width: side, height: side),
      pixelStride: 1,
      outputChannels: @[channel, channel, channel],
    )
  for component in 0 .. 2:
    writePgx(referencePath(dir, "p0_14", component, 0), side, side, 8, samples)
  let judged = judge(dir, "p0_14", StreamNames.find("p0_14"), 0, pixels, info)
  doAssert judged.code == passed, judged.status

proc addAlternatePaths(dir, input: string) =
  createDir(input / "z")
  writeFile(input / "z" / "p0_09.jp2", "damaged duplicate")
  when defined(posix):
    moveFile(input / "p0_07.j2c", dir / "linked picture.j2c")
    createSymlink(dir / "linked picture.j2c", input / "p0_07.j2c")
    createSymlink(input / "a1.jp2", input / "linked.JP2")
    createSymlink(dir / "absent.j2c", input / "p0_09.j2c")

proc testTable(dir: string) =
  let input = dir / InputDir
  let baseline = dir / BaselineDir
  createDir(input)
  createDir(baseline)
  writeFile(input / "COPYRIGHT", "Fixture notice")
  for name in StreamNames:
    if name == "p0_09":
      copyFile(FixtureDir / "grey53.jp2", input / (name & ".jp2"))
    elif name in Expected:
      writeFile(input / (name & ".j2c"), "")
    else:
      writeFile(input / (name & ".j2k"), RefusedPart2)
  copyFile(FixtureDir / "grey53.jp2", input / "a1.jp2")
  writeFile(input / "a2.j2k", "")
  addAlternatePaths(dir, input)
  let raw = readFile(FixtureDir / "grey53.r0.raw")
  var samples: seq[int]
  for y in 0 ..< 37:
    for x in 0 ..< 17:
      samples.add ord(raw[y * 61 + x])
  let pgx = baseline / "c1p0_09_0.pgx"
  writePgx(pgx, 17, 37, 8, samples)
  doAssert judge(dir, "p0_09", 8, 0, [], J2kInfo()).status ==
    "fail: missing output components"
  let reduced = baseline / "c1p0_08r1_0.pgx"
  writePgx(reduced, 1, 1, 8, [0])
  doAssert referencePath(dir, "p0_08", 0, 1) == reduced, "reduced reference filename"
  for index, name in StreamNames:
    let reduce = if name == "p0_08": 1 else: 0
    for component in 0 ..< Tolerances[index].len:
      let path = referencePath(dir, name, component, reduce)
      if not fileExists(path):
        writeFile(path, "")

  let executable = getAppFilename()
  let passed = run(executable, "", [dir])
  when defined(posix):
    doAssert passed.output.startsWith("Copyright notice:"),
      "named link missing: " & passed.output
    doAssert "p0_07 | pass" in passed.output, "named link row missing"
    doAssert "linked.JP2 | decoded | " in passed.output, "linked row missing"
  doAssert passed.code == 0, passed.output
  doAssert passed.output.endsWith($Expected.len & " of 23"), passed.output
  doAssert "p0_09 | pass | c0 peak 0/0 MSE 0.0/0.0" in passed.output, passed.output
  doAssert "p0_05 | refused: " & $j2fPart2AnnexB in passed.output, passed.output
  doAssert "first path per named stream" in passed.output, "duplicate policy missing"
  doAssert "a1.jp2 | decoded | " in passed.output, passed.output
  doAssert "a2.j2k | The file is cut short. | " in passed.output, passed.output
  doAssert input / "COPYRIGHT" in passed.output, passed.output

  samples[0] = samples[0] xor 1
  writePgx(pgx, 17, 37, 8, samples)
  let over = run(executable, "", [dir])
  doAssert over.code == 1 and "p0_09 | fail | c0 peak 1/0 MSE " in over.output,
    over.output
  samples[0] = samples[0] xor 1
  writePgx(pgx, 17, 37, 8, samples)

  writeFile(input / "p0_01.j2c", RefusedPart2)
  let refused = run(executable, "", [dir])
  doAssert refused.code == 1 and "(expected pass)" in refused.output, refused.output
  writeFile(input / "p0_01.j2c", "")
  copyFile(FixtureDir / "grey53level0.jp2", input / "p0_08.j2c")
  let reduction = run(executable, "", [dir])
  doAssert reduction.code == 1 and
    "p0_08 | fail: The requested image settings are invalid." in reduction.output,
    reduction.output
  writeFile(input / "p0_08.j2c", "")
  removeFile(input / "p0_02.j2c")
  when defined(posix):
    createSymlink(dir / "absent.j2c", input / "p0_02.j2c")
  let missing = run(executable, "", [dir])
  doAssert missing.code == 1 and
    missing.output.startsWith("1 missing: input/conformance/p0_02"), missing.output
  doAssert " of 23" notin missing.output, missing.output
  doAssert not fileExists(input / "p0_02.j2c"), "tool wrote the missing stream"
  when defined(posix):
    removeFile(input / "p0_02.j2c")

  writeFile(input / "p0_02.j2c", "damaged stream")
  let damaged = run(executable, "", [dir])
  doAssert damaged.code == 1 and
    "p0_02 | fail: This is not a JPEG 2000 image." in damaged.output, damaged.output
  var damagedPacket = readFile(FixtureDir / "grey53segsym.j2k")
  damagedPacket[697] = char(ord(damagedPacket[697]) xor 0x55)
  writeFile(input / "p0_02.j2c", damagedPacket)
  let afterPeek = checkPicture(dir, input / "p0_02.j2c", 1)
  doAssert afterPeek == ("fail: The image data is damaged.", failed), $afterPeek
  writeFile(input / "p0_02.j2c", "")
  writeFile(pgx, "damaged reference\n")
  let raised = run(executable, "", [dir])
  doAssert raised.code == 1 and "p0_09 | fail | c0 invalid PGX header" in raised.output,
    raised.output
  writePgx(pgx, 17, 37, 8, samples)
  writeFile(input / "a1.jp2", "")
  let crashed = run(executable, "", [dir])
  doAssert crashed.code == 1 and
    "a1.jp2 | fail: decoder child exited with code " in crashed.output, crashed.output
  doAssert crashed.output.endsWith($Expected.len & " of 23"), crashed.output
  testP014(dir)

let args = commandLineParams()
if args.len != 0:
  if args.len == 3 and args[0] == "--decode" and getFileSize(args[2]) == 0:
    # No matching fixture for the Expected streams other than p0_09. Supply successful
    # worker outcomes to exercise the exit policy while p0_09 and the refusals use the real decoder.
    if args[2].extractFilename == "a1.jp2":
      when defined(posix):
        discard kill(Pid(getCurrentProcessId()), SIGTERM)
      quit 7
    if args[2].splitFile.name in Expected:
      echo "pass"
      quit 0
  quit main(args)

let dir = createTempDir("j2k-conformance-", "")
try:
  testPgx(dir)
  testComparison()
  doAssert @Expected == PassingStreams, "streams that must pass"
  doAssertRaises IOError:
    discard outputBuffer(0)
  testOccupied(dir)
  testReadsOnly(dir)
  testTable(dir)
  when defined(linux):
    let sparse = dir / "oversized.j2k"
    let file = open(sparse, fmWrite)
    file.setFilePos(BufferLimit)
    file.write '\0'
    file.close()
    doAssertRaises IOError:
      discard checkPicture(dir, sparse, -1)
finally:
  removeDir(dir)
