## Checks regions of interest (RGN, Maxshift, T.800 Annex H) from the packets to the samples, on
## codestreams of one code-block that are written here: the empty bit-planes and the passes that a
## block can have with a shift, in every style of codeword segments and in several layers, and the
## samples of blocks with a region and a background beside it. What the passes do with a shift is
## checked in tpasses.nim, the reference pictures with regions in tdecode.nim, and every prefix of
## one in tregionprefixes.nim.
## Seen to fail with the shift left out of the planes that a header is read with, and out of
## `initBlock`, in packets.nim; with the limit of the empty planes there one higher or lower; with
## the empty planes of a block taken as none in a later layer, or when its entry is made; and with
## the passes of the packets before kept in a byte.

import std/[assertions, math, random, sequtils, strutils]
import nimJPEG2000io/[coding, segments, tables, types]
from nimJPEG2000io import J2kOptions, J2kRect, describe, ok
import blockencoder except bytes
from decoding import be, decode, toBytes
import packetstreams
from packetwriter import FirstLengthBits, packed, passCode
from peeking import siz

const
  Styles = [
    {},
    {flagTerminateAll},
    {flagBypass},
    {flagBypass, flagTerminateAll},
    {flagBypass, flagSegmentation, flagReset},
  ]
  NoRegion = -1 ## For a picture without an RGN.

type
  Shape = object ## What the headers of a picture say.
    side: int ## Samples across and down, all in one code-block.
    beside: bool
      ## A second block stands to the right of the first, which is then 64 samples wide. No
      ## packet includes it.
    depth: int ## Of the samples, which are unsigned.
    guardBits, exponent: int ## Together Mb + 1 (T.800 E-2).
    shift: int
    inTile: bool ## The RGN stands in the header of the tile-part.
    flags: set[BlockFlag]

  Share = object ## What a layer brings of the block. Without pieces it brings nothing.
    passes: seq[int] ## Of each piece of a codeword segment.
    bodies: seq[seq[byte]]

func planes(shape: Shape): int =
  shape.guardBits + shape.exponent - 1

func shapeOf(planes, shift: int, flags: set[BlockFlag] = {}, depth = 8): Shape =
  let guardBits = min(planes + 1, 7)
  Shape(
    side: 8,
    depth: depth,
    guardBits: guardBits,
    exponent: planes + 1 - guardBits,
    shift: shift,
    flags: flags,
  )

func marker(code: int, body: string): string =
  be(code, 2) & be(body.len + 2, 2) & body

func picture(shape: Shape, packets: openArray[seq[byte]]): seq[byte] =
  ## A grey picture without wavelet levels, a packet for each layer.
  var style = 0
  for flag in shape.flags:
    style += 1 shl ord(flag)
  let
    cod = marker(0xFF52, "\0\0" & be(packets.len, 2) & "\0\0\4\4" & char(style) & "\1")
    qcd = marker(0xFF5C, char(shape.guardBits shl 5) & char(shape.exponent shl 3))
    rgn =
      if shape.shift == NoRegion:
        ""
      else:
        marker(0xFF5E, "\0\0" & char(shape.shift))
    width =
      if shape.beside:
        64 + shape.side
      else:
        shape.side
    size = siz(width, shape.side, @[char(shape.depth - 1) & "\1\1"])
    (inMain, inTile) =
      if shape.inTile:
        ("", rgn)
      else:
        (rgn, "")
    data = concat(@packets)
    start = marker(0xFF90, be(0, 2) & be(14 + inTile.len + data.len, 4) & "\0\1")
  concat(
    toBytes(size & cod & qcd & inMain & start & inTile & "\xFF\x93"),
    data,
    toBytes("\xFF\xD9"),
  )

func endsWith(flags: set[BlockFlag], pass: int): bool =
  ## Whether a segment ends with a block's pass number `pass`, from zero (T.800 Tables D.8 and
  ## D.9): the first plane has a cleanup pass alone.
  let (plane, kind) = ((pass + 2) div 3, (pass + 2) mod 3) # Kind 2 is the cleanup.
  flagTerminateAll in flags or
    flagBypass in flags and (kind == 2 and plane >= 3 or kind == 1 and plane >= 4)

func shares(
    flags: set[BlockFlag], counts: openArray[int], segments: seq[seq[byte]]
): seq[Share] =
  ## The passes of a block in layers of `counts`. The first of two layers with passes of one
  ## segment gets half of the bytes that are left of it.
  var
    left = segments
    pass = 0
  for i, count in counts:
    var share = Share()
    for n in 1 .. count:
      if n == 1 or flags.endsWith(pass - 1):
        share.passes.add 0
      inc share.passes[^1]
      let last = i == counts.high and n == count
      if flags.endsWith(pass) or last:
        share.bodies.add left[0]
        left.delete(0)
      elif n == count:
        let half = left[0].len div 2
        share.bodies.add left[0][0 ..< half]
        left[0] = left[0][half .. ^1]
      inc pass
    result.add share

