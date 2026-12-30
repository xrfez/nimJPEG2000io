## Every kept fuzz seed runs once: each target `tests/fuzz/<name>.nim` with a folder
## `tests/fuzz/seeds/<name>` is built as an ordinary program, without libFuzzer and without clang,
## and gets each file of the folder. So a change in src/ that a target's assertion no longer fits
## fails here, not at the next run of the fuzzer. A target without a seed folder is passed over; a
## seed folder without a target fails. The pictures of tests/fixtures are seeds of fcalls too.
##
## The build is `-d:release --panics:on` whatever the tester's `--flags` say: every check stays on.
##
## Seen to fail with an assertion turned round in fpacked and one in fmarkers, with an index out of
## range in fpacked, each named with its seed, and with a seed folder that has no target.
## Seen to fail with a seed that hung: an endless loop on the second seed of fmarkers, which ran
## until the tester's limit with an empty log. Now the program is killed after SeedSeconds and the
## target is named `over 60 s`. Seen to pass with a program that quit with exit 0 at the third seed
## of fparts: now it is named `ended before its last seed`, as its progress file does not end with
## `all seeds done`. Seen to fail with the output reset removed: a silent failure shows compiler output.
## Seen to fail in fpackets with each of these: `apart-sop-divided` compared with its parts joined,
## `startBody` without its check for a lone FF (`apart-sop-first-byte` and `apart-sop-empty-part`),
## headers that stand apart not told to the reader, one bit alone choosing them, and a changed byte
## in each seed of parts, of layers and of a stop. In fcalls with `pixels` not set, and with
## `rgb-pixels` given 24 zero bytes in front, so byte 20 stayed clear.
## Seen to fail with `poStdErrToStdOut` in `runSeeds` on POSIX (a descriptor closed twice), and
## with the error output not read.

import
  std/[
    algorithm, assertions, monotimes, os, osproc, sequtils, streams, strutils, syncio,
    times,
  ]
import joinedoutput
when defined(posix):
  import std/posix except Time

const
  Root = currentSourcePath().parentDir.parentDir
  Fuzz = "tests" / "fuzz"
  MostJobs = 8
  SeedSeconds = 60
    ## Most time for all seeds of one target; today the slowest takes 0.2 s.
  ProgressName = "progress.txt"
    ## In a target's folder: each seed's path, before it runs.
  DoneMark = "all seeds done" ## The driver's last line, after the last seed.
  CallsZeros = 24
    ## Zero bytes before each seed of fcalls but those whose name ends in `rgb-pixels`, which
    ## already hold their options.
  Driver = """
## Does for one target what libFuzzer does: calls its initialize, then gives it each file.
## The first argument is the count of zero bytes to put before each file but those whose name ends
## in rgb-pixels, which already hold them. The second is the progress file: the path of each file
## goes there, flushed, before the file runs, and `$2` after the last.
import std/[strutils, syncio]
import $1

proc initialize(
  argc: ptr cint, argv: ptr cstringArray
): cint {.cdecl, importc: "LLVMFuzzerInitialize", raises: [].}

proc testOneInput(
  data: ptr UncheckedArray[byte], len: csize_t
): cint {.cdecl, importc: "LLVMFuzzerTestOneInput", raises: [].}

# The C `main` itself: initialize runs NimMain, which a `main` of Nim's would have run before.
proc main(argc: cint, argv: cstringArray): cint {.cdecl, exportc: "main", raises: [].} =
  var
    count = argc
    words = argv
  discard initialize(addr count, addr words)
  try:
    let progress = open($$argv[2], fmWrite)
    for i in 3 ..< int(argc):
      let path = $$argv[i]
      # Flushed: a program that is killed leaves the name of the seed it was on.
      progress.writeLine path
      progress.flushFile
      var input = readFile(path)
      if not path.endsWith("rgb-pixels"):
        input = newString(parseInt($$argv[1])) & input
      discard testOneInput(
        cast[ptr UncheckedArray[byte]](cstring(input)), csize_t(input.len)
      )
    progress.writeLine "$2"
    progress.close
    result = 0
  except IOError, ValueError:
    quit("Error: " & getCurrentExceptionMsg())
"""

