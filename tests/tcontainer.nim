## Guard test: contrib/devcontainer, the container for people who use this repository, keeps up with
## CI. It fails when the Dockerfile's Nim (version, release, addresses, checksums) or nph (version,
## checksum) differs from ci.yml's, when CI installs a system package the Dockerfile lacks (a line
## of ci.yml that ends in `# container: not needed` is left out: a job the container does not do),
## or when a README no longer names what is there. CI's job `container` proves that the image builds
## and that the suite passes in it.
## Held for each checksum of Nim (Linux x64, Linux arm64, Windows x64): both files name it, with the
## same 64 hexadecimal digits, also where only one of them uses it (arm64 the Dockerfile, Windows
## ci.yml). That it is the checksum of the file at either place, only the download itself proves.
## Held for each download of Nim: its step checks it with the sum of its own platform, the line
## that does so in each place, the Dockerfile's arch case with both sums included. The result of the
## check decides whether the file is taken, and a line that is commented out does not count.
## Held for the time of a download: no `--max-time`, which would end a slow line that works.
## Seen to fail with: the check line taken out of either job or the Dockerfile, or commented out
## there, `; return 0` for its `&& return 0`, an arch line of the Dockerfile commented out,
## `--max-time 300` back in either file, the Windows step given the Linux sum, another Nim version
## in the Dockerfile, a system package in ci.yml that the Dockerfile lacks, the folder's name gone
## from README.md, one digit changed in either file in NIM_VERSION, NIM_NIGHTLY, any of the three
## checksums of Nim, nph's version or nph's checksum, one character changed in any address of Nim,
## and one digit added to a checksum in both files.
## Each workflow has only top-level `contents: read` permissions, with no job overrides.
## Each checkout disables credential persistence. Each workflow has a two-space job key,
## and every job carries the public-only condition and a timeout.
## Seen to fail with an altered, extra or job-level permission, or with a checkout setting
## missing or repeated. Seen to fail when job keys with trailing blanks are skipped.
## Seen to fail with CI's Linux condition, conformance's timeout or run step removed,
## with jobs indented by four spaces, or with comment stripping removed from the jobs header.

import std/[os, strutils]

proc page(path: string): string =
  ## The file with LF line ends, whatever the checkout made of them.
  readFile(path).replace("\r\n", "\n")

proc installed(text: string): seq[string] =
  ## The packages of every `apt-get install` and `apt install` in `text`, with options before or
  ## after `install`, continuation lines included and comments left out.
  for line in text.replace("\\\n", " ").splitLines:
    if "# container: not needed" in line:
      continue
    for command in line.multiReplace(("&&", ";"), ("|", ";")).split(';'):
      var manager, install = false
      for word in command.splitWhitespace:
        if word.startsWith("#"):
          break
        elif install and not word.startsWith("-"):
          result.add word
        elif word in ["apt", "apt-get"]:
          manager = true
        elif manager and word == "install":
          install = true

proc setting(text, start: string): string =
  ## What follows `start` on the first line that begins with it, without quotes; else "".
  result = ""
  for line in text.splitLines:
    if line.startsWith(start):
      result = line[start.len .. ^1].strip(chars = {' ', '\'', '"'})
      break

proc linesWith(text, start: string): int =
  ## How many lines of `text` begin with `start` after their spaces: none that is commented out.
  result = 0
  for line in text.splitLines:
    if line.strip.startsWith(start):
      inc result

proc addresses(text: string): seq[string] =
  ## The quoted addresses `text` gets an archive of Nim from, in their order.
  result = @[]
  for part in text.split('"'):
    if part.startsWith("https://") and "/nim-${NIM_VERSION}" in part:
      result.add part

proc wrongSize(text: string): seq[string] =
  ## The lines of `text` that set a `NIM_..SHA256..` value which is not 64 hexadecimal digits.
  result = @[]
  for line in text.splitLines:
    let words = line.strip.multiReplace(("ARG ", ""), (": ", "=")).split('=')
    if words[0].startsWith("NIM_") and "SHA256" in words[0] and words.len == 2:
      if words[1].len != 64 or not words[1].allCharsInSet(HexDigits):
        result.add line.strip

