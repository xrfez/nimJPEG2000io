## Checks the rows of pictures with components that have fewer samples than there are pixels: every
## byte against a writer that follows the rule pixel by pixel, a part against the crop of the whole,
## the bytes around the output and between the channels, the memory, and what is refused. Most of
## them call the part of `emit` that follows `refusal`, `emitAccepted`, whose charges they count.
##
## Without `writeSpaced` nothing here passes. Seen to fail with each of these taken out alone.
## In spacedoutput.nim: every check of `holdsShown` and `checkSpacedPlanes` (testMismatches), the zeros
## of a component without samples (testNoSample) and the test for one in `nextRow`
## (testRowsOnce), a new row for the first pixel row (testSpacings), the empty list of indices of a
## channel that needs none (testSpacings), and the one spacing of a transform (testRefusal). With
## the refusal of a spacing put back into `pixels.refusal`, testRefusal fails. In
## rows.nim: every check of a spacing, and the width of zero for an output without rows
## (testCounts). In output.nim: the zeros of a picture without any sample (testNoSample).

## Selecting the uint16 path for placing, packing or repeating a four-byte row fails testDepths.

import std/[assertions, math]
import nimJPEG2000io/[budget, channels, coding, colour, grid, rows, synthesis, types]
import nimJPEG2000io/output {.all.} # `emitAccepted`
import nimJPEG2000io/spacedoutput {.all.} # `nextRow`
import spacedpictures

proc check(picture: Picture, output: Rect, scratch: var RowScratch) =
  let name = $output & " of " & $picture.whole & ", " & $picture.components
  if picture.transform != ctIrreversible:
    doAssert picture.emitted(output, scratch, int64) == picture.plainBytes(
      output, int64
    ), "5/3: " & name
  if picture.transform != ctReversible:
    doAssert picture.emitted(output, scratch, float64) ==
      picture.plainBytes(output, float64), "9/7: " & name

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
  ## Using four-byte placement, packing or repetition for eight-byte samples failed here.
  var scratch: RowScratch
  let whole = rect(1, 0, 40, 5)
  for components in [
    @[component(1, 1, 1), component(2, 2, 8), component(2, 1, 12), component(4, 4, 16)],
    @[component(2, 2, 16), component(1, 1, 8, true), component(1, 2, 1)],
    @[component(1, 1, 12), component(2, 2, 16, true), component(3, 1, 9)], # All in two.
    @[component(1, 1, 1), component(2, 2, 5, true), component(3, 3, 8)], # All in one.
    @[component(1, 1, 8), component(2, 2, 24, true)],
    @[component(1, 1, 17), component(2, 2, 24, true), component(3, 1, 31)],
    @[
      component(1, 1, 8),
      component(2, 2, 16),
      component(3, 1, 32),
      component(2, 1, 38, true),
    ],
    @[component(1, 1, 33), component(2, 2, 37, true), component(3, 1, 38)],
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
  testMemory()
  testCounts()
  testRowsOnce()
  testEmptyOutput()
  testMismatches()
  testRefusal()

when isMainModule:
  main()
