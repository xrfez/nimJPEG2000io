## Checks how channels are packed into pixels and rows, the sample limit, and which layouts are
## named as not built. Without pixels.nim the import fails. Dropping a rectangle, channel, depth,
## overflow or budget check accepts a layout refused here. Dropping the limit of 31 bits in
## `refusal`, or a name from PixelsUnsupportedFeatures, fails testRefusals, and refusing any other
## depth, sign, mix, count or spacing fails testAccepted. Repeats left at zero fail
## testMixedChannels; taken from the first component instead of the channel's own, not divided by
## the pixel spacing, or not compared by `describes`, they fail testRepeats, and read for a
## component that is not there they end it with an IndexDefect. Taking a
## channel's depth from its component instead of its source, or judging a component that no
## channel needs, fails testSources. Filling the format only on success loses the layout of a
## picture past a limit. A list not charged, made past its limit or kept charged by a refusal
## fails testListCharged, and `describes` without one of its comparisons fails testDescribes.

## Keeping the 16-bit limit fails testAccepted. Omitting either of the depth comparisons
## fails testSources for the named feature of a 32-bit column or index component.

import std/assertions
import nimJPEG2000io/[budget, channels, grid, pixels, types]

func channel(depth: int64, signed = false, dx = 1'i64, dy = 1'i64): Component =
  Component(dx: dx, dy: dy, precision: depth, signed: signed)

func refusal(components: openArray[Component], feature: var J2kFeature): J2kStatus =
  ## Asks for a picture whose channels are its components.
  var sources: seq[ChannelSource] = @[]
  for i, c in components:
    sources.add ChannelSource(
      component: i, column: NoColumn, depth: c.precision, signed: c.signed
    )
  refusal(components, sources, feature)

func sized(width, height: int64): Rect =
  Rect(x1: width, y1: height)

proc sampleBudget(samples: int64): Budget =
  doAssert initBudget(high(int64), 0, samples, result) == j2Ok

proc formatOf(output: Rect, channels: openArray[Component]): PixelFormat =
  var budget = sampleBudget(high(int64))
  doAssert pixelFormat(output, channels, 1, budget, result) == j2Ok

proc testMixedChannels() =
  let format = formatOf(
    Rect(x0: 5, y0: 7, x1: 15, y1: 11), [channel(12, signed = true), channel(8)]
  )
  doAssert format.channels ==
    @[
      J2kOutputChannel(
        offset: 0, depth: 12, signed: true, bytes: 2, xRepeat: 1, yRepeat: 1
      ),
      J2kOutputChannel(
        offset: 2, depth: 8, signed: false, bytes: 1, xRepeat: 1, yRepeat: 1
      ),
    ], "Channels follow each other without padding"
  doAssert format.pixelStride == 3
  doAssert format.width == 10 and format.height == 4,
    "The size does not depend on the rectangle's position"
  doAssert format.rowStride == 30 and format.totalBytes == 120
  # The public record takes the values as they are.
  let info = J2kInfo(outputChannels: format.channels, pixelStride: format.pixelStride)
  doAssert info.outputChannels.len == 2 and info.pixelStride == 3