type Target = object
  name: string
  seeds: seq[string] ## Paths from the project root.
  zeros: int
  folder: string ## Of this target's driver, cache, program and progress file.
  output: string
  code: int
  progress: string ## The progress file as the program left it.
  overtime: bool ## Killed for running over SeedSeconds.

proc filesOf(folder: string): seq[string] =
  ## The files in `folder`, a path from the project root, as such paths, sorted.
  for file in walkFiles(Root / folder / "*"):
    result.add file.relativePath(Root)
  result.sort

proc seededTargets(work: string): seq[Target] =
  for kind, path in walkDir(Root / Fuzz / "seeds"):
    if kind == pcDir:
      let name = path.extractFilename
      var target = Target(name: name, folder: work / name)
      target.seeds = filesOf(Fuzz / "seeds" / name)
      if name == "fcalls":
        let pictures = filesOf("tests" / "fixtures").filterIt(
            it.splitFile.ext.startsWith(".j2") or it.splitFile.ext.startsWith(".jp")
          )
        doAssert pictures.len > 0, "no picture in tests/fixtures"
        target.seeds.add pictures
        target.zeros = CallsZeros
      result.add target
  result.sort(
    proc(a, b: Target): int =
      cmp(a.name, b.name)
  )

proc runSeeds(target: ptr Target) =
  ## Runs the driver on the seeds, killed when it takes over SeedSeconds, then keeps what it
  ## printed, the error output last, and what it left in its progress file. Both are read after the
  ## end: a target that prints more to one than a pipe holds (64 kB on Linux, 4 kB on Windows)
  ## counts as over the time.
  target.output.setLen(0)
  let
    exe = target.folder / target.name.addFileExt(ExeExt)
    args = @[$target.zeros, target.folder / ProgressName] & target.seeds
    # Two pipes, as other threads run: `execJoined` says why. And no shell, which the kill at the
    # time limit would hit in place of the program.
    process = startProcess(exe, workingDir = Root, args = args, options = {})
    started = getMonoTime()
  target.code = process.waitForExit(SeedSeconds * 1_000)
  target.overtime = getMonoTime() - started >= initDuration(seconds = SeedSeconds)
  # Read to the end: a killed program may still be going when waitForExit returns (on Windows),
  # and its output ends only when it is gone.
  # Not `readAll`: on Windows it ends at the first short read of a pipe.
  for line in process.lines(keepNewLines = true):
    target.output.add line
  for line in process.errorStream.lines:
    target.output.add line & "\n"
  process.close()
  let file = target.folder / ProgressName
  if fileExists(file):
    target.progress = readFile(file)

proc run(target: ptr Target) {.thread.} =
  ## Builds the driver of the target, then runs it on the seeds.
  let
    driver = target.folder / "drive_" & target.name & ".nim"
    exe = target.folder / target.name.addFileExt(ExeExt)
    build = @[
      getCurrentCompilerExe(),
      "c",
      "--hints:off",
      "--warnings:off",
      "-d:release",
      "--panics:on",
      "--noMain:on",
      "--path:" & Root / "src",
      "--path:" & Root / Fuzz,
      "--nimcache:" & target.folder / "cache",
      "-o:" & exe,
      driver,
    ]
  (target.output, target.code) = execJoined(build, Root)
  if target.code == 0:
    runSeeds(target)
  # As in tfuzztargets: else LeakSanitizer takes the thread's cycle buffer for a leak.
  GC_fullCollect()

