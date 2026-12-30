## Checks tiles whose components have wavelets of their own (T.800 A.6.2): pictures spliced from
## those of one component by tools/fixtures_wavelets.py, small streams made here, and the planes
## of one sample type that all of a tile's components are brought to.
##
## Seen to fail with such tiles refused again in tile.nim (samplesOfEach), and with each of these
## changed alone. In mixedplanes.nim: the reversible transform not asked for by `emitsWhole`
## (samplesOfEach), no component carried over (samplesOfEach), the planes kept that one was
## carried over from (sameThroughTheOther), no work unit for a row (rowsCharged), and a row walked where the window has no columns
## (noColumn). In channelrows.nim: samples cut off in place of
## rounded, and the level shift left in them (samplesOfEach). In tile.nim: the second list, the
## samples that are carried over or what is given back for them not counted, and the rows of the
## output left out of the largest sum (memory). In decode.nim: the second list not charged or not
## given back (memory), and each of the three conditions that drop a plane or a list
## (storageBetweenTiles).

import std/[assertions, importutils, math, sequtils, strutils]
import nimJPEG2000io
import
  nimJPEG2000io/[
    budget, channels, coding, grid, mixedplanes, output, packets, passes, pixels,
    segments, synthesis, tile, types,
  ]
import nimJPEG2000io/decode {.all.} # `start`, which shows in no result.
import plannedtiles, refpics
import channelmodel except isSpaced
from peeking import least, siz
from decoding import
  be, box, Coding, Decoded, decode, Example, file, fixture, Grey8, HighPacket, inBits,
  LowPacket, Quant, storedSamples, stream, toBytes

const
  Coc97 = "\xFF\x53\x00\x09\x01\x00\x01\x04\x04\x00\x00"
    ## Component 1 with one level of the 9/7 wavelet.
  Qcc97 = "\xFF\x5D\x00\x0C\x01\x42" & repeat("\x48\x00", 4)
  Pictures = {
    "wave539753.j2k": @[0, 2],
    "wave975397sub.j2k": @[1],
    "wave53mct97.j2k": @[0, 1, 2],
    "wave53tilecoc.j2k": @[0, 2],
  } ## The components without loss, of the last one but for its third tile.

func twice(packets: varargs[string]): string =
  for packet in packets:
    result.add packet & packet

proc samplesOfEach() =
  ## The samples are those of each component's own picture: with the 5/3 wavelet the same ones,
  ## and with the 9/7 as near as those of any other picture, which tdecode.nim judges.
  for (name, lossless) in Pictures:
    for reduce in 0 .. (if name == "wave53mct97.j2k": 0 else: 2):
      let
        r = reference(name, reduce)
        got = fixture(name).decode(J2kOptions(reduce: reduce))
      doAssert got.r.ok and got.r.feature == j2fUnspecified, name
      let samples =
        if r.layout.allIt(it.dx == 1 and it.dy == 1):
          got.inBits(r.bits)
        else:
          got.storedSamples(r.bits)
      doAssert samples.len == r.byteLen, name
      let
        (own, want) = (samples.planes(r), r.sampleBytes.planes(r))
        verdict = samples.sameSamples(r)
      doAssert verdict.same, verdict.why
      for c in lossless:
        for i in 0 ..< want[c].len:
          let (x, y) = (i mod r.width shl reduce, i div r.width shl reduce)
          if name != "wave53tilecoc.j2k" or (x div 16, y div 11) != (0, 1):
            doAssert own[c][i] == want[c][i], name & " component " & $c

func cropped(whole: Decoded, region: J2kRect): seq[byte] =
  let info = whole.r.info
  for y in region.y ..< region.y + region.height:
    let first = (y * info.output.width + region.x) * info.pixelStride
    result.add whole.pixels[int(first) ..< int(first + region.width * info.pixelStride)]

