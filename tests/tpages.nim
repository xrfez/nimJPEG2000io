## Guard test: the pages people and coding agents read (README.md and docs/) are true. It fails when
## a link leads nowhere (a file or a heading), when a page cannot be reached from docs/index.md, when README.md grows past
## `ReadmeLines` or does not lead to docs/index.md, when docs/api.md is not what `nim apidoc` writes,
## when a status of `J2kStatus` has no row in docs/limits.md, when a module of src/ has not exactly one entry in
## docs/architecture.md, when an entry there names a .nim file that is not a module of src/, and when
## an example does not compile and run. The palette example fails when indexed.jp2 is missing.
## Seen to fail with: a link in docs/index.md to a page that is not there, a wrong status in a doAssert of
## docs/guide/untrusted.md, the row of `j2Stopped` taken out of docs/limits.md, in
## docs/architecture.md a second entry for coding.nim and none for tile.nim, and an entry for gone.nim.
## The standalone checks failed with the programs absent, an unlinked file in examples/,
## and each command-line or read-failure check removed in turn.
## The lines of identify.nim and untrusted.nim failed with: `maxSamples` removed or at 1_000_000,
## the loop over `gaps` gone, the `incomplete` test always false or true, and in identify.nim
## the info printed always or only when `ok`, and the `describe` taken out.
## The bad-file checks failed without each zero-byte check, and the occupied thumbnail path failed
## without the write-error handler.
##
## Examples: each `nim` code block of a page is a module of its own, so it must hold every import it needs, as a
## reader copies it. One program imports them all and runs in a folder with the example pictures.
## A block that is not a whole example has a second word after
## `nim`: "```nim fragment".

import std/[os, osproc, sets, strutils, tables]
from std/unicode import Rune, `$`, `==`, isAlpha, runes, size, toLower
import nimJPEG2000io
import ../tools/apidoc

const
  ReadmeLines = 150
  Photo = "photo.jp2" ## The file the examples read.
  Fixture = "tests/fixtures/rgb53.jp2"
  Indexed = "indexed.jp2" ## The file the palette example reads.
  IndexedFixture = "tests/fixtures/pal53rgb.jp2"
  Profiled = "profiled.jp2" ## The file the profile example reads.
  ProfiledFixture = "tests/fuzz/seeds/fcalls/grey53profile.jp2"

type Place = enum
  text ## an ordinary line
  fence ## the line that opens or closes a code block
  code ## a line of a block that is no whole Nim example
  example ## a line of a whole Nim example

iterator places(page: string): (Place, string) =
  ## Each line of `page` with where it stands. A block opens with three or more backticks or
  ## tildes and closes with at least as many of the same; its first word is the language.
  var open = ""
  var inside = text
  for line in readFile(page).splitLines:
    let bare = line.strip
    var mark = ""
    if bare.startsWith("```") or bare.startsWith("~~~"):
      mark =
        bare[0].repeat(bare.len - bare.strip(trailing = false, chars = {bare[0]}).len)
    let info = bare[mark.len .. ^1].splitWhitespace
    if open.len == 0 and mark.len > 0:
      open = mark
      inside = if info.len == 1 and info[0].toLowerAscii == "nim": example else: code
      yield (fence, line)
    elif open.len > 0 and mark.startsWith(open) and info.len == 0:
      open = ""
      yield (fence, line)
    elif open.len > 0:
      yield (inside, line)
    else:
      yield (text, line)

proc links(page: string): seq[string] =
  ## Where the Markdown links of `page` lead, headings included, code blocks left out.
  for place, line in page.places:
    if place != text:
      continue
    var at = line.find("](")
    while at >= 0:
      let stop = line.find(')', at)
      if stop < 0:
        break
      let target = line[at + 2 ..< stop]
      if target.len > 0 and ":" notin target:
        result.add target
      at = line.find("](", stop)

