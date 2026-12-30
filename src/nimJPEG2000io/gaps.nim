## Locates the pixels that show samples of tiles the decoder did not write.

import ./[budget, channels, grid, layout, parts, pixels, rows, sampling, tile, types]

func requestedTiles(plan: Plan): int64 =
  let indices = plan.tiles.indices
  # The checked tile range fits within the canvas's 65,535 tiles.
  (indices.x1 - indices.x0) * (indices.y1 - indices.y0)

func gapBytes*(plan: Plan): int64 {.raises: [].} =
  ## Counts one rectangle per requested tile. A single tile cannot leave a partial output.
  let count = plan.requestedTiles
  if count > 1:
    result = count * sizeof(J2kRect)

proc reserveGaps*(plan: Plan, budget: var Budget): J2kStatus {.inline, raises: [].} =
  ## Holds the space for possible gaps from planning through the end of decoding.
  result = budget.charge(costMemory, plan.gapBytes)

func footprintOf(canvas: Canvas, plan: Plan, channels: Channels, tile: int64): Rect =
  var bounds, reduced: Rect
  discard canvas.tileRect(tile, bounds)
  discard resolutionRect(bounds, plan.reduce, 0, reduced)
  let pixels = reduced.samplesOn(plan.pixelSpacing, plan.pixelSpacing)
  for source in channels.sources:
    let
      component = canvas.components[source.component]
      repeats = component.repeats(plan.pixelSpacing)
      samples = pixels.samplesOn(repeats.x, repeats.y)
    result.add component.channelPixels(
      samples, plan.image, plan.output, plan.pixelSpacing
    )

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
  for tile in plan.touched:
    if tile > last or uint16(tile) in badTiles or index.usableParts(tile) == 0:
      let pixels = canvas.footprintOf(plan, channels, tile)
      if pixels.x0 < pixels.x1 and pixels.y0 < pixels.y1:
        if result.len == 0:
          result = newSeqOfCap[J2kRect](int(plan.requestedTiles))
        result.add J2kRect(
          x: pixels.x0 - plan.output.x0,
          y: pixels.y0 - plan.output.y0,
          width: pixels.x1 - pixels.x0,
          height: pixels.y1 - pixels.y0,
        )
