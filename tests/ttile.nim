## Checks what `checkTiles` of tile.nim says before a tile is decoded: the memory it counts,
## against what the stages charge for the same tile, and what it refuses.
## Without tile.nim the import fails. Seen to fail with each of these taken out of tile.nim alone:
## the planes of all components but the first, the flags of a block, the rows of the output, that
## these hold one byte a sample whatever the depth, or a row for each channel of any widths, that
## an empty window has no row, the charge of the component list, the trial of the sum, either
## release, the refusal of several tile-parts, found or only announced, those of the packet order,
## the passes and the output, and the checks for a tile without a part and a canvas without
## components. Also with the tiles added up, and with the last one counted instead of the largest.

import std/assertions
import
  nimJPEG2000io/[
    budget, coding, grid, jp2, layout, markers, output, packets, parts, passes, pixels,
    segments, synthesis, tables, tile, types,
  ]
import refpics

const Ample = 1'i64 shl 40

type Picture = object ## A file read as far as its tile-parts, and a request planned.
  data: seq[byte]
  canvas: Canvas
  styles: CodingSet
  index: PartIndex
  plan: Plan
  format: PixelFormat

proc budgetOf(memory = Ample, work = Ample): Budget =
  doAssert initBudget(memory, work, Ample, result) == j2Ok