iterator jobs(text: string): tuple[name, fields: string] =
  ## Workflows use two spaces per level. Read job keys directly under jobs.
  var inJobs = false
  var job: tuple[name, fields: string]
  for line in text.splitLines:
    let key = line.strip
    if key.len > 0 and not key.startsWith("#"):
      if not line.startsWith(" "):
        if job.name.len > 0:
          yield job
          job = ("", "")
        inJobs = key.split('#', maxsplit = 1)[0].strip == "jobs:"
      elif inJobs:
        if line.startsWith("  ") and line[2] != ' ':
          if job.name.len > 0:
            yield job
          job = (key.split(':', maxsplit = 1)[0], "")
        else:
          job.fields.add line & "\n"
  if job.name.len > 0:
    yield job

block jobsWithComment:
  var names: seq[string]
  for (name, _) in "jobs:   # weekly\n  conformance:\n    timeout-minutes: 20\n".jobs:
    names.add name
  doAssert names == @["conformance"], "no job read from jobs: with an inline comment"

block jobsWithTrailingBlank:
  var names: seq[string]
  for (name, _) in "jobs:\n  first:\n  second: \n    timeout-minutes: 20\n".jobs:
    names.add name
  doAssert names == @["first", "second"], "job with trailing blank was skipped"

proc workflowPermissions(text: string): seq[string] =
  var inPermissions = false
  for line in text.splitLines:
    let entry = line.split('#', maxsplit = 1)[0].strip(leading = false)
    if entry.len > 0:
      if not entry.startsWith(" "):
        inPermissions = entry.startsWith("permissions:")
      if inPermissions:
        result.add entry

proc checkoutPersistence(step: string): seq[string] =
  var inWith = false
  for line in step.splitLines:
    let entry = line.split('#', maxsplit = 1)[0].strip(leading = false)
    if entry.startsWith("        ") and entry.len > 8:
      if entry[8] != ' ':
        inWith = entry == "        with:"
      elif inWith and entry.startsWith("          persist-credentials:"):
        result.add entry.split(':', maxsplit = 1)[1].strip

