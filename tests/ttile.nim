## Checks what `checkTiles` of tile.nim says before a tile is decoded: the memory it counts,
## against what the stages charge for the same tile, and what it refuses. Then `decodeTiles`.
## Without tile.nim the import fails. Seen to fail with each of these taken out of tile.nim alone:
## the planes of all components but the first, the flags of a block, the rows of the output, that
## these hold one byte a sample whatever the depth, or a row for each channel of any widths, that
## an empty window has no row, the charge of the component list, the trial of the sum, either
## release, those refusals of the packet order, the passes and the output, and the check for a
## canvas without components. Also with the tiles added up, and with the last one counted instead of the largest.
## In packetcounts.nim, with the first precinct counted instead of the largest: that of each
## resolution, or that of the tile.
## And with the rows sized for the components in place of the channels' sources, their width taken
## from the first component in place of the output, or channels without sources let in.
## Also with the reset, causal contexts or segmentation symbols refused by the passes, and with the
## bypass or TERMALL let through by the packets.
## `workOfATile` was seen to fail without any one of the charges for a component, for its levels and
## for the precincts, and with the first of them behind `resolve`.
## `sourcesAreCharged` was seen to fail without the charge for the sources, and with it behind
## `refusal`.
## `rowsOfSpacedPictures` was seen to fail with a pixel spacing of 1 for every picture.
## `widerSpacing` was seen to fail with a window that lacks the sample before the region.
## `ownSettings` was seen to fail with the planes of the first component counted for each,
## without the refusal of unlike wavelets, and without the records of the
## planes. `tileToPixels`, which runs `decodeTiles` of decode.nim, was seen to fail with each of these
## taken out: the transform, the fault that a cut tile returns, the checks for a usable part and for
## styles, and any one of the releases but that of the joined bytes, which one layer never needs.
## `channelsOfTheRequest` was seen to fail with the components given to `emit` as they stand, and
## with the first bytes of the file in place of all.
## `wrongSymbol` was seen to fail with a wrong symbol that ended the tile, with the planes above it
## not restored, and with the status not told.
## Those of several tiles were seen to fail with the first tile judged alone, with the rows of the
## whole output counted for each tile, with a tile without a usable part or styles judged, with the
## one tile of a picture passed over, and with several tiles refused beside a spaced channel.
## `tilesWithoutSamples` was seen to fail without the output counted for a picture that has no sample,
## and with it counted for a tile that has none in a picture with some.
## `whatStandsInTheWay` was seen to fail with a fault of the request told before the components are
## asked, and with it not told.
## `onlyWhatFitsIsKept` was seen to fail with any one of what drops a plane, and
## `onlyPlanesAreHeld` with the rows of the output kept.

import std/[assertions, importutils, math, sets]
import
  nimJPEG2000io/[
    budget, channels, coding, grid, jp2, layout, markers, output, packets, parts,
    passes, pixels, segments, synthesis, tables, tile, types,
  ]
import nimJPEG2000io/decode {.all.} # `start` and `goOn`, which show in no result.
from nimJPEG2000io/output {.all.} import emitAccepted
from nimJPEG2000io/parts {.all.} import addTile
from nimJPEG2000io/tile {.all.} import addRows, checkStyle
import refpics
from packetstreams import limitsOf

const Ample = 1'i64 shl 40

type Picture = object ## A file read as far as its tile-parts, and a request planned.
  data: seq[byte]
  canvas: Canvas
  styles: CodingSet
  index: PartIndex
  plan: Plan
  channels: Channels
  format: PixelFormat

proc budgetOf(memory = Ample, work = Ample): Budget =
  doAssert initBudget(memory, work, Ample, result) == j2Ok