proc regions() =
  ## A part of the picture is that part of the whole.
  for (name, _) in Pictures:
    let
      data = fixture(name)
      whole = data.decode
    for region in [
      J2kRect(x: 9, y: 5, width: 17, height: 13),
      J2kRect(x: 3, y: 11, width: 1, height: 1),
      J2kRect(x: 30, y: 0, width: 1, height: 22),
      J2kRect(x: 0, y: 21, width: 31, height: 1),
    ]:
      let got = data.decode(J2kOptions(region: region))
      doAssert got.r.ok and got.pixels == whole.cropped(region), name & $region

proc tilesInTurn() =
  ## A tile with both wavelets, then three of one: each is what it is alone. Then such pictures
  ## in turn with a decoder that is used again.
  let
    tiles = fixture("wave53tilecoc.j2k")
    whole = tiles.decode
  for (x, y) in [(0, 0), (16, 0), (0, 11), (16, 11)]:
    let one = J2kRect(x: x, y: y, width: min(16, 31 - x), height: 11)
    doAssert tiles.decode(J2kOptions(region: one)).pixels == whole.cropped(one), $one
  var decoder: J2kDecoder
  for name in [
    "wave53tilecoc.j2k", "rgb53.jp2", "wave539753.j2k", "rgb97.jp2", "wave53mct97.j2k",
    "wave975397sub.j2k", "wave539753.j2k", "grey53.jp2", "wave539753.j2k",
  ]:
    let data = fixture(name)
    doAssert decoder.decode(data).pixels == data.decode.pixels, name

proc handMadeStreams() =
  ## Two components of the same packets, the second read with the 9/7 wavelet: each is what it is
  ## alone. Then the irreversible transform over three and the 5/3 behind them, also in 38 bits.
  let
    settings = Quant & Coding
    quant97 = "\xFF\x5C\x00\x0B\x42" & repeat("\x48\x00", 4)
    lossy = quant97 & Coding[0 .. ^2] & "\x00"
    alone = stream([Grey8], LowPacket & HighPacket, lossy).toBytes.decode
    first = Example.toBytes.decode
    pair = stream(
      [Grey8, Grey8], twice(LowPacket, HighPacket), settings & Coc97 & Qcc97
    ).toBytes.decode
  doAssert pair.r.ok and alone.r.ok and alone.pixels != first.pixels, pair.r.describe
  for i in 0 ..< 9:
    doAssert pair.pixels[2 * i] == first.pixels[i]
    doAssert pair.pixels[2 * i + 1] == alone.pixels[i]
  let
    transform =
      lossy[0 ..< quant97.len] & Coding[0 .. 7] & "\x01" & Coding[9 .. ^2] & "\x00"
    coc53 = "\xFF\x53\x00\x09\x03\x00\x01\x04\x04\x00\x01"
    qcc53 = "\xFF\x5D\x00\x08\x03\x40\x40\x48\x48\x50"
    three = stream(
      newSeqWith(3, Grey8), LowPacket.repeat(3) & HighPacket.repeat(3), transform
    ).toBytes.decode
  doAssert three.r.ok, three.r.describe
  for fourth in ["\x07\x01\x01", "\xA5\x01\x01"]:
    let
      four = stream(
        newSeqWith(3, Grey8) & fourth,
        LowPacket.repeat(4) & HighPacket.repeat(4),
        transform & coc53 & qcc53,
      ).toBytes.decode
      own = stream([fourth], LowPacket & HighPacket).toBytes.decode
      size = own.pixels.len div 9
    doAssert four.r.ok and four.pixels.len == 9 * (3 + size), four.r.describe
    for i in 0 ..< 9:
      let at = i * (3 + size)
      doAssert four.pixels[at ..< at + 3] == three.pixels[3 * i ..< 3 * i + 3]
      doAssert four.pixels[at + 3 ..< at + 3 + size] ==
        own.pixels[size * i ..< size * (i + 1)]