proc headings(page: string): HashSet[string] =
  ## The names a repository page gives the headings of `page`: small letters, "-" for a space,
  ## other marks left out; the second of the same name ends in "-1".
  var seen: CountTable[string]
  for place, line in page.places:
    let title = line.strip(trailing = false, chars = {'#'})
    if place != text or title.len == line.len or not title.startsWith(" "):
      continue
    var name = ""
    for letter in title.strip.runes:
      if letter == Rune(' '):
        name.add '-'
      elif letter.isAlpha or letter.size > 1 or char(letter) in Digits + {'-', '_'}:
        name.add $letter.toLower
    result.incl(
      if seen[name] == 0:
        name
      else:
        name & "-" & $seen[name]
    )
    seen.inc name

proc examples(page: string): seq[string] =
  ## The page's whole examples, each as it stands there.
  var before = text
  for place, line in page.places:
    if place == example:
      if before != example:
        result.add ""
      result[^1].add line & "\n"
    before = place

proc checkModules(root: string) =
  ## Each module of src/ has one entry in docs/architecture.md: a line that begins with its name.
  ## Each entry there that names a .nim file names a module of src/.
  let source = root / "src"
  let page = readFile(root / "docs" / "architecture.md")
  var modules: HashSet[string]
  for file in walkDirRec(source):
    if file.endsWith(".nim"):
      # The page names the entry module by its path and the others by their file.
      let name =
        if file.parentDir == source:
          "src/" & file.extractFilename
        else:
          file.extractFilename
      modules.incl name
      let entries = page.count("\n- `" & name & "`")
      doAssert entries == 1,
        "docs/architecture.md has " & $entries & " entries for " & name & ", not one"
  for line in page.splitLines:
    let parts = line.split('`')
    if line.startsWith("- `") and parts.len > 2 and parts[1].endsWith(".nim"):
      doAssert parts[1] in modules,
        "docs/architecture.md has an entry for " & parts[1] &
          ", which is not a module of src/"

proc checkRun(exe, work: string, args: seq[string], expected: string, status = 0) =
  var (output, code) = execCmdEx(quoteShellCommand(@[exe] & args), workingDir = work)
  output.stripLineEnd()
  doAssert code == status and output == expected,
    exe.extractFilename & " " & args.join(" ") & " expected exit " & $status & " and " &
      expected & ", got exit " & $code & " and " & output

proc checkUntrusted(exe, work, cut, tiled, large, overLimit: string) =
  ## What examples/untrusted.nim says of pictures within and beyond the size limit,
  ## of one with its end lost, and of one that was shortened on purpose.
  checkRun(exe, work, @[large], "The operation succeeded. 1080000 RGB bytes.")
  checkRun(exe, work, @[overLimit], "The image exceeds a decoding limit.", 1)
  let short = work / "short.j2k"
  checkRun(
    exe,
    work,
    @[cut],
    "The file is cut short. 7869 RGB bytes.\nmissing: 29 x 19 pixels at 32, 24",
  )
  # The codestream alone, half of the last tile's data gone: its length (Psot, 6 bytes into
  # the SOT segment) is set to 0, "to the end", and the end marker put back.
  let
    stream = tiled.substr(tiled.find("\xff\x4f\xff\x51"))
    last = stream.rfind("\xff\x90")
    data = stream.find("\xff\x93", last) + 2
  var shortened =
    stream.substr(0, data + (stream.len - 2 - data) div 2 - 1) & "\xff\xd9"
  for i in last + 6 .. last + 9:
    shortened[i] = '\0'
  writeFile(short, shortened)
  checkRun(
    exe,
    work,
    @[short],
    "The operation succeeded. 7869 RGB bytes.\nSome parts of the picture have less detail.",
  )

proc checkBadInputs(exe, work, name: string) =
  let missing =
    if name == "memory":
      "Cannot read missing.jp2"
    else:
      "The image data could not be read."
  checkRun(exe, work, @["missing.jp2"], missing, 1)
  checkRun(exe, work, @["text.jp2"], "This is not a JPEG 2000 image.", 1)
  checkRun(exe, work, @["empty.jp2"], "The file is cut short.", 1)

