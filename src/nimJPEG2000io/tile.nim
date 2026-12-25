## Asks every stage that decodes a tile, before any of them runs, whether it can: for the features
## it does not build yet and for the memory it takes.

import
  ./[
    budget, channels, coding, grid, layout, order, output, packets, parts, passes,
    pixels, segments, synthesis, types,
  ]

const
  TileUnsupportedFeatures* = {j2fMultipleTileParts, j2fCoc}
    ## What `checkTiles` refuses of its own: the packets are read from one piece of the file, and
    ## `emit` takes one sample type, so components that differ in their wavelet are not written.
    ## `j2fCoc` only for those: any other setting of a single component is decoded.
  SampleBytes = sizeof(int64)

static:
  # Both wavelets count in samples of this size, and their records are of one size.
  doAssert sizeof(float64) == SampleBytes
  doAssert sizeof(WaveScratch[float64]) == sizeof(WaveScratch[int64])

func recordBytes*(canvas: Canvas): int64 {.raises: [].} =
  ## Counts the memory of the records that decoding a tile keeps for each component: what the
  ## request needs of it, and the `WaveScratch` around its planes.
  # A codestream has at most 16384 components, and each stands in a list already.
  int64(canvas.components.len) * (sizeof(TileComponent) + sizeof(WaveScratch[int64]))

func addPlanes(tc: TileComponent, total: var int64): J2kStatus =
  ## Adds the bytes of the planes that the wavelet of one component works in.
  let levels = int(tc.style.coding.levels)
  var samples, bytes = 0'i64
  result =
    if tc.style.coding.wavelet == wave53:
      sampleCount(int64, tc.bounds, levels, tc.resolution, tc.window, samples)
    else:
      sampleCount(float64, tc.bounds, levels, tc.resolution, tc.window, samples)
  if result == j2Ok:
    result = checkedMul(samples, SampleBytes, bytes)
  if result == j2Ok:
    result = checkedAdd(total, bytes, total)

func addRows(
    canvas: Canvas,
    plan: Plan,
    format: PixelFormat,
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    total: var int64,
): J2kStatus =
  ## Adds the bytes of the rows that the samples pass through on their way out.
  var bytes = 0'i64
  result = scratchBytes(
    plan.output, plan.pixelSpacing, canvas.components, format.channels, sources,
    transform, bytes,
  )
  if result == j2Ok:
    result = checkedAdd(total, bytes, total)

func tileMemory(
    canvas: Canvas,
    plan: Plan,
    components: openArray[TileComponent],
    format: PixelFormat,
    sources: openArray[ChannelSource],
    bytes: var int64,
    feature: var J2kFeature,
): J2kStatus =
  ## Counts what the stages hold together for one tile. See `checkTiles`.
  var total = 0'i64
  result = packetMemory(components, total, feature)
  if result == j2Ok:
    result = checkedAdd(total, CoeffBytes + FlagBytes, total)
  for tc in components:
    if result == j2Ok:
      result = tc.addPlanes(total)
  if result == j2Ok:
    result =
      addRows(canvas, plan, format, sources, components[0].style.transform, total)
  if result == j2Ok:
    bytes = total

proc checkParts(index: PartIndex, tile: int64, feature: var J2kFeature): J2kStatus =
  ## Refuses a tile whose packets lie in several tile-parts, found or announced.
  let at = index.find(uint16(tile))
  result = j2Ok
  if at >= 0 and max(index.tiles[at].count, index.tiles[at].announced) > 1:
    feature = j2fMultipleTileParts
    result = j2UnsupportedFeature

func checkWavelets(
    components: openArray[TileComponent], feature: var J2kFeature
): J2kStatus =
  ## Refuses components of different wavelets, which only a COC can bring.
  result = j2Ok
  for tc in components:
    if tc.style.coding.wavelet != components[0].style.coding.wavelet:
      feature = j2fCoc
      result = j2UnsupportedFeature

