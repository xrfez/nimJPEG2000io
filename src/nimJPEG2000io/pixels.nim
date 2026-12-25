## Works out how a picture's channels are interleaved in the caller's buffer.
## No samples are read or written here.

import ./[budget, channels, grid, types]

const
  PixelsUnsupportedFeatures* = {j2fSampleDepth}
    ## Layouts that `pixelFormat` describes but the decoder does not write yet.
  MaxWrittenDepth = 16 ## Bits of the deepest sample the decoder writes.

type PixelFormat* = object
  ## Rows from top to bottom, pixels from left to right, without padding between channels,
  ## pixels or rows. A sample is little-endian and right aligned in its bytes, extended by its
  ## sign or by zeros, and never rescaled.
  width*, height*: int64 ## Size in pixels.
  channels*: seq[J2kOutputChannel] ## In the order they are stored.
  pixelStride*: int64 ## Bytes from one pixel to the next.
  rowStride*: int64
    ## Bytes from one row to the next. Zero with a width above zero means beyond int64. The
    ## value can pass high(int) on a 32-bit computer: compare it before narrowing it.
  totalBytes*: int64
    ## Bytes of the whole picture. Zero with a width and height above zero means beyond int64.
    ## The value can pass high(int) on a 32-bit computer: compare it before narrowing it.

func depth(component: Component): int64 =
  ## Names the field as `ChannelSource` does.
  component.precision

func sampleBytes(depth: int64): int64 =
  # T.800 Table A.11 allows depths of 1 to 38 bits. Zero stands for any other depth.
  case depth
  of 1 .. 8: 1
  of 9 .. 16: 2
  of 17 .. 32: 4
  of 33 .. 38: 8
  else: 0

func measure[T: Component | ChannelSource](
    output: Rect, channels: openArray[T], sizes: var PixelFormat
): J2kStatus =
  ## Fills all of `sizes` but its list, and changes it only for `j2Ok` and `j2LimitReached`.
  if output.x0 < 0 or output.y0 < 0 or output.x1 < output.x0 or output.y1 < output.y0:
    result = j2InvalidRequest
  elif channels.len == 0:
    result = j2BadHeader
  else:
    # The sum cannot overflow: a channel adds at most 8 bytes and takes more than that in memory.
    var pixelStride = 0'i64
    for channel in channels:
      let bytes = sampleBytes(channel.depth)
      if bytes == 0:
        return j2BadHeader
      pixelStride += bytes
    let width = output.x1 - output.x0
    let height = output.y1 - output.y0
    var rowStride, totalBytes: int64
    # Only a limit can stop these two steps. A size past int64 leaves its variable at zero.
    result = checkedMul(width, pixelStride, rowStride)
    if result == j2Ok:
      result = checkedMul(rowStride, height, totalBytes)
    sizes = PixelFormat(
      width: width,
      height: height,
      pixelStride: pixelStride,
      rowStride: rowStride,
      totalBytes: totalBytes,
    )

func repeats*(
    component: Component, pixelSpacing: int64
): tuple[x, y: int64] {.raises: [].} =
  ## The pixels that show one sample, along each axis. Zero for a spacing that `pixelSpacing`
  ## does not divide, which no canvas has.
  func along(spacing: int64): int64 =
    if pixelSpacing >= 1 and spacing >= 1 and spacing mod pixelSpacing == 0:
      spacing div pixelSpacing
    else:
      0

  (along(component.dx), along(component.dy))

func repeatsOf(
    channel: Component, components: openArray[Component], pixelSpacing: int64
): tuple[x, y: int64] =
  channel.repeats(pixelSpacing)

func repeatsOf(
    channel: ChannelSource, components: openArray[Component], pixelSpacing: int64
): tuple[x, y: int64] =
  # `refusal` names a source whose component is not there; the layout is told all the same.
  if channel.component in 0 ..< components.len:
    components[channel.component].repeats(pixelSpacing)
  else:
    (0'i64, 0'i64)

func placed[T: Component | ChannelSource](
    channel: T, components: openArray[Component], pixelSpacing, offset: int64
): J2kOutputChannel =
  let repeats = channel.repeatsOf(components, pixelSpacing)
  J2kOutputChannel(
    offset: offset,
    depth: channel.depth,
    signed: channel.signed,
    bytes: sampleBytes(channel.depth),
    xRepeat: repeats.x,
    yRepeat: repeats.y,
  )

func interleaved[T: Component | ChannelSource](
    channels: openArray[T], components: openArray[Component], pixelSpacing: int64
): seq[J2kOutputChannel] =
  result = newSeqOfCap[J2kOutputChannel](channels.len)
  var offset = 0'i64
  for channel in channels:
    result.add placed(channel, components, pixelSpacing, offset)
    offset += result[^1].bytes

func channelListBytes*(count: int64, bytes: var int64): J2kStatus {.raises: [].} =
  ## Counts the memory of the list that `pixelFormat` makes for `count` channels. A negative
  ## count returns `j2InvalidRequest`, a size beyond int64 `j2LimitReached`, and both leave
  ## `bytes` unchanged.
  checkedMul(count, sizeof(J2kOutputChannel), bytes)

