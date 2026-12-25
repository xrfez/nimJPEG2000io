## Checks the pictures that `decodeJ2k` gives: the worked example of T.800 J.10, every reference
## picture, regions, and components with settings of their own. What an early end leaves behind is
## in tdecodeends.nim.
## Without the call it does not compile. Seen to fail with each of these taken out alone: the place
## of a band, the style and the depth of the block's own component, and the refusal of a decode
## that a peek refuses. With the refusal of spaced components put back into `pixels.refusal`,
## `referencePictures` counts 82 pictures decoded instead of 103.

import std/[assertions, random, sequtils, strutils]
import nimJPEG2000io
import decoding, refpics

proc workedExample() =
  # T.800 J.10.5.
  const Samples = @[101'u8, 103, 104, 105, 96, 97, 96, 102, 109]
  for data in [Example, file(Example)]:
    let got = data.toBytes.decode
    doAssert got.r.ok and got.r.written == 9, got.r.describe
    doAssert got.pixels == Samples, $got.pixels

func isSpaced(r: Reference): bool =
  r.layout.anyIt(it.dx != 1 or it.dy != 1)

proc referencePictures() =
  ## Every line of the manifest: the samples, or the refusal of a peek and nothing written. Of a
  ## picture with spaced channels, the samples at their own pixels, which every other pixel
  ## repeats.
  var decoded, refused, spaced = 0
  var decoder: J2kDecoder
  for r in references():
    let
      options = J2kOptions(reduce: r.reduction)
      data = r.fileBytes
      peek = peekJ2k(data, options)
      got = decoder.decode(data, options)
    if peek.ok:
      doAssert got.r.ok, r.file & ": " & got.r.describe
      var samples: seq[byte]
      if r.isSpaced:
        doAssert got.repeatsItsSamples, r.file & " at " & $r.reduction
        samples = got.storedSamples(r.bits)
        inc spaced
      else:
        samples = got.inBits(r.bits)
      let verdict = sameSamples(samples, r)
      doAssert verdict.same, verdict.why
      inc decoded
    else:
      doAssert got.r == peek and got.pixels.len == 0, r.file
      inc refused
  doAssert decoded == 103, $decoded
  doAssert refused == 64, $refused
  doAssert spaced == 21, $spaced

proc jpxFiles() =
  ## The headers of the first codestream and layer, wherever they stand, change no sample.
  let plain = Example.toBytes.decode
  for i, data in ownHeaders(Example):
    let got = data.toBytes.decode
    doAssert got.r.ok and got.r.info.wrapper == j2wJpx, $i & ": " & got.r.describe
    doAssert got.r.info.colourSpaces[0].kind == j2cGrey
    doAssert got.pixels == plain.pixels, $i

proc cropped(whole, part: Decoded): seq[byte] =
  ## The pixels of `whole` where `part` lies.
  let
    outer = whole.r.info.output
    inner = part.r.info.output
    stride = whole.r.info.pixelStride
  for y in inner.y ..< inner.y + inner.height:
    let first = ((y - outer.y) * outer.width + inner.x - outer.x) * stride
    result.add whole.pixels[int(first) ..< int(first + inner.width * stride)]

proc regionsOf(width, height: int64, rng: var Rand): seq[J2kRect] =
  ## Twenty regions: odd corners, single samples, whole rows and columns, and any others.
  template within(size: int64): int64 =
    rng.rand(size - 1)

  result = @[
    J2kRect(width: 1, height: 1),
    J2kRect(x: width - 1, y: height - 1, width: 1, height: 1),
    J2kRect(x: width div 2, y: height div 2, width: 1, height: 1),
    J2kRect(y: height div 2, width: width, height: 1),
    J2kRect(x: width div 2, width: 1, height: height),
    J2kRect(x: min(1, width - 1), y: min(1, height - 1), width: width, height: height),
    J2kRect(x: min(3, width - 1), y: min(5, height - 1), width: 7, height: 9),
  ]
  while result.len < 20:
    result.add J2kRect(
      x: within(width),
      y: within(height),
      width: 1 + within(width),
      height: 1 + within(height),
    )

proc regions() =
  var
    rng = initRand(5)
    decoder: J2kDecoder
    compared, empty = 0
  for r in references():
    if r.reduction == 0:
      let
        data = r.fileBytes
        info = peekJ2k(data).info
      if peekJ2k(data).ok:
        for reduce in 0 .. min(1, int(info.mainLevels)):
          let whole = decoder.decode(data, J2kOptions(reduce: reduce))
          for region in regionsOf(info.image.width, info.image.height, rng):
            let part = decoder.decode(data, J2kOptions(reduce: reduce, region: region))
            doAssert part.r.ok
            doAssert part.pixels == whole.cropped(part),
              r.file & " at " & $reduce & ": " & $region
            inc compared
            if part.pixels.len == 0:
              inc empty
  doAssert compared == 2800, $compared
  doAssert empty in 1 .. compared div 10, $empty

proc spacedRegions() =
  ## A part of a picture with spaced channels is the same crop of the whole at every reduction,
  ## also where it starts or ends between two samples, or between two pixels. Spacings of 2 at
  ## a reduction of up to 2 repeat after 8 points, so the parts start and end at every point of
  ## the first and last 9 rows and columns: to the end, 3 by 2 points, and from the origin.
  const Reach = 9
  var
    decoder: J2kDecoder
    compared, empty = 0
  for r in references():
    if r.reduction == 0 and r.isSpaced:
      let data = r.fileBytes
      for reduce in 0 .. 2:
        let whole = decoder.decode(data, J2kOptions(reduce: reduce))
        doAssert whole.r.ok, r.file & ": " & whole.r.describe
        for y in 0 ..< Reach:
          for x in 0 ..< Reach:
            for region in [
              J2kRect(x: x, y: y, width: r.width - x, height: r.height - y),
              J2kRect(x: x, y: y, width: 3, height: 2),
              J2kRect(width: r.width - x, height: r.height - y),
            ]:
              let part =
                decoder.decode(data, J2kOptions(reduce: reduce, region: region))
              doAssert part.r.ok and part.pixels == whole.cropped(part),
                r.file & " at " & $reduce & ": " & $region
              inc compared
              if part.pixels.len == 0:
                inc empty
  doAssert compared == 7 * 3 * 3 * Reach * Reach, $compared
  doAssert empty > 0, "No region between two pixels"

proc interleaved(parts: openArray[Decoded]): seq[byte] =
  for row in 0 ..< 9:
    for part in parts:
      let size = part.pixels.len div 9
      result.add part.pixels[row * size ..< (row + 1) * size]

proc ownSettings() =
  ## Components with other depths, guard bits and levels in one picture are what each of them is
  ## in a picture of its own.
  const
    Signed12 = "\x8B\x01\x01"
    MoreGuard = "\x60\x40\x48\x48\x50" # Three guard bits, so other bit-planes.
    NoLevel = "\x00\x04\x04\x00\x01"
  let
    plain = Example.toBytes.decode
    deep = stream([Signed12], LowPacket & HighPacket).toBytes.decode
    guarded = stream(
      [Grey8], LowPacket & HighPacket, "\xFF\x5C\x00\x07" & MoreGuard & Coding
    ).toBytes.decode
    flat = stream([Grey8], LowPacket, Quant & Coding[0 .. 8] & NoLevel).toBytes.decode
  doAssert plain.pixels != guarded.pixels and plain.pixels != flat.pixels
  doAssert deep.pixels[0 .. 1] == @[0xE5'u8, 0xFF], "101 - 128, without a level shift"
  let
    qcc = "\xFF\x5D\x00\x08\x02" & MoreGuard
    coc = "\xFF\x53\x00\x09\x03\x00" & NoLevel
    all = stream(
      [Grey8, Signed12, Grey8, Grey8],
      repeat(LowPacket, 4) & repeat(HighPacket, 3),
      Quant & Coding & qcc & coc,
    ).toBytes.decode
  doAssert all.r.ok and all.r.info.pixelStride == 5
  doAssert all.pixels == interleaved([plain, deep, guarded, flat])
  # The step of the 9/7 wavelet goes by the depth of the component (T.800 E-3).
  const Lossy =
    "\xFF\x5C\x00\x0B\x42" & "\x48\x00\x48\x00\x48\x00\x48\x00" & Coding[0 ..< 13] & "\0"
  let
    shallow = stream([Grey8], LowPacket & HighPacket, Lossy).toBytes.decode
    deeper = stream([Signed12], LowPacket & HighPacket, Lossy).toBytes.decode
    both = stream(
      [Grey8, Signed12], repeat(LowPacket, 2) & repeat(HighPacket, 2), Lossy
    ).toBytes.decode
  doAssert both.r.ok and both.pixels == interleaved([shallow, deeper])

proc withoutWrapper() =
  ## Two and four channels: in the bare codestream nothing says that one is opacity.
  for name in ["greyalpha53.jp2", "rgba53.jp2"]:
    let data = fixture(name)
    var text = newString(data.len)
    for i, value in data:
      text[i] = char(value)
    let got = decode(data.toOpenArray(text.find("jp2c") + 4, data.high))
    let verdict = sameSamples(got.pixels, reference(name, 0))
    doAssert verdict.same, verdict.why

proc unlikeWavelets() =
  ## Refused by name, and by the peek as well, which `decode` compares.
  let
    coc = "\xFF\x53\x00\x09\x01\x00\x01\x04\x04\x00\x00"
    qcc = "\xFF\x5D\x00\x0C\x01\x42" & repeat("\x48\x00", 4)
    packets = repeat(LowPacket, 2) & repeat(HighPacket, 2)
    got = stream([Grey8, Grey8], packets, Quant & Coding & coc & qcc).toBytes.decode
  doAssert got.r.feature == j2fCoc and got.r.written == 0, got.r.describe

proc main*() =
  workedExample()
  referencePictures()
  jpxFiles()
  regions()
  spacedRegions()
  ownSettings()
  withoutWrapper()
  unlikeWavelets()

when isMainModule:
  main()