proc freeMemory(budget: Budget): int64 =
  ## The largest charge the budget still takes.
  for shift in countdown(40, 0):
    var probe = budget
    if probe.charge(costMemory, result + (1'i64 shl shift)) == j2Ok:
      result += 1'i64 shl shift

proc planned(picture: var Picture, options: J2kOptions) =
  ## Plans the request. Several tiles are refused, but the plan is made.
  var
    budget = budgetOf()
    feature: J2kFeature
  let status =
    plan(picture.canvas, picture.styles, options, budget, picture.plan, feature)
  doAssert status == j2Ok or feature == j2fMultipleTiles, $status
  doAssert pixelFormat(
    picture.plan.output, picture.canvas.components, budget, picture.format
  ) == j2Ok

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
    picture: Picture, budget: var Budget
): tuple[status: J2kStatus, feature: J2kFeature] =
  result.status = checkTiles(
    picture.canvas, picture.styles, picture.index, picture.plan, picture.format, budget,
    result.feature,
  )

proc check(picture: Picture): tuple[status: J2kStatus, feature: J2kFeature] =
  var budget = budgetOf()
  picture.check(budget)

proc counted(picture: Picture): int64 =
  ## The least memory that is enough.
  var short = 0'i64 # Not enough.
  result = Ample
  while result - short > 1:
    let middle = short + (result - short) div 2
    var budget = budgetOf(memory = middle)
    case picture.check(budget).status
    of j2Ok:
      result = middle
    of j2LimitReached:
      short = middle
    else:
      doAssert false, "only the memory is short here"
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
  ## nothing given back before. Without the spans, which come with the packets.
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
    past = 0'i64
    feature: J2kFeature
  doAssert readPackets(
    picture.data,
    picture.index.parts[0].data,
    components,
    budget,
    packets,
    blocks,
    past,
    feature,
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
    components[0].style.transform,
    picture.plan.output,
    picture.format,
    budget,
    dst,
    feature,
  ) == j2Ok
  doAssert blocks.spans.release(budget) == j2Ok
  result = Ample - budget.freeMemory
  if blocks.list.len == 0:
    result += CoeffBytes + FlagBytes # Counted for every request.

proc orderTable(picture: Picture): int64 =
  ## The bytes `packetMemory` counts for the packet order.
  let components = picture.components
  8 * components.len * (int64(components[0].style.coding.levels) + 1)

proc sumIsWhatIsHeld() =
  let small = J2kOptions(reduce: 1)
  let part = J2kOptions(region: J2kRect(x: 20, y: 11, width: 9, height: 7))
  # Several columns of the reduced picture, but the one row lies between two of its rows.
  let flat = J2kOptions(reduce: 2, region: J2kRect(x: 20, y: 1, width: 30, height: 1))
  for file in ["grey53.jp2", "rgb53.jp2", "rgb53mct.jp2", "grey53level0.jp2"]:
    for options in [J2kOptions(), small, part, flat]:
      if file != "grey53level0.jp2" or options.reduce == 0:
        let picture = opened(file, options)
        let own = picture.canvas.components.len * sizeof(TileComponent)
        doAssert picture.counted == picture.held(int64) + own + picture.orderTable, file
  for file in ["grey97.jp2", "rgb97.jp2", "rgb97mct.jp2"]:
    for options in [J2kOptions(), small, part, flat]:
      let picture = opened(file, options)
      let own = picture.canvas.components.len * sizeof(TileComponent)
      doAssert picture.counted == picture.held(float64) + own + picture.orderTable, file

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
    let own = picture.canvas.components.len * sizeof(TileComponent)
    doAssert picture.counted == picture.held(T) + own + picture.orderTable, name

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
  ## A picture of tiles in a row, without a file, 64 samples high.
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
  result.planned(J2kOptions())

proc largestTileCounts() =
  # The tiles are as wide as two blocks, so that all of one size have as many blocks.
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

proc workIsLimited() =
  let picture = opened("rgb53.jp2")
  var none = budgetOf(work = 0)
  doAssert picture.check(none).status == j2LimitReached
  doAssert none.freeMemory == Ample, "memory stays charged"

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

proc refusals() =
  for (flag, name) in {
    flagBypass: j2fBypass,
    flagReset: j2fReset,
    flagTerminateAll: j2fTermAll,
    flagCausal: j2fVerticallyCausal,
    flagSegmentation: j2fSegmentationSymbols,
  }:
    expectRefusal(name):
      picture.coding.blockFlags = {flag}
  for (order, name) in {
    progRlcp: j2fRlcp, progRpcl: j2fRpcl, progPcrl: j2fPcrl, progCprl: j2fCprl
  }:
    expectRefusal(name):
      picture.packets.progression = order
  expectRefusal(j2fMultipleLayers):
    picture.packets.layers = 2
  expectRefusal(j2fSop):
    picture.packets.sop = true
  expectRefusal(j2fPrecinctSizes):
    picture.coding.precincts[1] = Precinct(x: 5, y: 5)
  # The output is asked before the packets.
  expectRefusal(j2fPart2AnnexJ):
    picture.packets.layers = 2
    picture.packets.transform = ctPart2
  # How an encoder ends a segment changes nothing for the passes.
  var predictable = handMade(100, 100)
  predictable.coding.blockFlags = {flagPredictable}
  doAssert predictable.check == (j2Ok, j2fUnspecified)

proc tileParts() =
  var picture = opened("grey53.jp2")
  doAssert picture.index.tiles[0].count == 1
  for (count, announced) in [(2, 2), (2, 0), (1, 3)]:
    picture.index.tiles[0].count = uint8(count)
    picture.index.tiles[0].announced = uint8(announced)
    doAssert picture.check == (j2UnsupportedFeature, j2fMultipleTileParts)
  doAssert TileUnsupportedFeatures == {j2fMultipleTileParts}
  # A tile without a part is cut data, which `readParts` has told.
  picture.index = PartIndex()
  doAssert picture.check.status == j2Ok

proc badTransform() =
  var picture = handMade(100, 100)
  picture.styles.main.cod.packets.transform = ctPart1
  doAssert picture.check.status == j2BadHeader, "one component cannot be transformed"
  picture.canvas.components = @[]
  doAssert picture.check.status == j2InvalidRequest

proc main*() =
  sumIsWhatIsHeld()
  sumOfOtherDepths()
  largestTileCounts()
  workIsLimited()
  refusals()
  tileParts()
  badTransform()

when isMainModule:
  main()
