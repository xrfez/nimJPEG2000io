## Checks the pictures that `decodeJ2k` gives: the worked example of T.800 J.10, every reference
## picture, regions, and components with settings of their own. What an early end leaves behind is
## in tdecodeends.nim.
## Without the call it does not compile. Seen to fail with each of these taken out alone: the place
## of a band, the style and the depth of the block's own component, and the refusal of a decode
## that a peek refuses. With the refusal of spaced components put back into `pixels.refusal`,
## `referencePictures` counts 21 pictures fewer. With palettes, mappings, colours in another order
## and opacity refused again in channels.nim, it counts 13 fewer, and `throughTheBoxes`,
## `spacedThroughBoxes`, `leftOutComponents` and `manyChannels` fail. While tiles in several parts
## were refused, it counted 2 fewer. `severalParts` was seen to fail with the parts behind a
## damaged one read too, and with a cut packet passed over.
## `severalParts` also fails if complete packets count as shortening, if a later unusable or
## missing part is ignored, or if a cut in an earlier span counts as shortening.
## While several tiles were refused beside spaced channels, `referencePictures` counted 12 fewer.
## With the channels of a tile taken to cover the same pixels, it fails for rgb53sub2x2tiles, and so
## does `everySeam`; with the output taken for the whole picture where the first
## samples are looked for, `regions` does.
## While pictures of several tiles were refused, `referencePictures` counted 13 fewer. With the first
## tile decoded alone, `everySeam`, `smallTiles`, `ownTiles` and `orderOfTheTiles` fail too.
## `orderOfTheTiles` was seen to fail with a missing tile that ends the decode, and without the
## clearing of the output; `smallTiles` with each tile clearing it, and like `ownTiles` with the
## settings of the first tile taken for all.
## With RLCP refused, four reference pictures and their eight reduced lines could not decode.
## CPRL failed in `referencePictures` with its refusal restored. `tilePacketOrder` failed
## with the tile's own progression replaced by the main header's.

import std/[algorithm, assertions, random, sequtils, strutils]
import nimJPEG2000io
import channelmodel, decoding, refpics

const OrderedPictures = [
  "rgb53rlcp.jp2", "rgb97rlcp.jp2", "rgb53tpr.j2k", "rgb53tpturns.j2k", "rgb53rpcl.jp2",
  "rgb97rpcl.jp2", "rgb53rpclparts.j2k", "rgb53rpclsubtiles.j2k", "rgb53pcrl.jp2",
  "rgb97pcrl.jp2", "rgb53pcrlsubtiles.j2k",
]
const CprlPictures =
  ["rgb53cprl.jp2", "rgb97cprl.jp2", "rgb53tpc.j2k", "rgb53cprlsubparts.j2k"]

