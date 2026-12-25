## Checks how channels are packed into pixels and rows, the sample limit, and which layouts are
## named as not built. Without pixels.nim the import fails. Dropping a rectangle, channel, depth,
## overflow or budget check accepts a layout refused here, and dropping a name from
## PixelsUnsupportedFeatures, or the test for it, loses a refusal.

import std/assertions
import nimJPEG2000io/[budget, grid, pixels, types]

func channel(depth: int64, signed = false, dx = 1'i64, dy = 1'i64): Component =
  Component(dx: dx, dy: dy, precision: depth, signed: signed)

func sized(width, height: int64): Rect =
  Rect(x1: width, y1: height)

proc sampleBudget(samples: int64): Budget =
  doAssert initBudget(0, 0, samples, result) == j2Ok

proc formatOf(output: Rect, channels: openArray[Component]): PixelFormat =
  var budget = sampleBudget(high(int64))
  doAssert pixelFormat(output, channels, budget, result) == j2Ok

proc testMixedChannels() =
  let format = formatOf(
    Rect(x0: 5, y0: 7, x1: 15, y1: 11), [channel(12, signed = true), channel(8)]
  )
  doAssert format.channels ==
    @[
      J2kOutputChannel(offset: 0, depth: 12, signed: true, bytes: 2),
      J2kOutputChannel(offset: 2, depth: 8, signed: false, bytes: 1),
    ], "Channels follow each other without padding"
  doAssert format.pixelStride == 3
  doAssert format.width == 10 and format.height == 4,
    "The size does not depend on the rectangle's position"
  doAssert format.rowStride == 30 and format.totalBytes == 120
  # The public record takes the values as they are.
  let info = J2kInfo(outputChannels: format.channels, pixelStride: format.pixelStride)
  doAssert info.outputChannels.len == 2 and info.pixelStride == 3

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
        @[J2kOutputChannel(depth: depth, signed: signed, bytes: bytes)],
        "Wrong width for depth " & $depth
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
    doAssert pixelFormat(sized(4, 3), channels, budget, format) == expected,
      "Wrong outcome at limit " & $limit
    if expected == j2Ok:
      doAssert budget.charge(costOutputSamples, limit - 24) == j2Ok
      doAssert budget.charge(costOutputSamples, 1) == j2LimitReached,
        "Every output sample is charged once"
    else:
      doAssert format == PixelFormat(), "A refusal leaves the format unchanged"
      doAssert budget.charge(costOutputSamples, limit) == j2Ok,
        "A refusal leaves the budget unchanged"

proc testOverflow() =
  # The budget allows every count an int64 can hold, so only the arithmetic can refuse.
  const side = (1'i64 shl 32) - 1
  for (output, depth) in [
    (sized(side, side), 33'i64), # The picture's bytes pass an int64.
    (sized(side, side), 8'i64), # So do its samples.
    (sized(high(int64), 1), 33'i64), # A single row does.
  ]:
    var budget = sampleBudget(high(int64))
    var format: PixelFormat
    doAssert pixelFormat(output, [channel(depth)], budget, format) == j2LimitReached,
      "A size beyond int64 must not wrap"
    doAssert format == PixelFormat()
    doAssert budget.charge(costOutputSamples, high(int64)) == j2Ok
  doAssert formatOf(sized(high(int64), 1), [channel(8)]).totalBytes == high(int64)

proc testEmptyRectangle() =
  for output in [
    sized(0, 0), sized(0, 9), sized(9, 0), Rect(x0: 4, y0: 4, x1: 4, y1: 9)
  ]:
    var budget = sampleBudget(0)
    var format: PixelFormat
    doAssert pixelFormat(output, [channel(8), channel(16)], budget, format) == j2Ok,
      "An empty picture needs no samples"
    doAssert format.totalBytes == 0
    doAssert format.pixelStride == 3 and format.channels.len == 2,
      "An empty picture still has a pixel layout"

proc testInvalidInput() =
  var budget = sampleBudget(100)
  var format: PixelFormat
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
    doAssert pixelFormat(output, [channel(8)], budget, format) == j2InvalidRequest,
      "Not a rectangle on the grid: " & $output
  let none: seq[Component] = @[]
  doAssert pixelFormat(sized(1, 1), none, budget, format) == j2BadHeader,
    "A picture has at least one channel"
  for depth in [low(int64), -1, 0, 39, high(int64)]:
    doAssert pixelFormat(sized(1, 1), [channel(8), channel(depth)], budget, format) ==
      j2BadHeader, "No such depth: " & $depth
  doAssert format == PixelFormat()
  doAssert budget.charge(costOutputSamples, 100) == j2Ok,
    "Invalid input leaves the budget unchanged"

proc doRefuse(channels: openArray[Component], expected: J2kFeature) =
  var feature = j2fUnspecified
  doAssert refusal(channels, feature) == j2UnsupportedFeature,
    "Must be refused: " & $expected
  doAssert feature == expected, "Named " & $feature & " instead of " & $expected
  doAssert feature in PixelsUnsupportedFeatures
  # What is not built is still worked out.
  doAssert formatOf(sized(2, 2), channels).channels.len == channels.len

proc testRefusals() =
  let grey = channel(8)
  for count in [1, 3]:
    var feature = j2fUnspecified
    var channels = newSeq[Component](count)
    for item in channels.mitems:
      item = channel(8, dx = 2, dy = 2)
    doAssert refusal(channels, feature) == j2Ok, "One grid shared by all is built"
    doAssert feature == j2fUnspecified, "Nothing is named without a refusal"

  for count in [2, 4, 16384]:
    var channels = newSeq[Component](count)
    for item in channels.mitems:
      item = grey
    doRefuse(channels, j2fComponentCount)
  for depth in [1'i64, 7, 9, 16, 38]:
    doRefuse([channel(depth)], j2fSampleDepth)
  doRefuse([channel(8, signed = true)], j2fSignedSamples)
  doRefuse([grey, grey, channel(8, signed = true)], j2fSignedSamples)
  doRefuse([grey, channel(12), grey], j2fMixedDepths)
  doRefuse([channel(12), grey, grey], j2fMixedDepths)
  doRefuse([grey, channel(8, dx = 2), grey], j2fSubsampling)
  doRefuse([grey, grey, channel(8, dy = 2)], j2fSubsampling)
  # With several reasons, the number of channels is named first.
  doRefuse([grey, grey, grey, channel(12, signed = true, dx = 2)], j2fComponentCount)

  doAssert PixelsUnsupportedFeatures == {
    j2fComponentCount, j2fSampleDepth, j2fSignedSamples, j2fMixedDepths, j2fSubsampling
  }

  var feature = j2fUnspecified
  let none: seq[Component] = @[]
  doAssert refusal(none, feature) == j2UnsupportedFeature, "Zero is not one or three"
  doAssert feature == j2fComponentCount

proc main*() =
  testMixedChannels()
  testDepths()
  testChannelCounts()
  testSampleLimit()
  testOverflow()
  testEmptyRectangle()
  testInvalidInput()
  testRefusals()

when isMainModule:
  main()
