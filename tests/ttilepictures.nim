## Checks what `decodeTiles` of decode.nim makes of a tile: its pixels against the reference
## pictures, the channels of the request, a damaged block, and what a workspace keeps.
## `tileToPixels` was seen to fail with each of these
## taken out: the transform, the fault that a cut tile returns, the checks for a usable part and for
## styles, and any one of the releases but that of the joined bytes, which one layer never needs.
## `channelsOfTheRequest` was seen to fail with the components given to `emit` as they stand, and
## with the first bytes of the file in place of all.
## `wrongSymbol` was seen to fail with a wrong symbol that ended the tile, with the planes above it
## not restored, and with the status not told.
## `onlyWhatFitsIsKept` was seen to fail with any one of what drops a plane, and
## `onlyPlanesAreHeld` with the rows of the output kept. `badTileStopsTheHelper` was seen to fail
## with the assertion of `check` (plannedtiles.nim) taken out, and with the call of `check` here.

import std/[algorithm, assertions, importutils, math, sequtils, strutils]
import nimJPEG2000io
import nimJPEG2000io/[budget, channels, coding, packets, parts, segments, tables, types]
import nimJPEG2000io/decode {.all.} # `start` and `goOn`, which show in no result.
import refpics
import plannedtiles
from blockencoder import Source, WrongSymbol, encode, bytes
from decoding import be, box, decode, segment, TilePart, toBytes
from packetwriter import FirstLengthBits, lengthCode, packed, passCode
from peeking import file, siz

proc decoded(
    picture: Picture,
    work: var Workspace,
    budget: var Budget,
    dst: var seq[byte],
    emitted: var bool,
): J2kStatus =
  var feature: J2kFeature
  var incomplete: bool
  var last: int64
  doAssert picture.check.isAccepted # And no tile is bad, which the `{}` below says.
  dst = newSeq[byte](picture.format.totalBytes)
  result = work.decodeTiles(
    picture.data,
    picture.canvas,
    picture.styles,
    picture.index,
    picture.plan,
    picture.format,
    picture.channels,
    {},
    nil,
    budget,
    dst,
    emitted,
    incomplete,
    last,
    feature,
  )

proc tileToPixels() =
  ## One workspace for all, and nothing stays charged after any of them.
  var
    work: Workspace
    dst: seq[byte]
    emitted: bool
  for file in ["rgb53mct.jp2", "rgb97mct.jp2", "grey53.jp2", "rgb97.jp2", "rgb53.jp2"]:
    for reduction in 0 .. 1:
      var budget = budgetOf()
      let picture = opened(file, J2kOptions(reduce: reduction))
      doAssert picture.decoded(work, budget, dst, emitted) == j2Ok and emitted, file
      let verdict = sameSamples(dst, reference(file, reduction))
      doAssert verdict.same, verdict.why
      doAssert budget.freeMemory == Ample, "memory stays charged"
  # Half of the packets are gone.
  var picture = opened("rgb53.jp2")
  picture.index.hasEoc = false
  picture.index.parts[0].data.len = picture.index.parts[0].data.len div 2
  var budget = budgetOf()
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and emitted
  doAssert not sameSamples(dst, reference("rgb53.jp2", 0)).same
  # No part of the tile is there, or none that can be read.
  picture.index.tiles[0].stylesLost = true
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and not emitted
  picture.index.tiles[0].stylesLost = false
  picture.index.tiles[0].usable = 0
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and not emitted
  picture.index = PartIndex()
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and not emitted
  for value in dst:
    doAssert value == 0, "written without a tile"

