## Guard test: contrib/devcontainer, the container for people who use this repository, keeps up with
## CI. It fails when the Dockerfile's Nim (version, addresses, checksums) or nph differs from ci.yml's, when CI installs a system
## package the Dockerfile lacks (a line of ci.yml that ends in `# container: not needed` is left out:
## a job the container does not do), or when a README no longer names what is there. CI's job
## `container` proves that the image builds and that the suite passes in it.
## Seen to fail with: another Nim version in the Dockerfile, a system package in ci.yml that the
## Dockerfile lacks, the folder's name gone from README.md, one digit changed in either file in
## NIM_VERSION, NIM_NIGHTLY or a Linux checksum, or in one of the two addresses, and one digit added
## to any checksum.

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

proc addresses(text: string): seq[string] =
  ## The quoted addresses `text` gets a Linux archive of Nim from, in their order.
  result = @[]
  for part in text.split('"'):
    if part.startsWith("https://") and "/nim-${NIM_VERSION}-${a}." in part:
      result.add part

proc wrongSize(text: string): seq[string] =
  ## The lines of `text` that set a `NIM_..SHA256..` value which is not 64 hexadecimal digits.
  result = @[]
  for line in text.splitLines:
    let words = line.strip.multiReplace(("ARG ", ""), (": ", "=")).split('=')
    if words[0].startsWith("NIM_") and "SHA256" in words[0] and words.len == 2:
      if words[1].len != 64 or not words[1].allCharsInSet(HexDigits):
        result.add line.strip

proc main() =
  let root = currentSourcePath().parentDir.parentDir
  let folder = root / "contrib" / "devcontainer"
  let dockerfile = page(folder / "Dockerfile")
  let ci = page(root / ".github" / "workflows" / "ci.yml")

  for text in [dockerfile, ci]:
    doAssert text.wrongSize.len == 0, "not a SHA-256: " & text.wrongSize.join(", ")
  for name in [
    "NIM_VERSION", "NIM_NIGHTLY", "NIM_ORG_TAR_SHA256_LINUX_X64", "NIM_SHA256_LINUX_X64"
  ]:
    let
      here = dockerfile.setting("ARG " & name & "=")
      used = ci.setting("  " & name & ": ")
    doAssert here.len > 0, "the Dockerfile has no ARG " & name
    doAssert used == here, name & ": ci.yml has " & used & ", the Dockerfile " & here
  doAssert dockerfile.addresses.len == 2,
    "the Dockerfile does not name two places for Nim"
  doAssert ci.addresses == dockerfile.addresses,
    "ci.yml gets Nim from " & $ci.addresses & ", the Dockerfile from " &
      $dockerfile.addresses
  let
    nim = dockerfile.setting("ARG NIM_VERSION=")
    nph = dockerfile.setting("ARG NPH_VERSION=")
  doAssert nph.len > 0, "the Dockerfile has no ARG NPH_VERSION"
  doAssert "nph/releases/download/v" & nph & "/" in ci,
    "ci.yml does not use nph " & nph & ", the Dockerfile does"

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

main()
