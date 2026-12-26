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

import std/[algorithm, assertions, os, osproc, sequtils, strutils]

const
  Root = currentSourcePath().parentDir.parentDir
  Fuzz = "tests" / "fuzz"
  MostJobs = 8
  SeedMark = "seed: " ## Before the name of the seed that runs next.
  CallsZeros = 24
    ## Zero bytes before each seed of fcalls: its default options, as its header tells.
  Driver = """
## Does for one target what libFuzzer does: calls its initialize, then gives it each file.
## The first argument is the count of zero bytes to put before each file.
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
    for i in 2 ..< int(argc):
      let path = $$argv[i]
      # stderr is not buffered: the name is out before a crash.
      stderr.writeLine "$2", path
      var input = newString(parseInt($$argv[1])) & readFile(path)
      discard testOneInput(
        cast[ptr UncheckedArray[byte]](cstring(input)), csize_t(input.len)
      )
    result = 0
  except IOError, ValueError:
    quit("Error: " & getCurrentExceptionMsg())
"""

type Target = object
  name: string
  seeds: seq[string] ## Paths from the project root.
  zeros: int
  folder: string ## Of this target's driver, cache and program.
  output: string
  code: int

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
    options = {poStdErrToStdOut, poUsePath}
  (target.output, target.code) =
    execCmdEx(quoteShellCommand(build), options, workingDir = Root)
  if target.code == 0:
    (target.output, target.code) = execCmdEx(
      quoteShellCommand(@[exe, $target.zeros] & target.seeds),
      options,
      workingDir = Root,
    )
  # As in tfuzztargets: else LeakSanitizer takes the thread's cycle buffer for a leak.
  GC_fullCollect()

proc runEvery(targets: var seq[Target], jobs: int) =
  ## `jobs` at a time: a thread waits for its process, so no pipe fills up unread.
  var threads = newSeq[Thread[ptr Target]](jobs)
  for first in countup(0, targets.high, jobs):
    let past = min(first + jobs, targets.len)
    for i in first ..< past:
      createThread(threads[i - first], run, addr targets[i])
    for i in first ..< past:
      joinThread(threads[i - first])

func failure(target: Target): string =
  ## One line: the target, the seed that ran last when one did, and what went wrong.
  let lines = target.output.strip.splitLines
  var seed, error = ""
  for line in lines:
    if line.startsWith(SeedMark):
      seed = line[SeedMark.len .. ^1]
    elif error.len == 0 and ("Error:" in line or "Defect]" in line):
      error = line
  if error.len == 0:
    error = "exit " & $target.code & ": " & lines[^1]
  result = Fuzz / target.name & ".nim"
  if seed.len > 0:
    result.add ", seed " & seed
  result.add ": " & error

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
    for target in targets:
      createDir(target.folder)
      writeFile(
        target.folder / "drive_" & target.name & ".nim",
        Driver % [target.name, SeedMark],
      )
    runEvery(targets, clamp(jobs, 1, MostJobs))
  finally:
    removeDir(work)
  let failed = targets.filterIt(it.code != 0)
  for target in failed:
    echo target.output
  # Last, one line each: the tester shows only the end of a log.
  for line in orphans & failed.mapIt(it.failure):
    echo line
  if orphans.len > 0 or failed.len > 0:
    quit(1)

main()