proc testSources() =
  # Channels that come through a palette or a mapping: the depth and sign are the source's.
  let sources = [
    ChannelSource(component: 1, column: NoColumn, depth: 12, signed: true),
    ChannelSource(component: 0, column: 2, offset: 7, depth: 38),
    ChannelSource(component: 0, column: 0, depth: 3),
  ]
  let components = [channel(12, signed = true), channel(38), channel(3)]
  let dense = [channel(8), channel(8)] # The components of `sources`.
  var budget = sampleBudget(24)
  var format: PixelFormat
  doAssert pixelFormat(sized(4, 2), dense, sources, 1, budget, format) == j2Ok
  doAssert format == formatOf(sized(4, 2), components)
  doAssert budget.charge(costOutputSamples, 1) == j2LimitReached,
    "Each channel's samples are charged"
  let none: seq[ChannelSource] = @[]
  doAssert pixelFormat(sized(4, 2), dense, none, 1, budget, format) == j2BadHeader
  for depth in [low(int64), 0, 39, high(int64)]:
    let odd = [ChannelSource(column: 0, depth: depth)]
    doAssert pixelFormat(sized(1, 1), dense, odd, 1, budget, format) == j2BadHeader

  # What is not built is named for a source and for the component it comes from.
  var feature = j2fUnspecified
  let far = channel(38, dx = 2)
  let direct = ChannelSource(component: 1, column: NoColumn, depth: 8)
  let deep = ChannelSource(component: 1, column: 0, depth: 32)
  doAssert refusal([far, channel(8)], [direct, direct], feature) == j2Ok,
    "No channel needs the first component"
  for index in [-1, 2, low(int), high(int)]:
    let nowhere = [direct, ChannelSource(component: index, depth: 8)]
    doAssert refusal([channel(8), channel(8)], nowhere, feature) == j2InvalidRequest
  doAssert feature == j2fUnspecified
  doAssert refusal([far, channel(8)], [direct, deep], feature) == j2UnsupportedFeature
  doAssert feature == j2fSampleDepth
  let sparse = ChannelSource(component: 0, column: 0, depth: 8)
  feature = j2fUnspecified
  doAssert refusal([channel(8, dy = 2)], [sparse], feature) == j2Ok
  doAssert feature == j2fUnspecified
  doAssert refusal([channel(32)], [sparse], feature) == j2UnsupportedFeature
  doAssert feature == j2fSampleDepth

proc testDepths() =
  const widths = {
    1'i64: 1'i64,
    8'i64: 1'i64,
    9'i64: 2'i64,
    16'i64: 2'i64,
    17'i64: 4'i64,
    32'i64: 4'i64,
    33'i64: 8'i64,
    38'i64: 8'i64,
  }
  for (depth, bytes) in widths:
    for signed in [false, true]:
      let format = formatOf(sized(3, 2), [channel(depth, signed)])
      doAssert format.channels ==
        @[
          J2kOutputChannel(
            depth: depth, signed: signed, bytes: bytes, xRepeat: 1, yRepeat: 1
          )
        ], "Wrong width for depth " & $depth
      doAssert format.pixelStride == bytes and format.rowStride == 3 * bytes and
        format.totalBytes == 6 * bytes

proc testChannelCounts() =
  for count in [1, 3, 4, 16384]:
    var channels = newSeq[Component](count)
    for item in channels.mitems:
      item = channel(16)
    let format = formatOf(sized(5, 3), channels)
    doAssert format.channels.len == count
    for i, item in format.channels:
      doAssert item.offset == 2 * int64(i), "Each offset adds the bytes before it"
    doAssert format.pixelStride == 2 * int64(count)
    doAssert format.totalBytes == 30 * int64(count)

