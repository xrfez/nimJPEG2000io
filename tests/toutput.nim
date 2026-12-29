## Checks that a tile's samples reach their place in the caller's buffer, and no byte beside it.
## Every channel here is the component in its place: tpalette.nim has the others.
## Without output.nim the import fails. Leaving out the level shift fails testLevelShift, and
## shifting signed components as well, clipping to another depth or swapping the two bytes of a
## sample fails testDepths. Converting before clipping, either comparison the other way round, or
## another rounding fails testRange. Refusing three components of one depth for their signs, or
## clipping all by the first one's, fails testTransformSigns. A channel written at another
## offset or distance fails testSideBySide or testChannelCounts, and a transform that reaches
## past the third component, or that is left out beside a fourth, fails testBesideTransform. A
## row or column counted from the tile instead of the picture fails testTilePositions, and
## reading a plane at the first one's place fails testOwnPlaces. A transform written into the
## planes fails testRepeat, and rows kept larger than their count, or left out of it, fail
## testDropped or testBudget. The output cleared for every tile, not at all, before the memory is
## had or for a tile without a pixel fails testFirstTile. Every check in `refusal` and
## `emit` has a case in testRefusals, testMismatches or testBudget that fails without it.

## Storing a wide row as uint16, or selecting that width for uniform channels, fails
## testDepths. Selecting it for mixed channels fails testSideBySide.

import std/[assertions, math, sequtils]
import nimJPEG2000io/[budget, channels, coding, grid, output, pixels, synthesis, types]

const
  Canary = 0xA5'u8
  Margin = 63
    ## Canaries before and after the picture. Odd, and so is every row of pixels.
  Levels = [0, 1, 127, 128, 254, 255]

type Picture = object ## All that `emit` needs besides the samples.
  components: seq[Component]
  output: Rect
  format: PixelFormat

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func component(depth: int64, signed = false): Component =
  Component(dx: 1, dy: 1, precision: depth, signed: signed)

func grey(): Component =
  component(8)

func inPlace(components: openArray[Component]): Channels =
  ## The channels of a picture without a palette or a mapping.
  result = Channels()
  for i, c in components:
    result.sources.add ChannelSource(
      component: i, column: NoColumn, depth: c.precision, signed: c.signed
    )

func refusal(
    components: openArray[Component],
    transform: ComponentTransform,
    feature: var J2kFeature,
): J2kStatus =
  refusal(components, inPlace(components).sources, transform, feature)

func scratchBytes(
    width: int64,
    channels: openArray[J2kOutputChannel],
    transform: ComponentTransform,
    bytes: var int64,
): J2kStatus =
  var sources = newSeq[ChannelSource](channels.len)
  for source in sources.mitems:
    source.column = NoColumn
  scratchBytes(rect(0, 0, width, 1), 1, [grey()], channels, sources, transform, bytes)

proc emit[T](
    scratch: var RowScratch,
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    transform: ComponentTransform,
    output: Rect,
    format: PixelFormat,
    budget: var Budget,
    dst: var openArray[byte],
    feature: var J2kFeature,
): J2kStatus =
  ## Writes a tile when others were written before, so that no other byte may change.
  var emitted = true
  scratch.emit(
    planes,
    components,
    inPlace(components),
    transform,
    output,
    output,
    1,
    format,
    [],
    budget,
    dst,
    emitted,
    feature,
  )

proc unlimited(): Budget =
  doAssert initBudget(high(int64), high(int64), high(int64), result) == j2Ok

proc picture(output: Rect, components: openArray[Component]): Picture =
  result = Picture(output: output, components: @components)
  var budget = unlimited()
  doAssert pixelFormat(output, components, 1, budget, result.format) == j2Ok

proc picture(output: Rect, channels: int): Picture =
  var components: seq[Component] = @[]
  for _ in 0 ..< channels:
    components.add grey()
  result = picture(output, components)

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

proc rowOf[T](
    channels: openArray[seq[T]], components: openArray[Component], transform = ctNone
): seq[byte] =
  ## The bytes of a picture of one row.
  let window = rect(0, 0, channels[0].len, 1)
  var planes: seq[WaveScratch[T]] = @[]
  for samples in channels:
    planes.add plane(window, samples)
  let target = picture(window, components)
  result = newSeq[byte](int(target.format.totalBytes))
  doAssert target.emitted(planes, transform, result) == j2Ok

