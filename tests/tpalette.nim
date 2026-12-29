## Checks channels that come through a palette or a mapping: `emit` against a plain writer that
## reads the palette as numbers, every byte of the caller's buffer, and what a palette may claim.
## Without palette.nim the import fails. An index not held to the last entry, or a negative one
## not held to the first, fails testIndexRange. Reading a value from the high bits, in the other
## byte order or without its sign fails testColumns. Taking channel i for component i fails
## testMapping, clipping an index row that belongs to another component fails testTwoIndices, and
## indexing before the component transform fails testTransformed. A row or column counted from
## the tile fails testPositions. Looking at a plane that no channel needs fails testUnused. Each
## check of a palette or a source has a case in testHostile or testExtremes, and each refusal one in
## testRefusals. An index row left out of the count, or charged where there is none, fails
## testScratch. Sources not charged, or charged after they are walked, fail testSourceCharges, a
## second list made to compare a format fails testFormatMismatch, and `fits` without its own
## judgement of a depth or an entry's size fails testPaletteDepths.

## Keeping the 16-bit bound or dropping the upper bound fails testPaletteDepths. Selecting
## two or four input bytes for a three-byte column, or two output bytes, fails testByHand.

import std/assertions
import
  nimJPEG2000io/
    [budget, channels, coding, grid, output, palette, pixels, synthesis, types]

const
  Canary = 0xA5'u8
  Margin = 63 ## Canaries before and after the picture.
  Lead = 5 ## Bytes of the file before the palette's values, at an odd place.

type
  Column = object
    depth: int64
    signed: bool

  Picture = object
    components: seq[Component]
    channels: Channels
    data: seq[byte] ## The file: the palette's values, with other bytes on both sides.
    entries: seq[seq[int64]] ## The palette as numbers: a value for each column.

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func component(depth: int64, signed = false): Component =
  Component(dx: 1, dy: 1, precision: depth, signed: signed)

func column(depth: int64, signed = false): Column =
  Column(depth: depth, signed: signed)

proc unlimited(): Budget =
  doAssert initBudget(high(int64), high(int64), high(int64), result) == j2Ok

func valueAt(entry, index: int, c: Column): int64 =
  ## A value for each place of a palette, with both ends of the column's range in it.
  let count = 1'i64 shl c.depth
  let least =
    if c.signed:
      -(count div 2)
    else:
      0'i64
  case entry mod 5
  of 0:
    least + (entry * 37 + index * 101) mod count
  of 1:
    least + count - 1
  of 2:
    least
  of 3:
    least + count div 2
  else:
    least + (entry * 11 + index * 3 + 1) mod count