func layOut[T: Component | ChannelSource](
    output: Rect,
    components: openArray[Component],
    channels: openArray[T],
    pixelSpacing: int64,
    budget: var Budget,
    format: var PixelFormat,
): J2kStatus =
  var made: PixelFormat
  result = measure(output, channels, made)
  if result in {j2Ok, j2LimitReached}:
    var listBytes = 0'i64
    var listed = channelListBytes(channels.len, listBytes)
    if listed == j2Ok:
      listed = budget.charge(costMemory, listBytes)
    if listed != j2Ok:
      result = listed
    else:
      if result == j2Ok:
        # A sample takes at least one byte, so this product is at most totalBytes.
        result = budget.charge(
          costOutputSamples, made.width * made.height * int64(channels.len)
        )
      made.channels = interleaved(channels, components, pixelSpacing)
      if result != j2Ok:
        discard budget.releaseMemory(listBytes) # Cannot fail: it was just charged.
    format = made

func pixelFormat*(
    output: Rect,
    components: openArray[Component],
    sources: openArray[ChannelSource],
    pixelSpacing: int64,
    budget: var Budget,
    format: var PixelFormat,
): J2kStatus {.raises: [].} =
  ## Works out the layout of the `output` rectangle and charges to `budget` its samples, over
  ## all channels, and the memory of `channelListBytes` for its list. That memory stays charged
  ## for as long as `budget` is used: whoever adds up a decode does not count it again.
  ## `sources` are the picture's channels in output order. A channel's repeats follow from the
  ## spacing of its component in `components` and from `pixelSpacing` of the canvas; they are
  ## zero for a component that is not there, or a spacing that `pixelSpacing` does not divide.
  ##
  ## An empty rectangle gives a layout of zero bytes. Reversed or negative bounds return
  ## `j2InvalidRequest`. No channels, or a depth outside 1 to 38, return `j2BadHeader`. More
  ## samples or memory than the budget has left, or a size beyond int64, return
  ## `j2LimitReached`.
  ##
  ## On `j2LimitReached`, `format` is filled all the same, with zero for a `rowStride` or
  ## `totalBytes` beyond int64, and with no list in `channels` when its memory was refused. Any
  ## other failure leaves `format` unchanged, and every failure leaves `budget` unchanged: a
  ## list made before another limit was met is not charged.
  layOut(output, components, sources, pixelSpacing, budget, format)

func pixelFormat*(
    output: Rect,
    components: openArray[Component],
    pixelSpacing: int64,
    budget: var Budget,
    format: var PixelFormat,
): J2kStatus {.raises: [].} =
  ## The layout of a picture whose channels are its components, each in its place.
  layOut(output, components, components, pixelSpacing, budget, format)

func describesAll[T: Component | ChannelSource](
    format: PixelFormat,
    output: Rect,
    components: openArray[Component],
    channels: openArray[T],
    pixelSpacing: int64,
): bool =
  var sizes: PixelFormat
  result =
    measure(output, channels, sizes) == j2Ok and format.width == sizes.width and
    format.height == sizes.height and format.pixelStride == sizes.pixelStride and
    format.rowStride == sizes.rowStride and format.totalBytes == sizes.totalBytes and
    format.channels.len == channels.len
  if result:
    var offset = 0'i64
    for i, channel in channels:
      let expected = placed(channel, components, pixelSpacing, offset)
      if format.channels[i] != expected:
        return false
      offset += expected.bytes

func describes*(
    format: PixelFormat,
    output: Rect,
    components: openArray[Component],
    sources: openArray[ChannelSource],
    pixelSpacing: int64,
): bool {.raises: [].} =
  ## Tells whether `format` is what `pixelFormat` makes of the other arguments when no limit is
  ## met. Nothing is allocated or charged.
  format.describesAll(output, components, sources, pixelSpacing)

func describes*(
    format: PixelFormat,
    output: Rect,
    components: openArray[Component],
    pixelSpacing: int64,
): bool {.raises: [].} =
  ## As `describes` for a picture whose channels are its components, each in its place.
  format.describesAll(output, components, components, pixelSpacing)

func refusal*(
    components: openArray[Component],
    sources: openArray[ChannelSource],
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Returns `j2Ok` for channels of up to 16 bits from components of up to 16 bits, in any
  ## number, any mix of depths and signs, and any spacing. For deeper ones returns
  ## `j2UnsupportedFeature` and names `j2fSampleDepth` in `feature`. A component that is no
  ## channel's source is not looked at.
  ##
  ## Returns `j2InvalidRequest` for a source whose component is not there. `feature` is changed
  ## only when it names a reason. Whether depths are valid is for `pixelFormat` to say.
  var tooDeep = false
  result = j2Ok
  for source in sources:
    if source.component notin 0 ..< components.len:
      return j2InvalidRequest
    let component = components[source.component]
    if source.depth > MaxWrittenDepth or component.precision > MaxWrittenDepth:
      tooDeep = true
  if tooDeep:
    feature = j2fSampleDepth
    result = j2UnsupportedFeature
