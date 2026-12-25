## Checks the rows of pictures with components that have fewer samples than there are pixels: every
## byte against a writer that follows the rule pixel by pixel, a part against the crop of the whole,
## tiles in any order against one tile, the bytes around the output and between the channels, the memory, and what is refused. Most of them call the part of
## `emit` that follows `refusal`, `emitAccepted`, whose charges they count.
##
## Without `writeSpaced` nothing here passes. Seen to fail with each of these taken out alone.
## In spacedoutput.nim: every check of `holdsShown` and `checkSpacedPlanes` (testMismatches), the zeros
## of a component without samples (testNoSample) and the test for one in `nextRow`
## (testRowsOnce), that channels are packed only when all cover the same pixels (testTiles), and not
## when none covers any (testTilesWithoutSamples), and that a channel is placed in its own rows only
## (testTiles), a new row for the first pixel row (testSpacings), the empty list of indices of a
## channel that needs none (testSpacings), and the one spacing of a transform (testRefusal). With
## the refusal of a spacing put back into `pixels.refusal`, testRefusal fails. In
## rows.nim: every check of a spacing, and the width of zero for an output without rows
## (testCounts), and that an empty rectangle widens no other (testTiles). In output.nim: the zeros of a
## picture without any sample (testNoSample), that only the first tile writes them
## (testTilesWithoutSamples) and none when a channel has samples (testTileWithoutPixels), and the
## charge for the pixels of the tile alone (testTileCharges).

import std/[assertions, math, random]
import
  nimJPEG2000io/[budget, channels, coding, colour, grid, pixels, rows, synthesis, types]
import nimJPEG2000io/output {.all.} # `emitAccepted`
import nimJPEG2000io/spacedoutput {.all.} # `nextRow`

const
  Canary = 0xA5'u8
  Margin = 67
  Lookups = 5 ## Entries of the palette in `paletted`.