proc checkThumbnail(exe, work, preview: string) =
  let ppm = work / "thumbnail.ppm"
  doAssert readFile(ppm) == "P6\n256 128\n255\n" & "\x20\x60\xa0".repeat(256 * 128),
    "thumbnail.ppm differs from the expected RGB preview"
  removeFile(ppm)
  createDir(ppm)
  checkRun(exe, work, @[preview], "Cannot write thumbnail.ppm", 1)

proc checkPrograms(root, scratch: string, paths: seq[string], linked: HashSet[string]) =
  type Program = object
    name, fixture, line, partial: string

  const
    Preview = "tests/exampledata/example-preview.jp2"
    Large = "tests/exampledata/example-large.jp2"
    OverLimit = "tests/exampledata/example-over-limit.jp2"
    Tiled = "tests/fixtures/rgb53tiles.jp2"
    Pixels = "61 x 43, 7869 RGB bytes. The operation succeeded."
    PartialPixels = "61 x 43, 7869 RGB bytes. The file is cut short."
    Programs = [
      Program(name: "pixels", fixture: Fixture, line: Pixels, partial: PartialPixels),
      Program(
        name: "thumbnail",
        fixture: Preview,
        line: "256 x 128 written to thumbnail.ppm. The operation succeeded.",
      ),
      Program(
        name: "region",
        fixture: Preview,
        line: "24 x 16, 1152 RGB bytes. The operation succeeded.",
        partial: "24 x 16, 1152 RGB bytes. The file is cut short.",
      ),
      Program(
        name: "identify",
        fixture: Fixture,
        line: "JP2, 61 x 43 pixels, 3 channels of 8 bits, sRGB",
      ),
      Program(name: "memory", fixture: Fixture, line: Pixels, partial: PartialPixels),
      Program(
        name: "untrusted",
        fixture: Fixture,
        line: "The operation succeeded. 7869 RGB bytes.",
      ),
    ]
  for file in walkDirRec(root / "examples"):
    doAssert file in linked, file.relativePath(root) & " has no link from a page"
  let
    work = scratch / "run"
    partial = work / "partial.jp2"
    tiled = readFile(root / Tiled)
    compiler =
      @[getCurrentCompilerExe(), "c", "--hints:off", "--warnings:off"] & paths &
      parseCmdLine(getEnv("NIM_TEST_FLAGS"))
  # Drop the last tile at its SOT marker and leave the JP2 box length as written.
  writeFile(partial, tiled.substr(0, tiled.rfind("\xff\x90") - 1))
  writeFile(work / "text.jp2", "This is a text file.\n")
  writeFile(work / "empty.jp2", "")
  writeFile(work / "thumbnail.ppm", "An older preview.")
  for program in Programs:
    let
      name = program.name
      file = root / "examples" / (name & ".nim")
      source = scratch / (name & " source") / file.extractFilename
      exe = scratch / addFileExt(name, ExeExt)
    createDir(source.parentDir)
    copyFile(file, source)
    let (output, code) = execCmdEx(
      quoteShellCommand(
        compiler & @["--nimcache:" & scratch / "program-cache", "--out:" & exe, source]
      ),
      workingDir = source.parentDir,
    )
    doAssert code == 0, file.relativePath(root) & " does not build:\n" & output
    checkRun(exe, work, @[root / program.fixture], program.line)
    checkRun(exe, work, @[], "Usage: " & name & " FILE", 1)
    checkBadInputs(exe, work, name)
    if program.partial.len > 0:
      checkRun(exe, work, @[partial], program.partial)
    if name == "thumbnail":
      checkThumbnail(exe, work, root / Preview)
    if name == "identify":
      # Cut after the size and colour, before the picture's own headers.
      let cut = work / "cut.jp2"
      writeFile(cut, readFile(root / Fixture).substr(0, 79))
      checkRun(
        exe,
        work,
        @[cut],
        "JP2, 61 x 43 pixels, unknown channels, sRGB\nThe file is cut short.",
        1,
      )
    if name == "untrusted":
      checkUntrusted(exe, work, partial, tiled, root / Large, root / OverLimit)