proc channelsOfTheRequest() =
  ## The channels are those that are asked for, and a palette is read from the file's bytes.
  var
    work: Workspace
    budget = budgetOf()
    plain, dst: seq[byte]
    emitted: bool
  let colours = opened("rgb53.jp2")
  template source(c: int): ChannelSource =
    direct(colours.canvas.components, c)

  doAssert colours.decoded(work, budget, plain, emitted) == j2Ok
  doAssert colours.through([source(2), source(0)]).decoded(work, budget, dst, emitted) ==
    j2Ok
  for i in 0 ..< dst.len div 2:
    doAssert dst[2 * i] == plain[3 * i + 2] and dst[2 * i + 1] == plain[3 * i]
  # Behind the file, an entry for each value: that value inverted.
  var grey = opened("grey53.jp2")
  doAssert grey.decoded(work, budget, plain, emitted) == j2Ok
  grey.channels.palette =
    Palette(entries: 256, entryBytes: 1, values: Span(offset: grey.data.len, len: 256))
  for value in countdown(255, 0):
    grey.data.add byte(value)
  let inverted = grey.through([column(0, 0, 8)])
  doAssert inverted.decoded(work, budget, dst, emitted) == j2Ok
  for i, value in dst:
    doAssert value == 255 - plain[i]
  doAssert budget.freeMemory == Ample, "memory stays charged"

proc fromPackets(picture: Picture, passes: int): seq[byte] =
  ## The pixels when the block at 10 in the list has only so many of its passes.
  privateAccess(Workspace)
  var
    work: Workspace
    budget = budgetOf()
    past: PacketPlace
    emitted = false
    fault = j2Ok
    feature: J2kFeature
  result = newSeq[byte](picture.format.totalBytes)
  doAssert work.start(picture.canvas, picture.styles, picture.plan, 0, budget, feature) ==
    j2Ok
  let span = picture.index.parts[0].data
  doAssert readPackets(
    picture.data,
    [span],
    work.components,
    nil,
    budget,
    work.packets,
    work.blocks,
    past,
    feature,
  ) == j2Ok
  work.blocks.list[10].spec.passes = typeof(BlockSpec().passes)(passes)
  doAssert work.write(
    int64, picture.data, picture.canvas, picture.plan, picture.format, picture.channels,
    nil, budget, result, emitted, fault, feature,
  ) == j2Ok
  doAssert fault == j2Ok

func squaredError(a, b: openArray[byte]): int =
  result = 0
  for i in 0 ..< a.len:
    result += (int(a[i]) - int(b[i])) * (int(a[i]) - int(b[i]))

proc wrongSymbol() =
  ## A block with a wrong segmentation symbol keeps the planes above it: 22 of its 34 passes,
  ## with this byte of its bytes changed. All other blocks are as they were.
  let sound = opened("grey53segsym.j2k")
  var damaged = sound
  damaged.data[868] = damaged.data[868] xor 0x55
  var
    work: Workspace
    budget = budgetOf()
    whole, dst: seq[byte]
    emitted: bool
  doAssert sound.decoded(work, budget, whole, emitted) == j2Ok
  doAssert sound.fromPackets(34) == whole
  doAssert damaged.decoded(work, budget, dst, emitted) == j2DamagedData and emitted
  doAssert dst == sound.fromPackets(22)
  doAssert squaredError(dst, whole) * 2 < squaredError(sound.fromPackets(0), whole)
  doAssert budget.freeMemory == Ample, "memory stays charged"
  # Packets that end early are told first.
  damaged.index.hasEoc = false
  damaged.index.parts[0].data.len -= 30
  doAssert damaged.decoded(work, budget, dst, emitted) == j2CutData and emitted

proc faultsAndEnds() =
  ## No picture has two faults that the driver can tell apart, so the rule is asked itself.
  var fault = j2Ok
  doAssert fault.goOn(j2Ok) == j2Ok and fault == j2Ok
  doAssert fault.goOn(j2BadPacket) == j2Ok and fault == j2BadPacket
  doAssert fault.goOn(j2DamagedData) == j2Ok and fault == j2BadPacket, "the first stays"
  for status in [j2LimitReached, j2Stopped, j2InvalidRequest]:
    doAssert fault.goOn(status) == status and fault == j2BadPacket

