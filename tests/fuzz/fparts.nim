## Fuzz the walk over the tile-parts with libFuzzer. The first bytes of the input choose the
## budgets for memory and work, the number of tiles, the extensions the main header signalled,
## where the codestream's span ends, and where a second reading of the same bytes is cut.
##
## The seeds in `seeds/fparts` have a POC, which a minute from an empty corpus did not reach, or
## PPT segments. `ppt-packed-lost-tiles-kept` is a budget that lacks the work to sort the packet
## headers that stand apart: those are lost, and the settings of its tiles are kept. A PPM is for
## `fpacked.nim`.
##
## Build and run from the project root:
##   nim c --cc:clang --noMain:on --panics:on -d:noSignalHandler -d:useMalloc \
##     --debugger:native --passC:-fsanitize=fuzzer,address,undefined \
##     --passL:-fsanitize=fuzzer,address,undefined tests/fuzz/fparts.nim
##   bin/fparts -max_len=512 -max_total_time=60 <corpus folder> tests/fuzz/seeds/fparts

import ../../src/nimJPEG2000io/[budget, coding, grid, markers, packed, parts, types]

const Prefix = 9

type Outcome = object
  status: J2kStatus
  styles: CodingSet
  index: PartIndex

proc nimMain() {.cdecl, importc: "NimMain", raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr ptr cstring
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  result = 0

func pictureOf(data: openArray[byte]): Canvas {.raises: [].} =
  ## Tiles of one sample in a row, from none to more than SOT can name.
  Canvas(
    image: Rect(x1: 256 * int64(data[3]) + int64(data[4]), y1: 1),
    tileWidth: 1,
    tileHeight: 1,
    components: @[Component(dx: 1, dy: 1, precision: 8)],
  )

proc read(data: openArray[byte], span: Span): Outcome {.raises: [].} =
  var budget: Budget
  let memory = 64 * (256 * int64(data[0]) + int64(data[1]))
  discard initBudget(memory, 4 * int64(data[2]), 0, budget)
  var header = MainHeader(sot: Prefix)
  if (data[5] and 1) != 0:
    header.extensions.incl extPart2
  if (data[5] and 2) != 0:
    header.extensions.incl extHt
  result = Outcome()
  result.status =
    readParts(data, span, pictureOf(data), header, budget, result.styles, result.index)
  var styles = result.styles
  var index = result.index
  doAssert release(index, styles, budget) == j2Ok, "more given back than charged"
  doAssert budget.charge(costMemory, memory) == j2Ok, "memory stays charged"

proc checkParts(data: openArray[byte], span: Span, r: Outcome) {.raises: [].} =
  ## Parts lie one behind the other, each from an SOT to an SOD and on to its data's end. Only
  ## the header of an unusable part may end elsewhere: then it is the whole part, and the walk
  ## went on at an SOT or EOC.
  var offset = int64(Prefix)
  for i, part in r.index.parts:
    doAssert part.header.offset == offset and part.header.len >= 14
    let start = int(offset)
    let stop = int(part.data.offset)
    doAssert offset + part.header.len == part.data.offset and part.data.len >= 0
    doAssert data[start] == 0xFF and data[start + 1] == 0x90
    if data[stop - 2] != 0xFF or data[stop - 1] != 0x93:
      doAssert part.data.len == 0 and part.flags == {partUnusable}
      doAssert stop + 2 <= int(span.offset + span.len), "went on past the codestream"
      doAssert data[stop] == 0xFF and data[stop + 1] in [0x90'u8, 0xD9]
    doAssert partCut notin part.flags or i == r.index.parts.high,
      "a part behind a cut one"
    offset = part.data.offset + part.data.len
  # Without a part the span may be one that is refused, or end before the first SOT.
  doAssert r.index.parts.len == 0 or offset <= span.offset + span.len,
    "past the codestream"

proc checkTiles(r: Outcome) {.raises: [].} =
  ## Every part is in the chain of its tile, in the order of its number.
  var chained = 0
  for i, tile in r.index.tiles:
    doAssert r.index.find(tile.tile) == i
    doAssert tile.announced == 0 or tile.count <= tile.announced
    var number = 0
    var usable = 0
    var unusable = false
    for part in r.index.partsOf(tile.tile):
      doAssert part.tile == tile.tile and int(part.number) == number
      doAssert partUnusable in part.flags or not unusable,
        "a sound part behind an unusable one"
      unusable = partUnusable in part.flags
      usable += int(not unusable)
      inc number
    doAssert usable == int(tile.usable), "the usable parts are miscounted"
    # A tile loses its styles only when a sort that a limit kept from running emptied
    # `styles.tiles` or `styles.packed`; the other list may keep its entries.
    doAssert not tile.stylesLost or r.styles.tiles.len == 0 or r.styles.packed.len == 0,
      "styles kept and lost"
    if unusable or r.status in {j2Ok, j2CutData}:
      doAssert r.index.decodable(tile.tile) == not (unusable or tile.stylesLost),
        "the tile and its parts differ"
    if unusable:
      doAssert r.status in {j2UnsupportedFeature, j2BadHeader, j2LimitReached},
        "an unusable part without a word"
    doAssert number == int(tile.count), "the chain and the count differ"
    chained += number
  doAssert chained == r.index.parts.len
  for i, own in r.styles.tiles:
    doAssert r.index.find(own.id) >= 0, "styles of a tile without a part"
    let changes = own.header.changes
    doAssert own.header.hasCodingQuantOrRegion or changes.len > 0,
      "a record for nothing"
    let tile = r.index.tiles[r.index.find(own.id)]
    for i, change in changes:
      doAssert i > 0 or change.part == 0, "the first part has no POC"
      doAssert i == 0 or changes[i - 1].part <= change.part, "volumes out of order"
      doAssert change.part == 0 or change.part < tile.usable, "a volume of a lost part"
    doAssert own.header.overrideBytes == 0, "a charge with two owners"
    for region in own.header.regions:
      doAssert region.id == 0, "a region of a component that is not there"
    doAssert i == 0 or r.styles.tiles[i - 1].id < own.id, "styles out of order"

proc checkPacked(r: Outcome) {.raises: [].} =
  ## What a tile has of PPT lies in the headers of its usable parts, in their order.
  for i, own in r.styles.packed:
    doAssert i == 0 or r.styles.packed[i - 1].id <= own.id,
      "packet headers out of order"
    doAssert r.index.find(own.id) >= 0, "packet headers of a tile without a part"
  for tile in r.index.tiles:
    var number = 0 # Of the part that holds the span.
    for i in r.styles.headersOf(tile.tile):
      let span = r.styles.packed[i].span
      var holder = -1
      for part in r.index.partsOf(tile.tile):
        let stop = part.header.offset + part.header.len
        if span.offset > part.header.offset and span.offset + span.len <= stop:
          holder = int(part.number)
      doAssert span.len > 0 and holder >= number, "a span outside its parts"
      doAssert holder < int(tile.usable), "packet headers of an unusable part"
      number = holder

proc check(data: openArray[byte], span: Span, r: Outcome) {.raises: [].} =
  checkParts(data, span, r)
  checkTiles(r)
  checkPacked(r)
  if r.status == j2UnsupportedFeature:
    doAssert r.index.feature in PartsUnsupportedFeatures and r.index.marker != 0
  elif r.status == j2Ok:
    doAssert r.index.marker in [0'u16, MarkerEoc]
    doAssert int64(r.index.tiles.len) == pictureOf(data).image.x1,
      "a tile without a part"
    for tile in r.index.tiles:
      doAssert tile.announced == 0 or tile.count == tile.announced, "parts missing"
    for part in r.index.parts:
      doAssert partCut notin part.flags, "cut data without a word"
  else:
    doAssert r.status in {j2CutData, j2BadHeader, j2LimitReached, j2InvalidRequest}

proc exercise(data: openArray[byte]) {.raises: [].} =
  if data.len >= Prefix:
    let span = Span(len: int64(data.len) + 8 - int64(data[6])) # Also past the end.
    check(data, span, read(data, span))

    let all = Span(len: data.len)
    let full = read(data, all)
    check(data, all, full)
    let cut = Span(len: min(Prefix + 256 * int64(data[7]) + int64(data[8]), all.len))
    let part = read(data, cut)
    check(data, cut, part)
    doAssert part.index.parts.len <= full.index.parts.len, "parts out of a cut"
    for tile in part.index.tiles:
      doAssert full.index.find(tile.tile) >= 0, "a tile out of a cut"
    # A cut stream is never called damaged, unless it is.
    if full.status == j2Ok and cut.len > Prefix:
      doAssert part.status in {j2Ok, j2CutData}, "wrong status when cut"

proc testOneInput(
    data: ptr UncheckedArray[byte], len: int
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if len > 0:
    exercise(data.toOpenArray(0, len - 1))
  result = 0