proc main*() =
  let root = currentSourcePath().parentDir.parentDir
  let index = root / "docs" / "index.md"
  var pages = @[root / "README.md"]
  for page in walkDirRec(root / "docs"):
    if page.endsWith(".md"):
      pages.add page

  var linked: HashSet[string]
  for page in pages:
    for link in page.links:
      let parts = link.split('#')
      let target =
        if parts[0].len == 0:
          page
        else:
          page.parentDir / parts[0]
      doAssert fileExists(target) or dirExists(target),
        page.relativePath(root) & " links to " & link & ", which is not there"
      linked.incl normalizedPath(target)
      if parts.len == 2 and target.endsWith(".md"):
        doAssert parts[1] in target.headings,
          page.relativePath(root) & " links to " & link & ", a heading that is not there"

  var reached = [index].toHashSet
  var next = @[index]
  while next.len > 0:
    let page = next.pop
    for link in page.links:
      let target = normalizedPath(page.parentDir / link.split('#')[0])
      if target.endsWith(".md") and fileExists(target) and
          not reached.containsOrIncl(target):
        next.add target
  for page in pages[1 .. ^1]:
    doAssert page in reached,
      page.relativePath(root) & " cannot be reached from docs/index.md"

  let readme = readFile(root / "README.md")
  # The line end that closes the last line opens no other.
  doAssert readme.countLines - ord(readme.endsWith('\n')) <= ReadmeLines,
    "README.md has over " & $ReadmeLines & " lines: move detail to docs/"
  doAssert "docs/index.md" in readme, "README.md does not lead to docs/index.md"

  let limits = readFile(root / "docs" / "limits.md")
  for status in J2kStatus:
    doAssert "\n| `" & $status & "` |" in limits,
      "docs/limits.md has no row for " & $status

  checkModules(root)

  when not defined(windows): # the compiler words some effects by platform
    doAssert readFile(root / "docs" / "api.md") == apiText(root),
      "docs/api.md is out of date: run `nim apidoc`"

  # The dependencies, as nim.cfg gives them.
  var paths = @["--path:" & root / "src"]
  for line in lines(root / "nim.cfg"):
    if line.startsWith("--path:"):
      paths.add "--path:" & root / line["--path:".len .. ^1].strip(chars = {'"', ' '})

  let scratch = getTempDir() / "nimJPEG2000io-pages-" & $getCurrentProcessId()
  createDir(scratch / "run")
  defer:
    removeDir(scratch)
  copyFile(root / Fixture, scratch / "run" / Photo)
  copyFile(root / IndexedFixture, scratch / "run" / Indexed)
  copyFile(root / ProfiledFixture, scratch / "run" / Profiled)
  checkPrograms(root, scratch, paths, linked)
  for i, page in pages:
    var program = ""
    for k, code in page.examples:
      # An imported module is not the main one: such a block would be skipped, and its faults with it.
      doAssert "isMainModule" notin code,
        page.relativePath(root) & ", example " & $(k + 1) &
          ": leave `when isMainModule` out, its body would not be tried"
      # The number says which one the compiler means.
      let name = "page" & $i & "example" & $(k + 1)
      writeFile(scratch / name & ".nim", code)
      program.add "import " & name & "\n"
    if program.len == 0:
      continue
    let file = scratch / "page" & $i & ".nim"
    writeFile(file, program)
    let (output, code) = execCmdEx(
      quoteShellCommand(
        @[getCurrentCompilerExe(), "r", "--hints:off", "--warnings:off"] & paths &
          @["--nimcache:" & scratch / "cache" & $i, file]
      ),
      workingDir = scratch / "run",
    )
    doAssert code == 0,
      "the examples of " & page.relativePath(root) & " fail:\n" & output
  doAssert examples(root / "README.md").len > 0, "README.md has no example"

when isMainModule:
  main()
