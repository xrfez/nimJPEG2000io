## Writes docs/api.md: every symbol `import nimJPEG2000io` brings in, with its signature and its doc comment,
## as plain text for an editor, a repository page or a coding agent. The source is the doc comments:
## change those, then run `nim apidoc`. tests/tpages.nim fails when the page is out of date.
##
##   nim apidoc          # or: nim r tools/apidoc.nim
##
## What is public is read from the `export` statements of src/nimJPEG2000io.nim: whole modules, modules
## with `except`, and single symbols.
##
## The comments stand on the page as they are written: Markdown, tables too; RST marks (`.. note::`)
## stay marks. A name without a doc comment is told when the page is written.

import std/[algorithm, json, os, osproc, sequtils, strutils, tables]

const Main = "nimJPEG2000io"

type Exported = object
  modules: OrderedTable[string, seq[string]]
    ## path below src/ → the names it leaves out
  symbols: seq[(string, string)] ## the module's path, "" when not said, and the name

proc statements(source, keyword: string): seq[string] =
  ## Each top-level `keyword` statement of `source` on one line, without the keyword.
  var open = false
  for raw in source.splitLines:
    let line = raw.split('#')[0]
    if line == keyword or line.startsWith(keyword & " "):
      result.add line[keyword.len .. ^1].strip
      open = true
    elif open and line.startsWith(" ") and line.strip.len > 0:
      result[^1].add " " & line.strip
    elif line.strip.len > 0:
      open = false

proc imported(source: string): Table[string, string] =
  ## Each module `source` imports, by the name it has there: `import a/[b, c as d]` gives
  ## b → a/b and d → a/c.
  for text in source.statements("import"):
    var folder = ""
    for part in text.replace("[", "[,").split(','):
      let item = part.strip
      if item.endsWith("["):
        folder = item[0 .. ^2]
        continue
      let words = item.strip(chars = {']', ' '}).split(" as ")
      if words[0].len > 0:
        let path = (folder & words[0].strip).replace(" ", "").replace("./", "")
        result[words[^1].strip.split('/')[^1]] = path
      if item.endsWith("]"):
        folder = ""

proc exported(source: string): Exported =
  let modules = source.imported
  for text in source.statements("export"):
    let halves = text.split(" except ")
    let left =
      if halves.len == 2:
        halves[1].split(',').mapIt(it.strip)
      else:
        @[]
    for name in halves[0].split(','):
      let parts = name.strip.split('.', maxsplit = 1)
      let last = parts[^1].strip(chars = {'`'})
      if parts.len == 2:
        result.symbols.add (modules.getOrDefault(parts[0].strip), last)
      elif last in modules:
        result.modules[modules[last]] = left
      else:
        result.symbols.add ("", last)

proc signature(entry: JsonNode): (string, string) =
  ## The declaration without the compiler's notes on effects, and what it raises, in words.
  var code = entry["code"].getStr.strip
  if entry["type"].getStr notin ["skType", "skConst", "skVar", "skLet"]:
    let pragma = code.rfind("{.")
    if pragma > 0:
      let effects = code[pragma .. ^1].splitWhitespace.join(" ")
      let at = effects.find("raises: [")
      if at >= 0:
        let what = effects[at + "raises: [".len .. ^1].split(']')[0]
        result[1] =
          if what.len == 0:
            "Raises nothing."
          else:
            "Raises: " & what & "."
      code = code[0 ..< pragma].strip
  result[0] = code

proc commentInSource(source: seq[string], first: int): string =
  ## The doc comment below the declaration that begins at line `first`. `nim jsondoc` (2.4.4) has none
  ## for a routine that returns `lent` or `var` and whose body is one expression. It stops at the next
  ## declaration: that one's comment is not this one's.
  const others = [
    "proc", "func", "method", "iterator", "converter", "template", "macro", "type",
    "const", "let", "var", "when", "import", "export",
  ]
  for i in first - 1 ..< source.high:
    let line = source[i].strip
    if line.len == 0 or i >= first and line.split({' ', '('})[0] in others:
      return
    if line.endsWith("="):
      for next in source[i + 1 .. ^1]:
        let text = next.strip
        if text.len == 0 and result.len == 0:
          continue
        if not text.startsWith("##") or text.startsWith("##["):
          break
        result.add text[(if text.startsWith("## "): 3 else: 2) .. ^1] & "\n"
      return result.strip

