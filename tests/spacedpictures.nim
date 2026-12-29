## Pictures of components with fewer samples than there are pixels, made by hand, and their
## rows: written by `emitAccepted`, and by a writer that follows the rule pixel by pixel.

import std/[assertions, math]
import
  nimJPEG2000io/[budget, channels, coding, colour, grid, pixels, rows, synthesis, types]
import nimJPEG2000io/output {.all.} # `emitAccepted`

const
  Canary* = 0xA5'u8 ## What a buffer holds where nothing should be written.
  Margin = 67
  Lookups = 5 ## Entries of the palette in `paletted`.

type
  Picture* = object ## Without a file; made by `picture` or `paletted`.
    whole*: Rect ## All pixels, on the output grid.
    spacing*: int64 ## Of the pixels, on the reference grid.
    components*: seq[Component]
    channels*: Channels
    data: seq[byte] ## Holds the palette.
    transform*: ComponentTransform

  Shown* = object ## Which samples a component has, and those that some pixels show.
    samples*, window*: Rect

func rect*(x0, y0, x1, y1: int64): Rect =
  ## The points from `(x0, y0)` to before `(x1, y1)`.
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func component*(dx, dy: int64, depth = 8'i64, signed = false): Component =
  ## A component with a sample every `dx` by `dy` points of the reference grid.
  Component(dx: dx, dy: dy, precision: depth, signed: signed)

func direct*(components: openArray[Component], c: int): ChannelSource =
  ## Component `c` as it stands.
  ChannelSource(
    component: c,
    column: NoColumn,
    depth: components[c].precision,
    signed: components[c].signed,
  )

func picture*(
    whole: Rect, components: openArray[Component], transform = ctNone, spacing = 1'i64
): Picture =
  ## Every component is a channel.
  result = Picture(
    whole: whole, spacing: spacing, components: @components, transform: transform
  )
  for c in 0 ..< components.len:
    result.channels.sources.add direct(components, c)

proc unlimited*(): Budget =
  ## A new budget without limits. A scratch gives its charge back only to the budget it
  ## charged, so keep this one as long as the scratch holds a charge.
  doAssert initBudget(high(int64), high(int64), high(int64), result) == j2Ok

func samplesAlong*(k, start, stop: int64): tuple[first, past: int64] =
  ## The samples on the pixels `start ..< stop` of the picture. Counted, not computed.
  result = (0'i64, 0'i64)
  while result.first * k < start:
    inc result.first
  result.past = result.first
  while result.past * k < stop:
    inc result.past

func plainSample*(pixel, k, first, past: int64): int64 =
  ## The last sample at or before the pixel, or the first of all.
  result = first
  for sample in first ..< past:
    if sample * k <= pixel:
      result = sample

func shown*(picture: Picture, c: int, output: Rect): Shown =
  ## The samples of component `c`, and the window of them that `output` shows, which is empty
  ## for an empty output or a component without samples.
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

proc planeOf*[T](shown: Shown, c: int, component: Component): WaveScratch[T] =
  ## What `reconstruct` leaves. Its rows stand at another offset for each count of levels.
  ## Its memory is charged to a budget of its own, which is dropped: do not release it.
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

proc planesOf*[T](picture: Picture, output: Rect): seq[WaveScratch[T]] =
  ## `planeOf` for each component, in order.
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

proc plainBytes*[T](picture: Picture, output: Rect, sample: typedesc[T]): seq[byte] =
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
        let size =
          if source.depth <= 8:
            1
          elif source.depth <= 16:
            2
          else:
            4
        for i in 0 ..< size:
          result.add byte((value shr (8 * i)) and 0xFF)

proc formatOf*(picture: Picture, output: Rect): PixelFormat =
  ## The layout of the pixels of `output`, one channel for each source.
  var budget = unlimited()
  doAssert pixelFormat(
    output, picture.components, picture.channels.sources, picture.spacing, budget,
    result,
  ) == j2Ok

proc run*[T](
    scratch: var RowScratch,
    picture: Picture,
    planes: openArray[WaveScratch[T]],
    output: Rect,
    budget: var Budget,
    dst: var openArray[byte],
    written: var bool,
): J2kStatus =
  ## Releases `scratch`, then writes one tile with `emitAccepted`. The new charge stays only when
  ## the reservation was accepted; a refused work charge returns before it. A scratch that holds
  ## a charge needs the budget of the run before.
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

proc run*[T](
    scratch: var RowScratch,
    picture: Picture,
    planes: openArray[WaveScratch[T]],
    output: Rect,
    budget: var Budget,
    dst: var openArray[byte],
): J2kStatus =
  ## The same, for a caller that does not ask whether the tile wrote.
  var written = false
  scratch.run(picture, planes, output, budget, dst, written)

proc emitted*[T](
    picture: Picture, output: Rect, scratch: var RowScratch, sample: typedesc[T]
): seq[byte] =
  ## The output, written between canaries. `scratch` must come without a charge and is
  ## returned without one.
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

proc paletted*(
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