func bitsOf(number: int): int =
  while number shr result > 0:
    inc result

func packets(shares: seq[Share], zeroPlanes: int, beside = false): seq[seq[byte]] =
  ## The packets of a tile of one block, which the first layer includes (T.800 B.10). With a
  ## block `beside` it the tag trees have a root above the two, and each layer has to bring some.
  var lengthBits = FirstLengthBits
  for layer, share in shares:
    if share.passes.len == 0:
      result.add @[0'u8]
    else:
      var bits =
        if layer == 0 and beside:
          "1 11" & repeat('0', zeroPlanes) & "11"
        elif layer == 0:
          "1 1" & repeat('0', zeroPlanes) & "1"
        else:
          "1 1"
      bits.add passCode(share.passes.sum)
      let before = lengthBits
      for i, passes in share.passes:
        lengthBits = max(lengthBits, share.bodies[i].len.bitsOf - passes.bitsOf + 1)
      bits.add repeat('1', lengthBits - before) & "0"
      for i, passes in share.passes:
        bits.add toBin(share.bodies[i].len, lengthBits + passes.bitsOf - 1) # B-19.
      if beside:
        bits.add '0' # Not included yet.
      result.add packed(bits) & concat(share.bodies)

func madeUp(flags: set[BlockFlag], counts: openArray[int]): seq[Share] =
  ## Passes whose segments have a byte each, for a test that decodes none.
  shares(flags, counts, newSeqWith(1 + counts.sum, @[0x55'u8]))

proc readBlock(
    shape: Shape, zeroPlanes: int, counts: openArray[int], options = J2kOptions()
): Outcome =
  let packets = madeUp(shape.flags, counts).packets(zeroPlanes, shape.beside)
  picture(shape, packets).opened(options).read()

proc testEmptyPlanes() =
  # The shift counts whole, whatever Mb is: 292 planes at most, of which one has to be coded.
  for (planes, shift) in [(37, 255), (37, 1), (8, 0), (0, 255), (0, 1), (1, 40)]:
    for inTile in [false, true]:
      var shape = shapeOf(planes, shift)
      shape.inTile = inTile
      let
        all = planes + shift
        got = shape.readBlock(all - 1, [1])
        name = $(planes, shift, inTile)
      doAssert got.status == j2Ok and got.blocks.list.len == 1, name
      let spec = got.blocks.list[0].spec
      doAssert (int(spec.planes), int(spec.shift)) == (planes, shift), name
      doAssert int(spec.zeroPlanes) == all - 1 and spec.passes == 1, name
      for empty in [all, all + 1]:
        doAssert shape.readBlock(empty, [1]).status == j2BadPacket, name & ": " & $empty
  # Without a guard bit and an exponent Mb would be -1 (T.800 E-2). It counts as zero, so the block
  # has the planes of the shift.
  let less = Shape(side: 8, depth: 8, shift: 5)
  doAssert less.planes == -1
  doAssert less.readBlock(4, [1]).status == j2Ok
  doAssert less.readBlock(5, [1]).status == j2BadPacket

proc testRunOfEmptyPlanes() =
  # A header that ends within the zero bits: as many as the block has planes can still be true,
  # one more cannot. Two bits come before them, and the last byte has no padding.
  for (shift, want) in [(249, j2CutData), (248, j2BadPacket)]:
    let
      header = packed("1 1" & repeat('0', 37 + 249))
      got = picture(shapeOf(37, shift), [header]).opened.read()
    doAssert header.len == 36
    doAssert got.status == want, $shift & ": " & $got.status

proc testMostPasses() =
  # 874 passes, at most 164 in a packet (T.800 Table B.4), and one more.
  const
    Full = [164, 164, 0, 164, 164, 164, 54]
    Over = [164, 164, 0, 164, 164, 164, 55]
  doAssert Full.sum == MaxPasses
  for flags in Styles:
    let
      shape = shapeOf(37, 255, flags)
      made = madeUp(flags, Full)
      got = shape.readBlock(0, Full)
    doAssert got.status == j2Ok, $flags & ": " & $got.status
    let piece = got.blocks.pieces[0]
    doAssert piece.passes == MaxPasses and piece.zeroPlanes == 0, $flags
    var bodies = 0
    for share in made:
      bodies += share.bodies.countIt(it.len > 0)
    doAssert piece.spans.len == bodies, $flags
    let over = shape.readBlock(0, Over)
    doAssert over.status == j2BadPacket, $flags & ": " & $over.status
    doAssert over.blocks.pieces[0].passes == MaxPasses - 54, $flags

proc testPassesBesideEmptyPlanes() =
  # The planes that the first packet calls empty count in each packet after it. The last of them
  # brings the passes that are left, or one too many. A request for the block beside it hears of
  # that too, though `segments.add` never sees the passes of one that is not kept.
  let right = J2kOptions(region: J2kRect(x: 64, width: 8, height: 8))
  for (planes, shift, empty) in [(5, 5, 3), (37, 255, 280), (37, 255, 100), (9, 0, 2)]:
    let most = maxPasses(planes + shift - empty)
    for flags in Styles:
      let
        shape = shapeOf(planes, shift, flags)
        layers = (most - 1) div 150
        counts = @[1] & newSeqWith(layers, 150) & @[most - 1 - 150 * layers]
        got = shape.readBlock(empty, counts)
        name = $(planes, shift, empty) & " " & $flags
      doAssert got.status == j2Ok, name & ": " & $got.status
      doAssert got.blocks.pieces[0].zeroPlanes == empty, name
      doAssert got.blocks.pieces[0].passes == most, name
      var more = counts
      inc more[^1]
      doAssert shape.readBlock(empty, more).status == j2BadPacket, name
      var two = shape
      two.beside = true
      let unwanted = two.readBlock(empty, counts, right)
      doAssert unwanted.status == j2Ok and unwanted.blocks.list.len == 0, name
      doAssert two.readBlock(empty, more, right).status == j2BadPacket, name

func magnitudeBits(value: int64, shift: int): PlaneSet =
  for bit in 0 .. 36:
    if (value shr bit and 1) == 1:
      result.incl bit + shift

proc makeSource(rng: var Rand, side, planes, shift: int): Source =
  ## Coefficients of which every second one is in the region. Those behind it stay below 2^shift,
  ## as T.800 H.2 asks. The highest plane is used.
  result = Source(width: side, height: side, band: LL)
  let behind = min(planes, shift)
  for i in 0 ..< side * side:
    let
      inRegion = i mod 2 == 0
      bits = if inRegion: planes else: behind
      top = (1'i64 shl bits) - 1
      size =
        if i == 0:
          top
        else:
          rng.rand(top) shr rng.rand(bits)
    result.values.add (if rng.rand(1) == 1 and size > 0: -size
    else: size)
    result.planeSets.add magnitudeBits(size, if inRegion: shift else: 0)

func samples(source: Source, depth: int): seq[byte] =
  ## Without wavelet levels a coefficient is a sample but for the shift of its level (T.800 G.1).
  ## Low byte first, in one or eight bytes.
  for value in source.values:
    let sample = value + 1'i64 shl (depth - 1)
    for i in 0 ..< (if depth == 8: 1 else: 8):
      result.add byte(sample shr (8 * i) and 0xFF)

proc testSamples() =
  # Every coefficient comes back, those of the region and those behind it, from one layer and
  # from several. With 38 bits and the largest shift the block has all 874 passes.
  var
    rng = initRand(31)
    turn = 0
  for (planes, shift, depth) in [
    (7, 7, 8), (7, 1, 8), (7, 12, 8), (7, 255, 8), (37, 37, 38), (37, 255, 38)
  ]:
    let source = rng.makeSource(8, planes, shift)
    for flags in Styles:
      let
        coded = planes + shift
        most = maxPasses(coded)
        encoded = source.encode(coded, Style(coding: CodingParams(blockFlags: flags)))
        name = $(planes, shift) & " " & $flags
      for step in [164, 41, 7]:
        var counts = newSeqWith(most div step, step)
        if most mod step > 0:
          counts.add most mod step
        # Two empty planes more than the coded ones, as an encoder with guard bits has them.
        var shape = shapeOf(min(planes + 2, 37), shift, flags, depth)
        let empty = shape.planes - planes
        shape.inTile = turn mod 2 == 1
        inc turn
        let
          data = picture(shape, shares(flags, counts, encoded.segments).packets(empty))
          got = data.decode
        doAssert got.r.ok, name & ": " & got.r.describe
        doAssert got.pixels == source.samples(depth), name & " in steps of " & $step

proc testNoShift() =
  # An RGN with a shift of zero changes nothing.
  var rng = initRand(7)
  let source = rng.makeSource(8, 7, 0)
  for flags in Styles:
    let
      encoded = source.encode(7, Style(coding: CodingParams(blockFlags: flags)))
      made = shares(flags, [10, 9], encoded.segments).packets(0)
      plain = picture(shapeOf(7, NoRegion, flags), made).decode
      zero = picture(shapeOf(7, 0, flags), made).decode
    doAssert plain.r.ok and zero.r.ok, $flags
    doAssert zero.pixels == plain.pixels, $flags
    doAssert plain.pixels == source.samples(8), $flags

proc testBandWithoutPlanes() =
  # With an Mb of zero all bits lie below the band's own planes, so every sample is the middle.
  let
    shape = shapeOf(0, 5)
    data = picture(shape, madeUp({}, [6, 7]).packets(0))
    got = data.decode
  doAssert shape.readBlock(0, [6, 7]).blocks.pieces[0].passes == 13
  doAssert got.r.ok, got.r.describe
  doAssert got.pixels == newSeqWith(64, 128'u8)

proc main() =
  testEmptyPlanes()
  testRunOfEmptyPlanes()
  testMostPasses()
  testPassesBesideEmptyPlanes()
  testSamples()
  testNoShift()
  testBandWithoutPlanes()

when isMainModule:
  main()