proc section(title: string, entries: seq[JsonNode], source: seq[string]): string =
  if entries.len == 0:
    return
  result = "\n## " & title & "\n"
  for entry in entries:
    let (code, raises) = entry.signature
    result.add "\n### `" & entry["name"].getStr.strip(chars = {'`'}) &
      "`\n\n```nim fragment\n" & code & "\n```\n"
    var description = entry{"description"}.getStr.strip
    if description.len == 0 and entry["type"].getStr notin ["skType", "skConst"]:
      description = source.commentInSource(entry["line"].getInt)
    if description.len > 0:
      result.add "\n" & description & "\n"
    if raises.len > 0:
      result.add "\n" & raises & "\n"

proc apiText*(root: string): string =
  ## The text of docs/api.md for the project at `root`.
  let main = root / "src" / Main.addFileExt("nim")
  let source = readFile(main)
  let public = source.exported
  let imports = toSeq(source.imported.values)
  let scratch = getTempDir() / Main & "-apidoc-" & $getCurrentProcessId()
  defer:
    removeDir(scratch)
  let (output, code) = execCmdEx(
    quoteShellCommand(
      [
        getCurrentCompilerExe(),
        "jsondoc",
        "--raw", # the comments as they are written, no HTML; Nim 2.2.0 does not know it
        "--project",
        "--docCmd:skip",
        "--hints:off",
        "--warnings:off",
        "--nimcache:" & scratch / "cache",
        "--outdir:" & scratch / "json",
        main,
      ]
    ),
    workingDir = root,
  )
  doAssert code == 0, "nim jsondoc failed:\n" & output

  result =
    "# " & Main & ": the API\n\nEverything `import " & Main &
    "` gives you. Written by `nim apidoc` from the doc comments in `src/`: change those, not this page.\n" &
    "For tasks and examples start at [index.md](index.md).\n"
  # A symbol exported by its name alone comes from a module the main one imports itself, when one of
  # them has it: an internal module may use the same name.
  proc has(path, name: string): bool =
    let file = scratch / "json" / path.addFileExt("json")
    fileExists(file) and
      parseFile(file){"entries"}.getElems.anyIt(
        it["name"].getStr.strip(chars = {'`'}) == name
      )

  proc single(title, name: string): bool =
    if (title, name) in public.symbols:
      return true
    ("", name) in public.symbols and
      (title in imports or not imports.anyIt(it.has(name)))

  var sections: Table[string, string]
  for path in walkDirRec(scratch / "json"):
    if not path.endsWith(".json") or path.extractFilename == "theindex.json":
      continue
    let title =
      path.relativePath(scratch / "json").changeFileExt("").replace(DirSep, '/')
    var chosen: seq[JsonNode]
    for entry in parseFile(path){"entries"}.getElems:
      let name = entry["name"].getStr.strip(chars = {'`'})
      let whole = title in public.modules and name notin public.modules[title]
      if title == Main or whole or title notin public.modules and single(title, name):
        chosen.add entry
    let file = root / "src" / title.addFileExt("nim")
    let source =
      if chosen.len > 0 and fileExists(file):
        readFile(file).splitLines
      else:
        @[]
    sections[title] = section(title, chosen, source)
  var titles = toSeq(sections.keys)
  titles.sort
  for title in titles:
    result.add sections[title]

proc withoutComment(page: string): seq[string] =
  ## The names on `page` that have a declaration and nothing said about them, there or in it.
  for part in page.split("\n### ")[1 .. ^1]:
    if "## " in part.split("\n```\n", maxsplit = 1)[0]:
      continue
    let said = part.split("\n```\n", maxsplit = 1)[^1].split("\n## ")[0].strip
    if said.len == 0 or said.startsWith("Raises") and '\n' notin said:
      result.add part.splitLines[0]

when isMainModule:
  let root = currentSourcePath().parentDir.parentDir
  createDir(root / "docs")
  let page = apiText(root)
  writeFile(root / "docs" / "api.md", page)
  echo "docs/api.md written"
  let bare = page.withoutComment
  if bare.len > 0:
    echo "without a doc comment: ", bare.join(", ")