proc rowOf[T](channels: openArray[seq[T]], transform = ctNone): seq[byte] =
  ## The same with eight bits a channel, unsigned.
  var components: seq[Component] = @[]
  for _ in channels:
    components.add grey()
  result = rowOf(channels, components, transform)

func bounds(c: Component): tuple[least, most, shift: int64] =
  ## What a component can store, and what is added to its samples.
  let count = 1'i64 shl c.precision
  if c.signed:
    result = (-(count div 2), count div 2 - 1, 0'i64)
  else:
    result = (0'i64, count - 1, count div 2)

func plainValue(sample: int64, c: Component): int64 =
  let (least, most, shift) = c.bounds
  if sample > most - shift:
    result = most
  elif sample < least - shift:
    result = least
  else:
    result = sample + shift

func plainValue(sample: float64, c: Component): int64 =
  ## NaN is the lowest value, and a half goes to the even one.
  let (least, most, shift) = c.bounds
  if sample >= float64(most - shift):
    result = most
  elif sample > float64(least - shift):
    # Taken towards zero, the fraction is exact: from the whole number below it is rounded.
    let whole = trunc(sample)
    let rest = abs(sample - whole)
    result = int64(whole) + shift
    if rest > 0.5 or (rest == 0.5 and (result and 1) == 1):
      result += (if sample < 0: -1 else: 1)
  else:
    result = least

func addPlain[T](bytes: var seq[byte], sample: T, c: Component) =
  ## The plain writer that `emit` is compared with: one sample, the low byte first.
  let value = plainValue(sample, c)
  let size =
    if c.precision <= 8:
      1
    elif c.precision <= 16:
      2
    else:
      4
  for i in 0 ..< size:
    bytes.add byte((value shr (8 * i)) and 0xFF)

func plainRow[T](
    channels: openArray[seq[T]], components: openArray[Component]
): seq[byte] =
  result = @[]
  for x in 0 ..< channels[0].len:
    for c, component in components:
      result.addPlain(channels[c][x], component)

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

proc testTransformSigns() =
  ## Three components of one depth with signs of their own: G.2 and G.3 ask one depth, and
  ## G.1.2 shifts the unsigned ones alone.
  let
    u = component(8)
    s = component(8, signed = true)
  # Green is 10 - floor((-20 + 40) / 4) = 5, red 40 + 5 and blue -20 + 5.
  const whole = [@[10'i64, 127, -128], @[-20'i64, 0, 0], @[40'i64, 4, -4]]
  for (components, expected) in [
    (@[u, u, u], @[173'u8, 133, 113, 255, 254, 254, 0, 1, 1]),
    (@[s, s, s], @[45'u8, 5, 0xF1, 127, 126, 126, 0x80, 0x81, 0x81]),
    (@[u, s, u], @[173'u8, 5, 113, 255, 126, 254, 0, 0x81, 1]),
    (@[s, u, u], @[45'u8, 133, 113, 127, 254, 254, 0x80, 1, 1]),
    (@[u, u, s], @[173'u8, 133, 0xF1, 255, 254, 126, 0, 1, 0x81]),
  ]:
    doAssert rowOf(whole, components, ctReversible) == expected, $components
  # Red is 10 + 140.2, green 10 + 34.413 - 71.414 = -27.001, and blue 10 - 177.2.
  const real = [@[10.0], @[-100.0], @[100.0]]
  for (components, expected) in [
    (@[u, u, u], @[255'u8, 101, 0]),
    (@[s, u, s], @[127'u8, 101, 0x80]),
    (@[u, s, u], @[255'u8, 0xE5, 0]),
  ]:
    doAssert rowOf(real, components, ctIrreversible) == expected, $components

func edges(T: typedesc, c: Component): seq[T] =
  ## Samples at both ends of a component's range, one past them, around zero and far outside.
  let (least, most, shift) = c.bounds
  result = @[]
  for value in [least, most]:
    for step in -1'i64 .. 1:
      result.add T(value - shift + step)
  for value in [-1'i64, 0, 1, -(1'i64 shl 37), 1'i64 shl 37, low(int64), high(int64)]:
    result.add T(value)
  when T is SomeFloat:
    result.add [NaN, Inf, -Inf, 1e300, -1e300, 0.5, -0.5, 1.5, 0.25, -0.75]
    result.add [0.49999999999999994, -0.49999999999999994] # Next to a half, but no half.
    for value in [least, most]:
      for step in [-0.75, -0.5, -0.25, 0.25, 0.5, 0.75]:
        result.add T(value - shift) + step

proc checkDepth(T: typedesc, c: Component) =
  # Repeated with an odd count, so that each sample meets each place of a vector and the tail.
  var samples: seq[T] = @[]
  for _ in 0 ..< 5:
    samples.add edges(T, c)
    samples.add T(0)
    if samples.len mod 2 == 0:
      samples.add T(1)
  for count in [1, 3, 4]:
    var channels: seq[seq[T]] = @[]
    var components: seq[Component] = @[]
    for shifted in 0 ..< count:
      channels.add samples[shifted .. ^1] & samples[0 ..< shifted]
      components.add c
    doAssert rowOf(channels, components) == plainRow(channels, components),
      $T & " in " & $count & " channels of " & $c

proc testDepths() =
  for depth in 1'i64 .. 31:
    for signed in [false, true]:
      checkDepth(int64, component(depth, signed))
      checkDepth(float64, component(depth, signed))
  # A few by hand, so that the plain writer is not the only witness.
  doAssert rowOf([@[-9'i64, -8, 0, 7, 8]], [component(4)]) == @[0'u8, 0, 8, 15, 15]
  doAssert rowOf([@[-9'i64, -8, 0, 7, 8]], [component(4, signed = true)]) ==
    @[0xF8'u8, 0xF8, 0, 7, 7], "A signed sample is not shifted"
  doAssert rowOf([@[-200.0, -1.0, NaN, 0.6, 200.0]], [component(8, signed = true)]) ==
    @[0x80'u8, 0xFF, 0x80, 1, 127]
  doAssert rowOf([@[-2'i64, -1, 0, 1]], [component(1)]) == @[0'u8, 0, 1, 1]
  doAssert rowOf([@[-2049'i64, -1, 0, 2048]], [component(12)]) ==
    @[0'u8, 0, 0xFF, 0x07, 0x00, 0x08, 0xFF, 0x0F]
  doAssert rowOf([@[-2049'i64, -1, 0, 2048]], [component(12, signed = true)]) ==
    @[0x00'u8, 0xF8, 0xFF, 0xFF, 0, 0, 0xFF, 0x07]
  doAssert rowOf([@[-40000.0, 0.0, 40000.0, NaN]], [component(16)]) ==
    @[0'u8, 0, 0x00, 0x80, 0xFF, 0xFF, 0, 0]
  # With one bit the level shift is odd: the half goes to the value stored as even.
  doAssert rowOf([@[-0.5, -0.4, -0.6]], [component(1)]) == @[0'u8, 1, 0]

proc testSideBySide() =
  # 8 bits unsigned, 12 signed and 5 unsigned: at 0, 1 and 3 in pixels of 4 bytes.
  let components = [component(8), component(12, signed = true), component(5)]
  let format = picture(rect(0, 0, 1, 1), components).format
  doAssert format.pixelStride == 4
  doAssert format.channels[1].offset == 1 and format.channels[2].offset == 3
  const expected = [
    0x80'u8,
    0xFE,
    0xFF,
    16, # 0, -2 and 0
    0xFF,
    0xFF,
    0x07,
    31, # Above the range of each.
    0x00,
    0x00,
    0xF8,
    0, # Below it.
    0x81,
    0x23,
    0x01,
    1, # 1, 0x123 and -15
  ]
  let whole =
    [@[0'i64, 999, -999, 1], @[-2'i64, 9999, -9999, 0x123], @[0'i64, 99, -99, -15]]
  doAssert rowOf(whole, components) == @expected
  let wide = [component(8), component(24, signed = true), component(5)]
  doAssert rowOf(whole, wide) == plainRow(whole, wide)
  var real: seq[seq[float64]] = @[]
  for samples in whole:
    real.add @[]
    for sample in samples:
      real[^1].add float64(sample)
  doAssert rowOf(real, components) == @expected
  doAssert rowOf(real, wide) == plainRow(real, wide)

func sampleAt(x, y: int64, channel: int): int64 =
  ## Different for neighbours in every direction, and never `Canary` once shifted.
  (x * 7 + y * 31 + int64(channel) * 53) mod 160 - 128

func ramp(width, channel: int, c: Component): seq[int64] =
  ## A row of samples that uses all bits of the component.
  result = @[]
  for x in 0 ..< width:
    result.add (sampleAt(x, 0, channel) * (1'i64 shl c.precision) + 77 * x) div 256

proc testChannelCounts() =
  for (count, width) in {1: 37, 2: 37, 3: 37, 4: 37, 5: 37, 256: 9, 257: 9, 16384: 2}:
    var bytes, words, mixed: seq[Component] = @[]
    for c in 0 ..< count:
      bytes.add component(8)
      words.add component(16)
      mixed.add component(1 + (c * 7 + 11) mod 16, signed = c mod 3 == 1)
    for components in [bytes, words, mixed]:
      var channels: seq[seq[int64]] = @[]
      for c, component in components:
        channels.add ramp(width, c, component)
      doAssert rowOf(channels, components) == plainRow(channels, components),
        $count & " channels, the first " & $components[0]

proc checkBeside[T](transform: ComponentTransform, transformed: array[3, seq[T]]) =
  ## The first three channels are those of a picture of three, and the others as they are.
  for depth in [8'i64, 12]:
    let extras = [component(depth), component(5, signed = true)]
    let rgb = [component(depth), component(depth), component(depth)]
    let colours = rowOf(transformed, rgb, transform)
    doAssert colours != plainRow(transformed, rgb), "The transform changes something"
    for count in 1 .. 2:
      var channels = @transformed
      for c in 0 ..< count:
        channels.add newSeq[T](transformed[0].len)
        for x, sample in channels[^1].mpairs:
          sample = T(sampleAt(x, 1, c))
      var expected: seq[byte] = @[]
      let size = colours.len div transformed[0].len
      for x in 0 ..< transformed[0].len:
        expected.add colours[x * size ..< (x + 1) * size]
        for c in 0 ..< count:
          expected.addPlain(channels[3 + c][x], extras[c])
      let components = @rgb & extras[0 ..< count]
      doAssert rowOf(channels, components, transform) == expected,
        $transform & " in " & $components.len & " channels"

proc testBesideTransform() =
  var whole: array[3, seq[int64]]
  var real: array[3, seq[float64]]
  for c in 0 .. 2:
    for x in 0'i64 ..< 23:
      whole[c].add sampleAt(x, 0, c)
      real[c].add float64(sampleAt(x, 0, c)) + 0.25
  checkBeside(ctReversible, whole)
  checkBeside(ctIrreversible, real)

proc checkTile(target: Picture, window: Rect, scratch: var RowScratch) =
  ## Emits one tile between canaries and looks at every byte of the buffer.
  var planes: seq[WaveScratch[int64]] = @[]
  for c in 0 ..< target.components.len:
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
      let inside = x in window.x0 ..< window.x1 and y in window.y0 ..< window.y1
      for c, component in target.components:
        var expected: seq[byte] = @[]
        expected.addPlain(sampleAt(x, y, c), component)
        for value in expected:
          doAssert buffer[i] == (if inside: value else: Canary),
            "Wrong byte at " & $(x, y, c) & " for tile " & $window
          inc i

proc testTilePositions() =
  # Tiles at the corners, on the edges and in the middle, one of them a single sample, and wide
  # enough for whole vectors with a tail. The scratch goes from one size to the next.
  let output = rect(3, 5, 103, 14)
  const columns = [3'i64, 4, 41, 103]
  const rows = [5'i64, 6, 9, 14]
  var scratch: RowScratch
  let
    word = component(16)
    short = component(12, signed = true)
  for components in [
    @[grey(), grey(), grey()],
    @[grey()],
    @[word, word, word],
    @[word],
    @[grey(), word], # Two bytes at an odd place in every other pixel.
    @[grey(), short, component(5)],
    @[grey(), word, short, grey()],
    @[short, component(8, signed = true), word, word, grey()],
    @[grey(), grey(), grey()],
  ]:
    let target = picture(output, components)
    checkTile(target, output, scratch)
    for r in 0 .. 2:
      for c in 0 .. 2:
        checkTile(
          target, rect(columns[c], rows[r], columns[c + 1], rows[r + 1]), scratch
        )
    for empty in [rect(7, 7, 7, 9), rect(7, 7, 9, 7), rect(0, 0, 0, 0)]:
      checkTile(target, empty, scratch)

proc testFirstTile() =
  ## The first tile that has pixels sets every other byte of the picture to zero, and no byte
  ## past it. A tile that is refused or has no pixel leaves the buffer and the flag as they are.
  let
    output = rect(3, 5, 9, 8)
    target = picture(output, 3)
    size = int(target.format.totalBytes)
    untouched = newSeqWith(size + Margin, Canary)
  var
    scratch: RowScratch
    dst = untouched
    emitted = false
    feature = j2fUnspecified

  proc write(window: Rect, value: int64, budget: var Budget): J2kStatus =
    let samples =
      newSeqWith(int((window.x1 - window.x0) * (window.y1 - window.y0)), value - 128)
    result = scratch.emit(
      samePlanes(window, samples),
      target.components,
      inPlace(target.components),
      ctNone,
      output,
      output,
      1,
      target.format,
      [],
      budget,
      dst,
      emitted,
      feature,
    )
    doAssert scratch.release(budget) == j2Ok or result != j2Ok

  func filled(tiles: openArray[(Rect, byte)]): seq[byte] =
    result = newSeq[byte](size) & newSeqWith(Margin, Canary)
    for (tile, value) in tiles:
      for y in tile.y0 ..< tile.y1:
        for x in tile.x0 ..< tile.x1:
          let at = int((y - output.y0) * 6 + x - output.x0) * 3
          for c in 0 .. 2:
            result[at + c] = value

  let
    first = rect(5, 5, 7, 7)
    second = rect(7, 7, 9, 8)
  var short: Budget
  doAssert initBudget(5, 1000, 0, short) == j2Ok
    # Two of six bytes for the rows, and work.
  doAssert write(first, 7, short) == j2LimitReached
  doAssert dst == untouched and not emitted,
    "cleared before the last step that can fail"
  var budget = unlimited()
  doAssert write(rect(3, 5, 3, 8), 7, budget) == j2Ok
  doAssert dst == untouched and not emitted, "a tile without a pixel is none"
  doAssert write(first, 7, budget) == j2Ok
  doAssert emitted and dst == filled([(first, 7'u8)])
  doAssert write(second, 9, budget) == j2Ok
  doAssert emitted and dst == filled([(first, 7'u8), (second, 9'u8)]), "cleared twice"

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
  doAssert pixelFormat(window, components, 1, budget, target.format) == j2Ok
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
    deep = component(32)
    deepest = component(38, signed = true)
    twelve = component(12)
    signed = component(8, signed = true)
    wide = Component(dx: 2, dy: 1, precision: 8)
    tall = Component(dx: 1, dy: 2, precision: 8)
    g = grey()
  # Legal, and named.
  for (components, transform, name) in [
    (@[deep], ctNone, j2fSampleDepth),
    (@[deep, deep, deep], ctReversible, j2fSampleDepth),
    (@[g, g, g, deepest], ctReversible, j2fSampleDepth),
    (@[g, deep, g], ctNone, j2fSampleDepth),
    (@[g, g, g], ctPart1, j2fPart2AnnexA),
    (@[g, g, g], ctPart2, j2fPart2AnnexJ),
  ]:
    doAssert refused(components, transform, j2UnsupportedFeature) == name
    doAssert name in OutputUnsupportedFeatures
  # T.800 G.2 and G.3 do not allow these.
  for transform in [ctReversible, ctIrreversible]:
    for components in [
      @[g],
      @[g, g],
      @[g, twelve, g],
      @[g, g, twelve],
      @[twelve, signed, g],
      @[g, wide, g],
      @[g, g, tall],
    ]:
      doAssert refused(components, transform, j2BadHeader) == j2fUnspecified
  var feature = j2fUnspecified
  for components in [
    @[g],
    @[g, signed],
    @[g, twelve, signed],
    @[g, g, g, g],
    @[component(1), component(16)],
    @[g, wide, g],
    @[g, tall, wide],
  ]:
    doAssert refusal(components, ctNone, feature) == j2Ok
  for transform in [ctNone, ctReversible, ctIrreversible]:
    # What lies beside the three plays no part in the transform.
    for components in [
      @[g, g, g],
      @[signed, signed, signed],
      @[twelve, twelve, twelve, signed, g],
      @[g, signed, g],
      @[g, g, signed],
      @[signed, g, g, g],
      @[wide, wide, wide, tall],
    ]:
      doAssert refusal(components, transform, feature) == j2Ok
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
  refuse "No channels at all":
    target.components = @[]
    planes = @[]
  refuse "Another sign than the format's":
    target.components[2].signed = true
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

proc testScratchBytes() =
  let
    g = grey()
    word = component(16)
    short = component(9, signed = true)
  func formatOf(components: seq[Component]): seq[J2kOutputChannel] =
    picture(rect(0, 0, 1, 1), components).format.channels

  # Rows of bytes for two to four channels of one width only, and three of eight bytes a
  # sample for a transform: five samples wide.
  for (components, plain, transformed) in [
    (@[g], 0'i64, 120'i64),
    (@[word], 0'i64, 120'i64),
    (@[g, g], 10'i64, 130'i64),
    (@[g, word], 0'i64, 120'i64),
    (@[g, g, g], 15'i64, 135'i64),
    (@[g, component(1), component(8, signed = true)], 15'i64, 135'i64),
    (@[word, word, word], 30'i64, 150'i64),
    (@[word, short, word], 30'i64, 150'i64),
    (@[component(17), component(24), component(31)], 60'i64, 180'i64),
    (@[g, word, g], 0'i64, 120'i64),
    (@[g, g, word], 0'i64, 120'i64),
    (@[g, g, g, g], 20'i64, 140'i64),
    (@[word, word, short, word], 40'i64, 160'i64),
    (@[g, g, g, word], 0'i64, 120'i64),
    (@[g, g, g, g, g], 0'i64, 120'i64),
    (@[word, word, word, word, g], 0'i64, 120'i64),
  ]:
    var needed = -1'i64
    doAssert scratchBytes(5, formatOf(components), ctNone, needed) == j2Ok
    doAssert needed == plain, $components
    for transform in [ctReversible, ctIrreversible]:
      doAssert scratchBytes(5, formatOf(components), transform, needed) == j2Ok
      doAssert needed == transformed, $components

  var needed = 7'i64
  let rgb = formatOf(@[g, g, g])
  let single = formatOf(@[g])
  doAssert scratchBytes(high(int64), rgb, ctNone, needed) == j2LimitReached
  doAssert scratchBytes(high(int64) div 8, single, ctReversible, needed) ==
    j2LimitReached
  doAssert scratchBytes(high(int64) div 25, rgb, ctReversible, needed) == j2LimitReached
  doAssert scratchBytes(-1, rgb, ctNone, needed) == j2InvalidRequest
  doAssert scratchBytes(-1, single, ctNone, needed) == j2InvalidRequest
  # No format of a picture, and no overflow either.
  for (bytes, expected) in {high(int64): j2LimitReached, -1'i64: j2InvalidRequest}:
    let odd = J2kOutputChannel(depth: 8, bytes: bytes)
    doAssert scratchBytes(5, [odd, odd, odd], ctReversible, needed) == expected
  let none = J2kOutputChannel(bytes: high(int64) div 3)
  doAssert scratchBytes(1, [none, none, none], ctReversible, needed) == j2LimitReached
  doAssert needed == 7

proc testBudget() =
  let window = rect(0, 0, 5, 4)
  let rgb = picture(window, 3)
  let single = picture(window, 1)
  var planes = samePlanes(window, newSeq[int64](20))
  var dst: array[60, byte]
  var feature = j2fUnspecified
  var scratch: RowScratch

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
  doAssert initBudget(14, 63, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2LimitReached
  doAssert dst == default(array[60, byte])
  doAssert budget.charge(costMemory, 14) == j2Ok, "A refusal keeps no memory"
  doAssert initBudget(15, 62, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2LimitReached
  doAssert dst == default(array[60, byte])
  doAssert initBudget(134, 63, 0, budget) == j2Ok
  doAssert rgb.run(budget, ctReversible) == j2LimitReached
  doAssert dst == default(array[60, byte])
  doAssert initBudget(135, 63, 0, budget) == j2Ok
  doAssert rgb.run(budget, ctReversible) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "Rows not charged"
  doAssert scratch.release(budget) == j2Ok
  # The next tile replaces the memory's charge and adds to the work.
  doAssert initBudget(15, 126, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "Memory not charged"
  doAssert rgb.run(budget) == j2Ok
  doAssert budget.charge(costWork, 1) == j2LimitReached, "Work not charged"
  doAssert scratch.release(budget) == j2Ok
  doAssert budget.charge(costMemory, 15) == j2Ok, "Memory not given back"
  doAssert scratch.release(budget) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "Given back twice"
  # A grey picture after an RGB one is charged nothing for rows.
  doAssert initBudget(15, 84, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2Ok
  doAssert single.run(budget) == j2Ok
  doAssert budget.charge(costMemory, 15) == j2Ok, "One channel needs no memory"
  # Nor is a narrower one charged for what a wider one left.
  let narrow = picture(rect(0, 0, 2, 4), 3)
  let slim = plane(narrow.output, newSeq[int64](8))
  doAssert initBudget(15, 63, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2Ok
  doAssert scratch.release(budget) == j2Ok
  doAssert initBudget(6, 27, 0, budget) == j2Ok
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
  # What a picture is charged follows its channels: twice the rows for two bytes a sample, a
  # row for each of two or four channels, and none for five.
  for (components, rows) in [
    (@[component(16), component(16), component(16)], 12'i64),
    (@[grey(), grey()], 4'i64),
    (@[grey(), grey(), grey(), grey()], 8'i64),
    (@[grey(), grey(), grey(), grey(), grey()], 0'i64),
  ]:
    let other = picture(narrow.output, components)
    var tile: seq[WaveScratch[int64]] = @[]
    for _ in components:
      tile.add plane(other.output, newSeq[int64](8))
    var room = newSeq[byte](int(other.format.totalBytes))
    doAssert initBudget(rows, 9 * int64(components.len), 0, budget) == j2Ok
    doAssert scratch.emit(
      tile, components, ctNone, other.output, other.format, budget, room, feature
    ) == j2Ok
    doAssert budget.charge(costMemory, 1) == j2LimitReached
    doAssert budget.charge(costWork, 1) == j2LimitReached
    doAssert scratch.release(budget) == j2Ok
  dst = default(array[60, byte])
  # A tile without samples needs nothing, however wide it is.
  let nothing = samePlanes(rect(0, 0, 5, 0), newSeq[int64](0))
  doAssert initBudget(0, 3, 0, budget) == j2Ok
  doAssert scratch.emit(
    nothing, rgb.components, ctNone, window, rgb.format, budget, dst, feature
  ) == j2Ok
  # A budget that never saw the charge cannot take it back.
  doAssert initBudget(15, 63, 0, budget) == j2Ok
  doAssert rgb.run(budget) == j2Ok
  var other: Budget
  doAssert rgb.run(other) == j2InvalidRequest

proc main*() =
  testLevelShift()
  testTransforms()
  testRange()
  testTransformSigns()
  testDepths()
  testSideBySide()
  testChannelCounts()
  testBesideTransform()
  testTilePositions()
  testFirstTile()
  testOwnPlaces()
  testRefusals()
  testMismatches()
  testScratchBytes()
  testBudget()
  testRepeat()
  testDropped()

when isMainModule:
  main()