proc testSampleLimit() =
  # 4 x 3 pixels of two channels are 24 samples, however many bytes each takes.
  let channels = [channel(8), channel(38)]
  for (limit, expected) in {23'i64: j2LimitReached, 24'i64: j2Ok, 25'i64: j2Ok}:
    var budget = sampleBudget(limit)
    var format: PixelFormat
    doAssert pixelFormat(sized(4, 3), channels, 1, budget, format) == expected,
      "Wrong outcome at limit " & $limit
    doAssert format == formatOf(sized(4, 3), channels),
      "The layout is the same on both sides of the limit"
    if expected == j2Ok:
      doAssert budget.charge(costOutputSamples, limit - 24) == j2Ok
      doAssert budget.charge(costOutputSamples, 1) == j2LimitReached,
        "Every output sample is charged once"
    else:
      doAssert budget.charge(costOutputSamples, limit) == j2Ok,
        "A refusal leaves the budget unchanged"

proc testLayoutPastLimit() =
  const limit = 1'i64 shl 26
  let rgb = [channel(8), channel(8), channel(8)]
  var budget = sampleBudget(limit)
  # What an earlier picture left in the record must not show through.
  var format = formatOf(sized(1, 1), [channel(38)])
  doAssert pixelFormat(sized(20_000, 20_000), rgb, 1, budget, format) == j2LimitReached
  doAssert format ==
    PixelFormat(
      width: 20_000,
      height: 20_000,
      channels: @[
        J2kOutputChannel(offset: 0, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1),
        J2kOutputChannel(offset: 1, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1),
        J2kOutputChannel(offset: 2, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1),
      ],
      pixelStride: 3,
      rowStride: 60_000,
      totalBytes: 1_200_000_000,
    ), "A picture past the sample limit still has its whole layout"
  doAssert budget.charge(costOutputSamples, limit) == j2Ok,
    "A refusal leaves the budget unchanged"

proc testOverflow() =
  # The budget allows every count an int64 can hold, so only the arithmetic can refuse.
  const side = (1'i64 shl 32) - 1
  for (output, depth, bytes, rowStride) in [
    # The picture's bytes pass an int64, with one byte a sample or eight.
    (sized(side, side), 33'i64, 8'i64, 8 * side),
    (sized(side, side), 8'i64, 1'i64, side),
    # A single row does.
    (sized(high(int64), 1), 33'i64, 8'i64, 0'i64),
  ]:
    var budget = sampleBudget(high(int64))
    var format = formatOf(sized(1, 1), [channel(16), channel(16)])
    doAssert pixelFormat(output, [channel(depth)], 1, budget, format) == j2LimitReached,
      "A size beyond int64 must not wrap"
    doAssert format ==
      PixelFormat(
        width: output.x1,
        height: output.y1,
        channels:
          @[J2kOutputChannel(depth: depth, bytes: bytes, xRepeat: 1, yRepeat: 1)],
        pixelStride: bytes,
        rowStride: rowStride,
        totalBytes: 0,
      ), "What fits an int64 is told, and the rest is zero"
    doAssert budget.charge(costOutputSamples, high(int64)) == j2Ok
  doAssert formatOf(sized(high(int64), 1), [channel(8)]).totalBytes == high(int64)

proc testEmptyRectangle() =
  for output in [
    sized(0, 0), sized(0, 9), sized(9, 0), Rect(x0: 4, y0: 4, x1: 4, y1: 9)
  ]:
    var budget = sampleBudget(0)
    var format: PixelFormat
    doAssert pixelFormat(output, [channel(8), channel(16)], 1, budget, format) == j2Ok,
      "An empty picture needs no samples"
    doAssert format.totalBytes == 0
    doAssert format.pixelStride == 3 and format.channels.len == 2,
      "An empty picture still has a pixel layout"

proc testInvalidInput() =
  let before = formatOf(sized(2, 2), [channel(8)])
  var budget = sampleBudget(100)
  var format = before
  for output in [
    Rect(x0: 2, x1: 1, y1: 1),
    Rect(y0: 2, x1: 1, y1: 1),
    Rect(x0: -1, x1: 1, y1: 1),
    Rect(y0: -1, x1: 1, y1: 1),
    Rect(x0: low(int64), x1: high(int64), y1: 1),
    Rect(y0: low(int64), x1: 1, y1: high(int64)),
    # The difference passes an int64, so the bounds are compared before it is taken.
    Rect(x0: 1, x1: low(int64), y1: 1),
    Rect(y0: 1, x1: 1, y1: low(int64)),
  ]:
    doAssert pixelFormat(output, [channel(8)], 1, budget, format) == j2InvalidRequest,
      "Not a rectangle on the grid: " & $output
  let none: seq[Component] = @[]
  doAssert pixelFormat(sized(1, 1), none, 1, budget, format) == j2BadHeader,
    "A picture has at least one channel"
  for depth in [low(int64), -1, 0, 39, high(int64)]:
    doAssert pixelFormat(sized(1, 1), [channel(8), channel(depth)], 1, budget, format) ==
      j2BadHeader, "No such depth: " & $depth
  doAssert format == before, "Invalid input leaves the format unchanged"
  doAssert budget.charge(costOutputSamples, 100) == j2Ok,
    "Invalid input leaves the budget unchanged"

proc testListCharged() =
  # The list takes memory, so it is charged, and a refused one is not made.
  let channels = [channel(8), channel(16), channel(38)]
  var listed = -1'i64
  doAssert channelListBytes(3, listed) == j2Ok
  doAssert listed == 3 * sizeof(J2kOutputChannel)
  doAssert channelListBytes(-1, listed) == j2InvalidRequest
  doAssert channelListBytes(high(int64), listed) == j2LimitReached
  doAssert listed == 3 * sizeof(J2kOutputChannel)
  var budget: Budget
  var format: PixelFormat
  doAssert initBudget(listed, 0, high(int64), budget) == j2Ok
  doAssert pixelFormat(sized(4, 3), channels, 1, budget, format) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "The list is not charged"
  doAssert initBudget(listed - 1, 0, high(int64), budget) == j2Ok
  doAssert pixelFormat(sized(4, 3), channels, 1, budget, format) == j2LimitReached
  doAssert format.channels.len == 0, "A list past the limit was made"
  doAssert format.pixelStride == 11 and format.totalBytes == 132,
    "The sizes are told without the list"
  doAssert budget.charge(costMemory, listed - 1) == j2Ok
  # Past the sample limit the list is told and not kept charged.
  doAssert initBudget(listed, 0, 35, budget) == j2Ok
  doAssert pixelFormat(sized(4, 3), channels, 1, budget, format) == j2LimitReached
  doAssert format.channels.len == 3
  doAssert budget.charge(costMemory, listed) == j2Ok, "A refusal kept memory"

proc testDescribes() =
  let channels = [channel(12, signed = true), channel(8)]
  let output = Rect(x0: 5, y0: 7, x1: 15, y1: 11)
  let format = formatOf(output, channels)
  doAssert format.describes(output, channels, 1)
  template differs(change: untyped) =
    block:
      var other {.inject.} = format
      change
      doAssert not other.describes(output, channels, 1), astToStr(change)

  differs(inc other.width)
  differs(inc other.height)
  differs(inc other.pixelStride)
  differs(inc other.rowStride)
  differs(inc other.totalBytes)
  differs(inc other.channels[1].offset)
  differs(inc other.channels[1].depth)
  differs:
    other.channels[1].signed = true
  differs(inc other.channels[1].bytes)
  differs(other.channels.setLen(1))
  differs(other.channels.add other.channels[1])
  # What `pixelFormat` refuses is described by nothing.
  let none: seq[Component] = @[]
  doAssert not PixelFormat().describes(Rect(), none, 1)
  doAssert not PixelFormat().describes(Rect(x0: 1), channels, 1)
  let wide = sized(high(int64), 2)
  var budget = sampleBudget(high(int64))
  var past: PixelFormat
  doAssert pixelFormat(wide, [channel(8)], 1, budget, past) == j2LimitReached
  doAssert not past.describes(wide, [channel(8)], 1)

proc doRefuse(channels: openArray[Component], expected: J2kFeature) =
  var feature = j2fUnspecified
  doAssert refusal(channels, feature) == j2UnsupportedFeature,
    "Must be refused: " & $expected
  doAssert feature == expected, "Named " & $feature & " instead of " & $expected
  doAssert feature in PixelsUnsupportedFeatures
  # What is not built is still worked out.
  doAssert formatOf(sized(2, 2), channels).channels.len == channels.len

proc doAccept(channels: openArray[Component]) =
  var feature = j2fUnspecified
  doAssert refusal(channels, feature) == j2Ok, "Refused as " & $feature
  doAssert feature == j2fUnspecified, "Nothing is named without a refusal"

proc testAccepted() =
  for count in [1, 2, 3, 4, 5, 256, 257, 16384]:
    var channels = newSeq[Component](count)
    for item in channels.mitems:
      item = channel(8)
    doAccept(channels)
    # Every depth and sign in one picture.
    for i, item in channels.mpairs:
      item = channel(1 + i mod 31, signed = i mod 3 == 0)
    doAccept(channels)
  for depth in 1'i64 .. 31:
    for signed in [false, true]:
      doAccept([channel(depth, signed)])
  # Any spacing, also one that all channels share.
  for (dx, dy) in {2'i64: 1'i64, 1'i64: 2'i64, 2'i64: 2'i64, 255'i64: 3'i64}:
    let sparse = channel(8, dx = dx, dy = dy)
    doAccept([sparse])
    doAccept([sparse, sparse, sparse])
    doAccept([channel(16), sparse, channel(1)])
  # Not a picture, which is for `pixelFormat` to say.
  let none: seq[Component] = @[]
  doAccept(none)

proc testRefusals() =
  let grey = channel(8)
  for depth in [32'i64, 33, 38]:
    for signed in [false, true]:
      doRefuse([channel(depth, signed)], j2fSampleDepth)
      doRefuse([grey, grey, channel(depth, signed)], j2fSampleDepth)
  # A spaced component is refused for its depth alone.
  doRefuse([channel(8, dx = 2), channel(32)], j2fSampleDepth)
  doRefuse([channel(32, dx = 3, dy = 2)], j2fSampleDepth)

  doAssert PixelsUnsupportedFeatures == {j2fSampleDepth}

proc testRepeats() =
  # T.800 J.14.3: luminance spaced 2 by 2 and colour 4 by 2 and 2 by 4 on pixels 2 points apart.
  let
    components = [
      channel(8, dx = 2, dy = 2),
      channel(8, dx = 4, dy = 2),
      channel(12, dx = 2, dy = 4),
    ]
    output = sized(5, 3)
  var budget = sampleBudget(high(int64))
  var format: PixelFormat
  doAssert pixelFormat(output, components, 2, budget, format) == j2Ok
  doAssert format.channels ==
    @[
      J2kOutputChannel(offset: 0, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1),
      J2kOutputChannel(offset: 1, depth: 8, bytes: 1, xRepeat: 2, yRepeat: 1),
      J2kOutputChannel(offset: 2, depth: 12, bytes: 2, xRepeat: 1, yRepeat: 2),
    ]
  doAssert format.describes(output, components, 2)
  doAssert not format.describes(output, components, 1),
    "Repeats of another pixel spacing"
  # A channel's repeats are those of its component, wherever it stands.
  let sources = [
    ChannelSource(component: 2, column: NoColumn, depth: 12),
    ChannelSource(component: 1, column: 0, depth: 8),
    ChannelSource(component: 3, column: NoColumn, depth: 8),
  ]
  doAssert pixelFormat(output, components, sources, 2, budget, format) == j2Ok
  doAssert format.channels ==
    @[
      J2kOutputChannel(offset: 0, depth: 12, bytes: 2, xRepeat: 1, yRepeat: 2),
      J2kOutputChannel(offset: 2, depth: 8, bytes: 1, xRepeat: 2, yRepeat: 1),
      J2kOutputChannel(offset: 3, depth: 8, bytes: 1),
    ], "No repeats for a component that is not there"
  doAssert format.describes(output, components, sources, 2)
  var other = format
  inc other.channels[1].xRepeat
  doAssert not other.describes(output, components, sources, 2)
  other = format
  inc other.channels[0].yRepeat
  doAssert not other.describes(output, components, sources, 2)
  # Every pixel has a sample of its own: 1 by 1.
  doAssert formatOf(output, [channel(8)]).channels[0].xRepeat == 1

proc main*() =
  testMixedChannels()
  testSources()
  testDepths()
  testChannelCounts()
  testSampleLimit()
  testLayoutPastLimit()
  testListCharged()
  testDescribes()
  testOverflow()
  testEmptyRectangle()
  testInvalidInput()
  testAccepted()
  testRefusals()
  testRepeats()

when isMainModule:
  main()
