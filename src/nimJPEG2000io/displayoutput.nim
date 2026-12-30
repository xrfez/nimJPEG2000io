## Plans the display layout and converts the assembled stored rows.

from std/importutils import privateAccess
import
  ./[
    budget, channels, coding, decode, display, grid, layout, parts, pixels, tile, types
  ]
from ./decode {.all.} import decodeTile, goOn

type DisplayOutput* = object
  ## The layout and scratch storage needed after decoding a request.
  conversion: DisplayPlan
  bytes*: int64
  buffered: bool

func displayChannels*(pixels: J2kPixels): int64 {.raises: [].} =
  ## Bytes per display pixel, or zero for the stored format.
  case pixels
  of j2pStored: 0
  of j2pRgb8: 3
  of j2pRgba8: 4

func storedChannels*(info: J2kInfo): int64 {.raises: [].} =
  ## Samples per pixel in the stored layout, as used by the sample limit.
  privateAccess(J2kInfo)
  if info.storedChannelCount > 0: info.storedChannelCount else: info.outputChannels.len

func hasDisplayLayout*(info: J2kInfo): bool {.raises: [].} =
  ## Whether the stored layout was replaced by the requested display layout.
  privateAccess(J2kInfo)
  info.storedChannelCount > 0

func displayBytes*(
    width, height, channels: int64, bytes: var int64
): J2kStatus {.raises: [].} =
  ## Counts a packed display buffer that fits in an openArray, including on 32-bit.
  var row: int64
  result = checkedMul(width, channels, row)
  if result == j2Ok:
    result = checkedMul(row, height, bytes)
  if result == j2Ok and bytes > int64(high(int)):
    result = j2LimitReached

proc planOutput*(
    info: J2kInfo,
    data: openArray[byte],
    pixels: J2kPixels,
    stored: PixelFormat,
    budget: var Budget,
    output: var DisplayOutput,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Plans display conversion and reserves its live storage before checking tile memory.
  let
    count = pixels.displayChannels
    form = if pixels == j2pRgb8: displayRgb else: displayRgba
  result = planDisplay(info, data, form, output.conversion, feature)
  if result == j2Ok:
    result = displayBytes(stored.width, stored.height, count, output.bytes)
  if result == j2Ok:
    # Stored output samples were already charged. Apply the same cap independently to both
    # layouts, so dropping opacity cannot make a larger stored picture pass.
    let extra = max(0'i64, count - int64(stored.channels.len))
    result = budget.charge(costOutputSamples, output.bytes div count * extra)
  if result == j2Ok:
    output.buffered = not output.conversion.directRgb(info)
    let lists =
      max(0'i64, count - int64(info.outputChannels.len)) * sizeof(J2kOutputChannel) +
      max(0'i64, count - int64(info.channels.len)) * sizeof(J2kChannel)
    let scratch = if output.buffered: stored.totalBytes else: 0'i64
    var bytes: int64
    result = checkedAdd(lists, scratch, bytes)
    if result == j2Ok:
      result = budget.charge(costMemory, bytes)

proc tellDisplay*(info: var J2kInfo, pixels: J2kPixels) {.raises: [].} =
  ## Replaces the layout after the request has passed the header checks.
  privateAccess(J2kInfo)
  let count = int(pixels.displayChannels)
  info.storedChannelCount = info.outputChannels.len
  info.pixelStride = int64(count)
  if info.outputChannels.len != count:
    info.outputChannels = @[]
    info.outputChannels = newSeq[J2kOutputChannel](count)
  if info.channels.len != count:
    info.channels = @[]
    info.channels = newSeq[J2kChannel](count)
  for i in 0 ..< count:
    info.outputChannels[i] =
      J2kOutputChannel(offset: i, depth: 8, bytes: 1, xRepeat: 1, yRepeat: 1)
    info.channels[i] =
      if i < 3:
        J2kChannel(index: i, kind: j2chColour, association: uint16(i + 1))
      else:
        J2kChannel(index: i, kind: j2chOpacity)

proc convertRows(
    conversion: DisplayPlan,
    stored: PixelFormat,
    src: openArray[byte],
    dst: var openArray[byte],
    rowBytes: int,
) =
  let storedRow = int(stored.rowStride)
  for y in 0 ..< int(stored.height):
    discard conversion.convertDisplay(
      src.toOpenArray(y * storedRow, (y + 1) * storedRow - 1),
      dst.toOpenArray(y * rowBytes, (y + 1) * rowBytes - 1),
      int(stored.width),
    )

proc clearMissing(
    dst: var openArray[byte],
    canvas: Canvas,
    index: PartIndex,
    plan: Plan,
    badTiles: set[uint16],
    last: int64,
    stride: int64,
) =
  let output = plan.output
  let rowBytes = (output.x1 - output.x0) * stride
  for tile in plan.touched:
    if tile > last or uint16(tile) in badTiles or index.usableParts(tile) == 0:
      var region, pixels: Rect
      discard canvas.tileRect(tile, region)
      discard canvas.outputRect(region, plan.reduce, pixels)
      let window = pixels.clip(output)
      let left = (window.x0 - output.x0) * stride
      let right = (window.x1 - output.x0) * stride
      for y in window.y0 ..< window.y1:
        let row = (y - output.y0) * rowBytes
        for at in int(row + left) ..< int(row + right):
          dst[at] = 0

proc decodeDisplay*(
    work: var Workspace,
    data: openArray[byte],
    canvas: Canvas,
    styles: CodingSet,
    index: PartIndex,
    plan: Plan,
    stored: PixelFormat,
    channels: Channels,
    badTiles: set[uint16],
    stop: StopAsked,
    budget: var Budget,
    output: DisplayOutput,
    dst: var openArray[byte],
    emitted: var bool,
    incomplete: var bool,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Uses the same tile decoder as stored output, keeping the last tile that finished.
  ## Separate channels can repeat samples across tile boundaries, so conversion waits for all
  ## the stored rows. Clear missing rectangles after assembling the output. Even packed RGB
  ## can have samples repeated across the boundary of a missing tile.
  var
    src: seq[byte] = @[]
    fault = j2Ok
    last = -1'i64
  template decodeInto(buffer: untyped) =
    for tile in plan.touched:
      if uint16(tile) notin badTiles:
        result = fault.goOn work.decodeTile(
          data, canvas, styles, index, plan, stored, channels, tile, stop, budget,
          buffer, emitted, incomplete, feature,
        )
        if result != j2Ok:
          break
        last = tile
    if result == j2Ok:
      result = fault

  if output.buffered:
    src = newSeqUninit[byte](int(stored.totalBytes))
    decodeInto(src)
  else:
    decodeInto(dst)
  if emitted:
    let rowBytes = output.bytes div stored.height
    if output.buffered:
      output.conversion.convertRows(stored, src, dst, int(rowBytes))
    dst.clearMissing(canvas, index, plan, badTiles, last, rowBytes div stored.width)