proc onlyWhatFitsIsKept() =
  ## The planes of the picture before are gone before the next one charges anything.
  privateAccess(Workspace)
  let whole = opened("rgb53.jp2")
  var
    work: Workspace
    budget = budgetOf()
    dst: seq[byte]
    emitted: bool
    feature: J2kFeature

  proc start(work: var Workspace, picture: Picture) =
    doAssert work.start(
      picture.canvas, picture.styles, picture.plan, 0, budget, feature
    ) == j2Ok

  proc samples(work: Workspace): seq[int] =
    for plane in work.whole:
      result.add plane.samples.len
    for plane in work.real:
      result.add plane.samples.len

  doAssert whole.decoded(work, budget, dst, emitted) == j2Ok
  let kept = work.samples
  doAssert kept.len == 3 and min(kept) > 61 * 43
  work.start(whole)
  doAssert work.samples == kept
  work.start(opened("rgb53.jp2", J2kOptions(reduce: 1)))
  doAssert work.samples == @[0, 0, 0]
  doAssert whole.decoded(work, budget, dst, emitted) == j2Ok
  work.start(opened("grey53.jp2"))
  doAssert work.samples == @[0], "a plane of a component that is gone"
  doAssert whole.decoded(work, budget, dst, emitted) == j2Ok
  work.start(opened("rgb97.jp2"))
  doAssert work.samples == @[0, 0, 0], "planes of the other wavelet"
  doAssert opened("rgb97.jp2").decoded(work, budget, dst, emitted) == j2Ok
  work.start(whole)
  doAssert work.samples == @[0, 0, 0], "planes of the other wavelet"

proc onlyPlanesAreHeld() =
  ## What a workspace holds beside its planes after a tile is no memory at all, also where the
  ## rows of the output are as wide as the picture and the tile was cut.
  privateAccess(Workspace)
  let whole = opened("rgb53mct.jp2")
  doAssert whole.check.isAccepted # As in `decoded`; `cut` has the same settings.
  var cut = whole
  cut.index.hasEoc = false
  cut.index.parts[0].data.len = cut.index.parts[0].data.len div 2
  var
    dst = newSeq[byte](whole.format.totalBytes)
    emitted: bool
    incomplete: bool
    last: int64
    budget = budgetOf()
    feature: J2kFeature

  proc run(work: var Workspace, picture: Picture) =
    discard work.decodeTiles(
      picture.data,
      picture.canvas,
      picture.styles,
      picture.index,
      picture.plan,
      picture.format,
      picture.channels,
      {},
      nil,
      budget,
      dst,
      emitted,
      incomplete,
      last,
      feature,
    )
    doAssert emitted

  for picture in [whole, cut]:
    let before = getOccupiedMem()
    var work: Workspace
    work.run(picture)
    when not defined(useMalloc): # That counts nothing.
      doAssert getOccupiedMem() > before + 3 * 61 * 43 * sizeof(int64)
    work.whole = @[]
    doAssert getOccupiedMem() == before,
      $(getOccupiedMem() - before) & " bytes beside the planes"

proc badTileStopsTheHelper() =
  ## A picture with a tile that `decodeTiles` must be told to pass over is not decoded as if it
  ## had none.
  var picture = handMade(320, 128)
  var own = picture.styles.main
  own.cod.packets.transform = ctPart1 # One component cannot be transformed.
  picture.styles.tiles = @[TileCoding(id: 1, header: own)]
  var
    work: Workspace
    budget = budgetOf()
    dst: seq[byte]
    emitted: bool
  doAssertRaises(AssertionDefect):
    discard picture.decoded(work, budget, dst, emitted)

func littleBytes(value: int64, size = 4): string =
  for i in 0 ..< size:
    result.add char((value shr (8 * i)) and 0xFF)

func number32(data: openArray[byte], at: int): int64 =
  for i in countdown(3, 0):
    result = result shl 8 or int64(data[at + i])