proc checkWorkflows(folder: string) =
  const PublicOnly =
    "${{ !github.event.repository.private }}   # free on public repositories only"
  for path in walkFiles(folder / "*"):
    if path.splitFile.ext in [".yml", ".yaml"]:
      let workflow = page(path)
      let filename = path.extractFilename
      doAssert workflow.workflowPermissions == @["permissions:", "  contents: read"],
        filename & " must grant only top-level contents: read"
      var foundJob = false
      for (name, fields) in workflow.jobs:
        foundJob = true
        let job = filename & " job " & name
        for line in fields.splitLines:
          if line.startsWith("    ") and not line.startsWith("     "):
            doAssert line.split(':', maxsplit = 1)[0].strip != "permissions",
              job & " overrides permissions"
        for step in fields.split("\n      - "):
          if step.startsWith("uses: actions/checkout@") or
              "\n        uses: actions/checkout@" in step:
            doAssert step.checkoutPersistence == @["false"],
              job & " checkout must set persist-credentials: false once"
        doAssert fields.setting("    if: ") == PublicOnly,
          job & " lacks the public-only if"
        let timeout =
          fields.setting("    timeout-minutes: ").split('#', maxsplit = 1)[0]
        doAssert not timeout.isEmptyOrWhitespace, job & " lacks timeout-minutes"
      doAssert foundJob, filename & " has no jobs at two-space indentation"
  let weekly = page(folder / "conformance.yml")
  let runTool =
    "- run: docker exec -w /work dev nim c -d:release -r tools/conformance.nim "
  doAssert weekly.linesWith(runTool) == 1,
    "conformance.yml does not run tools/conformance.nim"

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let folder = root / "contrib" / "devcontainer"
  let dockerfile = page(folder / "Dockerfile")
  let ci = page(root / ".github" / "workflows" / "ci.yml")

  for text in [dockerfile, ci]:
    doAssert text.wrongSize.len == 0, "not a SHA-256: " & text.wrongSize.join(", ")
    doAssert "--max-time" notin text,
      "a slow download that works is ended by --max-time"
  for name in [
    "NIM_VERSION", "NIM_NIGHTLY", "NIM_SHA256_LINUX_X64", "NIM_SHA256_LINUX_ARM64",
    "NIM_SHA256_WINDOWS_X64",
  ]:
    let
      here = dockerfile.setting("ARG " & name & "=")
      used = ci.setting("  " & name & ": ")
    doAssert here.len > 0, "the Dockerfile has no ARG " & name
    doAssert used == here, name & ": ci.yml has " & used & ", the Dockerfile " & here
  # Each download is checked with the sum of its own platform, where it is downloaded.
  let checks = [
    (
      ci,
      "echo \"$NIM_SHA256_LINUX_X64  $f\" | sha256sum --check --strict - && return 0",
      "CI's Linux job",
    ),
    (
      ci,
      "echo \"$NIM_SHA256_WINDOWS_X64 *$f\" | sha256sum --check --strict - && return 0",
      "CI's Windows job",
    ),
    (
      dockerfile, "echo \"$sum  $f\" | sha256sum --check --strict - && return 0",
      "the Dockerfile",
    ),
    (
      dockerfile, "amd64) a=linux_x64 sum=$NIM_SHA256_LINUX_X64 ;;",
      "the Dockerfile's amd64",
    ),
    (
      dockerfile, "arm64) a=linux_arm64 sum=$NIM_SHA256_LINUX_ARM64 ;;",
      "the Dockerfile's arm64",
    ),
  ]
  for (text, check, place) in checks:
    doAssert text.linesWith(check) == 1,
      place & " does not check its download with its own sum: " & check
  # Windows takes its archive from the same two places, under a name of its own at each.
  let linux = dockerfile.addresses
  doAssert linux.len == 2, "the Dockerfile does not name two places for Nim"
  let expected =
    linux &
    @[
      linux[0].replace("-${a}.tar.xz", "_x64.zip"),
      linux[1].replace("-${a}.tar.xz", "-windows_x64.zip"),
    ]
  doAssert ci.addresses == expected,
    "ci.yml gets Nim from " & $ci.addresses & ", the Dockerfile from " & $linux
  let
    nim = dockerfile.setting("ARG NIM_VERSION=")
    nph = dockerfile.setting("ARG NPH_VERSION=")
  doAssert nph.len > 0, "the Dockerfile has no ARG NPH_VERSION"
  doAssert "nph/releases/download/v" & nph & "/" in ci,
    "ci.yml does not use nph " & nph & ", the Dockerfile does"
  let nphSum = dockerfile.setting("ARG NPH_SHA256=")
  doAssert nphSum.len == 64 and "\"" & nphSum & "  $RUNNER_TEMP/nph.tar.gz\"" in ci,
    "ci.yml does not check nph against " & nphSum & ", the Dockerfile does"

  let there = dockerfile.installed
  for package in ci.installed:
    doAssert package in there, "CI installs " & package & ", the Dockerfile does not"

  doAssert nim in readFile(folder / "README.md"),
    "contrib/devcontainer/README.md does not name Nim " & nim
  doAssert "contrib/devcontainer/README.md" in page(root / "README.md"),
    "README.md does not link to contrib/devcontainer/README.md"
  var built = false
  for line in ci.splitLines:
    let command = line.split('#')[0]
    built = built or "docker build" in command and "contrib/devcontainer" in command
  doAssert built, "no job of ci.yml runs `docker build` on contrib/devcontainer"
  checkWorkflows(root / ".github" / "workflows")

main()
