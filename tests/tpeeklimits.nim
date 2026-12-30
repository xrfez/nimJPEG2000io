## Checks what `peekJ2k` and `outputSize` make of made-up claims and limits: nothing is made for
## what a file only claims, each list is charged, and the least memory for a peek is what a decode
## holds when its tile starts.
## Seen to fail with each of these taken out of the entry module alone: each charge of a list, and
## the sample limit of `outputSize`. Also with the channels' list charged twice by the entry module.
## `memoryOfOtherChannels` was seen to fail with the copy of the output's channels in `J2kInfo`
## charged by the number of components. `listsAreCharged` was seen to fail with the charge of
## either list of output channels taken out: the one in `layOutPixels` (entry module) and the one
## in `layOut` (pixels.nim).
## `workOfManyTiles` was seen to fail without the charge of `tileComponent`. `stopInAPeek` was seen to
## fail with nothing asked, with a question before every tile, with one after the last tile, and
## with the answer passed over. `limits` was seen to fail with twice as many words of flags for a
## block, and with the flags left out of what a peek counts.
## `noStrideWithoutChannels` was seen to fail when `layOutPixels` reported the stride despite
## the memory limit on the output-channel list. CPRL could not decode at the peek's least
## memory while that order was refused.
## `gapMemory` fails if the 32-byte reservation for each requested tile is left out.
## `gapWork` was seen to fail without the charge, with it made only for the tiles, with all
## channels counted in place of 255, with one made for a single tile, and with the refusal of
## the memory passed over.

import std/[assertions, sequtils, strutils]
import nimJPEG2000io
import
  nimJPEG2000io/[
    budget, channels, coding, grid, jp2, layout, markers, parts, passes, pixels,
    segments, tile,
  ]
import decoding except file, stream
import peeking, refpics
from packetstreams import limitsOf

proc listsAndTile(data: string, memory: int64): J2kStatus =
  ## Whether `memory` holds what a decode has when its tile starts: the lists of the headers,
  ## those of `J2kInfo` and the layout's, and then the memory of the tile.
  var
    budget: Budget
    wrapper: Wrapper
    canvas: Canvas
    styles: CodingSet
    header: MainHeader
    index: PartIndex
    channels: Channels
    request: Plan
    format: PixelFormat
    feature: J2kFeature
    badTiles: set[uint16]
  template bytes(): untyped =
    data.toOpenArrayByte(0, data.high)

  template step(call: untyped) =
    if result == j2Ok:
      result = call

  result = initBudget(memory, DefaultMaxWork, DefaultMaxSamples, budget)
  step unwrap(bytes, budget, wrapper)
  step readMainHeader(bytes, wrapper.codestream, budget, canvas, styles, header)
  step readParts(bytes, wrapper.codestream, canvas, header, budget, styles, index)
  step readChannels(bytes, wrapper, canvas, budget, channels)
  let colours = if wrapper.colour.kind == ckNone: 0 else: 1
  step budget.charge(
    costMemory,
    canvas.components.len * sizeof(J2kComponent) +
      channels.sources.len * sizeof(J2kOutputChannel) + colours * sizeof(J2kColourSpace),
  )
  step plan(canvas, J2kOptions(), limitsOf(), request)
  step pixelFormat(
    request.output, canvas.components, channels.sources, request.pixelSpacing, budget,
    format,
  )
  step checkTiles(
    canvas, styles, index, request, format, channels, j2Ok, nil, budget, feature,
    badTiles,
  )

