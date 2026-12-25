## Checks that a tile's samples reach their place in the caller's buffer, and no byte beside it.
## Without output.nim the import fails. Leaving out the level shift fails testLevelShift, and
## shifting signed components as well fails testDepths. Converting before clipping, either
## comparison the other way round, or another rounding fails testRange. A row or column counted
## from the tile instead of the picture fails testTilePositions, and reading a plane at the first
## one's place fails testOwnPlaces. A transform written into the planes fails testRepeat, and
## rows kept larger than their count, or left out of it, fail testDropped or testBudget. Every
## check in `refusal` and `emit` has a case in testRefusals, testMismatches or testBudget that
## fails without it.

import std/[assertions, math]
import nimJPEG2000io/[budget, coding, grid, output, pixels, synthesis, types]

const
  Canary = 0xA5'u8
  Margin = 64 ## Canaries before and after the picture.
  Levels = [0, 1, 127, 128, 254, 255]

type Picture = object ## All that `emit` needs besides the samples.
  components: seq[Component]
  output: Rect
  format: PixelFormat

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func grey(): Component =
  Component(dx: 1, dy: 1, precision: 8)

proc unlimited(): Budget =
  doAssert initBudget(high(int64), high(int64), high(int64), result) == j2Ok

proc picture(output: Rect, channels: int): Picture =
  result = Picture(output: output)
  for _ in 0 ..< channels:
    result.components.add grey()
  var budget = unlimited()
  doAssert pixelFormat(output, result.components, budget, result.format) == j2Ok

proc plane[T](window: Rect, samples: openArray[T]): WaveScratch[T] =
  ## The state `reconstruct` leaves for a tile-component without decomposition levels.
  var budget = unlimited()
  doAssert result.layOut(window, 0, 0, window, budget) == j2Ok
  doAssert result.samples.len == samples.len
  for i, sample in samples:
    result.samples[i] = sample

proc samePlanes[T](window: Rect, samples: openArray[T]): seq[WaveScratch[T]] =
  ## Three planes of the same samples, each built: a plane cannot be copied.
  result = @[]
  for _ in 0 .. 2:
    result.add plane(window, samples)

proc emitted[T](
    picture: Picture,
    planes: openArray[WaveScratch[T]],
    transform: ComponentTransform,
    dst: var openArray[byte],
): J2kStatus =
  var scratch: RowScratch
  var budget = unlimited()
  var feature = j2fUnspecified
  result = scratch.emit(
    planes, picture.components, transform, picture.output, picture.format, budget, dst,
    feature,
  )
  doAssert feature == j2fUnspecified

proc rowOf[T](channels: openArray[seq[T]], transform = ctNone): seq[byte] =
  ## The bytes of a picture of one row.
  let window = rect(0, 0, channels[0].len, 1)
  var planes: seq[WaveScratch[T]] = @[]
  for samples in channels:
    planes.add plane(window, samples)
  result = newSeq[byte](channels.len * channels[0].len)
  doAssert picture(window, channels.len).emitted(planes, transform, result) == j2Ok

