## Locates the pixels that show samples of tiles the decoder did not write.
##
## A file can name very many channels and leave out very many tiles, so no tile walks the
## channels: it walks their distinct spacings, of which each axis has at most `MaxRepeats`.

import ./[budget, channels, grid, layout, parts, pixels, sampling, tile, types]

const MaxRepeats = 255 ## The widest spacing of a component (T.800 Table A.11).

type
  Span = tuple[first, past: int64]

  Spacing = object ## The channels that repeat each sample equally often along one axis.
    repeats: int64
    first: int64 ## The pixel on which the first sample of the picture stands.
    others: set[uint8] ## Their repeats along the other axis.

  Axis = object ## The distinct spacings of the channels along one axis.
    len: int
    spacings: array[MaxRepeats, Spacing]

  Spans = array[MaxRepeats, Span]
    ## The pixels that show samples of a tile, for each of the `spacings` of an axis.

func requestedTiles(plan: Plan): int64 =
  let indices = plan.tiles.indices
  # The checked tile range fits within the canvas's 65,535 tiles.
  (indices.x1 - indices.x0) * (indices.y1 - indices.y0)

func gapBytes*(plan: Plan): int64 {.raises: [].} =
  ## Counts one rectangle per requested tile. A single tile cannot leave a partial output.
  let count = plan.requestedTiles
  if count > 1:
    result = count * sizeof(J2kRect)

func gapWork(plan: Plan, channels: Channels): int64 =
  ## A bound that grows as the work of `missingRects` does: a unit for each channel, and one for
  ## each distinct spacing of a tile along each axis, which stands for both passes over them. A
  ## complete decode pays it too, so the spacings are not counted.
  let count = plan.requestedTiles
  if count > 1:
    let
      sources = int64(channels.sources.len)
      spacings = 2 * min(sources, MaxRepeats)
    result = sources + count * spacings

proc reserveGaps*(
    plan: Plan, channels: Channels, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Holds the space for possible gaps from planning through the end of decoding, and pays for
  ## the work of locating them, which comes when `stop` and the limits are asked no more.
  result = budget.charge(costMemory, plan.gapBytes)
  if result == j2Ok:
    result = budget.charge(costWork, plan.gapWork(channels))

func nextSample(pixel, repeats: int64): int64 {.inline.} =
  ## The first pixel from `pixel` on that a sample stands on. Pixels are below 2^32, and dividing
  ## them in 32 bits takes a fraction of the time.
  let behind = int64(uint32(pixel) mod uint32(repeats))
  if behind == 0:
    pixel
  else:
    pixel - behind + repeats

func initAxis(others: array[uint8, set[uint8]], imageStart: int64): Axis =
  ## `others` has the repeats along the other axis for each number of repeats along this one.
  result = Axis()
  for repeats in 1'i64 .. MaxRepeats:
    if others[uint8(repeats)] != {}:
      result.spacings[result.len] = Spacing(
        repeats: repeats,
        first: nextSample(imageStart, repeats),
        others: others[uint8(repeats)],
      )
      inc result.len

func initAxes(
    canvas: Canvas, plan: Plan, channels: Channels
): tuple[across, down: Axis] =
  var across, down: array[uint8, set[uint8]]
  for source in channels.sources:
    let repeats = canvas.components[source.component].repeats(plan.pixelSpacing)
    across[uint8(repeats.x)].incl uint8(repeats.y)
    down[uint8(repeats.y)].incl uint8(repeats.x)
  (initAxis(across, plan.image.x0), initAxis(down, plan.image.y0))

func locate(axis: Axis, tile, output: Span, spans: var Spans): set[uint8] =
  ## Fills `spans` with the pixels of `output` that show a sample standing on the pixels `tile`,
  ## as `sampling.footprint` tells them. Returns the repeats along the other axis of the channels
  ## that have such pixels.
  result = {}
  for i in 0 ..< axis.len:
    let
      repeats = axis.spacings[i].repeats
      sample = nextSample(tile.first, repeats)
      pastSample = nextSample(tile.past, repeats)
    var span: Span = (0'i64, 0'i64)
    if sample < pastSample:
      # The first sample of the picture also covers the pixels before it.
      let first =
        if sample <= axis.spacings[i].first:
          output.first
        else:
          max(sample, output.first)
      span = (first, min(pastSample, output.past))
      if span.first < span.past:
        result = result + axis.spacings[i].others
    spans[i] = span

func joined(axis: Axis, spans: Spans, shown: set[uint8]): Span =
  ## The smallest span that holds those of the spacings in `shown`.
  result = (high(int64), 0'i64)
  for i in 0 ..< axis.len:
    let span = spans[i]
    if span.first < span.past and uint8(axis.spacings[i].repeats) in shown:
      result = (min(result.first, span.first), max(result.past, span.past))

func footprintOf(
    canvas: Canvas, plan: Plan, axes: tuple[across, down: Axis], tile: int64
): Rect =
  ## The smallest rectangle that holds all pixels showing a sample of `tile` in any channel.
  ## Without such pixels its bounds are reversed.
  var
    bounds, reduced: Rect
    columns, rows: Spans
  discard canvas.tileRect(tile, bounds)
  discard resolutionRect(bounds, plan.reduce, 0, reduced)
  let
    pixels = reduced.samplesOn(plan.pixelSpacing, plan.pixelSpacing)
    output = plan.output
    # A channel shows a tile only if it has samples there along both axes.
    shownDown =
      axes.across.locate((pixels.x0, pixels.x1), (output.x0, output.x1), columns)
    shownAcross = axes.down.locate((pixels.y0, pixels.y1), (output.y0, output.y1), rows)
    x = axes.across.joined(columns, shownAcross)
    y = axes.down.joined(rows, shownDown)
  Rect(x0: x.first, y0: y.first, x1: x.past, y1: y.past)

func missingRects*(
    canvas: Canvas,
    plan: Plan,
    channels: Channels,
    index: PartIndex,
    badTiles: set[uint16],
    last: int64,
): seq[J2kRect] {.raises: [].} =
  ## Use the outcome of `decodeTiles` once a tile was written. A cut or damaged tile can
  ## have usable parts and have been written. Allocate only for a gap with pixels.
  let axes = initAxes(canvas, plan, channels)
  for tile in plan.touched:
    if tile > last or uint16(tile) in badTiles or index.usableParts(tile) == 0:
      let pixels = canvas.footprintOf(plan, axes, tile)
      if pixels.x0 < pixels.x1 and pixels.y0 < pixels.y1:
        if result.len == 0:
          result = newSeqOfCap[J2kRect](int(plan.requestedTiles))
        result.add J2kRect(
          x: pixels.x0 - plan.output.x0,
          y: pixels.y0 - plan.output.y0,
          width: pixels.x1 - pixels.x0,
          height: pixels.y1 - pixels.y0,
        )
