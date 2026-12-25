## Asks every stage that decodes a tile, before any of them runs, whether it can: for the features
## it does not build yet and for the memory it takes.

import
  ./[
    budget, channels, coding, grid, layout, order, output, packets, parts, passes,
    pixels, rows, segments, synthesis, types,
  ]

const
  TileUnsupportedFeatures* = {j2fCoc, j2fMultipleTiles}
    ## What `checkTiles` refuses of its own. `j2fCoc` is for components that differ in their
    ## wavelet, as `emit` takes one sample type: any other setting of a single component is
    ## decoded. `j2fMultipleTiles` is for a picture of more than one tile where a channel has
    ## fewer samples than there are pixels, as `emit` then writes the whole output at once. That
    ## holds also when the request touches only one of the tiles.
  SampleBytes = sizeof(int64)

  # The work that is charged for judging a tile, beside that of `tileComponent`. Measured, so that
  # a unit takes as long as in a decode.
  SourceWork = 4 ## For each source.
  PrecinctWork = 40 ## For each precinct that `packetMemory` looks at.
  PrecinctsSeen = 9 ## The most it looks at of one resolution.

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
    components: openArray[TileComponent],
    format: PixelFormat,
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    total: var int64,
): J2kStatus =
  ## Adds the bytes of the rows that the samples pass through on their way out. `refusal` of the
  ## output has found the components of all `sources`, of which there is one.
  # `emit` writes the pixels of the tile, which are the samples of any of these components when
  # each pixel has a sample of its own. Else it writes the whole output.
  let pixels =
    if canvas.components.isSpaced(sources, plan.pixelSpacing):
      plan.output
    else:
      components[sources[0].component].window
  var bytes = 0'i64
  result = scratchBytes(
    pixels, plan.pixelSpacing, canvas.components, format.channels, sources, transform,
    bytes,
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
    result = addRows(
      canvas, plan, components, format, sources, components[0].style.transform, total
    )
  if result == j2Ok:
    bytes = total

func checkWavelets(
    components: openArray[TileComponent], feature: var J2kFeature
): J2kStatus =
  ## Refuses components of different wavelets, which only a COC can bring.
  result = j2Ok
  for tc in components:
    if tc.style.coding.wavelet != components[0].style.coding.wavelet:
      feature = j2fCoc
      result = j2UnsupportedFeature

func checkStyle(style: Style, feature: var J2kFeature): J2kStatus =
  ## Asks the packet order and then the coding passes for what they refuse.
  result = refusal(style.packets.progression, feature)
  if result == j2Ok:
    result = refusal(style.coding, feature)

proc nextComponent(
    plan: Plan,
    canvas: Canvas,
    styles: CodingSet,
    tile, component: int64,
    budget: var Budget,
    first: var ComponentTransform,
    tc: var TileComponent,
    feature: var J2kFeature,
): J2kStatus =
  ## Does what `tileComponent` does, for the components of a tile in their order, and compares
  ## what only several of them show. `first` keeps the transform of the first one.
  result = plan.tileComponent(canvas, styles, tile, component, budget, tc, feature)
  if result == j2Ok:
    # T.800 G.2 and G.3: the reversible transform goes with the 5/3 wavelet and the
    # irreversible one with the 9/7, so the three it takes resolve to the same transform.
    if component == 0:
      first = tc.style.transform
    elif component < 3 and tc.style.transform != first:
      result = j2BadHeader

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
  ## Charges and returns what `tileComponent` does, for the first one that fails. Returns
  ## `j2BadHeader` too for a component transform over two wavelets, in the turn of the component
  ## that differs.
  var first = ctNone
  result = j2Ok
  for i in 0 ..< components.len:
    if result == j2Ok:
      result = plan.nextComponent(
        canvas, styles, tile, i, budget, first, components[i], feature
      )

proc chargePrecincts(
    components: openArray[TileComponent], budget: var Budget
): J2kStatus =
  ## Pays for the precincts that `packetMemory` looks at, of all resolutions: small ones take
  ## longer than all else that is asked of a tile.
  var seen = 0'i64
  for tc in components:
    for r in 0 .. int(tc.style.coding.levels):
      var precincts: PrecinctGrid
      # More of them than can be counted are for `packetMemory` to refuse.
      if tc.precinctGrid(r, precincts) == j2Ok:
        seen += min(precincts.size.count, PrecinctsSeen)
  result = budget.charge(costWork, seen * PrecinctWork)

proc checkTile(
    canvas: Canvas,
    styles: CodingSet,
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
    result = budget.charge(costWork, SourceWork * int64(channels.sources.len))
  if result == j2Ok:
    result = components.chargePrecincts(budget)
  if result == j2Ok:
    result = refusal(
      canvas.components, channels.sources, components[0].style.transform, feature
    )
  if result == j2Ok:
    result = checkWavelets(components, feature)
  if result == j2Ok:
    result =
      tileMemory(canvas, plan, components, format, channels.sources, bytes, feature)
  for tc in components:
    if result == j2Ok:
      result = checkStyle(tc.style, feature)

func usableParts*(index: PartIndex, tile: int64): int {.raises: [].} =
  ## Counts the tile-parts that are decoded of a tile, from its first one on. Zero when there is
  ## none, and when the settings of the tile were lost: `resolve` would take the main header's for
  ## those of the tile.
  let at = index.find(uint16(tile))
  result = 0
  if at >= 0:
    if not index.tiles[at].stylesLost:
      result = int(index.tiles[at].usable)

iterator touched*(plan: Plan): int64 {.raises: [].} =
  ## The numbers of the tiles that the request touches, in raster order.
  let tiles = plan.tiles
  for y in tiles.indices.y0 ..< tiles.indices.y1:
    for x in tiles.indices.x0 ..< tiles.indices.x1:
      yield y * tiles.stride + x

iterator tilesToJudge(plan: Plan, index: PartIndex, isOnly: bool): int64 =
  ## The tiles of the request that something is decoded of, in raster order. `isOnly` tells that
  ## the picture has one tile. Without that one the main header is judged: that the picture could
  ## not be decoded anyway comes before what is missing.
  for tile in plan.touched:
    if isOnly or index.usableParts(tile) > 0:
      yield tile

proc largestTile(
    canvas: Canvas,
    styles: CodingSet,
    index: PartIndex,
    plan: Plan,
    format: PixelFormat,
    channels: Channels,
    isOnly: bool,
    stop: StopAsked,
    budget: var Budget,
    largest: var int64,
    feature: var J2kFeature,
): J2kStatus =
  ## Judges the tiles up to the first that is refused, and returns the memory of the largest.
  var components = newSeq[TileComponent](canvas.components.len)
  var questions = initQuestions(stop, budget)
  result = j2Ok
  for tile in plan.tilesToJudge(index, isOnly):
    # None is due before the first tile, nor asked after the last.
    result = questions.askWhenDue(budget)
    if result == j2Ok:
      var bytes = 0'i64
      result = checkTile(
        canvas, styles, plan, format, channels, tile, budget, components, bytes, feature
      )
      largest = max(largest, bytes)
    if result != j2Ok:
      return

proc checkComponents(
    canvas: Canvas,
    styles: CodingSet,
    index: PartIndex,
    plan: Plan,
    isOnly: bool,
    stop: StopAsked,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Asks for the components of the same tiles one at a time, which takes no memory, up to the
  ## first that the plan cannot have.
  var questions = initQuestions(stop, budget)
  result = j2Ok
  for tile in plan.tilesToJudge(index, isOnly):
    result = questions.askWhenDue(budget)
    var first = ctNone
    for component in 0 ..< canvas.components.len:
      if result == j2Ok:
        var tc: TileComponent
        result = plan.nextComponent(
          canvas, styles, tile, component, budget, first, tc, feature
        )
      if result != j2Ok:
        return

proc checkTiles*(
    canvas: Canvas,
    styles: CodingSet,
    index: PartIndex,
    plan: Plan,
    format: PixelFormat,
    channels: Channels,
    standing: J2kStatus,
    stop: StopAsked,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Tells from the headers whether the tiles of a request can be decoded within the memory that
  ## `budget` has left. `plan` was made from `canvas`, `index` was read with `styles`, and `format`
  ## was made for the output of the plan and the sources of `channels`, of which only these are
  ## looked at. Nothing is decoded.
  ##
  ## `standing` is what the request or its pixels already have in their way, or `j2Ok`. It is
  ## returned unless a component cannot be had, which is told first: that the file cannot be
  ## decoded matters more than what the caller can change. The same goes for the memory of the
  ## records. Nothing else is asked or counted then, and `format` may be empty.
  ##
  ## A tile without `usableParts` is passed over, as nothing of it is decoded. Only a picture of
  ## one tile is then judged by its main header.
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
  ## - the rows that `emit` works in: those of the tile's pixels, or of the whole output when a
  ##   channel has fewer samples than there are pixels.
  ##
  ## The list in `format` is not in the sum: `pixelFormat` charged it, and it stays charged.
  ## Not in the sum is what grows with the packets, of which the headers say nothing: the list of
  ## the blocks' spans, and the bytes of a block that several packets bring.
  ##
  ## The memory is charged and given back, so that `budget` has as much left as before. The work
  ## stays charged: that of `tileComponent`, and for each tile 4 units for each source and
  ## 40 for each precinct that `packetMemory` looks at.
  ##
  ## `stop` is asked between two tiles, when another `WorkPerQuestion` units are done, and not again
  ## after it said true, which returns `j2Stopped`. A picture of one tile brings no question.
  ##
  ## Returns, for the first tile where one applies:
  ## - what `tileComponents` returns for a component that the plan cannot have, among it
  ##   `j2InvalidRequest` for one with fewer levels than the request skips;
  ## - `j2UnsupportedFeature`, named in `feature`, for what `refusal` of the output refuses, for
  ##   components of two wavelets, and for what the packets, their order and the coding passes
  ##   refuse;
  ## - `j2BadHeader` for a component transform that does not fit the components.
  ##
  ## Returns `j2LimitReached` when the budget lacks the work or the memory, also for a sum beyond
  ## int64, and `j2InvalidRequest` for a canvas without components, for channels without
  ## sources and for a source whose component is not there. A picture of several tiles where a
  ## channel has fewer samples than there are pixels returns `j2UnsupportedFeature` when nothing
  ## else is in the way.
  let held = recordBytes(canvas)
  var count = 0'i64
  if held == 0 or (standing == j2Ok and channels.sources.len == 0):
    result = j2InvalidRequest
  else:
    result = tileCount(canvas, count)
  if result == j2Ok:
    let isOnly = count == 1
    var inTheWay = standing
    if inTheWay == j2Ok:
      inTheWay = budget.charge(costMemory, held)
    if inTheWay == j2Ok:
      var largest = 0'i64
      result = largestTile(
        canvas, styles, index, plan, format, channels, isOnly, stop, budget, largest,
        feature,
      )
      if result == j2Ok:
        result = budget.charge(costMemory, largest)
        if result == j2Ok:
          discard budget.releaseMemory(largest) # Charged just above.
      discard budget.releaseMemory(held)
      if result == j2Ok and not isOnly:
        if canvas.components.isSpaced(channels.sources, plan.pixelSpacing):
          feature = j2fMultipleTiles
          result = j2UnsupportedFeature
    else:
      result =
        checkComponents(canvas, styles, index, plan, isOnly, stop, budget, feature)
      if result == j2Ok:
        result = inTheWay