proc freeMemory(budget: Budget): int64 =
  ## The largest charge the budget still takes.
  for shift in countdown(40, 0):
    var probe = budget
    if probe.charge(costMemory, result + (1'i64 shl shift)) == j2Ok:
      result += 1'i64 shl shift

func direct(components: openArray[Component], c: int): ChannelSource =
  ## Component `c` as it stands.
  ChannelSource(
    component: c,
    column: NoColumn,
    depth: components[c].precision,
    signed: components[c].signed,
  )

proc layOutChannels(picture: var Picture) =
  var budget = budgetOf()
  doAssert pixelFormat(
    picture.plan.output, picture.canvas.components, picture.channels.sources,
    picture.plan.pixelSpacing, budget, picture.format,
  ) == j2Ok

proc planned(picture: var Picture, options: J2kOptions) =
  doAssert plan(picture.canvas, options, limitsOf(options), picture.plan) == j2Ok
  picture.channels = Channels()
  for c in 0 ..< picture.canvas.components.len:
    picture.channels.sources.add direct(picture.canvas.components, c)
  picture.layOutChannels

proc opened(file: string, options = J2kOptions()): Picture =
  var
    budget = budgetOf()
    wrapper: Wrapper
    header: MainHeader
  result = Picture(data: reference(file, 0).fileBytes)
  doAssert unwrap(result.data, budget, wrapper) == j2Ok
  doAssert readMainHeader(
    result.data, wrapper.codestream, budget, result.canvas, result.styles, header
  ) == j2Ok
  doAssert readParts(
    result.data, wrapper.codestream, result.canvas, header, budget, result.styles,
    result.index,
  ) == j2Ok
  result.planned(options)

proc check(
    picture: Picture, budget: var Budget, standing = j2Ok
): tuple[status: J2kStatus, feature: J2kFeature] =
  result.status = checkTiles(
    picture.canvas, picture.styles, picture.index, picture.plan, picture.format,
    picture.channels, standing, nil, budget, result.feature,
  )

proc check(picture: Picture): tuple[status: J2kStatus, feature: J2kFeature] =
  var budget = budgetOf()
  picture.check(budget)

func isAccepted(got: tuple[status: J2kStatus, feature: J2kFeature]): bool =
  got.status == j2Ok

proc counted(picture: Picture): int64 =
  ## The least memory that is enough, of a picture whose tiles are accepted.
  var short = 0'i64 # Not enough.
  result = Ample
  while result - short > 1:
    let middle = short + (result - short) div 2
    var budget = budgetOf(memory = middle)
    let got = picture.check(budget)
    if got.isAccepted:
      result = middle
    else:
      doAssert got.status == j2LimitReached, "only the memory is short here"
      short = middle
    doAssert budget.freeMemory == middle, "memory stays charged"

proc components(picture: Picture, tile = 0'i64): seq[TileComponent] =
  var
    budget = budgetOf()
    feature: J2kFeature
  for c in 0 ..< picture.canvas.components.len:
    var tc: TileComponent
    doAssert picture.plan.tileComponent(
      picture.canvas, picture.styles, tile, c, budget, tc, feature
    ) == j2Ok
    result.add tc

proc held[T: Sample](picture: Picture, sample: typedesc[T]): int64 =
  ## What the stages have charged when the pixels of the picture's one tile are written, with
  ## nothing given back before. Without what grows with the packets.
  let components = picture.components
  var
    budget = budgetOf()
    packets: PacketScratch
    blocks: TileBlocks
    flags: BlockScratch
    coeff: Coeff
    joined: BlockBytes
    rows: RowScratch
    planes = newSeq[WaveScratch[T]](components.len)
    dst = newSeq[byte](picture.format.totalBytes)
    past: PacketPlace
    emitted = false
    feature: J2kFeature
  let span = picture.index.parts[0].data
  doAssert readPackets(
    picture.data, [span], components, nil, budget, packets, blocks, past, feature
  ) == j2Ok
  for tile in blocks.list:
    let style = components[tile.component].style
    doAssert join(blocks.spans, tile.spec, style, picture.data, joined, budget) == j2Ok
    doAssert decodeBlock(
      tile.spec, style, picture.data, joined, flags, coeff, budget, feature
    ) == j2Ok
  for c, tc in components:
    let levels = int(tc.style.coding.levels)
    doAssert planes[c].layOut(tc.bounds, levels, tc.resolution, tc.window, budget) ==
      j2Ok
  doAssert rows.emit(
    planes,
    picture.canvas.components,
    picture.channels,
    components[0].style.transform,
    picture.plan.image,
    picture.plan.output,
    picture.plan.pixelSpacing,
    picture.format,
    picture.data,
    budget,
    dst,
    emitted,
    feature,
  ) == j2Ok
  # What grows with the packets: the spans, and the bytes of a block that several bring.
  doAssert blocks.spans.release(budget) == j2Ok
  doAssert joined.release(budget) == j2Ok
  result = Ample - budget.freeMemory
  if blocks.list.len == 0:
    result += CoeffBytes + FlagBytes # Counted for every request.

proc orderTable(picture: Picture): int64 =
  ## The bytes `packetMemory` counts for the packet order.
  var levels = 0'i64
  for tc in picture.components:
    levels = max(levels, tc.style.coding.levels)
  let tables = if picture.components[0].style.packets.layers > 1: 2 else: 1
  8 * tables * picture.canvas.components.len * (levels + 1)

func records(picture: Picture): int64 =
  ## What is kept for each component beside its planes.
  picture.canvas.components.len *
    int64(sizeof(TileComponent) + sizeof(WaveScratch[int64]))

proc sumIsWhatIsHeld() =
  let small = J2kOptions(reduce: 1)
  let part = J2kOptions(region: J2kRect(x: 20, y: 11, width: 9, height: 7))
  # Several columns of the reduced picture, but the one row lies between two of its rows.
  let flat = J2kOptions(reduce: 2, region: J2kRect(x: 20, y: 1, width: 30, height: 1))
  for file in [
    "grey53.jp2", "rgb53.jp2", "rgb53mct.jp2", "grey53level0.jp2", "grey53reset.j2k",
    "grey53causal.j2k", "grey53segsym.j2k",
  ]:
    for options in [J2kOptions(), small, part, flat]:
      if file != "grey53level0.jp2" or options.reduce == 0:
        let picture = opened(file, options)
        doAssert picture.counted ==
          picture.held(int64) + picture.records + picture.orderTable, file
  for file in ["grey97.jp2", "rgb97.jp2", "rgb97mct.jp2"]:
    for options in [J2kOptions(), small, part, flat]:
      let picture = opened(file, options)
      doAssert picture.counted ==
        picture.held(float64) + picture.records + picture.orderTable, file

proc withDepths(picture: Picture, depths: openArray[int64]): Picture =
  ## The same packets under a header with other depths. A negative one is a signed channel.
  result = picture
  for c, depth in depths:
    result.canvas.components[c].precision = abs(depth)
    result.canvas.components[c].signed = depth < 0
  result.planned(J2kOptions())

proc sumOfOtherDepths() =
  ## The rows of the output have the bytes of their samples, and none when the widths differ.
  template expectHeld(picture: Picture, T: typedesc, name: string) =
    doAssert picture.counted == picture.held(T) + picture.records + picture.orderTable,
      name

  for depth in ["u1", "s1", "u12", "s12", "u16", "s16"]:
    for options in [J2kOptions(), J2kOptions(reduce: 1)]:
      opened("grey53" & depth & ".j2k", options).expectHeld(int64, "5/3 " & depth)
      opened("grey97" & depth & ".j2k", options).expectHeld(float64, "9/7 " & depth)
  for depths in [
    [1'i64, 1, 1],
    [-12'i64, -12, -12],
    [16'i64, 16, 16],
    [1'i64, -8, 5], # All in one byte.
    [9'i64, -16, 12], # All in two.
    [8'i64, -12, 5],
    [16'i64, 1, -16],
  ]:
    let name = $depths
    opened("rgb53.jp2").withDepths(depths).expectHeld(int64, name)
    opened("rgb97.jp2").withDepths(depths).expectHeld(float64, name)
    if depths[0] == depths[1] and depths[1] == depths[2]:
      opened("rgb53mct.jp2").withDepths(depths).expectHeld(int64, name)
      opened("rgb97mct.jp2").withDepths(depths).expectHeld(float64, name)
  let bytes = opened("rgb53.jp2")
  doAssert bytes.withDepths([16'i64, 16, 16]).counted - bytes.counted == 3 * 61
  doAssert bytes.counted - bytes.withDepths([8'i64, 12, 8]).counted == 3 * 61

proc handMade(width: int64, tileWidth: int64, levels = 1): Picture =
  ## A picture of tiles in a row, without a file, 64 samples high. Each tile has a usable part.
  result.canvas = Canvas(
    image: Rect(x1: width, y1: 64),
    tileWidth: tileWidth,
    tileHeight: 64,
    components: @[Component(dx: 1, dy: 1, precision: 8)],
  )
  var params =
    CodingParams(levels: levels, blockWidth: 6, blockHeight: 6, wavelet: wave53)
  for r in 0 .. levels:
    params.precincts[r] = Precinct(x: 15, y: 15)
  var quant = Quantisation(kind: quantNone, guardBits: 2, count: 1 + 3 * levels)
  for i in 0 ..< int(quant.count):
    quant.steps[i].exponent = 8
  result.styles.main = CodingHeader(
    hasCod: true,
    cod: Cod(packets: PacketStyle(layers: 1), coding: params),
    hasQuant: true,
    quant: quant,
  )
  for tile in 0 ..< ceilDiv(int(width), int(tileWidth)):
    result.index.addTile TileParts(tile: uint16(tile), count: 1, usable: 1)
  result.planned(J2kOptions())

proc through(picture: Picture, sources: openArray[ChannelSource]): Picture =
  ## The same picture with other channels.
  result = picture
  result.channels.sources = @sources
  result.layOutChannels

func column(component: int, offset, depth: int64): ChannelSource =
  ChannelSource(component: component, column: int(offset), offset: offset, depth: depth)

proc sumOfOtherChannels() =
  ## A palette, a mapping and a component that feeds two channels.
  for (file, transformed) in [("rgb53.jp2", false), ("rgb53mct.jp2", true)]:
    for options in [J2kOptions(), J2kOptions(reduce: 1)]:
      var picture = opened(file, options)
      # Any bytes of the file serve as a palette: 16 entries of two columns, 12 and 8 bits.
      picture.channels.palette =
        Palette(entries: 16, entryBytes: 3, values: Span(offset: 0, len: 48))
      let
        first = direct(picture.canvas.components, 0)
        second = direct(picture.canvas.components, 1)
        third = direct(picture.canvas.components, 2)
        wide = column(1, 0, 12)
        narrow = column(1, 2, 8)
      for sources in [
        @[third, first], # A mapping.
        @[first, first], # One component for two channels.
        @[second, second, second, second, second],
        @[wide], # A palette, and alone.
        @[wide, narrow],
        @[third, wide, narrow, first],
      ]:
        let other = picture.through(sources)
        doAssert other.counted == other.held(int64) + other.records + other.orderTable,
          $transformed & " " & $sources

proc rowsOfTheOutput() =
  ## The rows are as wide as the output, whatever the first component is.
  var picture = handMade(128, 128)
  picture.canvas.components =
    @[Component(dx: 2, dy: 2, precision: 8), Component(dx: 1, dy: 1, precision: 8)]
  picture.planned(J2kOptions())
  let source = direct(picture.canvas.components, 1)
  # `checkTiles` refuses no spacing of a component that feeds no channel.
  let one = picture.through([source]).counted
  doAssert picture.through([source, source]).counted - one == 2 * 128

proc rowsOfSpacedPictures() =
  ## What is counted for the rows is what `emit` takes, for windows that the plan made.
  for file in [
    "rgb53sub2x2.j2k", "rgb53sub2x1.j2k", "rgb53sub1x2.j2k", "rgb53all2x2.j2k",
    "mixed53sub.j2k",
  ]:
    for options in [
      J2kOptions(),
      J2kOptions(reduce: 1),
      J2kOptions(region: J2kRect(x: 3, y: 5, width: 6, height: 4)),
      J2kOptions(region: J2kRect(x: 7, y: 2, width: 1, height: 1)),
      J2kOptions(reduce: 1, region: J2kRect(x: 6, y: 5, width: 9, height: 7)),
    ]:
      let
        picture = opened(file, options)
        components = picture.components
        transform = components[0].style.transform
      var
        planes = newSeq[WaveScratch[int64]](components.len)
        rows: RowScratch
        budget = budgetOf()
        counted = 0'i64
        dst = newSeq[byte](picture.format.totalBytes)
        emitted = false
      for c, tc in components:
        let levels = int(tc.style.coding.levels)
        doAssert planes[c].layOut(tc.bounds, levels, tc.resolution, tc.window, budget) ==
          j2Ok
      doAssert addRows(
        picture.canvas, picture.plan, components, picture.format,
        picture.channels.sources, transform, counted,
      ) == j2Ok
      let before = budget.freeMemory
      doAssert rows.emitAccepted(
        planes, picture.canvas.components, picture.channels, transform,
        picture.plan.image, picture.plan.output, picture.plan.pixelSpacing,
        picture.format, picture.data, budget, dst, emitted,
      ) == j2Ok, file & " " & $picture.plan.output
      doAssert before - budget.freeMemory == counted, file
      doAssert rows.bytes.len + 8 * rows.whole.len == counted, file
      doAssert counted > 0 or picture.plan.output.x0 == picture.plan.output.x1 or
        picture.plan.output.y0 == picture.plan.output.y1, file

proc widerSpacing() =
  ## The planes of a component spaced 2 by 2 hold the samples that the pixels show, also the one
  ## before a region that starts between two of them.
  var picture = handMade(128, 128, levels = 0)
  picture.canvas.components =
    @[Component(dx: 1, dy: 1, precision: 8), Component(dx: 2, dy: 2, precision: 8)]
  proc countedOf(x, y, width: int64): int64 =
    picture.planned(J2kOptions(region: J2kRect(x: x, y: y, width: width, height: 1)))
    # `checkTiles` refuses no spacing of a component that feeds no channel.
    picture.through([direct(picture.canvas.components, 0)]).counted

  let onSample = countedOf(2, 2, 1)
  let between = countedOf(3, 3, 1)
  doAssert between == onSample,
    "One pixel shows one sample: " & $between & ", on a sample " & $onSample
  # Pixels 2 and 3 show one sample, 3 and 4 two. Without levels a plane holds its window alone.
  doAssert countedOf(3, 2, 2) - countedOf(2, 2, 2) == sizeof(int64)

proc hostileSources() =
  ## Channels that no file gives are refused, or ignored where they do not matter here.
  var picture = opened("rgb53mct.jp2")
  let sound = picture.channels.sources
  proc told(sources: seq[ChannelSource]): (J2kStatus, J2kFeature) =
    var other = picture
    other.channels.sources = sources
    var budget = budgetOf()
    result = other.check(budget)
    doAssert budget.freeMemory == Ample, "memory stays charged"

  doAssert told(@[]) == (j2InvalidRequest, j2fUnspecified)
  for component in [-1, 3, high(int), low(int)]:
    for at in [0, 2]:
      var sources = sound
      sources[at].component = component
      doAssert told(sources) == (j2InvalidRequest, j2fUnspecified), $component
  for depth in [17'i64, high(int64)]:
    var sources = sound
    sources[1].depth = depth
    doAssert told(sources) == (j2UnsupportedFeature, j2fSampleDepth), $depth
  # Depths below 1 are for `pixelFormat` to refuse, and palette columns for `emit`.
  for depth in [0'i64, low(int64)]:
    var sources = sound
    sources[1].depth = depth
    sources[2].column = high(int)
    sources[2].offset = high(int64)
    doAssert told(sources)[0] == j2Ok, $depth

proc largestTileCounts() =
  # The tiles are as wide as two blocks, so that all of one size have as many blocks. The rows of
  # the output are those of the tile.
  let whole = handMade(128, 128).counted
  doAssert handMade(320, 128).counted == whole, "tiles are not added up"
  # The image starts in the middle of the first tile, which is then the smaller one.
  var late = handMade(256, 128)
  late.canvas.image.x0 = 64
  late.planned(J2kOptions())
  doAssert late.counted == whole, "the second tile is the larger one"
  # Only the tiles of the request count.
  var last = handMade(320, 128)
  last.planned(J2kOptions(region: J2kRect(x: 256, width: 64, height: 64)))
  doAssert last.counted < whole

proc withOwn(picture: Picture, tile: int, own: CodingHeader): Picture =
  result = picture
  result.styles.tiles = @[TileCoding(id: uint16(tile), header: own)]

proc rowsOfTheTile() =
  ## The rows are as wide as the pixels that `emit` writes at once: those of the tile, also when a
  ## channel has fewer samples.
  proc rows(picture: Picture): int64 =
    picture.through(@[picture.channels.sources[0], picture.channels.sources[0]]).counted -
      picture.counted

  doAssert handMade(320, 128).rows == 2 * 128
  var spaced = handMade(320, 128)
  spaced.canvas.components.add Component(dx: 2, dy: 2, precision: 8)
  spaced.planned(J2kOptions())
  let second = direct(spaced.canvas.components, 1)
  # A row of the pixels of both channels, and one of stored values.
  doAssert spaced.counted - spaced.through([direct(spaced.canvas.components, 0)]).counted ==
    2 * 128 + 64
  doAssert spaced.through([second]).counted -
    spaced.through([direct(spaced.canvas.components, 0)]).counted == 128 + 64

proc everyTileIsAsked() =
  ## The settings of its own that one tile among four has, wherever it lies.
  let
    row = handMade(512, 128)
    main = row.styles.main
    plain = row.counted
  for tile in 0 .. 3:
    let name = "tile " & $tile
    var deeper = handMade(128, 128, levels = 3).styles.main
    doAssert row.withOwn(tile, deeper).counted > plain, name & " with more levels"
    var small = main
    for r in 0 .. 1:
      small.cod.coding.precincts[r] = Precinct(x: 4, y: 4)
    small.cod.packets.layers = 2 # The states of all precincts are kept.
    doAssert row.withOwn(tile, small).counted > plain, name & " with small precincts"
    var bypass = main
    bypass.cod.coding.blockFlags = {flagBypass}
    doAssert row.withOwn(tile, bypass).check == (j2UnsupportedFeature, j2fBypass), name
    # With no levels, it cannot be had at half the size.
    var flat = row.withOwn(tile, handMade(128, 128, levels = 0).styles.main)
    doAssert flat.check.isAccepted, name
    flat.planned(J2kOptions(reduce: 1))
    doAssert flat.check.status == j2InvalidRequest, name & " with fewer levels"
    # Tiles 1 and 2 hold the region.
    flat.planned(J2kOptions(reduce: 1, region: J2kRect(x: 130, width: 200, height: 9)))
    doAssert (flat.check.status == j2InvalidRequest) == (tile in 1 .. 2), name

proc tilesWithoutParts() =
  ## Nothing is decoded of a tile without a usable part or without its settings, so nothing of it
  ## is in the way. Without its one tile a picture is judged by the main header.
  proc change(picture: var Picture, tile, kind: int) =
    case kind
    of 0:
      picture.index.tiles[tile].usable = 0
    of 1:
      picture.index.tiles[tile].stylesLost = true
    else:
      let kept = picture.index.tiles
      picture.index = PartIndex()
      for own in kept:
        if int(own.tile) != tile:
          picture.index.addTile(TileParts(tile: own.tile, count: 1, usable: own.usable))

  for kind in 0 .. 2:
    for tile in 0 .. 2:
      var deeper = handMade(320, 128)
      deeper = deeper.withOwn(tile, handMade(128, 128, levels = 0).styles.main)
      deeper.planned(J2kOptions(reduce: 1))
      doAssert deeper.check.status == j2InvalidRequest
      deeper.change(tile, kind)
      doAssert deeper.check.isAccepted, "tile " & $tile & ", way " & $kind
    var only = handMade(128, 128)
    let counted = only.counted
    only.change(0, kind)
    doAssert only.counted == counted
    only.styles.main.cod.packets.progression = progRlcp
    doAssert only.check == (j2UnsupportedFeature, j2fRlcp), "way " & $kind

proc spacedTiles() =
  ## Several tiles are accepted beside a channel of fewer samples than pixels too, and the rows of
  ## the largest are counted, not those of the output.
  var row = handMade(320, 128)
  doAssert row.check == (j2Ok, j2fUnspecified)
  # No channel needs the spaced component.
  row.canvas.components.add Component(dx: 2, dy: 2, precision: 8)
  row.planned(J2kOptions())
  doAssert row.through([direct(row.canvas.components, 0)]).check ==
    (j2Ok, j2fUnspecified)
  doAssert row.check == (j2Ok, j2fUnspecified)
  proc rowsOf(tile: int64): int64 =
    var picture = row
    let own = picture.components(tile)
    doAssert addRows(
      picture.canvas, picture.plan, own, picture.format, picture.channels.sources,
      ctNone, result,
    ) == j2Ok

  # A row of pixels for each channel, and one of the samples before they are repeated.
  doAssert [rowsOf(0), rowsOf(1), rowsOf(2)] ==
    [2'i64 * 128 + 64, 2 * 128 + 64, 2 * 64 + 32]
  var short = budgetOf(memory = row.counted - 1)
  doAssert row.check(short).status == j2LimitReached
  # Pixels 127 and 128 lie on two tiles.
  row.planned(J2kOptions(region: J2kRect(x: 127, width: 2, height: 9)))
  doAssert row.check == (j2Ok, j2fUnspecified)
  doAssert [rowsOf(0), rowsOf(1)] == [2'i64 + 1, 2 + 1]
  row.styles.main.cod.packets.progression = progRlcp
  doAssert row.check == (j2UnsupportedFeature, j2fRlcp)

proc tilesWithoutSamples() =
  ## Column 1 has no multiple of 2 or of 3. In a picture of that column alone all of the output is
  ## counted for each of the four tiles, as the first one writes its zeros. With column 2, whose
  ## samples lie in tiles of their own, those of column 1 write nothing.
  var picture = handMade(3, 1, levels = 0)
  picture.canvas.tileHeight = 16
  picture.canvas.components =
    @[Component(dx: 2, dy: 2, precision: 8), Component(dx: 3, dy: 3, precision: 8)]
  proc rowsOf(tile: int64): int64 =
    let own = picture.components(tile)
    doAssert addRows(
      picture.canvas, picture.plan, own, picture.format, picture.channels.sources,
      ctNone, result,
    ) == j2Ok

  picture.canvas.image = Rect(x0: 1, x1: 2, y1: 64)
  picture.canvas.tileX = 1
  picture.planned(J2kOptions())
  for tile in 0'i64 .. 3:
    doAssert rowsOf(tile) == 2 + 1, $tile
  picture.canvas.image.x1 = 3
  picture.planned(J2kOptions())
  for row in 0'i64 .. 3:
    doAssert rowsOf(2 * row) == 0, $row
    # Pixels 1 and 2, for two channels, and the samples before they are repeated.
    doAssert rowsOf(2 * row + 1) == 2 * 2 + 2, $row

proc workIsLimited() =
  let picture = opened("rgb53.jp2")
  var none = budgetOf(work = 0)
  doAssert picture.check(none).status == j2LimitReached
  doAssert none.freeMemory == Ample, "memory stays charged"

proc leastWork(picture: Picture): int64 =
  ## The least work that is enough, of a picture whose tiles are accepted.
  var short = 0'i64 # Not enough.
  result = 1'i64 shl 30
  while result - short > 1:
    let middle = short + (result - short) div 2
    var budget = budgetOf(work = middle)
    if picture.check(budget).status == j2LimitReached:
      short = middle
    else:
      result = middle

proc workOfATile() =
  ## A component of a tile costs 200 units and 25 a level, beside the 1 + 3 a level that `resolve`
  ## charges for its steps, 40 for each precinct that is looked at, and 4 for its channel.
  func expected(levels, precincts: int64): int64 =
    200 + 25 * levels + (1 + 3 * levels) + 40 * precincts + 4

  for levels in [0, 1, 5, 32]:
    let one = handMade(128, 128, levels)
    doAssert one.leastWork == expected(levels, levels + 1), $levels
    if levels <= 5:
      # With more, the tiles behind the first have no sample in the lowest ones.
      doAssert handMade(5 * 128, 128, levels).leastWork == 5 * one.leastWork, $levels
    var two = one
    two.canvas.components.add two.canvas.components[0]
    two.planned(J2kOptions())
    doAssert two.leastWork == 2 * one.leastWork, $levels
  # 128 by 64 samples: 8 by 4 precincts of 16 by 16 in resolution 1, 4 by 2 in resolution 0.
  var small = handMade(128, 128)
  for r in 0 .. 1:
    small.styles.main.cod.coding.precincts[r] = Precinct(x: 4, y: 4)
  doAssert small.leastWork == expected(1, 9 + 8)
  # The first 200 are paid before the settings are looked at, which are missing here.
  var none = handMade(128, 128)
  none.styles = CodingSet()
  var short = budgetOf(work = 199)
  doAssert none.check(short).status == j2LimitReached
  var enough = budgetOf(work = 200)
  doAssert none.check(enough).status == j2BadHeader

proc sourcesAreCharged() =
  ## Four units for each source, before any is looked at.
  func many(count: int): seq[ChannelSource] =
    for _ in 0 ..< count:
      result.add ChannelSource(column: NoColumn, depth: 8)

  let picture = opened("grey53.jp2")
  let one = picture.leastWork
  doAssert picture.through(many(300)).leastWork - one == 4 * 299
  var absent = picture.through(many(300))
  absent.channels.sources[0].component = 7
  var budget = budgetOf(work = one + 4 * 299 - 1)
  doAssert absent.check(budget).status == j2LimitReached,
    "looked at before it was paid for"
  doAssert absent.check.status == j2InvalidRequest

proc whatStandsInTheWay() =
  ## A fault of the request or its pixels is told, but after a component that cannot be had, of any
  ## tile. The same goes for the memory of the records, and neither takes any.
  proc told(picture: Picture, memory: int64, standing = j2Ok): J2kStatus =
    var budget = budgetOf(memory = memory)
    result = picture.check(budget, standing).status
    doAssert budget.freeMemory == memory, "memory stays charged"

  let plain = handMade(320, 128)
  doAssert plain.told(0, j2InvalidRequest) == j2InvalidRequest
  doAssert plain.told(0) == j2LimitReached
  var other = plain.styles.main
  other.changes = @[OrderChange()]
  for tile in 0 .. 2:
    let changed = plain.withOwn(tile, other)
    doAssert changed.told(0, j2InvalidRequest) == j2UnsupportedFeature, $tile
    doAssert changed.told(0) == j2UnsupportedFeature, $tile
    var absent = changed
    absent.index.tiles[tile].usable = 0
    doAssert absent.told(0) == j2LimitReached, $tile

template coding(picture: Picture): untyped =
  picture.styles.main.cod.coding

template packets(picture: Picture): untyped =
  picture.styles.main.cod.packets

template expectRefusal(name: J2kFeature, change: untyped) =
  ## Expects `name` for a picture that is decodable but for what `change` does to `picture`.
  block:
    var picture {.inject.} = handMade(100, 100)
    doAssert picture.check == (j2Ok, j2fUnspecified)
    change
    let got = picture.check
    doAssert got == (j2UnsupportedFeature, name), $got & " instead of " & $name

proc stylesAreAsked() =
  ## The packet order first, then the coding passes. `packetMemory` refuses another block coder
  ## before `checkTiles` comes to them, so they are asked here. Seen to fail with either question
  ## taken out of `checkStyle`, and with the two swapped.
  let ht = CodingParams(blockCoder: blockHt)
  var feature: J2kFeature
  doAssert checkStyle(Style(coding: ht), feature) == j2UnsupportedFeature
  doAssert feature == j2fHighThroughput
  let both = Style(packets: PacketStyle(progression: progRlcp), coding: ht)
  doAssert checkStyle(both, feature) == j2UnsupportedFeature
  doAssert feature == j2fRlcp

proc blockStyles() =
  ## All 64 values of the style byte. Only the bypass and TERMALL can give a block several lengths
  ## in a packet, and they are refused also beside others. The passes read every style.
  for bits in 0 ..< 64:
    var flags: set[BlockFlag] = {}
    for flag in BlockFlag:
      if (bits shr ord(flag) and 1) == 1:
        flags.incl flag
    let expected =
      if flagBypass in flags:
        (status: j2UnsupportedFeature, feature: j2fBypass)
      elif flagTerminateAll in flags:
        (status: j2UnsupportedFeature, feature: j2fTermAll)
      else:
        (status: j2Ok, feature: j2fUnspecified)
    var picture = handMade(100, 100)
    picture.coding.blockFlags = flags
    let got = picture.check
    doAssert got == expected, $got & " for " & $flags

proc precinctMemory(picture: Picture, length: int64): int64 =
  ## The bytes of precinct storage that `readPackets` holds after `length` bytes of the tile.
  let components = picture.components
  var
    budget = budgetOf()
    packets: PacketScratch
    blocks: TileBlocks
    past: PacketPlace
    feature: J2kFeature
  let
    span = Span(offset: picture.index.parts[0].data.offset, len: length)
    status = readPackets(
      picture.data, [span], components, nil, budget, packets, blocks, past, feature
    )
  doAssert status in {j2Ok, j2CutData}, $status
  let before = budget.freeMemory
  doAssert packets.release(budget) == j2Ok
  result = budget.freeMemory - before

proc sumHasTheLargestPrecinct[T: Sample](
    picture: Picture, sample: typedesc[T], name: string
) =
  ## `held` ends with the storage of the last precinct. A decode also has to have room for the
  ## largest one, which is found by ending the data after each of its bytes.
  let length = picture.index.parts[0].data.len
  var largest = 0'i64
  for cut in 0 .. length:
    largest = max(largest, picture.precinctMemory(cut))
  let held = picture.held(T) - picture.precinctMemory(length) + largest
  doAssert picture.counted == held + picture.records + picture.orderTable, name

proc bandBits(columns, rows: int): string =
  ## The header bits of a band whose blocks are all included, each with one pass, no zero
  ## bit-plane and no byte (T.800 B.10.4 to B.10.7). Every node of both tag trees is 0, so a
  ## block takes a 1 for each node above it that no block before it has told.
  var told: HashSet[(int, int, int)]
  for y in 0 ..< rows:
    for x in 0 ..< columns:
      var
        ones = ""
        level = 0
        above = true
      while above:
        if not told.containsOrIncl((level, x shr level, y shr level)):
          ones.add '1'
        above = (columns - 1) shr level > 0 or (rows - 1) shr level > 0
        inc level
      result.add ones & ones & "00000"

proc packetBytes(bits: string): seq[byte] =
  ## A packet header: after a byte FF the next one takes seven bits (T.800 B.10.1).
  var i = 0
  while i < bits.len:
    let room = if result.len > 0 and result[^1] == 0xFF: 7 else: 8
    var value = 0
    for _ in 1 .. room:
      value = value shl 1 or ord(i < bits.len and bits[i] == '1')
      inc i
    result.add byte(value)
  if result.len > 0 and result[^1] == 0xFF:
    result.add 0

proc severalPrecincts(options: J2kOptions): Picture =
  ## 80 by 64 samples from 48, 0, in two precincts at each of three resolutions, with blocks of
  ## 8 by 8. The precincts grow with the resolution, and the first of each is the smaller one.
  result = handMade(128, 128, levels = 2)
  result.canvas.image.x0 = 48
  result.coding.blockWidth = 3
  result.coding.blockHeight = 3
  for r, side in [4, 5, 6]:
    result.coding.precincts[r] = Precinct(x: uint8(side), y: uint8(side))
  # For each resolution its bands, the columns of its two precincts and their rows.
  for (bands, columns, rows) in [(1, [1, 2], 2), (3, [1, 2], 2), (3, [1, 4], 4)]:
    for across in columns:
      var bits = "1"
      for _ in 1 .. bands:
        bits.add bandBits(across, rows)
      result.data.add packetBytes(bits)
  result.index.parts = @[Part(data: Span(len: result.data.len))]
  result.planned(options)

proc sumOfSeveralPrecincts() =
  let
    small = J2kOptions(reduce: 1)
    smallest = J2kOptions(reduce: 2)
    part = J2kOptions(region: J2kRect(x: 20, y: 11, width: 9, height: 7))
    # No row of the reduced picture lies in it.
    flat = J2kOptions(reduce: 2, region: J2kRect(x: 20, y: 2, width: 30, height: 1))
  for options in [J2kOptions(), small, smallest, part, flat]:
    for file in ["grey53prec.j2k", "grey53prectiny.j2k"]:
      opened(file, options).sumHasTheLargestPrecinct(int64, file)
    severalPrecincts(options).sumHasTheLargestPrecinct(int64, "by hand")

proc sumOfSeveralLayers() =
  # The states of all precincts are alive to the last packet, also those of the resolutions
  # that a smaller size leaves out.
  let
    small = J2kOptions(reduce: 1)
    part = J2kOptions(region: J2kRect(x: 20, y: 11, width: 9, height: 7))
  for options in [J2kOptions(), small, part]:
    for file in ["rgb53layers.jp2", "rgb97layers.jp2"]:
      let
        picture = opened(file, options)
        own = picture.records
        held =
          if file == "rgb53layers.jp2":
            picture.held(int64)
          else:
            picture.held(float64)
      doAssert picture.packets.layers == 3
      doAssert picture.counted == held + own + picture.orderTable, file

proc refusals() =
  for (order, name) in {
    progRlcp: j2fRlcp, progRpcl: j2fRpcl, progPcrl: j2fPcrl, progCprl: j2fCprl
  }:
    expectRefusal(name):
      picture.packets.progression = order
  expectRefusal(j2fSop):
    picture.packets.sop = true
  # The output is asked before the packets.
  expectRefusal(j2fPart2AnnexJ):
    picture.packets.sop = true
    picture.packets.transform = ctPart2
  # Several precincts in a resolution are read.
  var precincts = handMade(100, 100)
  precincts.coding.precincts[1] = Precinct(x: 5, y: 5)
  doAssert precincts.check == (j2Ok, j2fUnspecified)
  # And several layers.
  var layers = handMade(100, 100)
  layers.packets.layers = 2
  doAssert layers.check == (j2Ok, j2fUnspecified)

proc badTransform() =
  var picture = handMade(100, 100)
  picture.styles.main.cod.packets.transform = ctPart1
  doAssert picture.check.status == j2BadHeader, "one component cannot be transformed"
  picture.canvas.components = @[]
  doAssert picture.check.status == j2InvalidRequest

proc withSecond(levels: int, change: proc(coding: var CodingParams)): Picture =
  ## Two components, the second with levels and settings of its own. The first has one level and
  ## blocks of 64 by 64.
  result = handMade(100, 100)
  result.canvas.components.add result.canvas.components[0]
  var other = handMade(100, 100, levels).styles.main
  change(other.cod.coding)
  if other.cod.coding.wavelet == wave97:
    other.quant.kind = quantExpounded
  result.styles.main.codings = @[ComponentCoding(id: 1, coding: other.cod.coding)]
  result.styles.main.quants = @[ComponentQuant(id: 1, quant: other.quant)]
  # Every block is in its packet, or the storage of a precinct would not be built whole.
  let codings = [result.styles.main.cod.coding, other.cod.coding]
  for r in 0 .. max(1, levels):
    for coding in codings:
      if r <= int(coding.levels):
        # Here the bands of a resolution have as many blocks as the lowest of them would.
        let
          scale = 1 shl (int(coding.levels) - max(r - 1, 0))
          columns = ceilDiv(ceilDiv(100, scale), 1 shl int(coding.blockWidth))
          rows = ceilDiv(ceilDiv(64, scale), 1 shl int(coding.blockHeight))
        var bits = "1"
        for _ in 1 .. (if r == 0: 1 else: 3):
          bits.add bandBits(columns, rows)
        result.data.add packetBytes(bits)
  result.index.parts = @[Part(data: Span(len: result.data.len))]
  result.planned(J2kOptions())

proc ownSettings() =
  ## A component is counted and asked by its own settings, not by those of the first.
  let small = withSecond(
    3,
    proc(coding: var CodingParams) =
      coding.blockWidth = 4
      coding.blockHeight = 3,
  )
  doAssert small.check == (j2Ok, j2fUnspecified)
  doAssert small.counted == small.held(int64) + small.records + small.orderTable
  let bypass = withSecond(
    1,
    proc(coding: var CodingParams) =
      coding.blockFlags = {flagBypass},
  )
  doAssert bypass.check == (j2UnsupportedFeature, j2fBypass)
  let unlike = withSecond(
    1,
    proc(coding: var CodingParams) =
      coding.wavelet = wave97,
  )
  doAssert unlike.check == (j2UnsupportedFeature, j2fCoc)
  doAssert TileUnsupportedFeatures == {j2fCoc}

proc decoded(
    picture: Picture,
    work: var Workspace,
    budget: var Budget,
    dst: var seq[byte],
    emitted: var bool,
): J2kStatus =
  var feature: J2kFeature
  dst = newSeq[byte](picture.format.totalBytes)
  result = work.decodeTiles(
    picture.data, picture.canvas, picture.styles, picture.index, picture.plan,
    picture.format, picture.channels, nil, budget, dst, emitted, feature,
  )

proc tileToPixels() =
  ## One workspace for all, and nothing stays charged after any of them.
  var
    work: Workspace
    dst: seq[byte]
    emitted: bool
  for file in ["rgb53mct.jp2", "rgb97mct.jp2", "grey53.jp2", "rgb97.jp2", "rgb53.jp2"]:
    for reduction in 0 .. 1:
      var budget = budgetOf()
      let picture = opened(file, J2kOptions(reduce: reduction))
      doAssert picture.decoded(work, budget, dst, emitted) == j2Ok and emitted, file
      let verdict = sameSamples(dst, reference(file, reduction))
      doAssert verdict.same, verdict.why
      doAssert budget.freeMemory == Ample, "memory stays charged"
  # Half of the packets are gone.
  var picture = opened("rgb53.jp2")
  picture.index.parts[0].data.len = picture.index.parts[0].data.len div 2
  var budget = budgetOf()
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and emitted
  doAssert not sameSamples(dst, reference("rgb53.jp2", 0)).same
  # No part of the tile is there, or none that can be read.
  picture.index.tiles[0].stylesLost = true
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and not emitted
  picture.index.tiles[0].stylesLost = false
  picture.index.tiles[0].usable = 0
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and not emitted
  picture.index = PartIndex()
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and not emitted
  for value in dst:
    doAssert value == 0, "written without a tile"

proc channelsOfTheRequest() =
  ## The channels are those that are asked for, and a palette is read from the file's bytes.
  var
    work: Workspace
    budget = budgetOf()
    plain, dst: seq[byte]
    emitted: bool
  let colours = opened("rgb53.jp2")
  template source(c: int): ChannelSource =
    direct(colours.canvas.components, c)

  doAssert colours.decoded(work, budget, plain, emitted) == j2Ok
  doAssert colours.through([source(2), source(0)]).decoded(work, budget, dst, emitted) ==
    j2Ok
  for i in 0 ..< dst.len div 2:
    doAssert dst[2 * i] == plain[3 * i + 2] and dst[2 * i + 1] == plain[3 * i]
  # Behind the file, an entry for each value: that value inverted.
  var grey = opened("grey53.jp2")
  doAssert grey.decoded(work, budget, plain, emitted) == j2Ok
  grey.channels.palette =
    Palette(entries: 256, entryBytes: 1, values: Span(offset: grey.data.len, len: 256))
  for value in countdown(255, 0):
    grey.data.add byte(value)
  let inverted = grey.through([column(0, 0, 8)])
  doAssert inverted.decoded(work, budget, dst, emitted) == j2Ok
  for i, value in dst:
    doAssert value == 255 - plain[i]
  doAssert budget.freeMemory == Ample, "memory stays charged"

proc fromPackets(picture: Picture, passes: int): seq[byte] =
  ## The pixels when the block at 10 in the list has only so many of its passes.
  privateAccess(Workspace)
  var
    work: Workspace
    budget = budgetOf()
    past: PacketPlace
    emitted = false
    fault = j2Ok
    feature: J2kFeature
  result = newSeq[byte](picture.format.totalBytes)
  doAssert work.start(picture.canvas, picture.styles, picture.plan, 0, budget, feature) ==
    j2Ok
  let span = picture.index.parts[0].data
  doAssert readPackets(
    picture.data,
    [span],
    work.components,
    nil,
    budget,
    work.packets,
    work.blocks,
    past,
    feature,
  ) == j2Ok
  work.blocks.list[10].spec.passes = typeof(BlockSpec().passes)(passes)
  doAssert work.write(
    int64, picture.data, picture.canvas, picture.plan, picture.format, picture.channels,
    nil, budget, result, emitted, fault, feature,
  ) == j2Ok
  doAssert fault == j2Ok

func squaredError(a, b: openArray[byte]): int =
  result = 0
  for i in 0 ..< a.len:
    result += (int(a[i]) - int(b[i])) * (int(a[i]) - int(b[i]))

proc wrongSymbol() =
  ## A block with a wrong segmentation symbol keeps the planes above it: 22 of its 34 passes,
  ## with this byte of its bytes changed. All other blocks are as they were.
  let sound = opened("grey53segsym.j2k")
  var damaged = sound
  damaged.data[868] = damaged.data[868] xor 0x55
  var
    work: Workspace
    budget = budgetOf()
    whole, dst: seq[byte]
    emitted: bool
  doAssert sound.decoded(work, budget, whole, emitted) == j2Ok
  doAssert sound.fromPackets(34) == whole
  doAssert damaged.decoded(work, budget, dst, emitted) == j2DamagedData and emitted
  doAssert dst == sound.fromPackets(22)
  doAssert squaredError(dst, whole) * 2 < squaredError(sound.fromPackets(0), whole)
  doAssert budget.freeMemory == Ample, "memory stays charged"
  # Packets that end early are told first.
  damaged.index.parts[0].data.len -= 30
  doAssert damaged.decoded(work, budget, dst, emitted) == j2CutData and emitted

proc faultsAndEnds() =
  ## No picture has two faults that the driver can tell apart, so the rule is asked itself.
  var fault = j2Ok
  doAssert fault.goOn(j2Ok) == j2Ok and fault == j2Ok
  doAssert fault.goOn(j2BadPacket) == j2Ok and fault == j2BadPacket
  doAssert fault.goOn(j2DamagedData) == j2Ok and fault == j2BadPacket, "the first stays"
  for status in [j2LimitReached, j2Stopped, j2InvalidRequest]:
    doAssert fault.goOn(status) == status and fault == j2BadPacket

proc onlyWhatFitsIsKept() =
  ## The planes of the picture before are gone before the next one charges anything.
  privateAccess(Workspace)
  let whole = opened("rgb53.jp2")
  var
    work: Workspace
    budget = budgetOf()
    dst: seq[byte]
    emitted: bool
    feature: J2kFeature

  proc start(work: var Workspace, picture: Picture) =
    doAssert work.start(
      picture.canvas, picture.styles, picture.plan, 0, budget, feature
    ) == j2Ok

  proc samples(work: Workspace): seq[int] =
    for plane in work.whole:
      result.add plane.samples.len
    for plane in work.real:
      result.add plane.samples.len

  doAssert whole.decoded(work, budget, dst, emitted) == j2Ok
  let kept = work.samples
  doAssert kept.len == 3 and min(kept) > 61 * 43
  work.start(whole)
  doAssert work.samples == kept
  work.start(opened("rgb53.jp2", J2kOptions(reduce: 1)))
  doAssert work.samples == @[0, 0, 0]
  doAssert whole.decoded(work, budget, dst, emitted) == j2Ok
  work.start(opened("grey53.jp2"))
  doAssert work.samples == @[0], "a plane of a component that is gone"
  doAssert whole.decoded(work, budget, dst, emitted) == j2Ok
  work.start(opened("rgb97.jp2"))
  doAssert work.samples == @[0, 0, 0], "planes of the other wavelet"
  doAssert opened("rgb97.jp2").decoded(work, budget, dst, emitted) == j2Ok
  work.start(whole)
  doAssert work.samples == @[0, 0, 0], "planes of the other wavelet"

proc onlyPlanesAreHeld() =
  ## What a workspace holds beside its planes after a tile is no memory at all, also where the
  ## rows of the output are as wide as the picture and the tile was cut.
  privateAccess(Workspace)
  let whole = opened("rgb53mct.jp2")
  var cut = whole
  cut.index.parts[0].data.len = cut.index.parts[0].data.len div 2
  var
    dst = newSeq[byte](whole.format.totalBytes)
    emitted: bool
    budget = budgetOf()
    feature: J2kFeature

  proc run(work: var Workspace, picture: Picture) =
    discard work.decodeTiles(
      picture.data, picture.canvas, picture.styles, picture.index, picture.plan,
      picture.format, picture.channels, nil, budget, dst, emitted, feature,
    )
    doAssert emitted

  for picture in [whole, cut]:
    let before = getOccupiedMem()
    var work: Workspace
    work.run(picture)
    when not defined(useMalloc): # That counts nothing.
      doAssert getOccupiedMem() > before + 3 * 61 * 43 * sizeof(int64)
    work.whole = @[]
    doAssert getOccupiedMem() == before,
      $(getOccupiedMem() - before) & " bytes beside the planes"

proc main*() =
  sumIsWhatIsHeld()
  sumOfOtherDepths()
  sumOfSeveralPrecincts()
  sumOfSeveralLayers()
  sumOfOtherChannels()
  rowsOfTheOutput()
  rowsOfSpacedPictures()
  widerSpacing()
  hostileSources()
  largestTileCounts()
  rowsOfTheTile()
  everyTileIsAsked()
  tilesWithoutParts()
  spacedTiles()
  tilesWithoutSamples()
  workIsLimited()
  workOfATile()
  whatStandsInTheWay()
  sourcesAreCharged()
  stylesAreAsked()
  blockStyles()
  refusals()
  badTransform()
  ownSettings()
  tileToPixels()
  channelsOfTheRequest()
  wrongSymbol()
  faultsAndEnds()
  onlyWhatFitsIsKept()
  onlyPlanesAreHeld()

when isMainModule:
  main()