proc runEvery(targets: var seq[Target], jobs: int) =
  ## `jobs` at a time, each in a thread that waits for its processes.
  var threads = newSeq[Thread[ptr Target]](jobs)
  for first in countup(0, targets.high, jobs):
    let past = min(first + jobs, targets.len)
    for i in first ..< past:
      createThread(threads[i - first], run, addr targets[i])
    for i in first ..< past:
      joinThread(threads[i - first])

func finished(target: Target): bool =
  ## Whether the driver ran every seed: its progress file ends with the mark after the last.
  target.progress.strip.endsWith(DoneMark)

func broken(target: Target): bool =
  target.code != 0 or target.overtime or not target.finished

func lastSeed(target: Target): string =
  ## The seed the progress file names last: the one the program was on when it ended.
  let lines = target.progress.strip.splitLines
  if lines.len > 0 and not target.finished:
    result = lines[^1]

func problem(target: Target): string =
  ## What went wrong: the time limit, the end before the last seed, or else the first error line.
  let text = target.output.strip
  let lines = text.splitLines
  var error = ""
  for line in lines:
    if error.len == 0 and ("Error:" in line or "Defect]" in line):
      error = line
  if target.overtime:
    result = "over " & $SeedSeconds & " s"
  elif target.code == 0 and not target.finished:
    result = "ended before its last seed"
  elif error.len > 0:
    result = error
  else:
    let last =
      if text.len > 0:
        lines[^1]
      else:
        "no output"
    result = "exit " & $target.code & ": " & last

func failure(target: Target): string =
  ## One line: the target, the seed the progress file names last, and what went wrong.
  result = Fuzz / target.name & ".nim"
  let seed = target.lastSeed
  if seed.len > 0:
    result.add ", seed " & seed
  result.add ": " & target.problem

proc testFailures(work: string) =
  ## A failure without output and one told in the error output, with no descriptor closed twice:
  ## the second close would leave EBADF in errno, also with one thread.
  createDir(work)
  copyFileWithPermissions(getAppFilename(), work / "failing".addFileExt(ExeExt))
  # There, as a look for a missing file would write over errno.
  writeFile(work / ProgressName, "")
  for (failure, problem) in {
    "--silent-failure": "exit 7: no output", "--told-failure": "Error: told"
  }:
    var target = Target(
      name: "failing", folder: work, seeds: @[failure], output: "compiler output"
    )
    when defined(posix):
      errno = 0
    runSeeds(addr target)
    when defined(posix):
      doAssert errno != EBADF, "a descriptor closed twice"
    doAssert target.problem == problem, target.problem

proc main() =
  let work = getTempDir() / "nimJPEG2000io-tfuzzseeds-" & $getCurrentProcessId()
  var targets = seededTargets(work)
  doAssert targets.len > 0, "no seed folder in tests/fuzz/seeds"
  var orphans: seq[string]
  for target in targets:
    if not fileExists(Root / Fuzz / target.name & ".nim"):
      orphans.add Fuzz / "seeds" / target.name & ": no target " & target.name & ".nim"
  targets.keepItIf(fileExists(Root / Fuzz / it.name & ".nim"))
  # The tester says how many it runs at once. By hand, its default.
  let jobs = parseInt(getEnv("NIM_TEST_JOBS", $(countProcessors() div 2)))
  try:
    testFailures(work)
    for target in targets:
      createDir(target.folder)
      writeFile(
        target.folder / "drive_" & target.name & ".nim",
        Driver % [target.name, DoneMark],
      )
    runEvery(targets, clamp(jobs, 1, MostJobs))
  finally:
    removeDir(work)
  let failed = targets.filterIt(it.broken)
  for target in failed:
    echo target.output
  # Last, one line each: the tester shows only the end of a log.
  for line in orphans & failed.mapIt(it.failure):
    echo line
  if orphans.len > 0 or failed.len > 0:
    quit(1)

if paramCount() == 3 and paramStr(3) in ["--silent-failure", "--told-failure"]:
  if paramStr(3) == "--told-failure":
    stderr.writeLine "Error: told"
  quit(7)
main()