proc transformOverBoth() =
  ## A component transform over two wavelets is a fault (T.800 G.2 and G.3).
  let
    transform = Quant & Coding[0 .. 7] & "\x01" & Coding[9 .. ^1]
    packets = LowPacket.repeat(3) & HighPacket.repeat(3)
    got =
      stream(newSeqWith(3, Grey8), packets, transform & Coc97 & Qcc97).toBytes.decode
  doAssert got.r.status == j2BadHeader and got.r.written == 0, got.r.describe

proc boxesAndDisplay() =
  ## A palette over either component, opacity, and RGB of a picture with both wavelets.
  let
    data = stream(
      [Grey8, Grey8], twice(LowPacket, HighPacket), Quant & Coding & Coc97 & Qcc97
    )
    plain = data.toBytes.decode
  for boxes in [
    palette(200, [8, 12]) & mapping([(1, 0), (0, -1), (0, 1), (1, 1)]),
    box("cdef", "\x00\x02" & "\x00\x00\x00\x00\x00\x01" & "\x00\x01\x00\x01\x00\x00"),
  ]:
    let
      wrapped = file(data, boxes)
      got = wrapped.toBytes.decode
    doAssert got.r.ok, got.r.describe
    doAssert got.pixels == plain.throughBoxes(wrapped)
  let
    colours = fixture("wave53tilecoc.j2k")
    shown = colours.decode(J2kOptions(pixels: j2pRgb8))
  doAssert shown.r.ok and shown.pixels == colours.decode.pixels, shown.r.describe

func row[T: Sample](samples: openArray[T], budget: var Budget): WaveScratch[T] =
  ## A plane of one row, rebuilt.
  let window = Rect(x1: samples.len, y1: 1)
  doAssert result.layOut(window, 0, 0, window, budget) == j2Ok
  for i, sample in samples:
    result.samples[i] = sample

proc emitted[T: Sample](plane: sink WaveScratch[T], component: Component): seq[byte] =
  ## What `emit` stores of a plane of one row.
  let
    components = [component]
    channels = Channels(sources: @[direct(components, 0)])
    window = plane.rebuilt.window
  var
    budget = budgetOf()
    planes = newSeq[WaveScratch[T]](1)
    rows: RowScratch
    format: PixelFormat
    feature: J2kFeature
    written = false
  planes[0] = plane
  doAssert pixelFormat(window, components, channels.sources, 1, budget, format) == j2Ok
  result = newSeq[byte](format.totalBytes)
  doAssert rows.emit(
    planes,
    components,
    channels,
    ctNone,
    window,
    window,
    1,
    format,
    [],
    budget,
    result,
    written,
    feature,
  ) == j2Ok

