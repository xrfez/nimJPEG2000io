## Works out how a picture's channels are interleaved in the caller's buffer.
## No samples are read or written here.

import ./[budget, grid, types]

const PixelsUnsupportedFeatures* =
  {j2fComponentCount, j2fSampleDepth, j2fSignedSamples, j2fMixedDepths, j2fSubsampling}
  ## Layouts that `pixelFormat` describes but the decoder does not write yet.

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

func sampleBytes(depth: int64): int64 =
  # T.800 Table A.11 allows depths of 1 to 38 bits. Zero stands for any other depth.
  case depth
  of 1 .. 8: 1
  of 9 .. 16: 2
  of 17 .. 32: 4
  of 33 .. 38: 8
  else: 0

func pixelBytes(channels: openArray[Component], stride: var int64): J2kStatus =
  # The sum cannot overflow: a channel adds at most 8 bytes and takes more than that in memory.
  if channels.len == 0:
    return j2BadHeader
  stride = 0
  for channel in channels:
    let bytes = sampleBytes(channel.precision)
    if bytes == 0:
      return j2BadHeader
    stride += bytes
  result = j2Ok

func interleaved(channels: openArray[Component]): seq[J2kOutputChannel] =
  result = newSeqOfCap[J2kOutputChannel](channels.len)
  var offset = 0'i64
  for channel in channels:
    let bytes = sampleBytes(channel.precision)
    result.add J2kOutputChannel(
      offset: offset, depth: channel.precision, signed: channel.signed, bytes: bytes
    )
    offset += bytes

func pixelFormat*(
    output: Rect,
    channels: openArray[Component],
    budget: var Budget,
    format: var PixelFormat,
): J2kStatus {.raises: [].} =
  ## Works out the layout of the `output` rectangle and charges its samples, over all channels,
  ## to `budget`. `channels` are in output order, and their spacing plays no part.
  ##
  ## An empty rectangle gives a layout of zero bytes. Reversed or negative bounds return
  ## `j2InvalidRequest`. No channels, or a depth outside 1 to 38, return `j2BadHeader`. More
  ## samples than the budget has left, or a size beyond int64, return `j2LimitReached`.
  ##
  ## On `j2LimitReached`, `format` is filled all the same, with zero for a `rowStride` or
  ## `totalBytes` beyond int64. Any other failure leaves `format` unchanged, and every failure
  ## leaves `budget` unchanged.
  if output.x0 < 0 or output.y0 < 0 or output.x1 < output.x0 or output.y1 < output.y0:
    result = j2InvalidRequest
  else:
    let width = output.x1 - output.x0
    let height = output.y1 - output.y0
    var pixelStride, rowStride, totalBytes: int64
    result = pixelBytes(channels, pixelStride)
    if result == j2Ok:
      # Only a limit can stop these three steps. A size past int64 leaves its variable at zero.
      result = checkedMul(width, pixelStride, rowStride)
      if result == j2Ok:
        result = checkedMul(rowStride, height, totalBytes)
      if result == j2Ok:
        # A sample takes at least one byte, so this product is at most totalBytes.
        result = budget.charge(costOutputSamples, width * height * int64(channels.len))
      # Also past a limit: the layout of a picture too large to decode can still be told.
      format = PixelFormat(
        width: width,
        height: height,
        channels: interleaved(channels),
        pixelStride: pixelStride,
        rowStride: rowStride,
        totalBytes: totalBytes,
      )

func featuresUsed(channels: openArray[Component]): set[J2kFeature] =
  result = {}
  if channels.len notin [1, 3]:
    result.incl j2fComponentCount
  for channel in channels:
    if channel.precision != 8:
      result.incl j2fSampleDepth
    if channel.signed:
      result.incl j2fSignedSamples
    if channel.precision != channels[0].precision:
      result.incl j2fMixedDepths
    if channel.dx != 1 or channel.dy != 1:
      result.incl j2fSubsampling

func refusal*(
    channels: openArray[Component], feature: var J2kFeature
): J2kStatus {.raises: [].} =
  ## Returns `j2Ok` for one or three channels of unsigned 8-bit samples spaced 1 by 1. For all
  ## others returns `j2UnsupportedFeature` and names one reason in `feature`, which is left
  ## unchanged on success. A spacing that all channels share is refused as well.
  ## Validity is not checked here: `pixelFormat` does that.
  var refused = featuresUsed(channels) * PixelsUnsupportedFeatures
  if j2fMixedDepths in refused:
    # One of several depths is always other than eight. That they differ says more.
    refused.excl j2fSampleDepth
  result = j2Ok
  for reason in refused:
    feature = reason
    return j2UnsupportedFeature
