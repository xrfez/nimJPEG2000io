## Measures decodes of one synthetic picture against `opj_decompress`: the table "How fast" of
## the README. Linux, with OpenJPEG's programs on the path. Run from the root, with a
## directory for the files and the flags the README tells its users (`-d:danger` in the place of
## `-d:release` for the times without checks):
##
##   nim c -d:release --passC:-march=x86-64-v3 -r tools/bench.nim .scratch/bench
##
## A time is the user time of a whole program that reads the file, decodes on one thread and
## writes a PPM, the best of `Runs`; the two programs run in turn. Memory is the smallest
## `maxBytes` that the decode accepts: without the file and the caller's buffer.

import std/[assertions, math, os, osproc, random, strutils]
import nimJPEG2000io

const
  Side = 2048
  Runs = 7
  Seed = 2048
  Shapes = 60 ## Flat discs with sharp edges, over a smooth ground.
  Noise = 3 ## The largest step of the noise, up or down.
  Corner = 992 ## Where the 64 by 64 region begins, across and down.
  Views = [
    (name: "whole", ours: J2kOptions(), theirs: newSeq[string]()),
    (
      name: "64 x 64 region",
      ours: J2kOptions(region: J2kRect(x: Corner, y: Corner, width: 64, height: 64)),
      theirs: @["-d", [Corner, Corner, Corner + 64, Corner + 64].join(",")],
    ),
    (name: "reduce 3", ours: J2kOptions(reduce: 3), theirs: @["-r", "3"]),
  ]
  Codings =
    [(name: "5/3", args: newSeq[string]()), (name: "9/7", args: @["-I", "-r", "10"])]

type
  Timeval {.importc: "struct timeval", header: "<sys/time.h>".} = object
    tv_sec, tv_usec: clong

  Rusage {.importc: "struct rusage", header: "<sys/resource.h>".} = object
    ru_utime: Timeval

var RusageChildren {.importc: "RUSAGE_CHILDREN", header: "<sys/resource.h>".}: cint

proc getrusage(
  who: cint, usage: var Rusage
): cint {.importc, header: "<sys/resource.h>".}

proc writePpm(path: string, width, height: int64, pixels: openArray[byte]) =
  let file = open(path, fmWrite)
  file.write "P6\n" & $width & " " & $height & "\n255\n"
  doAssert file.writeBytes(pixels, 0, pixels.len) == pixels.len
  file.close()

proc writePicture(path: string) =
  ## The same PPM on every run: waves of colour, discs and light noise.
  var rng = initRand(Seed)
  var pixels = newSeq[byte](Side * Side * 3)
  var discs: array[Shapes, tuple[x, y, radius: int, colour: array[3, int]]]
  for disc in discs.mitems:
    disc = (rng.rand(Side), rng.rand(Side), rng.rand(20 .. 220), [0, 0, 0])
    for c in disc.colour.mitems:
      c = rng.rand(20 .. 235)
  for y in 0 ..< Side:
    for x in 0 ..< Side:
      var colour = [
        int(128 + 90 * sin(x / 310) * cos(y / 270)),
        int(128 + 90 * sin((x + y) / 420)),
        int(128 + 90 * cos((x - 2 * y) / 530)),
      ]
      for disc in discs:
        if (x - disc.x) ^ 2 + (y - disc.y) ^ 2 < disc.radius ^ 2:
          colour = disc.colour
      for c in 0 .. 2:
        let value = colour[c] + rng.rand(-Noise .. Noise)
        pixels[(y * Side + x) * 3 + c] = byte(clamp(value, 0, 255))
  writePpm(path, Side, Side, pixels)

proc decode(file: string, options: J2kOptions): tuple[r: J2kResult, pixels: seq[byte]] =
  let data = readFile(file)
  let peek = peekJ2k(data.toOpenArrayByte(0, data.high), options)
  doAssert peek.ok, peek.describe
  result.pixels = newSeq[byte](outputSize(peek.info, options))
  result.r = decodeJ2k(data.toOpenArrayByte(0, data.high), result.pixels, options)

proc memory(file: string, options: J2kOptions): int64 =
  ## The smallest limit on memory that the decode accepts.
  let data = readFile(file)
  var
    pixels = newSeq[byte](Side * Side * 3)
    low = 1'i64
    high = DefaultMaxBytes
    limited = options
  while low < high:
    limited.maxBytes = (low + high) div 2
    if decodeJ2k(data.toOpenArrayByte(0, data.high), pixels, limited).ok:
      high = limited.maxBytes
    else:
      low = limited.maxBytes + 1
  low

proc size(file: string): string =
  ## The width and height line of a PPM, which OpenJPEG puts after a comment.
  var lines: seq[string]
  for line in file.lines:
    if not line.startsWith('#'):
      lines.add line
    if lines.len == 2:
      break
  lines[1]

proc run(program: string, args: openArray[string]) =
  let process =
    startProcess(program, args = args, options = {poUsePath, poStdErrToStdOut})
  # Not `readAll`: on Windows it ends at the first short read of a pipe.
  let (lines, code) = process.readLines()
  doAssert code == 0, program & ": " & lines.join("\n")
  process.close()

proc userSeconds(program: string, args: openArray[string]): float =
  var before, after: Rusage
  doAssert getrusage(RusageChildren, before) == 0
  run(program, args)
  doAssert getrusage(RusageChildren, after) == 0
  float(after.ru_utime.tv_sec - before.ru_utime.tv_sec) +
    float(after.ru_utime.tv_usec - before.ru_utime.tv_usec) / 1e6

proc measure(dir: string) =
  createDir(dir)
  let source = dir / "source.ppm"
  writePicture(source)
  for coding in Codings:
    let file = dir / coding.name.replace("/", "") & ".j2k"
    run("opj_compress", @["-i", source, "-o", file] & coding.args)
    echo coding.name, ": ", getFileSize(file), " bytes"
    for i, view in Views:
      let
        ours = dir / "ours.ppm"
        theirs = dir / "theirs.ppm"
      var best = [Inf, Inf]
      for _ in 1 .. Runs:
        best[0] = min(best[0], userSeconds(getAppFilename(), [file, $i, ours]))
        let args = @["-threads", "1", "-i", file, "-o", theirs] & view.theirs
        best[1] = min(best[1], userSeconds("opj_decompress", args))
      doAssert size(ours) == size(theirs), "not the same size of picture"
      echo "  ",
        view.name,
        ": this library ",
        formatFloat(best[0] * 1000, ffDecimal, 1),
        " ms, opj_decompress ",
        formatFloat(best[1] * 1000, ffDecimal, 1),
        " ms, memory ",
        formatFloat(memory(file, view.ours).float / 1e6, ffDecimal, 1),
        " MB"

proc main() =
  if paramCount() == 3: # A measured child: file, view, output.
    let (r, pixels) = decode(paramStr(1), Views[parseInt(paramStr(2))].ours)
    doAssert r.ok and r.written == pixels.len, r.describe
    writePpm(paramStr(3), r.info.output.width, r.info.output.height, pixels)
  elif paramCount() == 1:
    measure(paramStr(1))
  else:
    quit "usage: bench <directory>"

main()