proc testLevelShift() =
  # T.800 J.10.5: one column of nine samples, after the shift.
  const expected = [101'u8, 103, 104, 105, 96, 97, 96, 102, 109]
  const samples = [-27'i64, -25, -24, -23, -32, -31, -32, -26, -19]
  let window = rect(0, 0, 1, 9)
  var whole = [plane(window, samples)]
  var bytes: array[9, byte]
  doAssert picture(window, 1).emitted(whole, ctNone, bytes) == j2Ok
  doAssert bytes == expected
  var floats: array[9, float64]
  for i, sample in samples:
    floats[i] = float64(sample)
  var real = [plane(window, floats)]
  bytes = default(array[9, byte])
  doAssert picture(window, 1).emitted(real, ctNone, bytes) == j2Ok
  doAssert bytes == expected

proc testTransforms() =
  # The forward transforms of T.800 G-3 to G-5 and G-9 to G-11 on level shifted pixels.
  var expected: seq[byte] = @[]
  var whole: array[3, seq[int64]]
  var real: array[3, seq[float64]]
  for r in Levels:
    for g in Levels:
      for b in Levels:
        expected.add [byte(r), byte(g), byte(b)]
        let (i0, i1, i2) = (r - 128, g - 128, b - 128)
        whole[0].add floorDiv(i0 + 2 * i1 + i2, 4)
        whole[1].add i2 - i1
        whole[2].add i0 - i1
        let (f0, f1, f2) = (float64(i0), float64(i1), float64(i2))
        real[0].add 0.299 * f0 + 0.587 * f1 + 0.114 * f2
        real[1].add -0.16875 * f0 - 0.33126 * f1 + 0.5 * f2
        real[2].add 0.5 * f0 - 0.41869 * f1 - 0.08131 * f2
  doAssert rowOf(whole, ctReversible) == expected
  doAssert rowOf(real, ctIrreversible) == expected
  doAssert rowOf(whole) != expected and rowOf(real) != expected,
    "Without the transform the samples are written as they are"

proc testRange() =
  const far = 1'i64 shl 50
  doAssert rowOf([@[-129'i64, -128, -127, 126, 127, 128]]) ==
    @[0'u8, 0, 1, 254, 255, 255]
  doAssert rowOf([@[-far, far, low(int64), high(int64), low(int64) + 1]]) ==
    @[0'u8, 255, 0, 255, 0]
  # Red is Y2 + green, blue Y1 + green, and green Y0 - (Y1 + Y2) / 4.
  doAssert rowOf([@[0'i64], @[far], @[far]], ctReversible) == @[255'u8, 0, 255]
  doAssert rowOf([@[0'i64], @[-far], @[-far]], ctReversible) == @[0'u8, 255, 0]

  doAssert rowOf([@[-128.6, -128.0, 127.0, 127.4, 127.6, 1e300, -1e300]]) ==
    @[0'u8, 0, 255, 255, 255, 255, 0]
  doAssert rowOf([@[float64(far), -float64(far), 1e19, -1e19, Inf, -Inf, NaN]]) ==
    @[255'u8, 0, 255, 0, 255, 0, 0], "NaN is byte 0"
  doAssert rowOf([@[NaN], @[NaN], @[NaN]]) == @[0'u8, 0, 0]
  # A half goes to the even neighbour, whichever sign it has.
  doAssert rowOf([@[-2.5, -1.5, -0.5, 0.5, 1.5, 2.5, 126.5, -127.5]]) ==
    @[126'u8, 126, 128, 128, 130, 130, 254, 0]
  doAssert rowOf([@[0.49999999999999994, -0.49, 0.51, -0.51]]) ==
    @[128'u8, 128, 129, 127]
  doAssert rowOf([@[0.0], @[1e300], @[1e300]], ctIrreversible) == @[255'u8, 0, 255]
  # Red and blue are infinite, and green is the difference of two infinities.
  doAssert rowOf([@[0.0], @[-Inf], @[Inf]], ctIrreversible) == @[255'u8, 0, 0]

proc testDepths() =
  # `emit` refuses all of these but unsigned eight bits.
  var bytes: array[5, byte]
  clipRow([-9'i64, -8, 0, 7, 8], 4, false, bytes)
  doAssert bytes == [0'u8, 0, 8, 15, 15]
  clipRow([-9'i64, -8, 0, 7, 8], 4, true, bytes)
  doAssert bytes == [0xF8'u8, 0xF8, 0, 7, 7], "A signed sample is not shifted"
  clipRow([-200.0, -1.0, NaN, 0.6, 200.0], 8, true, bytes)
  doAssert bytes == [0x80'u8, 0xFF, 0x80, 1, 127]
  clipRow([-2'i64, -1, 0, 1, 2], 1, false, bytes)
  doAssert bytes == [0'u8, 0, 1, 1, 1]
  # The end of the shorter row is the end.
  bytes = [9'u8, 9, 9, 9, 9]
  clipRow([0'i64, 0], 8, false, bytes)
  doAssert bytes == [128'u8, 128, 9, 9, 9]
  clipRow([1'i64, 1, 1], 8, false, bytes.toOpenArray(0, 1))
  doAssert bytes == [129'u8, 129, 9, 9, 9]

func sampleAt(x, y: int64, channel: int): int64 =
  ## Different for neighbours in every direction, and never `Canary` once shifted.
  (x * 7 + y * 31 + int64(channel) * 53) mod 160 - 128

proc checkTile(target: Picture, window: Rect, scratch: var RowScratch) =
  ## Emits one tile between canaries and looks at every byte of the buffer.
  let channels = target.components.len
  var planes: seq[WaveScratch[int64]] = @[]
  for c in 0 ..< channels:
    var samples: seq[int64] = @[]
    for y in window.y0 ..< window.y1:
      for x in window.x0 ..< window.x1:
        samples.add sampleAt(x, y, c)
    planes.add plane(window, samples)
  let size = int(target.format.totalBytes)
  var buffer = newSeq[byte](size + 2 * Margin)
  for item in buffer.mitems:
    item = Canary
  var budget = unlimited()
  var feature = j2fUnspecified
  doAssert scratch.emit(
    planes,
    target.components,
    ctNone,
    target.output,
    target.format,
    budget,
    buffer.toOpenArray(Margin, Margin + size - 1),
    feature,
  ) == j2Ok
  doAssert scratch.release(budget) == j2Ok
  for i in 0 ..< Margin:
    doAssert buffer[i] == Canary and buffer[^(i + 1)] == Canary,
      "Wrote beside the picture"
  var i = Margin
  for y in target.output.y0 ..< target.output.y1:
    for x in target.output.x0 ..< target.output.x1:
      for c in 0 ..< channels:
        let inside = x in window.x0 ..< window.x1 and y in window.y0 ..< window.y1
        let expected =
          if inside:
            byte(sampleAt(x, y, c) + 128)
          else:
            Canary
        doAssert buffer[i] == expected,
          "Wrong byte at " & $(x, y, c) & " for tile " & $window
        inc i

proc testTilePositions() =
  # Tiles at the corners, on the edges and in the middle, one of them a single sample, and wide
  # enough for whole vectors with a tail. The scratch goes from one size to the next.
  let output = rect(3, 5, 103, 14)
  const columns = [3'i64, 4, 41, 103]
  const rows = [5'i64, 6, 9, 14]
  var scratch: RowScratch
  for channels in [3, 1, 3]:
    let target = picture(output, channels)
    checkTile(target, output, scratch)
    for r in 0 .. 2:
      for c in 0 .. 2:
        checkTile(
          target, rect(columns[c], rows[r], columns[c + 1], rows[r + 1]), scratch
        )
    for empty in [rect(7, 7, 7, 9), rect(7, 7, 9, 7), rect(0, 0, 0, 0)]:
      checkTile(target, empty, scratch)

proc levelled[T](tc, window: Rect, levels, channel: int): WaveScratch[T] =
  ## A plane of `tc` with that many decomposition levels, the samples of `window` in place.
  ## Each level count puts them at another offset.
  var budget = unlimited()
  doAssert result.layOut(tc, levels, levels, window, budget) == j2Ok
  let place = result.rebuilt
  doAssert place.window == window
  for y in window.y0 ..< window.y1:
    for x in window.x0 ..< window.x1:
      let at = (y - window.y0) * place.stride + (x - window.x0)
      result.samples[place.offset + int(at)] = T(sampleAt(x, y, channel))

proc checkOwnPlaces[T](transform: ComponentTransform) =
  ## Planes of unequal level counts give the bytes of planes without levels.
  let tc = rect(0, 0, 16, 16)
  for window in [tc, rect(3, 2, 12, 11)]:
    let target = picture(tc, 3)
    var alike, unlike: seq[WaveScratch[T]] = @[]
    for c in 0 .. 2:
      alike.add levelled[T](tc, window, 0, c)
      unlike.add levelled[T](tc, window, 2 - c, c)
    doAssert unlike[0].rebuilt.offset != unlike[1].rebuilt.offset
    doAssert unlike[1].rebuilt.offset != unlike[2].rebuilt.offset
    var expected = newSeq[byte](int(target.format.totalBytes))
    var actual = expected
    doAssert target.emitted(alike, transform, expected) == j2Ok
    doAssert target.emitted(unlike, transform, actual) == j2Ok
    doAssert actual == expected, $transform & " in " & $window

proc testOwnPlaces() =
  checkOwnPlaces[int64](ctNone)
  checkOwnPlaces[int64](ctReversible)
  checkOwnPlaces[float64](ctNone)
  checkOwnPlaces[float64](ctIrreversible)

proc checkRepeat[T](transform: ComponentTransform) =
  ## A second `emit` of the same planes writes the same bytes and leaves the planes alone.
  let window = rect(0, 0, 3, 1)
  let planes = [
    plane(window, [T(-3), T(100), T(0)]),
    plane(window, [T(-7), T(-255), T(1)]),
    plane(window, [T(5), T(-255), T(2)]),
  ]
  let target = picture(window, 3)
  var first, second = newSeq[byte](9)
  var scratch: RowScratch
  var budget = unlimited()
  var feature = j2fUnspecified
  for dst in [addr first, addr second]:
    doAssert scratch.emit(
      planes, target.components, transform, window, target.format, budget, dst[],
      feature,
    ) == j2Ok
  doAssert second == first, $transform
  doAssert planes[0].samples == @[T(-3), T(100), T(0)]
  doAssert planes[1].samples == @[T(-7), T(-255), T(1)]
  doAssert planes[2].samples == @[T(5), T(-255), T(2)]

proc testRepeat() =
  checkRepeat[int64](ctReversible)
  checkRepeat[float64](ctIrreversible)

proc emitRows[T](
    scratch: var RowScratch, width: int, channels: int, transform: ComponentTransform
) =
  let window = rect(0, 0, width, 1)
  let target = picture(window, channels)
  var planes: seq[WaveScratch[T]] = @[]
  for _ in 0 ..< channels:
    planes.add plane(window, newSeq[T](width))
  var dst = newSeq[byte](width * channels)
  var budget = unlimited()
  var feature = j2fUnspecified
  doAssert scratch.emit(
    planes, target.components, transform, window, target.format, budget, dst, feature
  ) == j2Ok
  doAssert scratch.release(budget) == j2Ok

proc testDropped() =
  ## A scratch that held wide rows gives them up: what it keeps is what it is charged for.
  ## Read from Nim's allocator, which `-d:useMalloc` replaces.
  when not defined(useMalloc):
    const Wide = 100_000
    var scratch: RowScratch
    for (channels, width) in [(1, Wide), (3, 0), (3, 4)]:
      emitRows[int64](scratch, Wide, 3, ctReversible)
      let before = getOccupiedMem()
      if width == 0:
        let none = plane(rect(0, 0, 4, 0), newSeq[int64](0))
        let target = picture(rect(0, 0, 4, 4), 3)
        var dst = newSeq[byte](48)
        var budget = unlimited()
        var feature = j2fUnspecified
        doAssert scratch.emit(
          [none, none, none],
          target.components,
          ctReversible,
          target.output,
          target.format,
          budget,
          dst,
          feature,
        ) == j2Ok
        doAssert scratch.release(budget) == j2Ok
      else:
        emitRows[int64](scratch, width, channels, ctNone)
      doAssert before - getOccupiedMem() > 20 * Wide, $(channels, width)
    # The other sample type and no transform: neither needs the rows of the one before.
    emitRows[int64](scratch, Wide, 3, ctReversible)
    var before = getOccupiedMem()
    emitRows[float64](scratch, 4, 3, ctIrreversible)
    doAssert before - getOccupiedMem() > 20 * Wide
    # One kind of row at a time is too large, and the others are as before.
    emitRows[int64](scratch, Wide, 3, ctNone)
    before = getOccupiedMem()
    emitRows[int64](scratch, 4, 3, ctNone)
    doAssert before - getOccupiedMem() > 2 * Wide, "Bytes kept"
    emitRows[int64](scratch, Wide, 3, ctReversible)
    before = getOccupiedMem()
    emitRows[int64](scratch, Wide, 3, ctNone)
    doAssert before - getOccupiedMem() > 20 * Wide, "Rows of int64 kept"
    emitRows[float64](scratch, Wide, 3, ctIrreversible)
    before = getOccupiedMem()
    emitRows[float64](scratch, Wide, 3, ctNone)
    doAssert before - getOccupiedMem() > 20 * Wide, "Rows of float64 kept"

proc refused(
    components: openArray[Component], transform: ComponentTransform, expected: J2kStatus
): J2kFeature =
  ## Asks `refusal`, and `emit` with planes that are otherwise sound.
  result = j2fUnspecified
  doAssert refusal(components, transform, result) == expected
  let window = rect(0, 0, 2, 1)
  var target = Picture(components: @components, output: window)
  var budget = unlimited()
  doAssert pixelFormat(window, components, budget, target.format) == j2Ok
  var planes: seq[WaveScratch[int64]] = @[]
  for _ in components:
    planes.add plane(window, [0'i64, 0])
  var scratch: RowScratch
  var feature = j2fUnspecified
  var dst = newSeq[byte](256)
  doAssert scratch.emit(
    planes, components, transform, window, target.format, budget, dst, feature
  ) == expected
  doAssert feature == result
  doAssert dst == newSeq[byte](256), "Nothing is written on a refusal"

proc testRefusals() =
  let
    deep = Component(dx: 1, dy: 1, precision: 12)
    signed = Component(dx: 1, dy: 1, precision: 8, signed: true)
    wide = Component(dx: 2, dy: 1, precision: 8)
    tall = Component(dx: 1, dy: 2, precision: 8)
    g = grey()
  # Legal, and named.
  for (components, transform, name) in [
    (@[g, g], ctNone, j2fComponentCount),
    (@[g, g, g, g], ctReversible, j2fComponentCount),
    (@[deep], ctNone, j2fSampleDepth),
    (@[deep, deep, deep], ctReversible, j2fSampleDepth),
    (@[signed], ctNone, j2fSignedSamples),
    (@[g, deep, g], ctNone, j2fMixedDepths),
    (@[g, wide, g], ctNone, j2fSubsampling),
    (@[wide, wide, wide], ctReversible, j2fSubsampling),
    (@[g, g, g], ctPart1, j2fPart2AnnexA),
    (@[g, g, g], ctPart2, j2fPart2AnnexJ),
  ]:
    doAssert refused(components, transform, j2UnsupportedFeature) == name
    doAssert name in OutputUnsupportedFeatures
  # T.800 G.2 and G.3 do not allow these.
  for transform in [ctReversible, ctIrreversible]:
    for components in [
      @[g], @[g, g], @[g, deep, g], @[g, g, deep], @[g, wide, g], @[g, g, tall]
    ]:
      doAssert refused(components, transform, j2BadHeader) == j2fUnspecified
  var feature = j2fUnspecified
  doAssert refusal([g], ctNone, feature) == j2Ok
  for transform in [ctNone, ctReversible, ctIrreversible]:
    doAssert refusal([g, g, g], transform, feature) == j2Ok
  doAssert feature == j2fUnspecified

proc testMismatches() =
  let window = rect(2, 2, 6, 5)
  let target = picture(rect(1, 1, 8, 7), 3)
  let zeros = newSeq[int64](12)
  var dst = newSeq[byte](int(target.format.totalBytes))
  var planes = samePlanes(window, zeros)
  doAssert target.emitted(planes, ctReversible, dst) == j2Ok
  let blank = newSeq[byte](dst.len)
  dst = blank

  template refuse(why: string, body: untyped) =
    block:
      var target {.inject.} = target
      var planes {.inject.} = samePlanes(window, zeros)
      var transform {.inject, used.} = ctNone
      body
      doAssert target.emitted(planes, transform, dst) == j2InvalidRequest, why
      doAssert dst == blank, why

  refuse "The transform of the other wavelet":
    transform = ctIrreversible
  refuse "A plane too few":
    planes.setLen 2
  refuse "A plane too many":
    planes.add plane(window, zeros)
  refuse "Planes with different windows":
    planes[2] = plane(rect(2, 2, 5, 6), zeros)
  refuse "One plane without samples":
    planes[1] = WaveScratch[int64]()
  refuse "Only one plane with samples":
    planes[0] = WaveScratch[int64]()
    planes[1] = WaveScratch[int64]()
  refuse "A plane that was cut":
    planes[2].samples.setLen 11
  refuse "The format of another width":
    target.format.width = 8
  refuse "A row stride too short":
    target.format.rowStride = 18
  refuse "Another order of the channels":
    swap(target.format.channels[0].offset, target.format.channels[2].offset)
  refuse "A size beyond int64":
    target.output = rect(0, 0, high(int64), high(int64))
  refuse "Reversed bounds":
    target.output = rect(8, 1, 1, 7)
  for outside in [
    rect(3, 1, 10, 7),
    rect(1, 3, 8, 9),
    rect(0, 0, 7, 6),
    rect(0, 0, 5, 6),
    rect(0, 0, 7, 4),
  ]:
    # Each rectangle leaves out a side of the window.
    let moved = picture(outside, 3)
    var room = newSeq[byte](int(moved.format.totalBytes))
    var planes = samePlanes(window, zeros)
    let expected = if outside in [rect(0, 0, 7, 6)]: j2Ok else: j2InvalidRequest
    doAssert moved.emitted(planes, ctNone, room) == expected, $outside

  var real = [plane(window, newSeq[float64](12))]
  let single = picture(rect(1, 1, 8, 7), 1)
  doAssert single.emitted(real, ctNone, dst) == j2Ok
  dst = blank
  var realRgb = samePlanes(window, newSeq[float64](12))
  doAssert target.emitted(realRgb, ctReversible, dst) == j2InvalidRequest
  doAssert target.emitted(planes, ctNone, dst.toOpenArray(0, dst.high - 1)) ==
    j2BufferTooSmall,
    "The buffer holds the whole picture, also when the tile is smaller"
  doAssert dst == blank

proc testBudget() =
  let window = rect(0, 0, 5, 4)
  let rgb = picture(window, 3)
  let single = picture(window, 1)
  var planes = samePlanes(window, newSeq[int64](20))
  var dst: array[60, byte]
  var feature = j2fUnspecified
  var scratch: RowScratch
  var needed = -1'i64
  doAssert scratchBytes(5, 3, ctNone, needed) == j2Ok and needed == 15
  doAssert scratchBytes(5, 1, ctNone, needed) == j2Ok and needed == 0
  doAssert scratchBytes(5, 3, ctReversible, needed) == j2Ok and needed == 135
  doAssert scratchBytes(5, 3, ctIrreversible, needed) == j2Ok and needed == 135
  needed = 7
  doAssert scratchBytes(high(int64), 3, ctNone, needed) == j2LimitReached
  doAssert scratchBytes(high(int64) div 8, 1, ctReversible, needed) == j2LimitReached
  doAssert scratchBytes(high(int64) div 25, 3, ctReversible, needed) == j2LimitReached
  doAssert scratchBytes(-1, 3, ctNone, needed) == j2InvalidRequest
  doAssert needed == 7

  proc run(picture: Picture, budget: var Budget, transform = ctNone): J2kStatus =
    scratch.emit(
      planes.toOpenArray(0, picture.components.high),
      picture.components,
      transform,
      picture.output,
      picture.format,
      budget,
      dst,
      feature,
    )

  # One unit too few of either.
  var budget: Budget
  doAssert initBudget(14, 60, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2LimitReached
  doAssert dst == default(array[60, byte])
  doAssert budget.charge(costMemory, 14) == j2Ok, "A refusal keeps no memory"
  doAssert initBudget(15, 59, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2LimitReached
  doAssert dst == default(array[60, byte])
  doAssert initBudget(134, 60, 0, budget) == j2Ok
  doAssert rgb.run(budget, ctReversible) == j2LimitReached
  doAssert dst == default(array[60, byte])
  doAssert initBudget(135, 60, 0, budget) == j2Ok
  doAssert rgb.run(budget, ctReversible) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "Rows not charged"
  doAssert scratch.release(budget) == j2Ok
  # The next tile replaces the memory's charge and adds to the work.
  doAssert initBudget(15, 120, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "Memory not charged"
  doAssert rgb.run(budget) == j2Ok
  doAssert budget.charge(costWork, 1) == j2LimitReached, "Work not charged"
  doAssert scratch.release(budget) == j2Ok
  doAssert budget.charge(costMemory, 15) == j2Ok, "Memory not given back"
  doAssert scratch.release(budget) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "Given back twice"
  # A grey picture after an RGB one is charged nothing for rows.
  doAssert initBudget(15, 80, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2Ok
  doAssert single.run(budget) == j2Ok
  doAssert budget.charge(costMemory, 15) == j2Ok, "One channel needs no memory"
  # Nor is a narrower one charged for what a wider one left.
  let narrow = picture(rect(0, 0, 2, 4), 3)
  let slim = plane(narrow.output, newSeq[int64](8))
  doAssert initBudget(15, 60, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2Ok
  doAssert scratch.release(budget) == j2Ok
  doAssert initBudget(6, 24, 0, budget) == j2Ok
  doAssert scratch.emit(
    [slim, slim, slim],
    narrow.components,
    ctNone,
    narrow.output,
    narrow.format,
    budget,
    dst,
    feature,
  ) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached
  doAssert scratch.release(budget) == j2Ok
  dst = default(array[60, byte])
  # A tile without samples needs nothing, however wide it is.
  let nothing = samePlanes(rect(0, 0, 5, 0), newSeq[int64](0))
  doAssert initBudget(0, 0, 0, budget) == j2Ok
  doAssert scratch.emit(
    nothing, rgb.components, ctNone, window, rgb.format, budget, dst, feature
  ) == j2Ok
  # A budget that never saw the charge cannot take it back.
  doAssert initBudget(15, 60, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2Ok
  var other: Budget
  doAssert rgb.run(other) == j2InvalidRequest

proc main*() =
  testLevelShift()
  testTransforms()
  testRange()
  testDepths()
  testTilePositions()
  testOwnPlaces()
  testRefusals()
  testMismatches()
  testBudget()
  testRepeat()
  testDropped()

when isMainModule:
  main()