proc hugeClaims() =
  # In little memory, so nothing is made for the samples or components a file only claims.
  let little = J2kOptions(maxBytes: 20_000)
  let side = (1'i64 shl 32) - 1
  let huge = siz(side, side, @[Grey8]).stream
  doAssert huge.len < 101
  let r = huge.expect(j2LimitReached, options = little)
  doAssert r.info.image == J2kRect(width: side, height: side)
  doAssert r.info.output == r.info.image and outputSize(r.info) == 0
  # A limit can be raised, but 2^64 bytes are beyond any number here.
  let most = J2kOptions(maxSamples: high(int64), maxBytes: high(int64))
  huge.expect(j2LimitReached, options = most)
  doAssert outputSize(r.info, most) == 0
  # The size of one corner of it is no trouble.
  let corner = J2kOptions(region: J2kRect(x: side - 5, y: 7, width: 9, height: 4))
  doAssert outputSize(r.info, corner) == 5 * 4
  # 16384 components, of which the bytes are missing.
  let many =
    "\xFF\x4F\xFF\x51" & be(38 + 3 * 16384, 2) & Example[6 .. 39] & be(16384, 2)
  doAssert many.len < 100
  many.expect(j2CutData, options = little)
  file(
    codestream = many,
    header = box("ihdr", be(side, 4) & be(side, 4) & "\x40\x00\x07\x07\x00\x00"),
  )
    .expect(j2CutData, options = little)
  # All there, all channel widths are told.
  var components: seq[string]
  for _ in 0 ..< 16384:
    components.add Deep
  let whole = siz(1, 9, components).stream
  doAssert whole.expect(j2Ok).info.pixelStride == 4 * 16384
  whole.expect(j2LimitReached, options = little)

proc wideOutput() =
  # Eight bytes per sample can exceed int32 without allocating the caller's buffer.
  const Width = 32768'i64
  const Height = 16385'i64
  let data = siz(Width, Height, @["\x25\x01\x01"]).stream
  let options = J2kOptions(maxSamples: Width * Height, maxBytes: 20_000)
  let info = data.expect(j2LimitReached, options = options).info
  var empty: array[0, byte]
  let decoded = decodeJ2k(data.toOpenArrayByte(0, data.high), empty, options)
  doAssert decoded.status == j2LimitReached and decoded.written == 0 and
    decoded.info == info
  doAssert info.pixelStride == 8
  when sizeof(int) >= 8:
    doAssert outputSize(info, options) == Width * Height * 8
  else:
    doAssert outputSize(info, options) == 0

proc listsAreCharged() =
  ## The lists of the channels are charged: a peek that describes all of them needs this much
  ## memory, and a request with too many skipped resolutions is refused at the same memory.
  const Count = 2000
  var components: seq[string]
  for _ in 0 ..< Count:
    components.add Deep
  let data = siz(1, 9, components).stream
  let enough = least(
    proc(memory: int64): bool =
      data.peek(J2kOptions(maxBytes: memory)).info.outputChannels.len == Count
  )
  data.expect(j2InvalidRequest, options = J2kOptions(maxBytes: enough, reduce: 2))
  # The canvas and source lists, the components and channels returned to the caller, and the
  # two lists of output channels: the one of the layout and the one in `info`.
  let lists =
    Count * (
      sizeof(Component) + sizeof(ChannelSource) + sizeof(J2kComponent) +
      sizeof(J2kChannel) + 2 * sizeof(J2kOutputChannel)
    )
  doAssert enough in lists .. lists + 1000, $enough & " instead of " & $lists

proc tileIsAddedToTheLists() =
  ## Nothing else is still held when the memory of the tile is tried: not the list that the
  ## layout of the pixels was made from.
  for count in [1, 3, 200]:
    var components: seq[string]
    for _ in 0 ..< count:
      components.add Grey8
    let data = siz(1, 9, components).stream
    let needed = least(
      proc(memory: int64): bool =
        data.listsAndTile(memory) == j2Ok
    )
    doAssert data.leastMemory == needed, $count & " components"

proc gapMemory() =
  var picture = mosaic([tkPlain, tkPlain, tkPlain], 3)
  for part in picture.parts.mitems:
    part.packets = "\0\0"
  let data = picture.toBytes.mapIt(char(it)).join
  let withoutGaps = least(
    proc(memory: int64): bool =
      data.listsAndTile(memory) == j2Ok
  )
  let enough = withoutGaps + 3 * 32
  doAssert data.leastMemory == enough, "one rectangle charged per requested tile"
  doAssert picture.toBytes.decode(J2kOptions(maxBytes: enough)).r.ok
  doAssert picture.toBytes.decode(J2kOptions(maxBytes: enough - 1)).r.written == 0,
    "gap reservation must succeed before writing pixels"

proc wideRowsAreCharged() =
  let narrow = siz(64, 9, @[Grey8, Grey8, Grey8]).stream
  for (deep, size) in [("\x17\1\1", 4), ("\x25\1\1", 8)]:
    let wide = siz(64, 9, @[deep, deep, deep]).stream
    let enough = wide.leastMemory
    doAssert enough == narrow.leastMemory + 64 * 3 * (size - 1)
    wide.expect(j2Ok, options = J2kOptions(maxBytes: enough))
    wide.expect(j2LimitReached, options = J2kOptions(maxBytes: enough - 1))

  # With empty packets there are no block spans to add to the reported memory.
  const
    Deep = "\x25\1\1"
    Cod = "\xFF\x52\0\x0C\0\0\0\1\0\0\4\4\0\1"
    Qcd = "\xFF\x5C\0\4\xE0\xF8"
  let tile = TilePart(count: 1, packets: "\0\0\0")
  let data = siz(16, 1, @[Deep, Deep, Deep]) & Cod & Qcd & tile.segment & "\xFF\xD9"
  let enough = data.leastMemory
  let options = J2kOptions(maxBytes: enough)
  let info = data.expect(j2Ok, options = options).info
  doAssert info.pixelStride == 24 and outputSize(info) == 384
  doAssert data.toBytes.decode(options).r.ok
  doAssert data.toBytes.decode(J2kOptions(maxBytes: enough - 1)).r.status ==
    j2LimitReached

proc memoryOfOtherChannels() =
  ## The same of files whose channels are not their components: the lists are as long as the
  ## channels are many, and the palette stays where it is.
  func text(data: seq[byte]): string =
    data.mapIt(char(it)).join
  let mapped = file(box("cmap", repeat("\0\0\0\0", 200)))
  for (name, file) in {
    "200 of one component": mapped,
    "pal53rgb.jp2": reference("pal53rgb.jp2", 0).fileBytes.text,
    "pal53depths.jp2": reference("pal53depths.jp2", 0).fileBytes.text,
    "pal53direct.jp2": reference("pal53direct.jp2", 0).fileBytes.text,
    "rgb53alpha.jp2": reference("rgb53alpha.jp2", 0).fileBytes.text,
  }:
    let data = file # For the closure.
    let needed = least(
      proc(memory: int64): bool =
        data.listsAndTile(memory) == j2Ok
    )
    doAssert data.leastMemory == needed, name

proc memoryOfASample() =
  ## The doc of `maxBytes` gives 16 to 19 bytes. This picture has one level.
  let data = siz(1000, 1000, @[Grey8, Grey8, Grey8]).stream
  let bytes = data.leastMemory
  doAssert bytes in 16 * 3_000_000'i64 .. 19 * 3_000_000'i64, $bytes

proc reducedOrderMemory(order: ProgressionOrder, layers = 2) =
  # Empty packets leave no spans or joined bytes for the peek to omit. PCRL and CPRL need
  # both resolutions at either output size. RLCP and RPCL only need the lowest here.
  const Cod = "\xFF\x52\x00\x0C\x00\x01\x00\x02\x00\x01\x04\x04\x00\x01"
  var cod = Cod
  cod[5] = char(ord(order))
  cod[7] = char(layers)
  let
    firstReduce = if order in {progPcrl, progCprl}: 0 else: 1
    part = TilePart(count: 1, packets: repeat('\0', layers * (2 - firstReduce)))
    data = siz(8, 8, @[Grey8]) & Quant & cod & part.segment & "\xFF\xD9"
  for reduce in firstReduce .. 1:
    var options = J2kOptions(reduce: reduce)
    options.maxBytes = least(
      proc(memory: int64): bool =
        data.peek(J2kOptions(reduce: reduce, maxBytes: memory)).ok
    )
    doAssert data.peek(options).ok and data.toBytes.decode(options).r.ok,
      $order & ": the peek's least memory is enough at reduction " & $reduce
    dec options.maxBytes
    doAssert data.peek(options).status == j2LimitReached
    doAssert data.toBytes.decode(options).r.status == j2LimitReached

proc limits() =
  for options in [
    J2kOptions(maxHeight: 8),
    J2kOptions(maxSamples: 8),
    J2kOptions(maxBytes: 1),
    J2kOptions(maxWork: 1),
  ]:
    file().expect(j2LimitReached, options = options)
  file().expect(j2Ok, options = J2kOptions(maxWidth: 1, maxHeight: 9, maxSamples: 9))
  let info = file().peek.info
  for options in [J2kOptions(maxHeight: 8), J2kOptions(maxSamples: 8)]:
    doAssert outputSize(info, options) == 0, "no pixels come of it"
  # The memory of the decode counts: the headers alone take far less than its block buffers.
  let r = file().expect(j2LimitReached, options = J2kOptions(maxBytes: 50_000))
  doAssert r.info.outputChannels.len == 1
  # The flags and the arrays of one block are most of what so small a picture takes.
  let blockBytes = int64(FlagBytes + CoeffBytes)
  let needed = file().leastMemory
  doAssert needed in blockBytes .. blockBytes + 20_000, $needed
  doAssert needed < 90_000, $needed

proc noStrideWithoutChannels() =
  for maxBytes in 206'i64 .. 232'i64:
    let info =
      Example.expect(j2LimitReached, options = J2kOptions(maxBytes: maxBytes)).info
    doAssert (info.pixelStride == 0) == (info.outputChannels.len == 0),
      "pixel stride without output channels at maxBytes " & $maxBytes

func manyTiles(count, components: int): string =
  ## Tiles of 1 by 9 points in a row, each with a tile-part without data.
  result = siz(count, 9, newSeqWith(components, Grey8), tileWidth = 1) & Quant & Coding
  for tile in 0 ..< count:
    result.add "\xFF\x90\x00\x0A" & be(tile, 2) & be(14, 4) & "\x00\x01\xFF\x93"
  result.add "\xFF\xD9"

proc leastWork(data: string): int64 =
  ## The smallest `maxWork` that is no limit for a peek at `data`.
  least(
    proc(work: int64): bool =
      data.peek(J2kOptions(maxWork: work)).status != j2LimitReached
  )

proc gapWork() =
  ## Tiles without parts cost a peek nothing but the search for their gaps in a decode, which
  ## goes over the distinct spacings: at most 255 along each axis, however many the channels.
  func oneOf(tiles, components: int): string =
    ## A picture `tiles` wide, in tiles of one point, of which only the first has a part.
    siz(tiles, 1, newSeqWith(components, "\x07\xFF\xFF"), tileWidth = 1) & Quant & Coding &
      "\xFF\x90\x00\x0A" & be(0, 2) & be(14 + 2 * components, 4) & "\x00\x01\xFF\x93" &
      repeat('\0', 2 * components) & "\xFF\xD9"

  for (components, spacings) in [(1, 1), (3, 3), (300, 255)]:
    let work = components + 1000 * 2 * spacings
    doAssert oneOf(1000, components).leastWork - oneOf(1, components).leastWork == work
  # Far more than the lists of the headers and the one tile.
  let rectangles = oneOf(10_200, 1).toBytes.decode(J2kOptions(maxBytes: 10_200 * 32)).r
  doAssert rectangles.status == j2LimitReached and rectangles.written == 0,
    "paying for the work must not hide that the memory is refused"
  let
    data = oneOf(10_200, 1000)
    enough = data.leastWork
    short = data.toBytes.decode(J2kOptions(maxWork: enough - 1)).r
  doAssert short.status == j2LimitReached and short.written == 0,
    "the work must be paid before the first tile is written"
  # Looking at every channel for every tile would take many times as long as this whole file.
  # Every 255th tile has a pixel.
  let r = data.toBytes.decode.r
  doAssert r.status == j2CutData and r.gaps.len == 10_199 div 255, $r.gaps.len

proc workOfManyTiles() =
  ## What a peek may do grows with the tiles and the components, not with the bytes of the file.
  let
    one = manyTiles(1, 20).leastWork
    many = manyTiles(200, 20).leastWork
  doAssert many - one in 199 * 20 * 225 .. 199 * 20 * 500, $(many - one)
  manyTiles(200, 20).expect(j2LimitReached, options = J2kOptions(maxWork: many - 1))
  manyTiles(200, 20).expect(j2Ok, options = J2kOptions(maxWork: many))
  # A megabyte can claim 65,535 tiles of 16,384 components each. The default limit ends such a
  # peek after some 14 million of these components, this one after 16 thousand.
  manyTiles(3000, 200).expect(j2LimitReached, options = J2kOptions(maxWork: 5_000_000))

proc stopInAPeek() =
  ## It is asked between tiles, once for each 2^20 units.
  const Step = 1 shl 20
  var
    asked = 0
    last = high(int) ## The question that is answered with true.
  let options = J2kOptions(
    stop: proc(): bool {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        inc asked
        asked == last
  )
  # As many units for each tile as for the next.
  let perTile = manyTiles(3, 300).leastWork - manyTiles(2, 300).leastWork
  let data = manyTiles(50, 300)
  let whole = data.expect(j2Ok)
  doAssert data.peek(options) == whole
  let questions = int(49 * perTile div Step)
  doAssert questions > 3 and asked == questions, $asked & " instead of " & $questions
  for stopAt in [1, questions]:
    asked = 0
    last = stopAt
    var told = data.expect(j2Stopped, options = options)
    doAssert asked == stopAt, "asked again after it said true"
    doAssert told.info == whole.info, "the headers are told"
    # A decode is refused by the same look at the tiles.
    asked = 0
    var nothing: seq[byte]
    told = decodeJ2k(data.toOpenArrayByte(0, data.high), nothing, options)
    doAssert told.status == j2Stopped and asked == stopAt and told.written == 0
  # Before a file is called cut.
  asked = 0
  last = 1
  data[0 .. ^9].expect(j2Stopped, options = options)
  # The same cancellation check for a 32-bit channel.
  asked = 0
  last = 1
  let deep = data.replace("\x07\x01\x01", Deep)
  deep.expect(j2Ok)
  deep.expect(j2Stopped, options = options)
  doAssert asked == 1
  # A tile that takes more than a step has one question behind it, and the last has none.
  asked = 0
  last = high(int)
  let large = manyTiles(3, 4000)
  doAssert large.leastWork > 3 * Step
  large.expect(j2Ok, options = options)
  doAssert asked == 2
  asked = 0
  manyTiles(1, 4000).expect(j2Ok, options = options)
  doAssert asked == 0, "a picture of one tile"

proc main*() =
  hugeClaims()
  wideOutput()
  listsAreCharged()
  tileIsAddedToTheLists()
  gapMemory()
  gapWork()
  wideRowsAreCharged()
  memoryOfOtherChannels()
  memoryOfASample()
  reducedOrderMemory(progRlcp)
  reducedOrderMemory(progRpcl)
  reducedOrderMemory(progPcrl, 1)
  reducedOrderMemory(progPcrl, 2)
  reducedOrderMemory(progCprl, 1)
  reducedOrderMemory(progCprl, 2)
  limits()
  noStrideWithoutChannels()
  workOfManyTiles()
  stopInAPeek()

when isMainModule:
  main()
