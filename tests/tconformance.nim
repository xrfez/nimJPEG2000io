## Exercises the offline corpus path with a repository fixture and PGX references.
## Seen to fail with PGX header and length checks, component grid alignment, tolerances,
## resolution reduction, decoder status and expected-pass checks removed.
## Seen to fail with corpus ownership checks removed and the 149-row p0_14 limit restored.
## Seen to fail with the partial-folder refusal, the trailing-slash symlink check, the
## stored-width sample read, the reference sign and size checks, and inherited GIT_DIR removed.

import std/[assertions, tempfiles]
when defined(posix):
  from std/posix import Pid, SIGTERM, kill

const ConformanceTest = true
include ../tools/conformance

const FixtureDir = currentSourcePath().parentDir / "fixtures"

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

proc clearInheritedGit() =
  delEnv("GIT_DIR")
  for name in [
    "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_INDEX_FILE", "GIT_CONFIG",
    "GIT_SHALLOW_FILE",
  ]:
    delEnv(name)

proc testCorpus(dir: string) =
  clearInheritedGit()
  let
    executable = getAppFilename()
    occupied = dir / "occupied"
    repo = dir / "repo"
    nested = repo / "nested"
    trace = dir / "git.trace"
  createDir(occupied)
  writeFile(occupied / "keep", "user file")
  createDir(repo)
  let init = run("git", repo, ["init", "--initial-branch=unrelated"])
  doAssert init.code == 0, init.output
  let config = repo / ".git" / "config"
  let head = repo / ".git" / "HEAD"
  let original = (readFile(config), readFile(head))

  putEnv("GIT_ALLOW_PROTOCOL", "file")
  putEnv("GIT_TRACE", trace)
  defer:
    delEnv("GIT_TRACE")
    delEnv("GIT_ALLOW_PROTOCOL")

  let nonempty = run(executable, occupied, ["."])
  doAssert readFile(occupied / "keep") == "user file" and
    not dirExists(occupied / ".git") and not dirExists(occupied & ".part"),
    "occupied folder changed"
  doAssert nonempty.code == 1 and "refusing to populate corpus folder" in nonempty.output,
    nonempty.output
  let unrelated = run(executable, repo, ["."])
  doAssert (readFile(config), readFile(head)) == original,
    "unrelated repository changed"
  doAssert unrelated.code == 1 and
    "refusing to populate corpus folder" in unrelated.output, unrelated.output
  doAssert not fileExists(trace), "Git ran in a refused folder"

  createDir(nested)
  when defined(posix):
    createSymlink(nested, repo / "linked")
    for link in ["linked", "linked/"]:
      let linked = run(executable, repo, [link])
      doAssert linked.code == 1 and "refusing to populate corpus folder" in linked.output,
        link & " was accepted: " & linked.output
      doAssert not dirExists(nested / ".git"), "symlink target was populated: " & link
      doAssert not dirExists(repo / "linked.part"), "symlink started a fetch: " & link
      doAssert not fileExists(trace), "Git ran in a refused folder"

  putEnv("GIT_COMMON_DIR", repo / ".git")
  defer:
    delEnv("GIT_COMMON_DIR")
  # A fetch that stops leaves the folder as it was and a sibling to delete.
  let first = run(executable, repo, ["nested"])
  doAssert (readFile(config), readFile(head)) == original, "parent repository changed"
  doAssert "git fetch failed" in first.output, first.output
  doAssert first.code == 1
  doAssert dirExists(nested) and not dirExists(nested / ".git"),
    "failed fetch wrote the corpus folder"
  doAssert dirExists(nested & ".part"), "partial fetch folder missing"
  doAssert "https://github.com/uclouvain/openjpeg-data" in
    readFile((nested & ".part") / ".git" / "config"),
    "fetch did not start in the sibling folder"
  removeFile(trace)
  let again = run(executable, repo, ["nested"])
  doAssert again.code == 1 and "delete the unfinished corpus folder" in again.output and
    (nested & ".part") in again.output, again.output
  doAssert not fileExists(trace), "Git ran instead of naming the partial folder"
  doAssert not dirExists(nested / ".git"), "second run wrote the corpus folder"
  let fresh = repo / "fresh"
  let missing = run(executable, repo, ["fresh"])
  doAssert "git fetch failed" in missing.output, missing.output
  doAssert not dirExists(fresh), "failed fetch created the corpus folder"
  doAssert dirExists(fresh & ".part"), "partial fetch folder missing for a new folder"
  removeFile(trace)
  let missingAgain = run(executable, repo, ["fresh"])
  doAssert missingAgain.code == 1 and
    "delete the unfinished corpus folder" in missingAgain.output and
    (fresh & ".part") in missingAgain.output, missingAgain.output
  doAssert not fileExists(trace), "Git ran instead of naming the partial folder"
  doAssert (readFile(config), readFile(head)) == original, "parent repository changed"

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
      copyFile(FixtureDir / "grey53eph.j2k", input / (name & ".j2k"))
  copyFile(FixtureDir / "grey53.jp2", input / "a1.jp2")
  writeFile(input / "a2.j2k", "")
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

  let executable = getAppFilename()
  let passed = run(executable, "", [dir])
  doAssert passed.code == 0, passed.output
  doAssert passed.output.endsWith($Expected.len & " of 23"), passed.output
  doAssert "p0_09 | pass | c0 peak 0/0 MSE 0.0/0.0" in passed.output, passed.output
  doAssert "p0_08 | refused: " & $j2fEph in passed.output, passed.output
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

  copyFile(FixtureDir / "grey53eph.j2k", input / "p0_01.j2c")
  let refused = run(executable, "", [dir])
  doAssert refused.code == 1 and "(expected pass)" in refused.output, refused.output
  writeFile(input / "p0_01.j2c", "")
  copyFile(FixtureDir / "grey53level0.jp2", input / "p0_08.j2k")
  let reduction = run(executable, "", [dir])
  doAssert reduction.code == 1 and
    "p0_08 | fail: The requested image settings are invalid." in reduction.output,
    reduction.output
  copyFile(FixtureDir / "grey53eph.j2k", input / "p0_08.j2k")
  removeFile(input / "p0_02.j2k")
  let missing = run(executable, "", [dir])
  doAssert missing.code == 1 and "p0_02 | fail: missing stream" in missing.output,
    missing.output

  writeFile(input / "p0_02.j2k", "damaged stream")
  let damaged = run(executable, "", [dir])
  doAssert damaged.code == 1 and
    "p0_02 | fail: This is not a JPEG 2000 image." in damaged.output, damaged.output
  var damagedPacket = readFile(FixtureDir / "grey53segsym.j2k")
  damagedPacket[697] = char(ord(damagedPacket[697]) xor 0x55)
  writeFile(input / "p0_02.j2k", damagedPacket)
  let afterPeek = checkPicture(dir, input / "p0_02.j2k", 1)
  doAssert afterPeek == ("fail: The image data is damaged.", failed), $afterPeek
  copyFile(FixtureDir / "grey53eph.j2k", input / "p0_02.j2k")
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

  let absent = run(executable, "", [dir / "missing" / "corpus"])
  doAssert absent.code == 1 and "corpus parent folder is missing" in absent.output,
    absent.output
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
  doAssertRaises IOError:
    discard outputBuffer(0)
  testCorpus(dir)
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