proc wideOpenJpeg() =
  ## Encode 16 by 8 PGX inputs with opj_compress -n 2, adding -t 8,8 for the tiled
  ## case and -I for 9/7. Decode the raw references with opj_decompress, using -r 1
  ## for the reduced tiled picture, and store them as little-endian uint32.
  ## The 9/7 PGX sources are min(131071, (16*y + x)*1040) at 17 bits and
  ## (64000 + 137*x + 23*y + 5*x*y)*128 at 24 bits. The 5/3 sources are below.
  ## These files use four-byte samples, beyond the reference manifest's 8 and 16.
  const Pictures = [
    (17, staticRead("widefixtures/grey53u17.j2k")),
    (24, staticRead("widefixtures/grey53u24tiles.j2k")),
  ]
  for (depth, data) in Pictures:
    let got = decode(data.toBytes)
    doAssert got.r.ok, got.r.describe
    doAssert got.r.info.outputChannels[0].depth == depth
    let count = 1'i64 shl depth
    var expected: string
    for x in [0'i64, 1, 0, 1, count - 2, count - 1]:
      expected.add littleBytes(x)
    for i in 0 ..< 16 * 8 - 6:
      expected.add littleBytes((int64(i) * 0x9E3779B9'i64) mod count)
    doAssert got.pixels == expected.toBytes, "5/3 against the PGX source at " & $depth

  let tiled = Pictures[1][1].toBytes
  let reduced = decode(tiled, J2kOptions(reduce: 1))
  const Reduced = staticRead("widefixtures/grey53u24tiles.r1.raw")
  let reference = Reduced.toBytes
  doAssert reduced.r.ok and reduced.r.info.tilesAcross == 2, reduced.r.describe
  doAssert reduced.pixels == reference
  let region = J2kRect(x: 6, y: 2, width: 6, height: 4)
  let part = decode(tiled, J2kOptions(reduce: 1, region: region))
  doAssert part.r.ok, part.r.describe
  doAssert part.pixels == reference[44 ..< 56] & reference[76 ..< 88],
    "Reduced region crossing the tile seam"

  const Lossy = [
    (
      17,
      staticRead("widefixtures/grey97u17.j2k"),
      staticRead("widefixtures/grey97u17.r0.raw"),
    ),
    (
      24,
      staticRead("widefixtures/grey97u24.j2k"),
      staticRead("widefixtures/grey97u24.r0.raw"),
    ),
  ]
  for (depth, data, samples) in Lossy:
    let lossy = decode(data.toBytes)
    doAssert lossy.r.ok, lossy.r.describe
    let wanted = samples.toBytes
    doAssert lossy.pixels.len == wanted.len
    var largest: int64
    var squared: float64
    for at in countup(0, wanted.len - 4, 4):
      let delta = abs(lossy.pixels.number32(at) - wanted.number32(at))
      largest = max(largest, delta)
      squared += float64(delta) * float64(delta)
    let mse = squared / float64(wanted.len div 4)
    echo depth, "-bit 9/7, max error ", largest, ", MSE ", mse
    doAssert largest <= 2 and mse <= 0.30

proc noisyWavelet() =
  ## Generate a PGX headed "PG ML + 24 16 12" followed by a newline and 192
  ## big-endian uint32 samples. Draw them with Python's Random(str(('noise', 24,
  ## '0', 0))).randint(0, 2**24 - 1), reusing the generator for all samples.
  ## Encode with opj_compress -I -n 3 -b 32,32. For the 30-bit stream set Ssiz at
  ## offset 42 to 29, which scales the dequantization step and level shift by 64.
  ## The raw references are the samples of a decoder written from T.800 apart from this
  ## library, in double precision, packed as little-endian uint32; it gave the same samples
  ## in every case. That decoder is not kept in the repository, so only the .j2k files can be
  ## made again. Substituting OpenJPEG's high-band scale for 1/K in the library's inverse
  ## lifting made both comparisons fail.
  const Pictures = [
    (
      staticRead("widefixtures/noise97u24.j2k"),
      staticRead("widefixtures/noise97u24.r0.raw"),
    ),
    (
      staticRead("widefixtures/noise97u30.j2k"),
      staticRead("widefixtures/noise97u30.r0.raw"),
    ),
  ]
  for (data, expected) in Pictures:
    let got = decode(data.toBytes)
    doAssert got.r.ok, got.r.describe
    doAssert got.pixels == expected.toBytes,
      $got.r.info.outputChannels[0].depth & "-bit 9/7"

proc widePacket(
    samples: seq[int64], bandPlanes: int, band = LL, wrong = WrongSymbol()
): string =
  ## One block in one LL packet, with up to 37 magnitude planes.
  var magnitude = 0'i64
  for value in samples:
    magnitude = max(magnitude, abs(value))
  if magnitude == 0:
    result = "\0"
  else:
    var planes = 0
    while magnitude != 0:
      inc planes
      magnitude = magnitude shr 1
    let source = Source(width: samples.len, height: 1, band: band, values: samples)
    let style =
      if wrong.plane == 0:
        Style()
      else:
        Style(coding: CodingParams(blockFlags: {flagSegmentation}))
    let blockData = encode(source, planes, style, wrong).bytes
    let passes = 3 * planes - 2
    var lengthBits = FirstLengthBits
    let bits =
      "11" & repeat('0', bandPlanes - planes) & "1" & passCode(passes) &
      lengthCode(passes, blockData.len, lengthBits)
    for b in bits.packed:
      result.add char(b)
    for b in blockData:
      result.add char(b)

func wideHeader(
    width: int,
    components: seq[string],
    exponent: int,
    lossy, transformed: bool,
    levels = 0,
    tileWidth = width,
): string =
  let styles = if lossy: 2 else: 1
  let bands = 1 + 3 * levels
  let quant = "\xFF\x5C" & be(3 + bands * styles, 2) & (if lossy: "\xE2" else: "\xE0")
  let step = be(exponent shl (if lossy: 11 else: 3), styles)
  let coding =
    "\xFF\x52\0\x0C\0\0\0\1" & be(ord(transformed), 1) & be(levels, 1) & "\4\4\0" &
    be(ord(not lossy), 1)
  siz(width, 1, components, tileWidth = tileWidth) & quant & repeat(step, bands) & coding

proc wideStream(
    components: seq[string],
    samples: openArray[seq[int64]],
    exponent = 31,
    lossy = false,
    transformed = false,
): string =
  ## Without wavelet levels the planes are the samples. 9/7 uses a step of 1 when the
  ## exponent equals the precision, and restores the midpoint before rounding.
  var tile = TilePart(count: 1)
  for values in samples:
    tile.packets.add widePacket(values, exponent + 6)
  wideHeader(samples[0].len, components, exponent, lossy, transformed) & tile.segment &
    "\xFF\xD9"

proc deepSamples() =
  ## Compare with the centred source samples and with the exact RCT at the 31-bit endpoints.
  for depth in [17, 24, 25, 31]:
    let half = 1'i64 shl (depth - 1)
    let values = @[-half, -12'i64, 0, 18, half - 2, half - 1]
    let reverse = values.reversed
    let blue = values[1 .. ^1] & values[0 .. 0]
    var y, cb, cr: seq[int64]
    for i, v in values:
      cb.add blue[i] - reverse[i]
      cr.add v - reverse[i]
      y.add reverse[i] + ((cb[i] + cr[i]) shr 2)
    for signed in [false, true]:
      let component = be((depth - 1) or (ord(signed) shl 7), 1) & "\1\1"
      let shift = if signed: 0'i64 else: half
      var grey, rgb: string
      for i, v in values:
        grey.add littleBytes(v + shift)
        rgb.add littleBytes(v + shift)
        rgb.add littleBytes(reverse[i] + shift)
        rgb.add littleBytes(blue[i] + shift)
      for (lossy, transformed, planes, expected) in [
        (false, false, @[values], grey),
        (true, false, @[values], grey),
        (false, true, @[y, cb, cr], rgb),
        (true, false, @[values, reverse, blue], rgb),
      ]:
        let components =
          if planes.len == 1:
            @[component]
          else:
            @[component, component, component]
        let stream = wideStream(components, planes, depth, lossy, transformed)
        let got = decode(stream.toBytes)
        doAssert got.r.ok, got.r.describe
        doAssert got.pixels == expected.toBytes, $depth & " " & $signed & " " & $lossy

proc deepClipping() =
  # Maximal 37-plane coefficients can exceed the channel range even with no synthesis.
  const Half = 1'i64 shl 30
  const Magnitude = (1'i64 shl 37) - 1
  let values = @[-Magnitude, -Half - 1, Half, Magnitude]
  for lossy in [false, true]:
    let stream = wideStream(@["\x9E\1\1"], [values], lossy = lossy)
    let got = decode(stream.toBytes)
    doAssert got.r.ok, got.r.describe
    let want = repeat(littleBytes(-Half), 2) & repeat(littleBytes(Half - 1), 2)
    doAssert got.pixels == want.toBytes, "37-plane coefficients must clip at 31 bits"

proc deepChannels() =
  let stream = wideStream(
    @["\7\1\1", "\x8F\2\1", "\x1F\2\1", "\x25\1\1"],
    [
      @[-127'i64, -25, 0, 127],
      @[-32_000'i64, 32_000],
      @[0'i64, 0x765432],
      @[-0x1FFFFFFFFF'i64, -1, 0, 0x1FFFFFFFFF],
    ],
  )
  let header = box("ihdr", be(1, 4) & be(4, 4) & "\0\4\xFF\7\0\0")
  let colour = box("colr", "\1\0\0" & be(18, 4))
  let definitions = box(
    "cdef", "\0\4" & "\0\0\0\0\0\1" & "\0\1\0\0\0\2" & "\0\2\0\0\0\3" & "\0\3\0\1\0\0"
  )
  let wrapped = file(colour & definitions, stream, header = header).toBytes
  let got = decode(wrapped)
  doAssert got.r.ok and got.r.info.pixelStride == 15, got.r.describe
  doAssert got.r.info.colourSpaces[0].kind == j2cSycc
  doAssert got.r.info.channels[^1] == J2kChannel(index: 3, kind: j2chOpacity)
  var want: string
  for i, luma in [1'i64, 103, 128, 255]:
    want.add littleBytes(luma, 1)
    want.add littleBytes([-32_000'i64, 32_000][i div 2], 2)
    want.add littleBytes([0x80000000'i64, 0x80765432][i div 2])
    want.add littleBytes([1'i64, 0x1FFFFFFFFF, 0x2000000000, 0x3FFFFFFFFF][i], 8)
  doAssert got.pixels == want.toBytes
  let region = J2kOptions(region: J2kRect(x: 1, width: 2, height: 1))
  let part = decode(wrapped, region)
  doAssert part.r.ok and part.pixels == want[15 ..< 45].toBytes

proc forward53(row: array[8, int64]): tuple[low, high: seq[int64]] =
  ## T.800 F-3 and F-4 on a row starting at an even position.
  result.high = newSeq[int64](4)
  result.low = newSeq[int64](4)
  for i in 0 ..< 4:
    result.high[i] = row[2 * i + 1] - ((row[2 * i] + row[min(2 * i + 2, 6)]) shr 1)
  for i in 0 ..< 4:
    result.low[i] =
      row[2 * i] + ((result.high[max(i - 1, 0)] + result.high[i] + 2) shr 2)

func constant97(low, high: float64): array[2, float64] =
  ## F-7 through F-11. Equal coefficients in each half give two equal neighbours
  ## at every lift, also where the boundary reflects them.
  var
    even = low * 1.230174104914001
    odd = high / 1.230174104914001
  even -= 0.443506852043971 * (2 * odd)
  odd -= 0.882911075530934 * (2 * even)
  even += 0.052980118572961 * (2 * odd)
  odd += 1.586134342059924 * (2 * even)
  [even, odd]

func stored(sample: float64, depth: int, signed: bool): int64 =
  let half = 1'i64 shl (depth - 1)
  let rounded = int64(round(sample))
  clamp(rounded, -half, half - 1) + (if signed: 0'i64 else: half)

proc checkDepthStream(data, full, low: string, width, size, channels: int) =
  let stride = size * channels
  for reduce in 0 .. ord(low.len != 0):
    let pixels = if reduce == 0: full else: low
    for region in [J2kRect(), J2kRect(x: width div 2 - 2, width: 4, height: 1)]:
      let options = J2kOptions(reduce: reduce, region: region)
      let got = decode(data.toBytes, options)
      doAssert got.r.ok, got.r.describe
      let outRect = got.r.info.output
      let start = int(outRect.x) * stride
      let stop = start + int(outRect.width) * stride
      doAssert got.r.info.pixelStride == stride and
        outputSize(got.r.info, options) == stop - start
      doAssert got.pixels == pixels[start ..< stop].toBytes

proc reversibleDepth(depth: int, signed, rgb: bool, tiles: int) =
  let
    spread = 1'i64 shl (depth - 3)
    size = if depth == 32: 4 else: 8
    shift =
      if signed:
        0'i64
      else:
        4 * spread
    component = char(depth - 1 + 128 * ord(signed)) & "\1\1"
    channels = if rgb: 3 else: 1
    source = [-spread, 7'i64, spread - 1, -23, spread div 2, -spread div 3, 1, 95]
  var
    data =
      wideHeader(tiles * 8, sequtils.repeat(component, channels), 31, false, rgb, 1, 8)
    full, reduced: string
  for t in 0 ..< tiles:
    var coded, low: array[3, array[8, int64]]
    var base = source
    if t == 1:
      base.reverse()
    for x, sample in base:
      let r = sample
      let g = base[7 - x]
      let b = base[(x + 2) mod 8]
      coded[0][x] =
        if rgb:
          (r + 2 * g + b) shr 2
        else:
          r
      coded[1][x] = b - g
      coded[2][x] = r - g
      for v in (if rgb: @[r, g, b] else: @[r]):
        full.add littleBytes(v + shift, size)
    var ll, hl: string
    for c in 0 ..< channels:
      let bands = forward53(coded[c])
      ll.add widePacket(bands.low, 37)
      hl.add widePacket(bands.high, 37, HL)
      for x, sample in bands.low:
        low[c][x] = sample
    for x in 0 ..< 4:
      if rgb:
        let g = low[0][x] - ((low[1][x] + low[2][x]) shr 2)
        for sample in [g + low[2][x], g, g + low[1][x]]:
          let centered = clamp(sample, -4 * spread, 4 * spread - 1)
          reduced.add littleBytes(centered + shift, size)
      else:
        reduced.add littleBytes(low[0][x] + shift, size)
    data.add TilePart(tile: t, count: 1, packets: ll & hl).segment
  checkDepthStream(data & "\xFF\xD9", full, reduced, tiles * 8, size, channels)

proc irreversibleDepth(depth: int, signed, rgb, leveled: bool) =
  let
    width = if leveled: 8 else: 4
    size = if depth == 32: 4 else: 8
    delta = float64(1'i64 shl (depth - 31))
    component = char(depth - 1 + 128 * ord(signed)) & "\1\1"
    channels = if rgb: 3 else: 1
  var data = wideHeader(
    2 * width, sequtils.repeat(component, channels), 31, true, rgb, ord(leveled), width
  )
  var full, reduced: string
  for t in 0 .. 1:
    let sign = if t == 0: 1'i64 else: -1'i64
    var ll, hl: string
    var low: array[3, float64]
    var row: array[3, array[2, float64]]
    for c, coeff in [311_256_021'i64, 48_191_331, -68_251_932]:
      if c < channels:
        let l = sign * coeff
        let h = sign * (coeff div 5)
        ll.add widePacket(repeat(l, 4), 37)
        if leveled:
          hl.add widePacket(repeat(h, 4), 37, HL)
        low[c] =
          (float64(coeff) + (if coeff < 0: -0.5 else: 0.5)) * float64(sign) * delta
        let high = (float64(h) + (if h < 0: -0.5 else: 0.5)) * (2 * delta)
        row[c] =
          if leveled:
            constant97(low[c], high)
          else:
            [low[c], low[c]]
    template addPixel(dst: var string, y, cb, cr: float64) =
      if rgb:
        for value in [y + 1.402 * cr, y - 0.34413 * cb - 0.71414 * cr, y + 1.772 * cb]:
          dst.add littleBytes(stored(value, depth, signed), size)
      else:
        dst.add littleBytes(stored(y, depth, signed), size)

    for x in 0 ..< width:
      let k = x mod 2
      addPixel(full, row[0][k], row[1][k], row[2][k])
    if leveled:
      for _ in 0 ..< 4:
        addPixel(reduced, low[0], low[1], low[2])
    data.add TilePart(tile: t, count: 1, packets: ll & hl).segment
  checkDepthStream(data & "\xFF\xD9", full, reduced, 2 * width, size, channels)

proc lastDepths() =
  ## The old depth refusal stopped these streams before their tiles.
  for depth in [32, 33, 37, 38]:
    for signed in [false, true]:
      for rgb in [false, true]:
        for tiles in [1, 2]:
          reversibleDepth(depth, signed, rgb, tiles)
        for leveled in [false, true]:
          irreversibleDepth(depth, signed, rgb, leveled)

proc minimum38() =
  ## E-2 limits Mb to 37. A single reversible coefficient stops one short of
  ## -2^37, but the RCT can reconstruct it, or go below it and trigger clipping.
  const
    Least = -(1'i64 shl 37)
    Most = -Least - 1
  for signed in [false, true]:
    let component = char(37 + 128 * ord(signed)) & "\1\1"
    let shift =
      if signed:
        0'i64
      else:
        -Least
    let grey = wideStream(@[component], [@[Least + 1, Most]])
    let got = decode(grey.toBytes)
    doAssert got.r.ok, got.r.describe
    doAssert got.pixels ==
      (littleBytes(Least + 1 + shift, 8) & littleBytes(Most + shift, 8)).toBytes
    let rgb = wideStream(
      sequtils.repeat(component, 3),
      [@[Least + 1, Least + 1], @[2'i64, 4], @[2'i64, 4]],
      transformed = true,
    )
    let transformed = decode(rgb.toBytes)
    doAssert transformed.r.ok, transformed.r.describe
    var expected: string
    for value in [Least + 2, Least, Least + 2, Least + 3, Least, Least + 3]:
      expected.add littleBytes(value + shift, 8)
    doAssert transformed.pixels == expected.toBytes

proc damaged38() =
  for lossy in [false, true]:
    let header = wideHeader(2, @["\xA5\1\1"], 31, lossy, false)
    let samples = @[711_643_019'i64, -327_821_311]
    let plain = decode(wideStream(@["\xA5\1\1"], [samples], lossy = lossy).toBytes)
    doAssert plain.r.ok, plain.r.describe
    let broken = widePacket(samples, 37, wrong = WrongSymbol(plane: 3, symbol: 0))
    let tile = TilePart(count: 1, packets: broken).segment
    let data = header[0 .. ^3] & "\x20" & header[^1] & tile & "\xFF\xD9"
    let partial = decode(data.toBytes)
    doAssert partial.r.status == j2DamagedData and partial.r.written == 16,
      partial.r.describe
    doAssert partial.pixels != plain.pixels and partial.pixels != newSeq[byte](16)

proc main() =
  wideOpenJpeg()
  noisyWavelet()
  deepSamples()
  deepClipping()
  deepChannels()
  lastDepths()
  minimum38()
  damaged38()
  badTileStopsTheHelper()
  tileToPixels()
  channelsOfTheRequest()
  wrongSymbol()
  faultsAndEnds()
  onlyWhatFitsIsKept()
  onlyPlanesAreHeld()

when isMainModule:
  main()