proc checkStyle(style: Style, feature: var J2kFeature): J2kStatus =
  ## Asks the packet order and the coding passes for what they refuse.
  # Each looks at the style before it charges anything, so with a budget of nothing a style
  # that is built ends at the limit, and no storage is made.
  var
    nothing: Budget
    walk: Progression
    scratch: BlockScratch
    coeff: Coeff
  result = initProgression(
    style.packets.progression, @[1'i64], 0, style.packets.layers, nothing, walk, feature
  )
  if result != j2UnsupportedFeature:
    result = decodeBlock(
      BlockSpec(), style, [], BlockBytes(), scratch, coeff, nothing, feature
    )
  if result != j2UnsupportedFeature:
    result = j2Ok

proc tileComponents*(
    plan: Plan,
    canvas: Canvas,
    styles: CodingSet,
    tile: int64,
    budget: var Budget,
    components: var openArray[TileComponent],
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Fills `components`, one for each of `canvas`, with what the plan needs of those of `tile`.
  ## Charges and returns what `tileComponent` does, for the first one that fails.
  result = j2Ok
  for i in 0 ..< components.len:
    if result == j2Ok:
      result =
        plan.tileComponent(canvas, styles, tile, i, budget, components[i], feature)

proc checkTile(
    canvas: Canvas,
    styles: CodingSet,
    index: PartIndex,
    plan: Plan,
    format: PixelFormat,
    channels: Channels,
    tile: int64,
    budget: var Budget,
    components: var seq[TileComponent],
    bytes: var int64,
    feature: var J2kFeature,
): J2kStatus =
  ## Fills `components` with those of `tile`, asks each stage, and counts the tile's memory.
  result = plan.tileComponents(canvas, styles, tile, budget, components, feature)
  if result == j2Ok:
    # A file can name very many sources, and every tile has them walked.
    result = budget.charge(costWork, int64(channels.sources.len))
  if result == j2Ok:
    result = refusal(
      canvas.components, channels.sources, components[0].style.transform, feature
    )
  if result == j2Ok:
    result = checkWavelets(components, feature)
  if result == j2Ok:
    result = index.checkParts(tile, feature)
  if result == j2Ok:
    result =
      tileMemory(canvas, plan, components, format, channels.sources, bytes, feature)
  for tc in components:
    if result == j2Ok:
      result = checkStyle(tc.style, feature)

proc checkTiles*(
    canvas: Canvas,
    styles: CodingSet,
    index: PartIndex,
    plan: Plan,
    format: PixelFormat,
    channels: Channels,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Tells from the headers whether the tiles of a request can be decoded within the memory that
  ## `budget` has left. `plan` was made from `canvas` and `styles`, `format` for its output and
  ## the sources of `channels`, and `index` holds the tile-parts of the same codestream. Of
  ## `channels` only the sources are looked at. Nothing is decoded.
  ##
  ## Tiles are decoded one after the other, so the largest one counts. These are alive
  ## together until its pixels are written, and added up:
  ## - the records of `recordBytes`. The list of what the request needs is made here too;
  ## - what `packetMemory` counts: the list of blocks, and the tag trees and block states of the
  ##   largest precinct, or of all precincts when there are several layers. The table of the packet
  ##   order is in that count, though it is given back before the planes are made: 8 bytes for each
  ##   component and resolution, 16 with several layers;
  ## - the coefficients and the flags of one block, as the blocks of all components are decoded
  ##   one after the other;
  ## - the planes of every component. They are rebuilt one after the other, but the pixels are
  ##   written from all of them;
  ## - the rows that `emit` works in, for the whole output, as a picture has one tile.
  ##
  ## The list in `format` is not in the sum: `pixelFormat` charged it, and it stays charged.
  ## Not in the sum is what grows with the packets, of which the headers say nothing: the list of
  ## the blocks' spans, and the bytes of a block that several packets bring.
  ##
  ## The memory is charged and given back, so that `budget` has as much left as before. The work
  ## stays charged: that to resolve each style, and one unit a tile for each source.
  ##
  ## Returns, for the first tile where one applies:
  ## - `j2UnsupportedFeature`, named in `feature`, for what `refusal` of the output refuses, for
  ##   one of `TileUnsupportedFeatures`, and for what the packets, their order and the coding
  ##   passes refuse;
  ## - `j2BadHeader` for a component transform that does not fit the components;
  ## - what `tileComponent` returns for a component that the plan cannot have.
  ##
  ## Returns `j2LimitReached` when the budget lacks the work or the memory, also for a sum beyond
  ## int64, and `j2InvalidRequest` for a canvas without components, for channels without
  ## sources and for a source whose component is not there.
  let held = recordBytes(canvas)
  if held == 0 or channels.sources.len == 0:
    result = j2InvalidRequest
  else:
    result = budget.charge(costMemory, held)
  if result == j2Ok:
    var components = newSeq[TileComponent](canvas.components.len)
    var largest = 0'i64
    let tiles = plan.tiles
    for y in tiles.indices.y0 ..< tiles.indices.y1:
      for x in tiles.indices.x0 ..< tiles.indices.x1:
        if result == j2Ok:
          var bytes = 0'i64
          result = checkTile(
            canvas,
            styles,
            index,
            plan,
            format,
            channels,
            y * tiles.stride + x,
            budget,
            components,
            bytes,
            feature,
          )
          largest = max(largest, bytes)
    if result == j2Ok:
      result = budget.charge(costMemory, largest)
      if result == j2Ok:
        discard budget.releaseMemory(largest) # Charged just above.
    discard budget.releaseMemory(held)