proc addPalette(picture: var Picture, count: int, columns: openArray[Column]) =
  ## Gives the picture a palette, laid out as T.800 I.5.3.4 says.
  picture.data = newSeq[byte](Lead)
  for item in picture.data.mitems:
    item = 0x5A
  for entry in 0 ..< count:
    picture.entries.add @[]
    for i, c in columns:
      let value = valueAt(entry, i, c)
      picture.entries[^1].add value
      let padded = value and ((1'i64 shl c.depth) - 1)
      for k in countdown((c.depth + 7) div 8 - 1, 0):
        picture.data.add byte((padded shr (8 * k)) and 0xFF)
  let length = picture.data.len - Lead
  picture.channels.palette = Palette(
    entries: count,
    entryBytes: length div count,
    values: Span(offset: Lead, len: length),
  )
  for _ in 0 ..< Lead:
    picture.data.add 0x5A

proc addDirect(picture: var Picture, component: int) =
  let c = picture.components[component]
  picture.channels.sources.add ChannelSource(
    component: component, column: NoColumn, depth: c.precision, signed: c.signed
  )

proc addColumn(
    picture: var Picture, component, index: int, columns: openArray[Column]
) =
  var offset = 0'i64
  for c in columns[0 ..< index]:
    offset += (c.depth + 7) div 8
  picture.channels.sources.add ChannelSource(
    component: component,
    column: index,
    offset: offset,
    depth: columns[index].depth,
    signed: columns[index].signed,
  )

proc paletted(
    index: Component, count: int, columns: openArray[Column], used: openArray[int]
): Picture =
  ## One component whose samples select from the `used` columns.
  result.components = @[index]
  result.addPalette(count, columns)
  for i in used:
    result.addColumn(0, i, columns)

func storedNumber(sample: int64, c: Component): int64 =
  ## What a component stores for a sample: shifted if it is unsigned, then clipped.
  let half = 1'i64 shl (c.precision - 1)
  if c.signed:
    result = max(-half, min(half - 1, sample))
  else:
    result = max(0, min(2 * half - 1, sample + half))

proc plainPixel(picture: Picture, samples: openArray[int64]): seq[byte] =
  ## The bytes of one pixel from the samples of all components at its place.
  result = @[]
  for source in picture.channels.sources:
    var value =
      storedNumber(samples[source.component], picture.components[source.component])
    if source.column != NoColumn:
      let entry = max(0, min(picture.entries.high, int(value)))
      value = picture.entries[entry][source.column]
    const StorageBytes = [1, 2, 4, 4]
    let size = StorageBytes[(source.depth - 1) div 8]
    for i in 0 ..< size:
      result.add byte((value shr (8 * i)) and 0xFF)

proc planeOf[T](window: Rect, samples: openArray[int64]): WaveScratch[T] =
  var budget = unlimited()
  doAssert result.layOut(window, 0, 0, window, budget) == j2Ok
  doAssert result.samples.len == samples.len
  for i, sample in samples:
    result.samples[i] = T(sample)

proc emitted[T](
    picture: Picture,
    planes: openArray[WaveScratch[T]],
    output: Rect,
    dst: var openArray[byte],
    transform = ctNone,
    feature: var J2kFeature,
): J2kStatus =
  var
    scratch: RowScratch
    budget = unlimited()
    format: PixelFormat
    written = false
  doAssert pixelFormat(
    output, picture.components, picture.channels.sources, 1, budget, format
  ) == j2Ok
  result = scratch.emit(
    planes, picture.components, picture.channels, transform, output, output, 1, format,
    picture.data, budget, dst, written, feature,
  )

proc emitted[T](
    picture: Picture,
    planes: openArray[WaveScratch[T]],
    output: Rect,
    dst: var openArray[byte],
    transform = ctNone,
): J2kStatus =
  var feature = j2fUnspecified
  result = picture.emitted(planes, output, dst, transform, feature)
  doAssert feature == j2fUnspecified

proc checkRow[T](picture: Picture, samples: openArray[seq[int64]], transform = ctNone) =
  ## Compares a picture of one row, between canaries, with the plain writer. Of a transform the
  ## samples are the result, and the planes get what gives it.
  let width = samples[0].len
  let window = rect(0, 0, width, 1)
  var coded = @samples
  if transform == ctReversible:
    for x in 0 ..< width:
      let green = samples[1][x] # G-3 to G-5, solved for a luma that gives green back.
      coded[1][x] = samples[2][x] - green
      coded[2][x] = samples[0][x] - green
      coded[0][x] = green + ((coded[1][x] + coded[2][x]) shr 2)
  var planes: seq[WaveScratch[T]] = @[]
  for channel in coded:
    planes.add planeOf[T](window, channel)
  var expected: seq[byte] = @[]
  for x in 0 ..< width:
    var pixel: seq[int64] = @[]
    for channel in samples:
      pixel.add channel[x]
    expected.add picture.plainPixel(pixel)
  var buffer = newSeq[byte](expected.len + 2 * Margin)
  for item in buffer.mitems:
    item = Canary
  doAssert picture.emitted(
    planes, window, buffer.toOpenArray(Margin, Margin + expected.len - 1), transform
  ) == j2Ok
  doAssert buffer[Margin ..< Margin + expected.len] == expected,
    $T & " " & $picture.components & " " & $picture.channels.sources
  for i in 0 ..< Margin:
    doAssert buffer[i] == Canary and buffer[^(i + 1)] == Canary, "Wrote beside the row"

func indices(c: Component, count: int): seq[int64] =
  ## Samples that select each of `count` entries, one past them on both sides, the ends of the
  ## component's range and far beyond it. An odd number, longer than a vector.
  let shift =
    if c.signed:
      0'i64
    else:
      1'i64 shl (c.precision - 1)
  result = @[]
  for i in -2 .. count + 2:
    result.add i - shift
  let range = 1'i64 shl c.precision
  for sample in [
    -range, range, -range div 2, range div 2, -(1'i64 shl 50), 1'i64 shl 50
  ]:
    result.add sample
  while result.len < 37 or result.len mod 2 == 0:
    result.add result.len mod count - shift

proc check(picture: Picture, count: int) =
  ## Both sample types, with the samples of each component starting at another one.
  var samples: seq[seq[int64]] = @[]
  var width = high(int)
  for i, c in picture.components:
    let all = indices(c, count)
    samples.add all[i .. ^1] & all[0 ..< i]
    width = min(width, all.len)
  for channel in samples.mitems:
    channel.setLen width
  checkRow[int64](picture, samples)
  checkRow[float64](picture, samples)

proc testByHand() =
  # Three entries of 8 bits unsigned, 20 signed and 5 signed, so that the plain writer is not
  # the only witness. The padding of the last value is not zero, and only its low bits count.
  const columns = [column(8), column(20, signed = true), column(5, signed = true)]
  var picture = paletted(component(2), 3, columns, [0, 1, 2])
  picture.data = @[7'u8, 0xAF, 0xFF, 0xFE, 1, 8, 0x01, 0x23, 0x45, 31, 9, 8, 0, 0, 0xF0]
  picture.channels.palette.values = Span(offset: 0, len: 15)
  # The indices 0, 1, 2, and 3 which is past the last entry.
  let planes = [planeOf[int64](rect(0, 0, 4, 1), [-2'i64, -1, 0, 1])]
  var bytes: array[24, byte]
  doAssert picture.emitted(planes, rect(0, 0, 4, 1), bytes) == j2Ok
  doAssert bytes == [
    7'u8, 0xFE, 0xFF, 0xFF, 0xFF, 1, 8, 0x45, 0x23, 1, 0, 0xFF, 9, 0, 0, 0xF8, 0xFF,
    0xF0, 9, 0, 0, 0xF8, 0xFF, 0xF0,
  ]

proc testColumns() =
  for depth in 1'i64 .. 16:
    for signed in [false, true]:
      let columns = [column(depth, signed), column(8), column(17 - depth, not signed)]
      check(paletted(component(8), 256, columns, [0]), 256)
      check(paletted(component(8), 256, columns, [0, 1, 2]), 256)
      check(paletted(component(8), 200, columns, [2, 0, 0, 1, 2]), 200)
  # Moving either edge of the three-byte range inward made these checks fail.
  for depth in [8'i64, 12, 17, 24, 25, 31]:
    let columns = [column(depth), column(depth), column(depth), column(depth)]
    check(paletted(component(8), 100, columns, [0, 1, 2]), 100)
    check(paletted(component(8), 100, columns, [3, 1, 2, 0]), 100)
  # A column of 38 bits that no channel takes lies before the one that is read.
  check(paletted(component(8), 9, [column(38), column(8)], [1]), 9)

proc testIndexRange() =
  for count in [1, 2, 255, 256, 257, 1024]:
    for depth in [1'i64, 2, 8, 9, 10, 11, 16]:
      for signed in [false, true]:
        let index = component(depth, signed)
        check(paletted(index, count, [column(8), column(12)], [0, 1]), count)
  # A signed index selects by its value: 0 is the first entry, and so is all below it.
  var picture = paletted(component(4, signed = true), 3, [column(8)], [0])
  picture.data = @[10'u8, 20, 30]
  picture.channels.palette.values = Span(offset: 0, len: 3)
  var bytes: array[6, byte]
  let window = rect(0, 0, 6, 1)
  let whole = [planeOf[int64](window, [-9'i64, -1, 0, 1, 2, 3])]
  doAssert picture.emitted(whole, window, bytes) == j2Ok
  doAssert bytes == [10'u8, 10, 10, 20, 30, 30]
  # A float64 index is rounded as a sample is, and NaN is the lowest one.
  var real = [planeOf[float64](window, [0'i64, 0, 0, 0, 0, 0])]
  for i, sample in [NaN, 0.5, 1.5, 0.6, Inf, -Inf]:
    real[0].samples[i] = sample
  doAssert picture.emitted(real, window, bytes) == j2Ok
  doAssert bytes == [10'u8, 10, 30, 20, 30, 10]

proc testMapping() =
  # Fewer and more channels than components, reordered, repeated and left out, no palette.
  let mixed = @[component(8), component(12, signed = true), component(5), component(8)]
  let bytes = @[component(8), component(7), component(8, signed = true), component(8)]
  for components in [mixed, bytes]:
    for order in [
      @[0],
      @[3],
      @[2, 1, 0],
      @[1, 0],
      @[0, 0, 0],
      @[3, 2, 1, 0],
      @[1, 1],
      @[0, 1, 2, 3],
      @[3, 0, 0, 2, 1, 3, 1],
    ]:
      var picture = Picture(components: components)
      for c in order:
        picture.addDirect(c)
      check(picture, 7)

proc testBesidePalette() =
  # A component as it stands before, between and after columns, also the index itself.
  const columns = [column(8), column(12, signed = true), column(8)]
  for others in [component(8), component(11), component(3, signed = true)]:
    var picture = Picture(components: @[component(8), others])
    picture.addPalette(50, columns)
    picture.addDirect(1)
    picture.addColumn(0, 0, columns)
    picture.addDirect(0)
    picture.addColumn(0, 1, columns)
    picture.addColumn(0, 2, columns)
    picture.addDirect(1)
    check(picture, 50)
  # Red, green and blue from a palette with the opacity as a component of its own.
  var picture = Picture(components: @[component(8), component(8)])
  const rgb = [column(8), column(8), column(8)]
  picture.addPalette(256, rgb)
  for i in 0 .. 2:
    picture.addColumn(0, i, rgb)
  picture.addDirect(1)
  check(picture, 256)

proc testTwoIndices() =
  # Two components select from one palette in turns, and a third is never used.
  const columns = [column(8), column(10)]
  var picture =
    Picture(components: @[component(8), component(4), component(6, signed = true)])
  picture.addPalette(12, columns)
  for (index, i) in {0: 0, 2: 0, 2: 1, 0: 1, 0: 0}:
    picture.addColumn(index, i, columns)
  check(picture, 12)

proc testTransformed() =
  # The transform comes first: a palette and a mapping take what it gives.
  const columns = [column(8), column(12), column(8, signed = true)]
  let eight = component(8)
  for extra in 0 .. 1:
    var components = @[eight, eight, eight]
    for _ in 0 ..< extra:
      components.add component(5, signed = true)
    var samples: seq[seq[int64]] = @[]
    for i in 0 ..< components.len:
      samples.add @[]
      for x in 0'i64 ..< 41:
        samples[i].add (x * (7 + 2 * i) + i * 50) mod 256 - 128
    for order in [@[2, 1, 0], @[1], @[components.high], @[0, 1, 2, components.high, 0]]:
      var direct = Picture(components: components)
      var indexed = Picture(components: components)
      indexed.addPalette(200, columns)
      for i, c in order:
        direct.addDirect(c)
        indexed.addColumn(c, i mod 3, columns)
      checkRow[int64](direct, samples, ctReversible)
      checkRow[int64](indexed, samples, ctReversible)

proc checkTile(picture: Picture, output, window: Rect, scratch: var RowScratch) =
  ## Emits one tile between canaries and looks at every byte of the buffer.
  func sampleAt(x, y: int64, c: int): int64 =
    (x * 7 + y * 31 + int64(c) * 53) mod 160 - 128

  var planes: seq[WaveScratch[int64]] = @[]
  for c in 0 ..< picture.components.len:
    var samples: seq[int64] = @[]
    for y in window.y0 ..< window.y1:
      for x in window.x0 ..< window.x1:
        samples.add sampleAt(x, y, c)
    planes.add planeOf[int64](window, samples)
  var
    budget = unlimited()
    feature = j2fUnspecified
    format: PixelFormat
  doAssert pixelFormat(
    output, picture.components, picture.channels.sources, 1, budget, format
  ) == j2Ok
  let size = int(format.totalBytes)
  var buffer = newSeq[byte](size + 2 * Margin)
  for item in buffer.mitems:
    item = Canary
  var written = true # No other byte may change.
  doAssert scratch.emit(
    planes,
    picture.components,
    picture.channels,
    ctNone,
    output,
    output,
    1,
    format,
    picture.data,
    budget,
    buffer.toOpenArray(Margin, Margin + size - 1),
    written,
    feature,
  ) == j2Ok
  doAssert scratch.release(budget) == j2Ok
  for i in 0 ..< Margin:
    doAssert buffer[i] == Canary and buffer[^(i + 1)] == Canary, "Wrote beside it"
  var at = Margin
  for y in output.y0 ..< output.y1:
    for x in output.x0 ..< output.x1:
      var samples: seq[int64] = @[]
      for c in 0 ..< picture.components.len:
        samples.add sampleAt(x, y, c)
      let inside = x in window.x0 ..< window.x1 and y in window.y0 ..< window.y1
      for value in picture.plainPixel(samples):
        doAssert buffer[at] == (if inside: value else: Canary),
          "Wrong byte at " & $(x, y) & " for tile " & $window
        inc at

proc testPositions() =
  let output = rect(3, 5, 60, 12)
  const columns = [column(8), column(12), column(8)]
  var beside = Picture(components: @[component(8), component(8)])
  beside.addPalette(77, columns)
  beside.addDirect(1)
  beside.addColumn(0, 1, columns)
  var swapped = Picture(components: @[component(8), component(8), component(8)])
  for c in [2, 1, 0]:
    swapped.addDirect(c)
  var scratch: RowScratch
  for picture in [
    paletted(component(8), 77, columns, [0, 1, 2]),
    paletted(component(8), 77, columns, [0]),
    beside,
    swapped,
  ]:
    for window in [
      output,
      rect(3, 5, 4, 6),
      rect(3, 5, 41, 8),
      rect(41, 8, 60, 12),
      rect(20, 6, 37, 11),
      rect(59, 11, 60, 12),
      rect(7, 7, 7, 9),
    ]:
      checkTile(picture, output, window, scratch)

proc testUnused() =
  # Nothing is asked of a component that no channel needs: no depth, spacing or samples.
  let window = rect(0, 0, 4, 1)
  let far = Component(dx: 2, dy: 2, precision: 38)
  var bytes: array[4, byte]
  for first in [false, true]:
    var picture = Picture(components: @[component(8), component(8)])
    var planes: array[2, WaveScratch[int64]]
    let unused = if first: 0 else: 1
    picture.components[unused] = far
    planes[1 - unused] = planeOf[int64](window, [1'i64, 2, 3, 4])
    planes[unused] = planeOf[int64](rect(0, 0, 2, 1), [9'i64, 9])
    picture.addDirect(1 - unused)
    doAssert picture.emitted(planes, window, bytes) == j2Ok
    doAssert bytes == [129'u8, 130, 131, 132]
  # A transform is for three components: each has to be there as soon as one is used.
  var picture =
    Picture(components: @[component(8), component(8), component(8), component(8)])
  picture.addDirect(3)
  var planes: array[4, WaveScratch[int64]]
  planes[3] = planeOf[int64](window, [1'i64, 2, 3, 4])
  doAssert picture.emitted(planes, window, bytes, ctReversible) == j2Ok
  doAssert bytes == [129'u8, 130, 131, 132]
  picture.channels.sources[0].component = 0
  planes[0] = planeOf[int64](window, [1'i64, 2, 3, 4])
  doAssert picture.emitted(planes, window, bytes, ctReversible) == j2InvalidRequest
  doAssert picture.emitted(planes, window, bytes) == j2Ok

proc testRefusals() =
  proc refused(picture: Picture, transform = ctNone): J2kFeature =
    ## Asks `refusal` and `emit`, which have to agree.
    result = j2fUnspecified
    doAssert refusal(picture.components, picture.channels.sources, transform, result) ==
      j2UnsupportedFeature
    let window = rect(0, 0, 2, 1)
    var planes: seq[WaveScratch[int64]] = @[]
    for _ in picture.components:
      planes.add planeOf[int64](window, [0'i64, 0])
    var feature = j2fUnspecified
    var dst: array[64, byte]
    doAssert picture.emitted(planes, window, dst, transform, feature) ==
      j2UnsupportedFeature
    doAssert feature == result and result in OutputUnsupportedFeatures
    doAssert dst == default(array[64, byte])

  for depth in [32'i64, 33, 38]:
    for signed in [false, true]:
      let columns = [column(8), column(depth, signed)]
      doAssert paletted(component(8), 4, columns, [0, 1]).refused == j2fSampleDepth
  doAssert paletted(component(32), 4, [column(8)], [0]).refused == j2fSampleDepth
  var sparse = paletted(component(8), 4, [column(8)], [0])
  sparse.components[0].dx = 2
  sparse.components[0].precision = 32
  doAssert sparse.refused == j2fSampleDepth, "A spaced component, for its depth"
  # A transform of components that no channel takes is judged all the same.
  var feature = j2fUnspecified
  let g = component(8)
  let last = [ChannelSource(component: 3, column: NoColumn, depth: 8)]
  doAssert refusal([g, g, component(9), g], last, ctReversible, feature) == j2BadHeader
  doAssert refusal([g, g, component(9), g], last, ctNone, feature) == j2Ok
  for index in [-1, 4, low(int), high(int)]:
    let nowhere = [ChannelSource(component: index, column: NoColumn, depth: 8)]
    doAssert refusal([g, g, g, g], nowhere, ctNone, feature) == j2InvalidRequest
  doAssert feature == j2fUnspecified

proc testHostile() =
  const columns = [column(8), column(12), column(8)]
  let sound = paletted(component(8), 10, columns, [0, 1, 2])
  let window = rect(0, 0, 3, 1)
  let planes = [planeOf[int64](window, [-128'i64, 0, 127])]
  var dst: array[12, byte]
  doAssert sound.emitted(planes, window, dst) == j2Ok
  dst = default(array[12, byte])

  template refuse(why: string, body: untyped) =
    block:
      var picture {.inject.} = sound
      body
      doAssert picture.emitted(planes, window, dst) == j2InvalidRequest, why
      doAssert dst == default(array[12, byte]), why

  template values(): untyped =
    picture.channels.palette.values

  refuse "No entry":
    picture.channels.palette.entries = 0
  refuse "Entries below zero":
    picture.channels.palette.entries = -1
  refuse "An entry more than the values":
    picture.channels.palette.entries = 11
  refuse "Entries whose bytes pass an int64":
    picture.channels.palette.entries = high(int64)
  refuse "No bytes an entry":
    picture.channels.palette.entryBytes = 0
  refuse "Bytes an entry below zero":
    picture.channels.palette.entryBytes = -4
  refuse "Bytes an entry as far below zero as they go":
    picture.channels.palette.entryBytes = low(int64)
  refuse "Values before the file":
    values.offset = -1
  refuse "Values past the file":
    values.offset = picture.data.len - values.len + 1
  refuse "Values far past the file":
    values.offset = high(int64)
  refuse "A length below zero":
    values.len = -1
  refuse "A file that was cut":
    picture.data.setLen Lead + 39
  refuse "No file":
    picture.data = @[]
  refuse "A column before its entry":
    picture.channels.sources[0].offset = -1
  refuse "A column across the end of its entry":
    picture.channels.sources[1].offset = 3
  refuse "A column past its entry":
    picture.channels.sources[2].offset = 4
  refuse "A column far past it":
    picture.channels.sources[2].offset = high(int64)
  refuse "A component that is not there":
    picture.channels.sources[1].component = 1
  refuse "A component below zero":
    picture.channels.sources[1].component = -1
  refuse "An index without a depth":
    picture.components[0].precision = 0
  refuse "An index with a depth below zero":
    picture.components[0].precision = low(int64)
  refuse "A component with another depth than its channel":
    picture.channels.sources[0] = ChannelSource(column: NoColumn, depth: 7)
  refuse "A component with another sign than its channel":
    picture.channels.sources[0] =
      ChannelSource(column: NoColumn, depth: 8, signed: true)
  # What no channel reads is not judged.
  var direct = Picture(components: @[component(8)])
  direct.addDirect(0)
  direct.channels.palette =
    Palette(entries: -5, entryBytes: 0, values: Span(offset: -9, len: high(int64)))
  doAssert direct.emitted(planes, window, dst) == j2Ok
  doAssert dst[0 .. 2] == [0'u8, 128, 255]

proc testExtremes() =
  ## Every mix of extreme numbers is refused or reads inside the file, which AddressSanitizer
  ## watches.
  const numbers = [low(int64), -1, 0, 1, 2, 7, high(int64)]
  let window = rect(0, 0, 3, 1)
  let planes = [planeOf[int64](window, [-128'i64, 0, 127])]
  var picture = paletted(component(8), 7, [column(12)], [0])
  picture.data = newSeq[byte](15)
  var dst: array[6, byte]
  var accepted = 0
  for entries in numbers:
    for entryBytes in numbers:
      for start in numbers:
        for length in [low(int64), -1, 0, 14, 15, high(int64)]:
          for offset in numbers:
            picture.channels.palette = Palette(
              entries: entries,
              entryBytes: entryBytes,
              values: Span(offset: start, len: length),
            )
            picture.channels.sources[0].offset = offset
            let status = picture.emitted(planes, window, dst)
            if status == j2Ok:
              inc accepted
              doAssert start + length <= 15 and entries * entryBytes <= length
              doAssert start >= 0 and entries >= 1 and offset >= 0
              doAssert offset + 2 <= entryBytes
            else:
              doAssert status == j2InvalidRequest
  # 1, 2 or 7 entries of 2 bytes, and 1 or 2 of 7 bytes with three offsets: from 14 bytes at 0
  # or 1, or from 15 at 0.
  doAssert accepted == (3 + 2 * 3) * 3, $accepted

proc testScratch() =
  # A row of indices of two bytes each, and no rows of bytes then.
  let window = rect(0, 0, 5, 2)
  const columns = [column(8), column(8), column(8)]
  var beside = paletted(component(8), 4, columns, [0, 1, 2])
  beside.addDirect(0)
  var mapped = Picture(components: @[component(8)])
  for _ in 0 .. 2:
    mapped.addDirect(0)
  for (picture, plain) in {
    paletted(component(8), 4, columns, [0]): 10'i64,
    paletted(component(8), 4, columns, [0, 1, 2]): 10'i64,
    paletted(component(12), 4, columns, [0, 1, 2, 0, 1, 2]): 10'i64,
    beside: 10'i64,
    mapped: 15'i64,
  }:
    var
      scratch: RowScratch
      budget = unlimited()
      format: PixelFormat
      needed = -1'i64
      feature = j2fUnspecified
    let sources = picture.channels.sources
    doAssert pixelFormat(window, picture.components, sources, 1, budget, format) == j2Ok
    template count(transform: ComponentTransform): J2kStatus =
      scratchBytes(
        window, 1, picture.components, format.channels, sources, transform, needed
      )

    doAssert count(ctNone) == j2Ok
    doAssert needed == plain
    doAssert count(ctReversible) == j2Ok
    doAssert needed == plain + 120
    # `emit` charges that count, and a unit of work for each source and each sample it writes.
    let work = 11 * int64(sources.len)
    let planes = [planeOf[int64](window, newSeq[int64](10))]
    var dst = newSeq[byte](int(format.totalBytes))
    var written = false
    for (memory, units, expected) in [
      (plain - 1, work, j2LimitReached),
      (plain, work - 1, j2LimitReached),
      (plain, work, j2Ok),
    ]:
      doAssert initBudget(memory, units, 0, budget) == j2Ok
      doAssert scratch.emit(
        planes, picture.components, picture.channels, ctNone, window, window, 1, format,
        picture.data, budget, dst, written, feature,
      ) == expected
      doAssert scratch.release(budget) == j2Ok
  let index = [ChannelSource(column: 0, depth: 8)]
  var needed = 7'i64
  doAssert scratchBytes(
    rect(0, 0, high(int64), 1),
    1,
    [component(8)],
    [J2kOutputChannel(bytes: 1)],
    index,
    ctNone,
    needed,
  ) == j2LimitReached
  doAssert needed == 7

proc testSourceCharges() =
  # A file can name a great many channels, and every tile asks for each of them.
  const Count = 1000
  var picture = Picture(components: @[component(8)])
  for _ in 0 ..< Count:
    picture.addDirect(0)
  let
    sources = picture.channels.sources
    window = rect(0, 0, 4, 3)
    planes = [planeOf[int64](rect(0, 0, 0, 0), [])]
  var
    scratch: RowScratch
    budget: Budget
    format: PixelFormat
    feature = j2fUnspecified
    dst = newSeq[byte](12 * Count)
    written = false
  doAssert initBudget(0, 0, high(int64), budget) == j2Ok
  doAssert pixelFormat(window, picture.components, sources, 1, budget, format) ==
    j2LimitReached, "The list of channels is memory"
  doAssert initBudget(high(int64), 0, high(int64), budget) == j2Ok
  doAssert pixelFormat(window, picture.components, sources, 1, budget, format) == j2Ok

  proc run(budget: var Budget): J2kStatus =
    scratch.emit(
      planes, picture.components, picture.channels, ctNone, window, window, 1, format,
      picture.data, budget, dst, written, feature,
    )

  doAssert initBudget(0, 0, 0, budget) == j2Ok
  doAssert run(budget) == j2LimitReached, "A tile without samples still has sources"
  # A thousand empty tiles cost a unit a source each.
  doAssert initBudget(0, Count * Count, 0, budget) == j2Ok
  for tile in 0 ..< Count:
    doAssert run(budget) == j2Ok, "Tile " & $tile
  doAssert budget.charge(costWork, 1) == j2LimitReached
  # The units are taken before anything looks at the sources.
  picture.channels.sources[^1].component = 1
  doAssert initBudget(0, Count - 1, 0, budget) == j2Ok
  doAssert run(budget) == j2LimitReached, "Sources walked before they were charged"

proc testFormatMismatch() =
  # The format is compared as it stands: no second list is made of a quarter of a million.
  const Count = 1 shl 18
  # Made at their size: a list that grew leaves free room, which would hide another one.
  var picture = Picture(components: @[component(8)])
  picture.channels.sources = newSeq[ChannelSource](Count)
  for source in picture.channels.sources.mitems:
    source = ChannelSource(column: NoColumn, depth: 8)
  let
    window = rect(0, 0, 1, 1)
    planes = [planeOf[int64](window, [0'i64])]
  var
    scratch: RowScratch
    budget = unlimited()
    format: PixelFormat
    feature = j2fUnspecified
    dst = newSeq[byte](Count)
  doAssert pixelFormat(
    window, picture.components, picture.channels.sources, 1, budget, format
  ) == j2Ok
  format.channels[^1].signed = true
  var written = false
  let occupied = getOccupiedMem()
  when declared(getMaxMem): # Only Nim's own allocator keeps the peak.
    let peak = getMaxMem()
  doAssert scratch.emit(
    planes, picture.components, picture.channels, ctNone, window, window, 1, format,
    picture.data, budget, dst, written, feature,
  ) == j2InvalidRequest
  doAssert getOccupiedMem() == occupied, "The comparison kept memory"
  when declared(getMaxMem):
    doAssert getMaxMem() == peak, "The comparison allocated"

proc testPaletteDepths() =
  # `lookUpRow` reads columns of 1 to 31 bits, and `fits` says so for any number.
  let palette = Palette(entries: 1, entryBytes: 8)
  for depth in [low(int64), -1, 0, 32, 38, high(int64) - 6, high(int64)]:
    doAssert not ChannelSource(column: 0, depth: depth).fits(palette), $depth
  for depth in [1'i64, 8, 9, 16, 17, 24, 25, 31]:
    doAssert ChannelSource(column: 0, depth: depth).fits(palette), $depth
  for offset in [low(int64), -1, 7, high(int64)]:
    doAssert not ChannelSource(column: 0, offset: offset, depth: 16).fits(palette)
  for entryBytes in [low(int64), -1, 0, 1]:
    doAssert not ChannelSource(column: 0, depth: 16).fits(
      Palette(entries: 1, entryBytes: entryBytes)
    ), $entryBytes

proc main*() =
  testSourceCharges()
  testFormatMismatch()
  testPaletteDepths()
  testByHand()
  testColumns()
  testIndexRange()
  testMapping()
  testBesidePalette()
  testTwoIndices()
  testTransformed()
  testPositions()
  testUnused()
  testRefusals()
  testHostile()
  testExtremes()
  testScratch()

when isMainModule:
  main()
