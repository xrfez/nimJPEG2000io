## What the files that check `peekJ2k` and `outputSize` share: streams and files made around the
## worked example of T.800 J.10, a peek that checks what every one promises, and the least memory
## that is enough. `be`, `box` and the example itself are those of decoding.nim.

import std/[assertions, strutils]
import nimJPEG2000io
import decoding except file, stream

const
  SotAt* = 0o104 ## Where the SOT of `Example` starts.
  Signature* = "\x00\x00\x00\x0CjP  \x0D\x0A\x87\x0A" ## The signature box of a JP2 file.
  Unspecified* = 65535'u16 ## The association of a channel that is not told.

func siz*(
    width, height: int64, components: seq[string], tileWidth = width, rsiz = 0
): string =
  ## SOC and SIZ. A component is its three bytes: depth, spacing across and down.
  "\xFF\x4F\xFF\x51" & be(38 + 3 * components.len, 2) & be(rsiz, 2) & be(width, 4) &
    be(height, 4) & be(0, 8) & be(tileWidth, 4) & be(height, 4) & be(0, 8) &
    be(components.len, 2) & components.join

const
  Deep* = "\x1F\x01\x01" ## An unsigned component of 32 bits.
  Header* = box("ihdr", be(9, 4) & be(1, 4) & "\x00\x01\x07\x07\x00\x00")
    ## The ihdr box of a JP2 file around `Example`.
  GreyColour* = box("colr", "\x01\x00\x00" & be(17, 4))
    ## The colour box of a grey picture.
  Tile* = Example[SotAt .. ^1] ## The one tile-part of J.10, and EOC.

func stream*(start: string): string =
  ## A picture of the coding of J.10 behind another SOC and SIZ. Unlike `stream` of decoding.nim,
  ## which makes the SIZ itself.
  start & Quant & Coding & Tile

func file*(
    boxes = GreyColour, codestream = Example, brand = "jp2 ", header = Header
): string =
  ## A JP2 file. Unlike `file` of decoding.nim, whose boxes come beside a colour box, `boxes` are
  ## all that follow the image header.
  Signature & box("ftyp", brand & be(0, 4) & brand) & box("jp2h", header & boxes) &
    box("jp2c", codestream)

proc peek*(data: string, options = J2kOptions()): J2kResult =
  ## The result of a peek, held to what every peek promises.
  result = peekJ2k(data.toOpenArrayByte(0, data.high), options)
  doAssert result.written == 0, "a peek writes nothing"
  doAssert (result.status == j2UnsupportedFeature) or result.feature == j2fUnspecified

proc expect*(
    data: string, status: J2kStatus, feature = j2fUnspecified, options = J2kOptions()
): J2kResult {.discardable.} =
  ## The same for a peek that has to end with `status` and `feature`.
  result = data.peek(options)
  doAssert result.status == status and result.feature == feature,
    $result.status & " (" & $result.feature & ") instead of " & $status

proc least*(isEnough: proc(memory: int64): bool): int64 =
  ## The smallest memory that is enough.
  var short = 0'i64
  result = 1'i64 shl 28
  while result - short > 1:
    let middle = (short + result) div 2
    if isEnough(middle):
      result = middle
    else:
      short = middle

proc leastMemory*(data: string): int64 =
  ## The smallest `maxBytes` that is no limit for a peek at `data`.
  least(
    proc(memory: int64): bool =
      data.peek(J2kOptions(maxBytes: memory)).status != j2LimitReached
  )