proc sameThroughTheOther() =
  ## A sample carried over into the other type is stored as it would have been: halves, what does
  ## not fit, NaN and infinities from float64, and any int64 at all, at every depth and sign.
  var
    real = @[
      0.0, 0.5, 1.5, -0.5, -1.5, 2.5, 0.49999999999999994, NaN, Inf, -Inf, 1e300, -1e300
    ]
    whole = @[0'i64, 1, -1, 2, high(int64), low(int64), high(int64) - 1, low(int64) + 1]
  for bits in 0 .. 62:
    for near in [-1'i64, 0, 1]:
      for value in [(1'i64 shl bits) + near, near - (1'i64 shl bits)]:
        whole.add value
        real.add [float64(value) - 0.5, float64(value), float64(value) + 0.5]
  var budget = budgetOf()
  for depth in 1 .. 38:
    for signed in [false, true]:
      let component = Component(dx: 1, dy: 1, precision: depth, signed: signed)
      var
        fromReal = real.row(budget)
        toWhole: WaveScratch[int64]
        fromWhole = whole.row(budget)
        toReal: WaveScratch[float64]
      doAssert fromReal.carryOver(toWhole, component, budget) == j2Ok
      doAssert fromWhole.carryOver(toReal, component, budget) == j2Ok
      doAssert fromReal.samples.len == 0 and fromWhole.samples.len == 0
      let name = $depth & (if signed: " signed" else: " unsigned")
      var other = budgetOf()
      doAssert toWhole.emitted(component) == real.row(other).emitted(component), name
      doAssert toReal.emitted(component) == whole.row(other).emitted(component), name

proc rowsCharged() =
  ## The walk over the rows is work: `carryOver` charges what `layOut` does, and a unit a row.
  privateAccess(Budget)
  let
    window = Rect(x1: 3, y1: 5)
    component = Component(dx: 1, dy: 1, precision: 8)
  var
    budget = budgetOf()
    alone = budgetOf()
    source: WaveScratch[float64]
    target, laidOut: WaveScratch[int64]
  doAssert source.layOut(window, 0, 0, window, budget) == j2Ok
  doAssert laidOut.layOut(window, 0, 0, window, alone) == j2Ok
  let before = budget.used[costWork]
  doAssert source.carryOver(target, component, budget) == j2Ok
  doAssert budget.used[costWork] - before == alone.used[costWork] + 5,
    "no work unit a row"

proc least(data: seq[byte], options: J2kOptions, decodes: bool): int64 =
  ## The least `maxBytes` that is no limit.
  var dst = newSeq[byte](1 shl 14)
  least(
    proc(memory: int64): bool =
      var limited = options
      limited.maxBytes = memory
      let r =
        if decodes:
          decodeJ2k(data, dst, limited)
        else:
          peekJ2k(data, limited)
      doAssert r.ok or r.status == j2LimitReached, r.describe
      r.ok
  )

proc leastBehindThePackets(picture: Picture): int64 =
  ## The least memory that the stages behind the packets get along with, when these bring no
  ## block. The caller has charged the records.
  privateAccess(Workspace)
  var dst = newSeq[byte](picture.format.totalBytes)
  least(
    proc(memory: int64): bool =
      var
        work: Workspace
        budget = budgetOf(memory)
        written = false
        fault = j2Ok
        feature: J2kFeature
      template write(T: typedesc): J2kStatus =
        work.write(
          T, picture.data, picture.canvas, picture.plan, picture.format,
          picture.channels, nil, budget, dst, written, fault, feature,
        )

      var status =
        work.start(picture.canvas, picture.styles, picture.plan, 0, budget, feature)
      if status == j2Ok:
        status =
          if work.components.emitsWhole:
            write(int64)
          else:
            write(float64)
      work.finish(budget)
      doAssert status in {j2Ok, j2LimitReached} and budget.freeMemory == memory
      status == j2Ok
  )

let flat = stream(
  newSeqWith(4, Grey8),
  "\x00\x00\x00\x00",
  "\xFF\x5C\x00\x04\x40\x40" & "\xFF\x52\x00\x0C\x00\x00\x00\x01\x01\x00\x04\x04\x00\x01" &
    "\xFF\x53\x00\x09\x03\x00\x00\x04\x04\x00\x00" & "\xFF\x5D\x00\x06\x03\x42\x48\x00",
).toBytes
  ## Four components without a level and without data, the last one with the 9/7 wavelet. Of one row
  ## of it the rows of the transform take more than the samples that are carried over.

proc isExact(picture: Picture): bool =
  ## Whether the count is what the stages hold at most.
  var
    packets = 0'i64
    feature: J2kFeature
  doAssert packetMemory(picture.components, packets, feature) == j2Ok
  picture.leastBehindThePackets ==
    picture.counted - recordBytes(picture.canvas) - packets - CoeffBytes - FlagBytes

proc memory() =
  ## A peek counts exactly what the tile holds at most: the second list of planes, all planes
  ## and the samples that are carried over, or the rows of the output in place of what was given
  ## back. A decode is refused with a byte less, as the peek is.
  let dot = J2kOptions(region: J2kRect(width: 1, height: 1))
  for options in [J2kOptions(), dot]:
    doAssert flat.least(options, decodes = true) == flat.least(options, decodes = false)
    doAssert opened(flat, options).isExact
  for (name, _) in Pictures:
    for options in [
      J2kOptions(),
      dot,
      J2kOptions(region: J2kRect(x: 2, y: 9, width: 25, height: 1)),
      J2kOptions(region: J2kRect(x: 9, y: 5, width: 11, height: 4)),
    ]:
      let
        data = fixture(name)
        enough = data.least(options, decodes = false)
      doAssert opened(name, options).isExact, name
      # No peek knows the list of the blocks' spans, nor the bytes of a block from two layers.
      var limited = options
      limited.maxBytes = enough + 64 * 24 + 256
      doAssert data.decode(limited).r.ok, name
      limited.maxBytes = enough - 1
      doAssert data.decode(limited).r.status == j2LimitReached, name

proc storageBetweenTiles() =
  ## Between two tiles only the planes stay that the next one takes again, each in the list of its
  ## component's wavelet.
  privateAccess(Workspace)
  var
    work: Workspace
    budget = budgetOf()
    feature: J2kFeature

  proc run(picture: Picture) =
    var
      dst = newSeq[byte](picture.format.totalBytes)
      emitted, incomplete: bool
      last: int64
    doAssert work.decodeTiles(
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
    ) == j2Ok

  proc kept(picture: Picture): (seq[bool], seq[bool]) =
    ## Which planes are there when the first tile of a picture starts: whole and real ones.
    doAssert work.start(
      picture.canvas, picture.styles, picture.plan, 0, budget, feature
    ) == j2Ok
    for plane in work.whole:
      result[0].add plane.samples.len > 0
    for plane in work.real:
      result[1].add plane.samples.len > 0
    work.finish(budget)

  run(opened("wave539753.j2k")) # In float64: the first and the last were carried over.
  doAssert kept(opened("wave539753.j2k")) ==
    (@[false, false, false], @[false, true, false])
  doAssert kept(opened("rgb53.jp2")) == (@[false, false, false], @[])
  run(opened("wave53mct97.j2k")) # In int64: the last one was.
  doAssert kept(opened("wave53mct97.j2k")) ==
    (@[true, true, true, false], @[false, false, false, false])
  doAssert kept(opened("grey97.jp2")) == (@[], @[false])
  # Here the samples that were carried over are as many as those of the planes.
  run(opened(flat))
  doAssert kept(opened(flat)) ==
    (@[true, true, true, false], @[false, false, false, false])
  run(opened("rgb97.jp2"))
  doAssert kept(opened("wave539753.j2k")) ==
    (@[false, false, false], @[false, false, false])
  doAssert budget.freeMemory == Ample, "memory stays charged"

proc noColumn() =
  ## A window with no columns walks no row. The picture is 4 by 65,536, spacing 2 by 2, and the
  ## region is the column at x = 1: 32,768 empty rows. That is `j2Ok` and nothing written under
  ## `maxWork` 4,000. Walking the rows would pass the limit.
  let
    spaced = "\x07\x02\x02"
    data = (
      siz(4, 65_536, @[spaced, spaced]) & "\xFF\x5C\x00\x04\x40\x40" &
      "\xFF\x52\x00\x0C\x00\x00\x00\x01\x00\x00\x04\x04\x00\x01" &
      "\xFF\x53\x00\x09\x01\x00\x00\x04\x04\x00\x00" & "\xFF\x5D\x00\x06\x01\x42\x48\x00" &
      "\xFF\x90\x00\x0A\x00\x00" & be(16, 4) & "\x00\x01\xFF\x93\x00\x00\xFF\xD9"
    ).toBytes
    got = data.decode(
      J2kOptions(
        region: J2kRect(x: 1, width: 1, height: 65_536), maxWork: 4_000, maxSamples: 4
      )
    )
  doAssert got.r.ok and got.r.written == 0 and got.r.info.output.width == 0,
    $got.r.status

samplesOfEach()
regions()
noColumn()
tilesInTurn()
handMadeStreams()
transformOverBoth()
boxesAndDisplay()
sameThroughTheOther()
rowsCharged()
memory()
storageBetweenTiles()