type
  Picture = object
    whole: Rect ## All pixels, on the output grid.
    spacing: int64 ## Of the pixels, on the reference grid.
    components: seq[Component]
    channels: Channels
    data: seq[byte] ## Holds the palette.
    transform: ComponentTransform

  Shown = object ## Which samples a component has, and those that some pixels show.
    samples, window: Rect

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func component(dx, dy: int64, depth = 8'i64, signed = false): Component =
  Component(dx: dx, dy: dy, precision: depth, signed: signed)

func direct(components: openArray[Component], c: int): ChannelSource =
  ChannelSource(
    component: c,
    column: NoColumn,
    depth: components[c].precision,
    signed: components[c].signed,
  )

func picture(
    whole: Rect, components: openArray[Component], transform = ctNone, spacing = 1'i64
): Picture =
  ## Every component is a channel.
  result = Picture(
    whole: whole, spacing: spacing, components: @components, transform: transform
  )
  for c in 0 ..< components.len:
    result.channels.sources.add direct(components, c)

proc unlimited(): Budget =
  doAssert initBudget(high(int64), high(int64), high(int64), result) == j2Ok

func samplesAlong(k, start, stop: int64): tuple[first, past: int64] =
  ## The samples on the pixels `start ..< stop` of the picture. Counted, not computed.
  result = (0'i64, 0'i64)
  while result.first * k < start:
    inc result.first
  result.past = result.first
  while result.past * k < stop:
    inc result.past

func plainSample(pixel, k, first, past: int64): int64 =
  ## The last sample at or before the pixel, or the first of all.
  result = first
  for sample in first ..< past:
    if sample * k <= pixel:
      result = sample

func shown(picture: Picture, c: int, output: Rect): Shown =
  let
    (kx, ky) = (
      picture.components[c].dx div picture.spacing,
      picture.components[c].dy div picture.spacing,
    )
    x = samplesAlong(kx, picture.whole.x0, picture.whole.x1)
    y = samplesAlong(ky, picture.whole.y0, picture.whole.y1)
  result.samples = rect(x.first, y.first, x.past, y.past)
  if x.first < x.past and y.first < y.past and output.x0 < output.x1 and
      output.y0 < output.y1:
    result.window = rect(
      plainSample(output.x0, kx, x.first, x.past),
      plainSample(output.y0, ky, y.first, y.past),
      plainSample(output.x1 - 1, kx, x.first, x.past) + 1,
      plainSample(output.y1 - 1, ky, y.first, y.past) + 1,
    )

func sampleAt(T: typedesc, x, y: int64, c: int, component: Component): T =
  ## Differs between neighbours, and goes past the component's range now and then.
  let range = 1'i64 shl component.precision
  let mixed = (x * 7919 + y * 104729 + int64(c) * 611953 + x * y * 31) and 0xFFFFF
  result = T(mixed mod (range + range div 4 + 2) - range div 2 - range div 8 - 1)
  when T is SomeFloat:
    result += 0.25

proc planeOf[T](shown: Shown, c: int, component: Component): WaveScratch[T] =
  ## What `reconstruct` leaves. Its rows stand at another offset for each count of levels.
  var budget = unlimited()
  let levels = c mod 3
  let bounds =
    # At the full resolution the samples are the tile-component.
    if shown.window == Rect():
      Rect()
    else:
      shown.samples
  doAssert result.layOut(bounds, levels, levels, shown.window, budget) == j2Ok
  let place = result.rebuilt
  doAssert place.window == shown.window
  for sample in result.samples.mitems:
    sample = T(-77_777) # Beside the window.
  for y in shown.window.y0 ..< shown.window.y1:
    for x in shown.window.x0 ..< shown.window.x1:
      let at = (y - shown.window.y0) * place.stride + (x - shown.window.x0)
      result.samples[int(place.offset + at)] = sampleAt(T, x, y, c, component)

proc planesOf[T](picture: Picture, output: Rect): seq[WaveScratch[T]] =
  result = @[]
  for c, component in picture.components:
    result.add planeOf[T](picture.shown(c, output), c, component)

func stored[T](sample: T, component: Component): int64 =
  ## T.800 G.1.2, then clipped to what the component can hold. No sample here is a half.
  let half = 1'i64 shl (component.precision - 1)
  let whole =
    when T is SomeFloat:
      int64(round(sample))
    else:
      sample
  if component.signed:
    clamp(whole, -half, half - 1)
  else:
    clamp(whole + half, 0, 2 * half - 1)

func transformed[T](picture: Picture, x, y: int64): array[3, T] =
  ## The first three components at one sample, after the transform.
  var coded, plain: array[3, array[1, T]]
  for c in 0 .. 2:
    coded[c][0] = sampleAt(T, x, y, c, picture.components[c])
  when T is SomeFloat:
    undoIct(coded[0], coded[1], coded[2], plain[0], plain[1], plain[2])
  else:
    undoRct(coded[0], coded[1], coded[2], plain[0], plain[1], plain[2])
  [plain[0][0], plain[1][0], plain[2][0]]

func column(picture: Picture, source: ChannelSource, index: int64): int64 =
  ## The value in the palette, extended by its sign, in the bytes a channel has.
  let entry = clamp(index, 0, Lookups - 1) * picture.channels.palette.entryBytes
  let at = int(picture.channels.palette.values.offset + entry + source.offset)
  result = int64(picture.data[at])
  if source.depth > 8:
    result = result shl 8 or int64(picture.data[at + 1])
  result = result and (1'i64 shl source.depth - 1)
  if source.signed and (result shr (source.depth - 1)) == 1:
    result -= 1'i64 shl source.depth

proc plainBytes[T](picture: Picture, output: Rect, sample: typedesc[T]): seq[byte] =
  ## The rule, pixel by pixel: the sample that the channel's component has at the pixel or last
  ## before it, transformed, stored, and looked up.
  result = @[]
  var shown: seq[Shown] = @[]
  for c in 0 ..< picture.components.len:
    shown.add picture.shown(c, output)
  for y in output.y0 ..< output.y1:
    for x in output.x0 ..< output.x1:
      for source in picture.channels.sources:
        let
          c = source.component
          component = picture.components[c]
          all = shown[c].samples
        var value = 0'i64
        if all.x0 < all.x1 and all.y0 < all.y1:
          let
            sx = plainSample(x, component.dx div picture.spacing, all.x0, all.x1)
            sy = plainSample(y, component.dy div picture.spacing, all.y0, all.y1)
          value =
            if picture.transform != ctNone and c < 3:
              stored(transformed[T](picture, sx, sy)[c], component)
            else:
              stored(sampleAt(T, sx, sy, c, component), component)
          if source.column != NoColumn:
            value = picture.column(source, value)
        result.add byte(value and 0xFF)
        if source.depth > 8:
          result.add byte((value shr 8) and 0xFF)

proc formatOf(picture: Picture, output: Rect): PixelFormat =
  var budget = unlimited()
  doAssert pixelFormat(
    output, picture.components, picture.channels.sources, picture.spacing, budget,
    result,
  ) == j2Ok

proc run[T](
    scratch: var RowScratch,
    picture: Picture,
    planes: openArray[WaveScratch[T]],
    output: Rect,
    budget: var Budget,
    dst: var openArray[byte],
    written: var bool,
): J2kStatus =
  doAssert scratch.release(budget) == j2Ok
  scratch.emitAccepted(
    planes,
    picture.components,
    picture.channels,
    picture.transform,
    picture.whole,
    output,
    picture.spacing,
    picture.formatOf(output),
    picture.data,
    budget,
    dst,
    written,
  )

proc run[T](
    scratch: var RowScratch,
    picture: Picture,
    planes: openArray[WaveScratch[T]],
    output: Rect,
    budget: var Budget,
    dst: var openArray[byte],
): J2kStatus =
  ## The first tile.
  var written = false
  scratch.run(picture, planes, output, budget, dst, written)

proc emitted[T](
    picture: Picture, output: Rect, scratch: var RowScratch, sample: typedesc[T]
): seq[byte] =
  ## The output, written between canaries.
  let size = int(picture.formatOf(output).totalBytes)
  var buffer = newSeq[byte](size + 2 * Margin)
  for item in buffer.mitems:
    item = Canary
  var budget = unlimited()
  let planes = planesOf[T](picture, output)
  doAssert scratch.run(
    picture, planes, output, budget, buffer.toOpenArray(Margin, Margin + size - 1)
  ) == j2Ok, $output & " of " & $picture.components
  doAssert scratch.release(budget) == j2Ok
  for i in 0 ..< Margin:
    doAssert buffer[i] == Canary and buffer[^(i + 1)] == Canary,
      "Wrote beside the output"
  result = buffer[Margin ..< Margin + size]

proc check(picture: Picture, output: Rect, scratch: var RowScratch) =
  let name = $output & " of " & $picture.whole & ", " & $picture.components
  if picture.transform != ctIrreversible:
    doAssert picture.emitted(output, scratch, int64) == picture.plainBytes(
      output, int64
    ), "5/3: " & name
  if picture.transform != ctReversible:
    doAssert picture.emitted(output, scratch, float64) ==
      picture.plainBytes(output, float64), "9/7: " & name

proc paletted(
    whole: Rect, index: Component, others: openArray[Component] = []
): Picture =
  ## Component 0 selects from columns of 8, 12 and 5 signed bits; the others stand as they are.
  result = picture(whole, @[index] & @others)
  result.channels.palette =
    Palette(entries: Lookups, entryBytes: 4, values: Span(offset: 3, len: 4 * Lookups))
  for i in 0 ..< 3 + 4 * Lookups:
    result.data.add byte((i * 73 + 41) and 0xFF)
  result.channels.sources[0 .. 0] = [
    ChannelSource(component: 0, column: 0, offset: 0, depth: 8),
    ChannelSource(component: 0, column: 1, offset: 1, depth: 12),
    ChannelSource(component: 0, column: 2, offset: 3, depth: 5, signed: true),
  ]

iterator outputs(whole: Rect): Rect =
  ## The whole, single rows and columns, and parts that begin on and between samples.
  yield whole
  for start in [0'i64, 1, 2, 3, 5]:
    let (x, y) = (whole.x0 + start, whole.y0 + start)
    if x < whole.x1 and y < whole.y1:
      yield rect(x, y, whole.x1, whole.y1)
      yield rect(x, whole.y0, x + 1, whole.y1) # One column.
      yield rect(whole.x0, y, whole.x1, y + 1) # One row.
      yield rect(whole.x0, whole.y0, x + 1, y + 1)

proc testSpacings() =
  ## One dense component and two spaced ones, on pictures that begin on and between samples and are
  ## longer than a few vectors.
  var scratch: RowScratch
  for (dx, dy) in [
    (2'i64, 2'i64),
    (2'i64, 1'i64),
    (1'i64, 2'i64),
    (3'i64, 1'i64),
    (4'i64, 4'i64),
    (255'i64, 255'i64),
    (5'i64, 3'i64),
  ]:
    for whole in [rect(0, 0, 77, 6), rect(1, 1, 80, 8), rect(3, 5, 70, 11)]:
      let components = [component(1, 1), component(dx, dy), component(dx, dy)]
      for count in 2 .. 3:
        let spaced = picture(whole, components[0 ..< count])
        for output in outputs(whole):
          spaced.check(output, scratch)
      # Alone among the channels, beside a dense component that none shows.
      var alone = picture(whole, components[0 .. 1])
      alone.channels.sources = @[direct(components, 1)]
      alone.check(whole, scratch)

proc testWidest() =
  ## Several samples 255 pixels apart, and the pixels of each.
  var scratch: RowScratch
  let whole = rect(100, 254, 800, 258)
  let widest = picture(whole, [component(1, 1), component(255, 255, 12)])
  for output in [whole, rect(254, 254, 256, 256), rect(509, 255, 766, 256)]:
    widest.check(output, scratch)

proc testDepths() =
  ## Channels of one and two bytes and of either sign, spaced in turn.
  var scratch: RowScratch
  let whole = rect(1, 0, 40, 5)
  for components in [
    @[component(1, 1, 1), component(2, 2, 8), component(2, 1, 12), component(4, 4, 16)],
    @[component(2, 2, 16), component(1, 1, 8, true), component(1, 2, 1)],
    @[component(1, 1, 12), component(2, 2, 16, true), component(3, 1, 9)], # All in two.
    @[component(1, 1, 1), component(2, 2, 5, true), component(3, 3, 8)], # All in one.
    @[
      component(1, 1),
      component(2, 2),
      component(2, 2),
      component(1, 1),
      component(2, 1, 16),
    ],
  ]:
    let mixed = picture(whole, components)
    for output in outputs(whole):
      mixed.check(output, scratch)

proc testTransforms() =
  ## Three components at 2 by 2 under a transform, with opacity at 1 by 1 and without, and with
  ## one of the three shown by no channel.
  var scratch: RowScratch
  let whole = rect(3, 1, 42, 8)
  for transform in [ctReversible, ctIrreversible]:
    for (dx, dy) in [(2'i64, 2'i64), (2'i64, 1'i64), (1'i64, 2'i64), (4'i64, 3'i64)]:
      let colour = component(dx, dy)
      for components in [
        @[colour, colour, colour, component(1, 1)],
        @[colour, colour, colour, component(1, 1, 16)],
        @[colour, component(dx, dy, signed = true), colour],
      ]:
        let spaced = picture(whole, components, transform)
        for output in outputs(whole):
          spaced.check(output, scratch)
        var fewer = spaced
        fewer.channels.sources.delete 1
        fewer.check(whole, scratch)
    # The three have a sample for each pixel, and what lies beside them has not.
    let g = component(1, 1)
    let beside = picture(whole, [g, g, g, component(2, 2)], transform)
    beside.check(whole, scratch)

proc testPalette() =
  var scratch: RowScratch
  let whole = rect(1, 1, 36, 6)
  for index in [component(2, 2), component(3, 1, 12), component(1, 2, 4, true)]:
    for others in [@[component(1, 1)], @[component(1, 1), component(4, 4, 16)]]:
      let spaced = paletted(whole, index, others)
      for output in outputs(whole):
        spaced.check(output, scratch)
  # The palette stands behind the dense component, and two components select.
  let dense = paletted(whole, component(1, 1), [component(2, 2)])
  dense.check(whole, scratch)
  var both = dense
  both.channels.sources.add ChannelSource(component: 1, column: 0, offset: 0, depth: 8)
  both.channels.sources.add ChannelSource(component: 0, column: 0, offset: 0, depth: 8)
  both.check(whole, scratch)
  # Two components select, spaced 2 and 4 in that order, also on pixels 2 points apart.
  for spacing in [1'i64, 2]:
    var wider = paletted(whole, component(2, 2), [component(4, 4)])
    wider.spacing = spacing
    wider.channels.sources.add ChannelSource(
      component: 1, column: 0, offset: 0, depth: 8
    )
    for output in outputs(whole):
      wider.check(output, scratch)

proc testPixelSpacing() =
  ## T.800 J.14.3: spacings of 2 and 4 on pixels that are 2 points apart.
  var scratch: RowScratch
  let whole = rect(1, 0, 24, 9)
  let halved =
    picture(whole, [component(2, 2), component(4, 4), component(4, 4)], spacing = 2)
  for output in outputs(whole):
    halved.check(output, scratch)
  # No component has a sample on every pixel.
  let none = picture(whole, [component(2, 2), component(3, 3)])
  for output in outputs(whole):
    none.check(output, scratch)

proc testNoSample() =
  ## No multiple of 9 lies in the picture: the channel is zero, also behind the palette, and the
  ## rows of the pictures before leave nothing behind.
  var scratch: RowScratch
  let whole = rect(10, 1, 17, 4)
  let dense = component(1, 1)
  picture(rect(0, 0, 40, 4), [component(2, 2), dense]).check(rect(0, 0, 40, 4), scratch)
  for components in [@[component(9, 1), dense], @[dense, component(1, 5, 16)]]:
    picture(whole, components).check(whole, scratch)
  # Rows of the same size are used again.
  for rows in [2'i64, 5]:
    picture(whole, [dense, component(1, rows)]).check(whole, scratch)
  let sparse = component(9, 9)
  picture(whole, [sparse, sparse, sparse, dense], ctReversible).check(whole, scratch)
  let shows = paletted(whole, sparse, [dense])
  shows.check(whole, scratch)
  doAssert shows.emitted(whole, scratch, int64)[0 .. 3] == @[0'u8, 0, 0, 0]

proc testEveryRegion() =
  ## Every part of a small picture is the crop of the whole.
  var scratch: RowScratch
  let whole = rect(1, 3, 8, 8)
  for spaced in [
    picture(whole, [component(1, 1), component(2, 2), component(3, 2)]),
    picture(
      whole,
      [component(2, 2), component(2, 2), component(2, 2), component(1, 1)],
      ctReversible,
    ),
    paletted(whole, component(2, 3), [component(1, 1)]),
  ]:
    let
      all = spaced.emitted(whole, scratch, int64)
      stride = int(spaced.formatOf(whole).pixelStride)
      width = int(whole.x1 - whole.x0)
    doAssert all == spaced.plainBytes(whole, int64)
    for y0 in whole.y0 ..< whole.y1:
      for y1 in y0 + 1 .. whole.y1:
        for x0 in whole.x0 ..< whole.x1:
          for x1 in x0 + 1 .. whole.x1:
            let part = rect(x0, y0, x1, y1)
            var crop: seq[byte] = @[]
            for y in y0 ..< y1:
              let first = (int(y - whole.y0) * width + int(x0 - whole.x0)) * stride
              crop.add all[first ..< first + int(x1 - x0) * stride]
            doAssert spaced.emitted(part, scratch, int64) == crop, $part

func inTile(picture: Picture, c: int, output, tile: Rect): Shown =
  ## The samples that `output` shows and that stand on the pixels of a tile.
  let component = picture.components[c]
  result = picture.shown(c, output)
  if result.window != Rect():
    let
      x = samplesAlong(component.dx div picture.spacing, tile.x0, tile.x1)
      y = samplesAlong(component.dy div picture.spacing, tile.y0, tile.y1)
      own = result.window.clip(rect(x.first, y.first, x.past, y.past))
    result.window =
      if own.x0 < own.x1 and own.y0 < own.y1:
        own
      else:
        Rect()

func tilesOf(whole: Rect, x, y, width, height: int64): seq[Rect] =
  ## The tiles of a grid that starts at `x`, `y`, cut to the picture.
  result = @[]
  for top in countup(y, whole.y1 - 1, height):
    for left in countup(x, whole.x1 - 1, width):
      let tile = rect(left, top, left + width, top + height).clip(whole)
      if tile.x0 < tile.x1 and tile.y0 < tile.y1:
        result.add tile

func shows(picture: Picture, part: Shown, c: int, x, y: int64): bool =
  ## Whether pixel x, y shows a sample of the tile, by the rule as it is worded.
  let
    component = picture.components[c]
    (all, window) = (part.samples, part.window)
  result = window != Rect()
  if result:
    let sx = plainSample(x, component.dx div picture.spacing, all.x0, all.x1)
    let sy = plainSample(y, component.dy div picture.spacing, all.y0, all.y1)
    result = sx in window.x0 ..< window.x1 and sy in window.y0 ..< window.y1

proc checkTiles[T](
    picture: Picture,
    output: Rect,
    tiles: seq[Rect],
    scratch: var RowScratch,
    sample: typedesc[T],
) =
  ## Each tile alone writes the pixels that show its samples, in each channel its own, and leaves
  ## every other byte. One after the other in the order given they are the output of one tile.
  let
    expected = picture.plainBytes(output, T)
    channels = picture.formatOf(output).channels
    name = $output & " of " & $picture.whole & ", " & $picture.components
  var
    together = newSeq[byte](expected.len)
    written = false
  for tile in tiles:
    var
      planes: seq[WaveScratch[T]] = @[]
      parts: seq[Shown] = @[]
      alone = newSeq[byte](expected.len)
      budget = unlimited()
      before = true # As if another tile was written before.
      at = 0
    for c, component in picture.components:
      parts.add picture.inTile(c, output, tile)
      planes.add planeOf[T](parts[c], c, component)
    for item in alone.mitems:
      item = Canary
    doAssert scratch.run(picture, planes, output, budget, alone, before) == j2Ok, name
    for y in output.y0 ..< output.y1:
      for x in output.x0 ..< output.x1:
        for c, channel in channels:
          let component = picture.channels.sources[c].component
          let own = picture.shows(parts[component], component, x, y)
          for _ in 0 ..< channel.bytes:
            let right =
              if own:
                expected[at]
              else:
                Canary
            doAssert alone[at] == right,
              "tile " & $tile & ", channel " & $c & " at " & $(x, y) & ": " & name
            inc at
    doAssert scratch.run(picture, planes, output, budget, together, written) == j2Ok
    doAssert scratch.release(budget) == j2Ok
  doAssert written and together == expected, "together: " & name

proc testTiles() =
  ## Tiles in any order, that begin and end between samples and are narrower than the spacing.
  let
    whole = rect(3, 1, 30, 14)
    (dense, half) = (component(1, 1), component(2, 2))
  var
    scratch: RowScratch
    rng = initRand(11)
  for picture in [
    picture(whole, [dense, half, half]),
    picture(whole, [dense, component(2, 1), component(2, 1, 12)]),
    picture(whole, [component(2, 2, 16), component(3, 3, 16), component(1, 4, 16)]),
    picture(whole, [half, half, half, dense], ctReversible),
    picture(whole, [half, half, half, component(5, 1, 12)], ctIrreversible),
    picture(whole, [half, half, half], ctReversible),
    picture(whole, [half, component(4, 4), component(4, 4)], spacing = 2),
    picture(whole, [dense, component(40, 1)]), # One without samples.
    paletted(whole, half, [dense]),
    paletted(whole, component(3, 1), [component(2, 3)]),
  ]:
    for (x, y, width, height) in [
      (0'i64, 0'i64, 64'i64, 64'i64), # One tile.
      (0'i64, 0'i64, 8'i64, 8'i64), # Alike for spacings of 2 and 4.
      (2'i64, 0'i64, 7'i64, 5'i64),
      (3'i64, 1'i64, 9'i64, 3'i64),
      (1'i64, 1'i64, 1'i64, 64'i64),
      (3'i64, 0'i64, 64'i64, 1'i64),
      (0'i64, 1'i64, 3'i64, 2'i64),
    ]:
      var tiles = whole.tilesOf(x, y, width, height)
      for output in [whole, rect(6, 3, 17, 12), rect(5, 6, 14, 7)]:
        rng.shuffle(tiles)
        if picture.transform != ctIrreversible:
          picture.checkTiles(output, tiles, scratch, int64)
        if picture.transform != ctReversible:
          picture.checkTiles(output, tiles, scratch, float64)

proc testTileCharges() =
  ## A tile is charged for the smallest rectangle that holds its pixels in all channels.
  let
    whole = rect(0, 0, 40, 10)
    spaced = picture(whole, [component(1, 1), component(2, 2)])
    # Column 7 lies in the next tile, but shows the sample of column 6.
    tile = rect(3, 0, 7, 5)
    area = rect(3, 0, 8, 6)
  var planes: seq[WaveScratch[int64]] = @[]
  for c, component in spaced.components:
    planes.add planeOf[int64](spaced.inTile(c, whole, tile), c, component)
  let
    memory = 2 * 5'i64 + 3 # Two rows of pixels, which show up to three samples.
    work = 2 * 5'i64 * 6
  var needed = 0'i64
  let format = spaced.formatOf(whole)
  doAssert scratchBytes(
    area, 1, spaced.components, format.channels, spaced.channels.sources, ctNone, needed
  ) == j2Ok
  doAssert needed == memory, $needed
  for (bytes, units, status) in [
    (memory - 1, work, j2LimitReached),
    (memory, work - 1, j2LimitReached),
    (memory, work, j2Ok),
  ]:
    var
      scratch: RowScratch
      budget: Budget
      dst = newSeq[byte](int(format.totalBytes))
    doAssert initBudget(bytes, units, 0, budget) == j2Ok
    doAssert scratch.run(spaced, planes, whole, budget, dst) == status

proc testTilesWithoutSamples() =
  ## Column 1 shows no sample of any channel. The first tile sets all to zero, and the others
  ## do and cost nothing.
  let
    whole = rect(1, 0, 2, 9)
    none = picture(whole, [component(2, 2), component(3, 3)])
    planes = planesOf[int64](none, whole)
  var
    scratch: RowScratch
    budget: Budget
    dst: array[19, byte]
    written = false
  # Rows of the same size, with samples in them, are there already.
  doAssert picture(whole, [component(1, 1), component(2, 2)]).emitted(
    whole, scratch, int64
  ) != newSeq[byte](18)
  for item in dst.mitems:
    item = Canary
  doAssert initBudget(1 shl 10, 2 * 9, 0, budget) == j2Ok
  for _ in 1 .. 3:
    doAssert scratch.run(none, planes, whole, budget, dst, written) == j2Ok
    doAssert written
    for i, value in dst:
      doAssert value == (if i < 18: 0'u8 else: Canary), $i

proc testTileWithoutPixels() =
  ## No pixel shows a sample of the first tile, but others have some: it writes and costs nothing,
  ## and the output is not cleared for it.
  let
    whole = rect(1, 0, 3, 9)
    spaced = picture(whole, [component(2, 2), component(3, 3)])
    tile = rect(1, 0, 2, 9)
  var
    planes: seq[WaveScratch[int64]] = @[]
    scratch: RowScratch
    budget: Budget
    dst: array[2 * 18, byte]
    written = false
  for c, component in spaced.components:
    planes.add planeOf[int64](spaced.inTile(c, whole, tile), c, component)
  for item in dst.mitems:
    item = Canary
  doAssert initBudget(0, 0, 0, budget) == j2Ok
  doAssert scratch.run(spaced, planes, whole, budget, dst, written) == j2Ok
  doAssert not written
  for value in dst:
    doAssert value == Canary

proc testMemory() =
  ## The bytes that are counted are those that are charged and those that are held.
  let
    whole = rect(1, 0, 12, 4) # 11 pixels; at a spacing of 2 they show samples 0 to 5.
    dense = component(1, 1)
    half = component(2, 2)
  var mapped = picture(whole, [dense, half])
  mapped.channels.sources = @[direct(mapped.components, 1)]
  for (spaced, expected) in [
    (picture(whole, [dense, half, half]), 3 * 11 + 6),
    (picture(whole, [dense, component(1, 2)]), 2 * 11),
      # Nothing is repeated along a row.
    (picture(whole, [dense, component(2, 1, 16)]), 3 * 11 + 6 * 2),
    (picture(whole, [half, half, component(4, 4, 12)]), 4 * 11 + 6),
    (picture(whole, [half, half, half, dense], ctReversible), 4 * 11 + 6 + 3 * 8 * 6),
    (picture(whole, [dense, dense, dense, half], ctReversible), 4 * 11 + 6 + 3 * 8 * 11),
    (paletted(whole, half, [dense]), 5 * 11 + 6 * 2 + 6 * 2),
    (paletted(whole, dense, [half]), 5 * 11 + 6 + 11 * 2),
    (mapped, 11 + 6),
  ]:
    let
      format = spaced.formatOf(whole)
      planes = planesOf[int64](spaced, whole)
      work = 44 * int64(spaced.channels.sources.len)
      name = $spaced.components
    var needed = -1'i64
    doAssert scratchBytes(
      whole, 1, spaced.components, format.channels, spaced.channels.sources,
      spaced.transform, needed,
    ) == j2Ok
    doAssert needed == expected, name & ": " & $needed & " for " & $expected
    for (memory, units, status) in [
      (needed - 1, work, j2LimitReached),
      (needed, work - 1, j2LimitReached),
      (needed, work, j2Ok),
    ]:
      var
        scratch: RowScratch
        budget: Budget
        dst = newSeq[byte](int(format.totalBytes))
      doAssert initBudget(memory, units, 0, budget) == j2Ok
      doAssert scratch.run(spaced, planes, whole, budget, dst) == status, name
      if status == j2Ok:
        doAssert budget.charge(costMemory, 1) == j2LimitReached, "Not charged: " & name
        doAssert budget.charge(costWork, 1) == j2LimitReached, name
        doAssert scratch.bytes.len + 8 * scratch.whole.len == needed, name
      else:
        doAssert dst == newSeq[byte](dst.len), "Written past the budget"

proc testCounts() =
  ## What no picture has is refused, and leaves the count alone.
  let spaced = picture(rect(0, 0, 8, 8), [component(1, 1), component(6, 6)])
  let sources = spaced.channels.sources
  let channels = spaced.formatOf(spaced.whole).channels
  var bytes = 7'i64
  proc count(
      pixels: Rect, spacing: int64, components = spaced.components, transform = ctNone
  ): J2kStatus =
    scratchBytes(pixels, spacing, components, channels, sources, transform, bytes)

  for spacing in [low(int64), -1, 0, 4, high(int64)]:
    doAssert count(spaced.whole, spacing) == j2InvalidRequest, $spacing
  let three = [component(5, 1), component(3, 3), component(3, 3)]
  doAssert count(spaced.whole, 3, @three) == j2InvalidRequest
  let last = [component(5, 1), component(1, 1), component(2, 2)]
  var fromLast = sources
  for c in 0 .. 1:
    fromLast[c].component = 1 + c
  doAssert scratchBytes(spaced.whole, 2, last, channels, fromLast, ctNone, bytes) ==
    j2InvalidRequest, "Component 1 has more samples than there are pixels"
  let odd = [component(3, 3), component(2, 2), component(4, 4)]
  doAssert scratchBytes(spaced.whole, 2, odd, channels, fromLast, ctReversible, bytes) ==
    j2InvalidRequest, "The rows of the transform have no width"
  for none in [component(0, 1), component(1, 0), component(-1, 1), component(1, -1)]:
    doAssert count(spaced.whole, 1, @[none, none]) == j2InvalidRequest, $none
  # Such components have no pixels either, nor a sample.
  let window = rect(0, 0, 2, 2)
  for (other, spacing) in [
    (component(3, 2), 2'i64),
    (component(2, 3), 2),
    (component(2, 2), 0),
    (component(0, 1), 1),
    (component(1, -1), 1),
  ]:
    doAssert other.channelPixels(window, spaced.whole, spaced.whole, spacing) == Rect()
    doAssert [other, other].hasNoSample(sources, spaced.whole, spacing), $other
  doAssert not spaced.components.hasNoSample(sources, spaced.whole, 1)
  doAssert count(rect(0, 0, -1, 1), 1) == j2InvalidRequest
  doAssert count(rect(0, 0, high(int64), 1), 1) == j2LimitReached
  doAssert count(rect(0, 0, high(int64) div 9, 1), 1, transform = ctReversible) ==
    j2LimitReached
  doAssert bytes == 7
  for empty in [rect(5, 5, 5, 9), rect(5, 5, 9, 5), Rect()]:
    doAssert count(empty, 1) == j2Ok and bytes == 0, $empty

proc testRowsOnce() =
  ## A row of samples is asked for by the first pixel row that shows it, and by no other.
  let window = rect(0, 2, 4, 5)
  proc asked(output: Rect, window: Rect): seq[int] =
    result = @[]
    for y in output.y0 ..< output.y1:
      result.add window.nextRow(output, y, 3)

  doAssert asked(rect(0, 7, 9, 13), window) == @[0, -1, 1, -1, -1, 2]
  doAssert asked(rect(0, 8, 9, 10), window) == @[0, 1]
  doAssert asked(rect(0, 4, 9, 10), window) == @[0, -1, -1, -1, -1, 1],
    "Before the first"
  doAssert asked(rect(0, 7, 9, 10), rect(2, 2, 2, 5)) == @[-1, -1, -1], "No sample"

proc testEmptyOutput() =
  ## Nothing is written, charged or held for an output without pixels.
  let spaced = picture(rect(0, 0, 8, 8), [component(1, 1), component(2, 2)])
  for output in [rect(3, 3, 3, 5), rect(3, 3, 5, 3)]:
    var
      scratch: RowScratch
      budget: Budget
      dst: array[4, byte]
    doAssert initBudget(0, 0, 0, budget) == j2Ok
    let planes = planesOf[int64](spaced, output)
    doAssert scratch.run(spaced, planes, output, budget, dst) == j2Ok, $output
    doAssert dst == default(array[4, byte])

proc testMismatches() =
  ## Planes that do not hold what the output shows are refused, and nothing is written.
  let
    whole = rect(0, 0, 12, 8)
    output = rect(3, 3, 9, 7) # Samples 1 to 4 across, and 1 to 3 down.
    half = component(2, 2)
    spaced = picture(whole, [half, half, half, component(1, 1)])
    sound = rect(1, 1, 5, 4)
  doAssert spaced.shown(0, output).window == sound
  var dst = newSeq[byte](int(spaced.formatOf(output).totalBytes))

  template refuse(why: string, body: untyped) =
    block:
      var spaced {.inject.} = spaced
      var planes {.inject.} = planesOf[int64](spaced, output)
      body
      var scratch: RowScratch
      var budget = unlimited()
      doAssert scratch.run(spaced, planes, output, budget, dst) == j2InvalidRequest, why
      doAssert dst == newSeq[byte](dst.len), why

  proc plane(window: Rect): WaveScratch[int64] =
    planeOf[int64](Shown(samples: window, window: window), 0, half)

  # A part of the window can be that of a tile, but none has a sample beside it.
  for wrong in [
    rect(0, 1, 5, 4),
    rect(1, 1, 6, 4),
    rect(1, 0, 5, 4),
    rect(1, 1, 5, 5),
    rect(0, 2, 1, 3),
    rect(3, 3, 9, 7), # The window of a dense component.
  ]:
    refuse "Another window: " & $wrong:
      planes[1] = plane(wrong)
  refuse "A dense plane with another window":
    planes[3] = plane(rect(3, 3, 10, 6))
  refuse "A plane that was cut":
    planes[0].samples.setLen 11
  refuse "A plane too few":
    planes.setLen 3
  refuse "The transform of the other wavelet":
    spaced.transform = ctIrreversible
  for spacing in [-2'i64, 0, 4]:
    refuse "Pixels " & $spacing & " apart":
      spaced.spacing = spacing
  refuse "Three windows that begin at different samples":
    spaced.transform = ctReversible
    planes[1] = plane(rect(2, 1, 5, 4))
  refuse "A plane that only the transform needs":
    spaced.transform = ctReversible
    spaced.channels.sources.delete 1
    planes[1] = WaveScratch[int64]()
  refuse "A plane that only the transform needs, cut":
    spaced.transform = ctReversible
    spaced.channels.sources.delete 1
    planes[1].samples.setLen 0
  # The same without a transform: nothing needs that plane.
  var
    unused = spaced
    planes = planesOf[int64](spaced, output)
    scratch: RowScratch
    budget = unlimited()
  unused.channels.sources.delete 1
  planes[1] = WaveScratch[int64]()
  doAssert scratch.run(unused, planes, output, budget, dst) == j2Ok
  doAssert scratch.run(
    spaced, planesOf[int64](spaced, output), output, budget, dst.toOpenArray(0, 3)
  ) == j2BufferTooSmall

proc testRefusal() =
  ## `emit` itself: three components of two spacings cannot be transformed, and what lies beside
  ## them, or has no transform, is written.
  let
    dense = component(1, 1)
    half = component(2, 2)
    whole = rect(0, 0, 4, 4)
  for (components, transform, expected, name) in [
    (@[half, half, component(2, 1)], ctReversible, j2BadHeader, j2fUnspecified),
    (@[dense, half, half], ctReversible, j2BadHeader, j2fUnspecified),
    (@[half, half, half, dense], ctReversible, j2Ok, j2fUnspecified),
    (@[dense, half, half], ctNone, j2Ok, j2fUnspecified),
  ]:
    let spaced = picture(whole, components, transform)
    var
      scratch: RowScratch
      budget = unlimited()
      feature = j2fUnspecified
      dst = newSeq[byte](64)
      written = false
    doAssert scratch.emit(
      planesOf[int64](spaced, whole),
      components,
      spaced.channels,
      transform,
      whole,
      whole,
      1,
      spaced.formatOf(whole),
      [],
      budget,
      dst,
      written,
      feature,
    ) == expected
    doAssert written == (expected == j2Ok)
    doAssert feature == name
    doAssert (dst == newSeq[byte](64)) == (expected != j2Ok)

proc main*() =
  testSpacings()
  testWidest()
  testDepths()
  testTransforms()
  testPalette()
  testPixelSpacing()
  testNoSample()
  testEveryRegion()
  testTiles()
  testTileCharges()
  testTilesWithoutSamples()
  testTileWithoutPixels()
  testMemory()
  testCounts()
  testRowsOnce()
  testEmptyOutput()
  testMismatches()
  testRefusal()

when isMainModule:
  main()