proc workedExample() =
  # T.800 J.10.5.
  const Samples = @[101'u8, 103, 104, 105, 96, 97, 96, 102, 109]
  # One component, one layer and one precinct in each resolution give the same packet bytes.
  var rpcl = Example
  let cod = rpcl.find("\xFF\x52")
  doAssert cod >= 0
  rpcl[cod + 5] = '\x02'
  var pcrl = rpcl
  pcrl[cod + 5] = '\x03'
  for data in [Example, file(Example), rpcl, pcrl]:
    let got = data.toBytes.decode
    doAssert got.r.ok and got.r.written == 9, got.r.describe
    doAssert got.pixels == Samples, $got.pixels

type Parted = object ## A picture of one tile, taken apart.
  name: string
  lead: string ## The main header.
  parts: seq[string] ## The packets of each tile-part, with nothing between SOT and SOD.

func partSegment(number, count: int, packets: string, header = ""): string =
  ## A tile-part of the first tile (T.800 A.4.2).
  "\xFF\x90\x00\x0A\x00\x00" & be(14 + header.len + packets.len, 4) & be(number, 1) &
    be(count, 1) & header & "\xFF\x93" & packets

proc parted(name: string): Parted =
  const
    Header = 14 ## SOT and SOD.
    Length = 6 ## Where SOT has Psot.
  let data = fixture(name).toText
  var at = data.find("\xFF\x90")
  result = Parted(name: name, lead: data[0 ..< at])
  while data[at + 1] == '\x90':
    var length = 0
    for i in 0 ..< 4:
      length = length shl 8 or ord(data[at + Length + i])
    result.parts.add data[at + Header ..< at + length]
    at += length
  doAssert data[at .. ^1] == "\xFF\xD9"

func file(p: Parted, parts: openArray[string]): seq[byte] =
  ## The picture with these tile-parts.
  toBytes(p.lead & parts.join & "\xFF\xD9")

func numbered(parts: openArray[string], count: int): seq[string] =
  ## Tile-parts that say that there are `count` of them, or do not say it, for zero.
  result = @[]
  for i, packets in parts:
    result.add partSegment(i, count, packets)

proc inOnePart(p: Parted, packets: string): Decoded =
  let data = p.file([partSegment(0, 1, packets)])
  decode(data.toOpenArray(0, data.high - 2))

proc check(
    p: Parted,
    parts: seq[string],
    status, peeked: J2kStatus,
    packets, what: string,
    incomplete = false,
) =
  ## The tile-parts give the pixels of `packets` in one part. Use the same decoder after a
  ## complete decode, as well as a fresh one in `decode`.
  var decoder: J2kDecoder
  doAssert decoder.decode(fixture(p.name)).r.ok
  let
    data = p.file(parts)
    got = decoder.decode(data)
    peek = peekJ2k(data)
    name = p.name & ", " & what
  doAssert peek.status == peeked, name & ": " & peek.describe
  doAssert got.r.status == status, name & ": " & got.r.describe
  doAssert got.r.info.incomplete == incomplete, name & ": wrong incomplete flag"
  doAssert got.pixels.len > 0 and got.pixels == p.inOnePart(packets).pixels, name
  doAssert sameSamples(got.pixels, reference(p.name, 0)).same ==
    (status == j2Ok and not incomplete), name

proc soundParts(p: Parted) =
  let
    count = p.parts.len
    most = p.parts[0] & newSeq[string](255 - count) & p.parts[1 .. ^1]
    all = p.parts.join
  doAssert p.file(p.parts.numbered(count)) == fixture(p.name)
  p.check(p.parts.numbered(count), j2Ok, j2Ok, all, "as it is")
  p.check(p.parts.numbered(0), j2Ok, j2Ok, all, "without the number of parts")
  # T.800 A.4.2 numbers them from 0 to 254.
  p.check(most.numbered(255), j2Ok, j2Ok, all, "with as many empty parts as fit")

proc lostParts(p: Parted) =
  ## From a part that is missing, damaged or out of order on, the tile has no packets.
  let
    count = p.parts.len
    sound = p.parts.numbered(count)
  for i in 1 ..< count:
    let
      before = p.parts[0 ..< i].join
      untold = p.parts[0 ..< i].numbered(0)
    p.check(sound[0 ..< i], j2CutData, j2CutData, before, $i & " parts are there")
    p.check(
      untold,
      j2Ok,
      j2Ok,
      before,
      $i & " are there, and only packets tell",
      incomplete = true,
    )
    var damaged = sound
    # A resync marker has no place in a header.
    damaged[i] = partSegment(i, count, p.parts[i], "\xFF\x91\x00\x04\x00\x00")
    p.check(damaged, j2BadHeader, j2BadHeader, before, "bad header of part " & $i)
    if i + 1 < count:
      var swapped = sound
      swap(swapped[i], swapped[i + 1])
      p.check(swapped, j2BadHeader, j2BadHeader, before, "swapped from part " & $i)
  # Without its first part nothing of the tile is known.
  var swapped = sound
  swap(swapped[0], swapped[1])
  let lost = p.file(swapped).decode
  doAssert lost.r.status == j2BadHeader and lost.r.written == 0, lost.r.describe

proc cutParts(p: Parted) =
  ## A packet can run out of bytes in any part. Only the last part can be shortened.
  for i, packets in p.parts:
    let kept = packets[0 ..< packets.len div 2]
    let last = i == p.parts.high
    var cut = p.parts
    cut[i] = kept
    p.check(
      cut.numbered(cut.len),
      (if last: j2Ok else: j2CutData),
      j2Ok,
      p.parts[0 ..< i].join & kept,
      "part " & $i & " cut",
      incomplete = last,
    )
  let withoutLast = p.parts[0 ..< p.parts.high]
  let emptyLast = withoutLast & @["", "", ""]
  p.check(
    emptyLast.numbered(emptyLast.len),
    j2Ok,
    j2Ok,
    withoutLast.join,
    "empty final parts",
    incomplete = true,
  )

proc severalParts() =
  ## One tile in several tile-parts, rearranged, cut and damaged in memory. What is decoded is
  ## what the same packets give in one part, up to the place where the tile ends.
  for (name, count) in [("rgb53onetpl.j2k", 2), ("rgb53onetpr.j2k", 6)]:
    let p = parted(name)
    doAssert p.parts.len == count, name
    p.soundParts
    p.lostParts
    p.cutParts
  let
    lead = Example[0 ..< Example.find("\xFF\x90")]
    parts =
      partSegment(0, 3, LowPacket) & partSegment(1, 3, HighPacket[0 ..< 1]) &
      partSegment(2, 3, "")
    data = (lead & parts & "\xFF\xD9").toBytes
  var decoder: J2kDecoder
  doAssert decoder.decode(Example.toBytes).r.ok
  let cut = decoder.decode(data)
  doAssert cut.r.status == j2CutData and not cut.r.info.incomplete,
    "cut in the first packet after a part boundary: " & cut.r.describe

proc shortenedAmongFour() =
  ## Every position of the shortened tile, including one outside a reduced region.
  let picture = tiled("rgb53tiles.jp2")
  var decoder: J2kDecoder
  let whole = decoder.decode(picture.toBytes)
  doAssert whole.tileCount == 4
  for tile in 0 ..< whole.tileCount:
    var short = picture
    short.parts[tile].packets.setLen(short.parts[tile].packets.len div 2)
    let
      data = short.toBytes
      got = decoder.decode(data)
      cut = decoder.decode(data[0 ..< data.len - 2])
    doAssert got.r.ok and got.r.info.incomplete,
      "short tile " & $tile & ": " & got.r.describe
    doAssert cut.r.status == j2CutData and not cut.r.info.incomplete
    doAssert got.pixels == cut.pixels
    for other in 0 ..< whole.tileCount:
      doAssert (got.ofTile(other) == whole.ofTile(other)) == (other != tile)
    short.parts[tile].packets.setLen(0)
    let options =
      J2kOptions(reduce: 1, region: J2kRect(x: 0, y: 0, width: 8, height: 8))
    let region = decoder.decode(short.toBytes, options)
    doAssert region.r.ok and region.r.info.incomplete == (tile == 0),
      "reduced region, short tile " & $tile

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
      doAssert r.file notin OrderedPictures and r.file notin CprlPictures,
        r.file & ": " & peek.describe
      doAssert got.r == peek and got.pixels.len == 0, r.file
      inc refused
  doAssert decoded == 211, $decoded
  doAssert refused == 16, $refused
  doAssert spaced == 48, $spaced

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
    cprlRng = initRand(5) # Keep the same regions for the other reference pictures.
    decoder: J2kDecoder
    compared, empty, cprlCompared = 0
  for r in references():
    if r.reduction == 0:
      let
        data = r.fileBytes
        info = peekJ2k(data).info
      if peekJ2k(data).ok:
        let
          cprl = r.file in CprlPictures
          last = if cprl or r.file in OrderedPictures: 2 else: 1
        for reduce in 0 .. min(last, int(info.mainLevels)):
          let
            whole = decoder.decode(data, J2kOptions(reduce: reduce))
            regions =
              if cprl:
                regionsOf(info.image.width, info.image.height, cprlRng)
              else:
                regionsOf(info.image.width, info.image.height, rng)
          for region in regions:
            let part = decoder.decode(data, J2kOptions(reduce: reduce, region: region))
            doAssert part.r.ok
            doAssert part.pixels == whole.cropped(part),
              r.file & " at " & $reduce & ": " & $region
            if cprl:
              inc cprlCompared
            else:
              inc compared
              if part.pixels.len == 0:
                inc empty
  doAssert cprlCompared == CprlPictures.len * 3 * 20, $cprlCompared
  doAssert compared == 3900 + 9 * 2 * 20 + 6 * 2 * 20 + OrderedPictures.len * 3 * 20,
    $compared
  doAssert empty in 1 .. compared div 10, $empty

proc everySeam() =
  ## Regions that start up to `Reach` pixels before a seam and end as far behind it, of tiles that
  ## start at odd places. The wavelet of neither tile reaches over the seam. The seams of the
  ## pictures with spaced channels lie between two samples.
  const Reach = 6
  var decoder: J2kDecoder
  for (name, seams) in {
    "grey53offset.jp2": 1,
    "grey97offset.jp2": 1,
    "rgb53sub2x2tiles.j2k": 2,
    "rgb53sub2x1tiles.j2k": 2,
    "rgb53all2x2tiles.j2k": 2,
    "rgb97sub2x2tiles.j2k": 2,
    "rgb97sub2x1tiles.j2k": 2,
    "rgb97all2x2tiles.j2k": 2,
  }:
    let
      data = fixture(name)
      info = peekJ2k(data).info
    doAssert info.tilesAcross == seams + 1 and info.tilesDown == seams + 1, name
    for (seam, reduce) in product([toSeq(1 .. seams), toSeq(0 .. 2)]).mapIt(
      (it[0], it[1])
    ):
      let
        # The first tile of each row and column is cut by the edge of the picture.
        column = info.firstTile.x + seam * info.firstTile.width - info.image.x
        row = info.firstTile.y + seam * info.firstTile.height - info.image.y
        whole = decoder.decode(data, J2kOptions(reduce: reduce))
      doAssert column in 1 ..< info.image.width and row in 1 ..< info.image.height
      doAssert whole.r.ok, whole.r.describe
      for before in 0 .. Reach:
        for behind in 0 .. Reach:
          if before + behind > 0:
            for region in [
              J2kRect(x: column - before, y: 3, width: before + behind, height: 5),
              J2kRect(x: 7, y: row - before, width: 4, height: before + behind),
              J2kRect(
                x: column - before,
                y: row - behind,
                width: before + behind,
                height: before + behind,
              ),
            ]:
              let part =
                decoder.decode(data, J2kOptions(reduce: reduce, region: region))
              doAssert part.r.ok and part.pixels == whole.cropped(part),
                name & " at " & $reduce & ": " & $region

const Mixed = [
  tkDeep, tkPlain, tkFlat, tkLossy, tkPlain, tkLossy, tkPlain, tkFlat, tkLossy, tkFlat,
  tkDeep, tkPlain,
] ## Tiles in rows of four, among which neighbours differ.

proc smallTiles() =
  ## Tiles with levels and wavelets of their own in one picture are what each is in a picture of
  ## its own. Every region is the crop of the whole; at half the size, one that touches a tile
  ## without a level is refused.
  const
    Across = 4
    Down = Mixed.len div Across
  let data = mosaic(Mixed, Across).toBytes
  var decoder: J2kDecoder
  let whole = decoder.decode(data)
  doAssert whole.r.ok, whole.r.describe
  for i, kind in Mixed:
    let alone = mosaic([kind], 1, kind).toBytes.decode
    doAssert alone.r.ok and not alone.pixels.isBlack, $kind
    doAssert whole.ofTile(i) == alone.pixels, "tile " & $i & ", " & $kind
  for i, kind in Mixed:
    # The one pixel that each tile has at half the size.
    let region = J2kRect(
      x: Side * (i mod Across), y: Side * (i div Across), width: Side, height: Side
    )
    let part = decoder.decode(data, J2kOptions(reduce: 1, region: region))
    doAssert part.r.ok == (kind != tkFlat), "tile " & $i
  # Without the flat tiles, for a whole at half the size.
  var levelled = Mixed
  for kind in levelled.mitems:
    if kind == tkFlat:
      kind = tkPlain
  let halved = mosaic(levelled, Across).toBytes
  let half = decoder.decode(halved, J2kOptions(reduce: 1))
  doAssert half.r.ok and half.pixels.len == Mixed.len
  for y in 0 ..< Side * Down:
    for x in 0 ..< Side * Across:
      for height in 1 .. Side * Down - y:
        for width in 1 .. Side * Across - x:
          let region = J2kRect(x: x, y: y, width: width, height: height)
          let part = decoder.decode(data, J2kOptions(region: region))
          doAssert part.r.ok and part.pixels == whole.cropped(part), $region
          let small = decoder.decode(halved, J2kOptions(reduce: 1, region: region))
          doAssert small.r.ok and small.pixels == half.cropped(small), $region

proc ownTiles() =
  ## Each tile of a picture in turn coded with the 9/7 wavelet among others with the 5/3: both
  ## files are of one source in the same tiles, and OpenJPEG's samples of either say what is right.
  var
    reversible = tiled("rgb53tiles.jp2")
    lossy = tiled("rgb97tiles.jp2")
  func settings(picture: Tiled): string =
    ## COD and QCD, which follow one another, with nothing but a comment behind them.
    picture.lead[picture.lead.find("\xFF\x52") ..< picture.lead.find("\xFF\x64")]

  let
    whole = reversible.toBytes.decode
    other = lossy.toBytes.decode
  for tile in 0 ..< reversible.parts.len:
    var mixed = reversible
    mixed.parts[tile].packets = lossy.parts[tile].packets
    mixed.parts[tile].header = lossy.settings
    let got = mixed.toBytes.decode
    doAssert got.r.ok, got.r.describe
    for i in 0 ..< mixed.parts.len:
      let expected = if i == tile: other else: whole
      doAssert got.ofTile(i) == expected.ofTile(i), $tile & ", tile " & $i
    doAssert other.ofTile(tile) != whole.ofTile(tile)

proc orderOfTheTiles() =
  ## The tiles in any order in the file, parts of several tiles that take turns, and a tile that is
  ## not there.
  let
    picture = tiled("rgb53tpl.j2k")
    whole = picture.toBytes.decode
    count = whole.tileCount
  doAssert picture.toBytes == fixture("rgb53tpl.j2k")
  doAssert whole.r.ok and count == 4 and picture.parts.len == 2 * count
  var turned, reversed = picture
  turned.parts = @[]
  for number in 0 .. 1:
    turned.parts.add picture.parts.filterIt(it.number == number)
  reversed.parts = @[]
  for tile in countdown(count - 1, 0):
    reversed.parts.add picture.parts.filterIt(it.tile == tile)
  for other in [turned, reversed]:
    doAssert other.parts != picture.parts
    let got = other.toBytes.decode
    doAssert got.r.ok and got.pixels == whole.pixels, got.r.describe
  for lost in 0 ..< count:
    var rest = turned
    rest.parts.keepItIf(it.tile != lost)
    let got = rest.toBytes.decode
    doAssert got.r.status == j2CutData, got.r.describe
    doAssert got.pixels.len == whole.pixels.len,
      "nothing is written without tile " & $lost
    for tile in 0 ..< count:
      if tile == lost:
        doAssert got.ofTile(tile).isBlack, "tile " & $tile
      else:
        doAssert got.ofTile(tile) == whole.ofTile(tile), "tile " & $tile

proc tilePacketOrder() =
  ## A tile's COD can choose its own progression order.
  let
    lrcp = tiled("rgb53lrcp.jp2")
    rlcp = tiled("rgb53rlcp.jp2")
    rpcl = tiled("rgb53rpcl.jp2")
    pcrl = tiled("rgb53pcrl.jp2")
    cprl = tiled("rgb53cprl.jp2")
  for (main, own) in [
    (lrcp, rlcp),
    (rlcp, lrcp),
    (lrcp, rpcl),
    (rpcl, lrcp),
    (lrcp, pcrl),
    (pcrl, lrcp),
    (lrcp, cprl),
    (cprl, lrcp),
  ]:
    let
      at = own.lead.find("\xFF\x52")
      past = at + 2 + ord(own.lead[at + 2]) * 256 + ord(own.lead[at + 3])
    var mixed = main.withHeader(0, own.lead[at ..< past])
    mixed.parts[0].packets = own.parts[0].packets
    let data = mixed.toBytes
    for reduce in 0 .. 2:
      let
        options = J2kOptions(
          reduce: reduce, region: J2kRect(x: 35, y: 33, width: 15, height: 12)
        )
        whole = main.toBytes.decode(options)
        got = data.decode(options)
      doAssert peekJ2k(data, options).ok, "a tile's own order in a peek"
      doAssert got.r.ok and got.pixels == whole.pixels, "a tile's own order in a decode"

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

proc sameThroughBoxes(name, file: string, options: J2kOptions) =
  ## The picture is what the boxes make of the components, which the bare codestream gives.
  let
    got = file.toBytes.decode(options)
    components = file.codestream.toBytes.decode(options)
  doAssert got.r.ok and components.r.ok, name & ": " & got.r.describe
  doAssert got.pixels == components.throughBoxes(file),
    name & " at " & $options.reduce & ": " & $options.region

func requests(info: J2kInfo): seq[J2kOptions] =
  ## The whole picture, a part of the middle, one pixel and an odd corner, at each size.
  let (width, height) = (info.image.width, info.image.height)
  result = @[]
  for reduce in 0 .. int(info.mainLevels):
    for region in [
      J2kRect(),
      J2kRect(x: 3, y: 5, width: width div 2, height: height div 3),
      J2kRect(x: width div 2, y: height div 2, width: 1, height: 1),
      J2kRect(x: width - 5, y: height - 3, width: 5, height: 3),
    ]:
      result.add J2kOptions(reduce: reduce, region: region)

proc throughTheBoxes() =
  ## Every picture with a palette, a mapping, channel definitions or opacity, at each size.
  ##
  ## T.800 I.5.3.4 and I.5.3.5 make a channel from the decoded samples of a component: the sample
  ## is the index. They say nothing of a reduced size, where the wavelet's low band holds
  ## averages of neighbouring indices. So such a pixel shows the entry of an averaged index,
  ## which can be a colour that is nowhere near, and never an average of colours.
  var pictures, palettes = 0
  for r in references():
    if r.meaning.len > 0 or r.file in ["greyalpha53.jp2", "rgba53.jp2"]:
      let file = r.fileBytes.toText
      for options in peekJ2k(r.fileBytes).info.requests:
        sameThroughBoxes(r.file, file, options)
      inc pictures
      if "pclr" in file:
        inc palettes
  doAssert pictures == 18, $pictures
  doAssert palettes == 7, $palettes

proc spacedThroughBoxes() =
  ## A palette, a mapping and opacity over components of a wider spacing, of other depths and
  ## with negative samples, which select the first entry.
  let boxes =
    palette(200, [8, 12, 3]) & mapping([(1, 1), (0, -1), (2, -1), (1, 0), (2, 2)]) &
    definitions([(0, 0, 3), (1, 0, 1), (2, 1, 0), (3, 0, 2), (4, 2, 1)])
  for name in [
    "rgb53sub2x2.j2k", "rgb53sub2x1.j2k", "rgb53sub1x2.j2k", "rgb53all2x2.j2k",
    "rgb97sub2x2.j2k", "mixed53sub.j2k", "mixed53.j2k", "rgb53mct.jp2",
  ]:
    let own = fixture(name).toText
    let file = file(if name.endsWith("j2k"): own else: own.codestream, boxes)
    for options in peekJ2k(file.toBytes).info.requests:
      sameThroughBoxes(name, file, options)

proc leftOutComponents() =
  ## A component that feeds no channel changes nothing, whatever its depth and spacing.
  let
    packets = repeat(LowPacket, 2) & repeat(HighPacket, 2)
    plain = Example.toBytes.decode.pixels
  for other in ["\x25\x01\x01", "\xA5\x01\x01", "\x10\x01\x01", "\x07\x01\x01"]:
    let got = file(stream([other, Grey8], packets), mapping([(1, -1)])).toBytes.decode
    doAssert got.r.ok and got.pixels == plain, got.r.describe
  let deep =
    file(stream([Grey8, "\x1F\x01\x01"], packets), mapping([(1, -1)])).toBytes.decode
  doAssert deep.r.ok and deep.r.info.pixelStride == 4, deep.r.describe
  for i, value in plain:
    let sample = (1'i64 shl 31) + int64(value) - 128
    for b in 0 ..< 4:
      doAssert deep.pixels[4 * i + b] == byte((sample shr (8 * b)) and 0xFF)

proc manyChannels() =
  ## A small file with the most components a codestream may have as channels, all from its one
  ## component through the largest palette. Each limit holds to the last unit.
  const
    Channels = 16_384
    Columns = 255
    Pixels = 9
  var columns: seq[(int, int)]
  for c in 0 ..< Channels:
    columns.add (0, c mod Columns)
  let
    boxes = palette(1024, newSeqWith(Columns, 8)) & mapping(columns)
    data = file(Example, boxes).toBytes
    got = data.decode(J2kOptions(maxSamples: Pixels * Channels))
  doAssert got.r.ok and got.pixels.len == Pixels * Channels, got.r.describe
  doAssert got.pixels == Example.toBytes.decode.throughBoxes(data.toText)
  for options in [
    J2kOptions(maxSamples: Pixels * Channels - 1),
    J2kOptions(maxWork: 2 * Channels),
    J2kOptions(maxBytes: 2 * Channels),
  ]:
    doAssert data.decode(options).r.status == j2LimitReached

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
  tilePacketOrder()
  severalParts()
  shortenedAmongFour()
  jpxFiles()
  regions()
  everySeam()
  smallTiles()
  ownTiles()
  orderOfTheTiles()
  ownSettings()
  withoutWrapper()
  throughTheBoxes()
  spacedThroughBoxes()
  leftOutComponents()
  manyChannels()
  unlikeWavelets()

when isMainModule:
  main()
