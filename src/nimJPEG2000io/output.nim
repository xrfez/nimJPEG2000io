## Writes the samples of a tile to their place in the caller's buffer: component transform, level
## shift, rounding and clipping (T.800 Annex G), then the palette (I.5.3.4), and packing.

import std/endians
import ./[budget, channels, coding, colour, grid, palette, pixels, synthesis, types]

const
  OutputUnsupportedFeatures* =
    PixelsUnsupportedFeatures + {j2fPart2AnnexA, j2fPart2AnnexJ}
    ## What `refusal` and `emit` refuse. Annex J defines the component transforms of Part 2.
    ## Annex A stands for a Part 1 transform beside a Part 2 wavelet: which of the two it is
    ## follows from the filter that Annex A's marker segments define.

  # 1.5 * 2^52. A float64 of this size has no fraction bits, so adding a small number rounds
  # that to a whole one, and the low bits of the sum are its two's complement.
  RoundingBias = 6755399441055744.0

type
  RowScratch* = object
    ## The rows `emit` works in, used again for every row and tile: for two to four channels
    ## of one width a row of bytes each, or for a palette one row of indices, and for a
    ## component transform three rows of samples. Keep one
    ## owner.
    bytes: seq[byte] ## Channels to be packed, or palette indices: no picture needs both.
    whole: seq[int64] ## Transformed rows of the reversible transform.
    real: seq[float64] ## Transformed rows of the irreversible one.
    charged: int64 ## Bytes charged to the budget of the last `emit`.

  Clip[T] = object ## How the samples of a channel become the values that are stored.
    least, most: T ## Ends of the channel's range, before the level shift.
    bias: T
      ## Added to a clipped sample: the level shift, and `RoundingBias` for float64.

  Tile = object ## A tile's window, and where it lies in the caller's buffer.
    transformed: bool ## Whether a component transform is to be undone.
    width, height: int
    start: int ## Index of the first byte.
    pixelStride, rowStride: int

func usesPalette(sources: openArray[ChannelSource]): bool =
  result = false
  for source in sources:
    if source.column != NoColumn:
      return true

func packsApart(
    channels: openArray[J2kOutputChannel], sources: openArray[ChannelSource]
): bool =
  ## Tells whether `emit` clips a picture's channels into rows of their own and then packs
  ## those, which is fastest for two to four channels of one width. All others are written
  ## in place, and so are those of a palette, whose values are looked up one at a time.
  result = channels.len in 2 .. 4 and not sources.usesPalette
  if result:
    for channel in channels:
      result = result and channel.bytes == channels[0].bytes

func scratchBytes*(
    width: int64,
    channels: openArray[J2kOutputChannel],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    bytes: var int64,
): J2kStatus {.raises: [].} =
  ## Counts the memory `emit` needs for tiles of up to `width` samples a row, with `channels`
  ## as `pixelFormat` lists them for `sources`: a row of two bytes a sample when a source is a
  ## column of the palette, or else a row of bytes for each of two to four channels that take
  ## the same number of bytes, or else none. A `transform` other than `ctNone` adds three rows
  ## of eight-byte samples, which hold the transformed values. Negative counts return
  ## `j2InvalidRequest`, a count beyond int64 `j2LimitReached`, and both leave `bytes`
  ## unchanged.
  var column = 0'i64 # Bytes for one sample of each row.
  result = j2Ok
  if sources.usesPalette:
    column = IndexBytes
  elif packsApart(channels, sources):
    result = checkedMul(int64(channels.len), channels[0].bytes, column)
  if result == j2Ok and transform != ctNone:
    result = checkedAdd(column, 3 * sizeof(int64), column)
  if result == j2Ok:
    result = checkedMul(width, column, bytes)

proc release*(scratch: var RowScratch, budget: var Budget): J2kStatus {.raises: [].} =
  ## Returns the memory charge to the budget that `emit` charged. The storage stays for an
  ## `emit` of the same count, which charges it again.
  result = budget.releaseMemory(scratch.charged)
  if result == j2Ok:
    scratch.charged = 0

proc reserve[T: Sample](
    scratch: var RowScratch,
    width: int64,
    channels: openArray[J2kOutputChannel],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    budget: var Budget,
): J2kStatus =
  ## Charges the count of `scratchBytes` and makes the rows exactly that large. Larger storage
  ## is not used again, as no budget would see what it holds beyond the count.
  var needed = 0'i64
  result = scratchBytes(width, channels, sources, transform, needed)
  if result == j2Ok:
    let samples =
      if transform == ctNone:
        0'i64
      else:
        3 * width
    let wholeCount = when T is SomeSignedInt: samples else: 0'i64
    let realCount = when T is SomeFloat: samples else: 0'i64
    let byteCount = needed - samples * sizeof(int64)
    let same =
      scratch.bytes.len == byteCount and scratch.whole.len == wholeCount and
      scratch.real.len == realCount
    if not same:
      # Drop the old storage first, so that the two are never live together.
      scratch.bytes = @[]
      scratch.whole = @[]
      scratch.real = @[]
    result = budget.charge(costMemory, needed)
    if result == j2Ok:
      scratch.charged = needed
      if not same:
        scratch.bytes = newSeq[byte](int(byteCount))
        scratch.whole = newSeq[int64](int(wholeCount))
        scratch.real = newSeq[float64](int(realCount))

func checkTransform(
    components: openArray[Component],
    transform: ComponentTransform,
    feature: var J2kFeature,
): J2kStatus =
  result = j2Ok
  case transform
  of ctNone:
    discard
  of ctPart1:
    feature = j2fPart2AnnexA
    result = j2UnsupportedFeature
  of ctPart2:
    feature = j2fPart2AnnexJ
    result = j2UnsupportedFeature
  of ctReversible, ctIrreversible:
    # T.800 G.2 and G.3: three components with one separation and one bit depth. Their signs
    # may differ: G.1.2 shifts each component by its own.
    if components.len < 3:
      result = j2BadHeader
    else:
      let first = components[0]
      for c in 1 .. 2:
        let other = components[c]
        let sameSpacing = other.dx == first.dx and other.dy == first.dy
        if not sameSpacing or other.precision != first.precision:
          result = j2BadHeader

func refusal*(
    components: openArray[Component],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Tells from the headers whether `emit` can write a picture whose channels come from
  ## `sources`. `transform` is that of the first component's `Style`.
  ##
  ## Returns `j2BadHeader` for a Part 1 transform when there are no three components or the
  ## first three differ in spacing or depth, also when no channel needs them. Returns
  ## `j2UnsupportedFeature` for one of `OutputUnsupportedFeatures`, named in `feature`, and
  ## `j2InvalidRequest` for a source whose component is not there. `feature` is unchanged
  ## unless it is named.
  result = checkTransform(components, transform, feature)
  if result == j2Ok:
    result = refusal(components, sources, feature)

func checkSources(
    components: openArray[Component], channels: Channels, dataLen: int
): J2kStatus =
  ## Accepts what `readChannels` makes of `components` and a file of `dataLen` bytes, once
  ## `refusal` has found every component. What is read from the file later follows from these
  ## numbers.
  if channels.sources.usesPalette and not channels.palette.fits(dataLen):
    result = j2InvalidRequest
  else:
    result = j2Ok
    for source in channels.sources:
      let component = components[source.component]
      let sound =
        if source.column == NoColumn:
          source.depth == component.precision and source.signed == component.signed
        else:
          component.precision >= 1 and source.fits(channels.palette)
      if not sound:
        result = j2InvalidRequest

func checkTarget(
    sources: openArray[ChannelSource], output: Rect, format: PixelFormat
): J2kStatus =
  ## Accepts what `pixelFormat` makes of `output` and `sources`. The samples were charged
  ## when the caller asked it, so here they count against no limit.
  var unlimited: Budget
  var expected: PixelFormat
  discard initBudget(0, 0, high(int64), unlimited) # Only a negative limit fails.
  result = pixelFormat(output, sources, unlimited, expected)
  if result != j2Ok or format != expected:
    result = j2InvalidRequest

func fits[T: Sample](plane: WaveScratch[T], window: Rect): bool =
  ## Tells whether the plane holds the samples of `window`, which is not empty.
  let place = plane.rebuilt
  if place.window == window:
    let lastRow = int64(place.offset) + (window.y1 - window.y0 - 1) * place.stride
    result = lastRow + (window.x1 - window.x0) <= int64(plane.samples.len)
  else:
    result = false

func empty(r: Rect): bool =
  r.x0 >= r.x1 or r.y0 >= r.y1

func usesTransform(
    sources: openArray[ChannelSource], transform: ComponentTransform
): bool =
  ## Whether a channel comes from the three components that the transform is for.
  result = false
  if transform != ctNone:
    for source in sources:
      if source.component < 3:
        return true

func checkPlanes[T: Sample](
    planes: openArray[WaveScratch[T]],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    output: Rect,
): J2kStatus =
  ## Accepts planes that all hold one window inside `output`, or all none, in the sample type
  ## of the transform. Those that no channel needs are not looked at.
  const other = when T is SomeSignedInt: ctIrreversible else: ctReversible
  let window = planes[sources[0].component].rebuilt.window

  func sound(plane: WaveScratch[T]): bool =
    if window.empty:
      plane.rebuilt.window.empty
    else:
      plane.fits(window)

  result = j2Ok
  if transform == other:
    result = j2InvalidRequest
  elif not window.empty and (
    window.x0 < output.x0 or window.y0 < output.y0 or window.x1 > output.x1 or
    window.y1 > output.y1
  ):
    result = j2InvalidRequest
  else:
    for source in sources:
      if not sound(planes[source.component]):
        result = j2InvalidRequest
    if sources.usesTransform(transform):
      for c in 0 .. 2:
        if not sound(planes[c]):
          result = j2InvalidRequest

func levelShift(depth: int64, signed: bool): int64 =
  ## An unsigned component is shifted by half its range (T.800 G-2), a signed one is not.
  if signed:
    0
  else:
    1'i64 shl (depth - 1)

func clipOf[T: Sample](depth: int64, signed: bool): Clip[T] =
  ## What a component stores for a sample.
  let half = 1'i64 shl (depth - 1)
  let shift = T(levelShift(depth, signed))
  let bias =
    when T is SomeFloat:
      RoundingBias + shift
    else:
      shift
  result = Clip[T](least: T(-half), most: T(half - 1), bias: bias)

func indexClip[T: Sample](component: Component, entries: int64): Clip[T] =
  ## What a component stores for a sample, held to the entries of the palette. The standard
  ## does not say what an index without an entry selects, nor what a negative one does: here
  ## it is the entry nearest to it, the last or the first.
  let shift = levelShift(component.precision, component.signed)
  result = clipOf[T](component.precision, component.signed)
  result.least = max(result.least, T(-shift))
  result.most = min(result.most, T(entries - 1 - shift))

func storedValue[T: Sample](clip: Clip[T], sample: T): int64 {.inline.} =
  ## Returns a number whose low 16 bits are the stored value of a sample.
  # Clipped before anything is added or converted, so that no value is too large for it. No
  # comparison holds for NaN: the first one has to be the one that keeps the sample.
  let raised = if sample > clip.least: sample else: clip.least
  let clipped = if raised < clip.most: raised else: clip.most
  when T is SomeFloat:
    result = cast[int64](clipped + clip.bias)
  else:
    result = clipped +% clip.bias

proc clipRow[T: Sample](
    samples: openArray[T],
    clip: Clip[T],
    Stored: typedesc,
    bytes: var openArray[byte],
    step: int,
) {.inline.} =
  ## Writes the samples of a channel as `emit` stores them, one every `step` bytes from the
  ## start of `bytes`, which has room for all. A `step` that the compiler knows lets it write
  ## whole vectors.
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< samples.len:
    let value = cast[Stored](clip.storedValue(samples[i]))
    when Stored is byte:
      bytes[i * step] = value
    else:
      littleEndian16(addr bytes[i * step], addr value) # Also right at an odd address.
  {.pop.}

proc interleave(
    Stored: typedesc,
    count: static int,
    rows: openArray[byte],
    width: int,
    pixels: var openArray[byte],
) {.inline.} =
  ## Packs `count` rows of `width` values as large as `Stored` into pixels.
  const size = sizeof(Stored)
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< width:
    for c in 0 ..< count:
      copyMem(
        addr pixels[(count * i + c) * size], addr rows[(c * width + i) * size], size
      )
  {.pop.}

func rowStart[T: Sample](plane: WaveScratch[T], row: int): int =
  ## Where a row of the rebuilt window starts. The planes of one window lie at different
  ## places when their level counts differ, so each is asked for its own.
  plane.rebuilt.offset + row * plane.rebuilt.stride

template storedRow(plane, row, width: untyped): untyped =
  ## The samples of a component, as `reconstruct` left them.
  plane.samples.toOpenArray(plane.rowStart(row), plane.rowStart(row) + width - 1)

template transformedRow(rows, component, width: untyped): untyped =
  ## The samples of one of the first three components after the component transform.
  rows.toOpenArray(component * width, (component + 1) * width - 1)

proc undoTransform[T: Sample](
    planes: openArray[WaveScratch[T]], row, width: int, rows: var openArray[T]
) =
  ## Reads from the planes and writes to `rows` in one pass, so that the planes stay as they
  ## are.
  template undo(transform: untyped) =
    transform(
      storedRow(planes[0], row, width),
      storedRow(planes[1], row, width),
      storedRow(planes[2], row, width),
      transformedRow(rows, 0, width),
      transformedRow(rows, 1, width),
      transformedRow(rows, 2, width),
    )

  when T is SomeSignedInt:
    undo(undoRct)
  else:
    undo(undoIct)

proc clipComponent[T: Sample](
    planes: openArray[WaveScratch[T]],
    rows: openArray[T],
    tile: Tile,
    component, row: int,
    clip: Clip[T],
    Stored: typedesc,
    bytes: var openArray[byte],
    step: int,
) {.inline.} =
  ## Runs `clipRow` on a row of a component, transformed if the transform is for it.
  if tile.transformed and component < 3:
    clipRow(transformedRow(rows, component, tile.width), clip, Stored, bytes, step)
  else:
    clipRow(storedRow(planes[component], row, tile.width), clip, Stored, bytes, step)

proc writeAlike[T: Sample](
    Stored: typedesc,
    count: static int,
    planes: openArray[WaveScratch[T]],
    sources: openArray[ChannelSource],
    tile: Tile,
    rows: var openArray[T],
    packed, dst: var openArray[byte],
) =
  ## Writes a tile of `count` channels that are components, all stored as `Stored`. One alone
  ## goes straight to its place, and several are clipped apart in `packed` first.
  const size = sizeof(Stored)
  let rowBytes = tile.width * size
  var clips: array[count, Clip[T]]
  for c in 0 ..< count:
    clips[c] = clipOf[T](sources[c].depth, sources[c].signed)
  for row in 0 ..< tile.height:
    let start = tile.start + row * tile.rowStride
    let stop = start + tile.width * tile.pixelStride
    if tile.transformed:
      undoTransform(planes, row, tile.width, rows)
    when count == 1:
      clipComponent(
        planes,
        rows,
        tile,
        sources[0].component,
        row,
        clips[0],
        Stored,
        dst.toOpenArray(start, stop - 1),
        size,
      )
    else:
      for c in 0 ..< count:
        clipComponent(
          planes,
          rows,
          tile,
          sources[c].component,
          row,
          clips[c],
          Stored,
          packed.toOpenArray(c * rowBytes, (c + 1) * rowBytes - 1),
          size,
        )
      interleave(Stored, count, packed, tile.width, dst.toOpenArray(start, stop - 1))

proc writeDirect[T: Sample](
    planes: openArray[WaveScratch[T]],
    rows: openArray[T],
    tile: Tile,
    row: int,
    source: ChannelSource,
    channel: J2kOutputChannel,
    pixels: var openArray[byte],
) =
  ## Writes a row of a channel that is a component. `pixels` starts at its first sample.
  template clip(Stored: typedesc) =
    clipComponent(
      planes,
      rows,
      tile,
      source.component,
      row,
      clipOf[T](source.depth, source.signed),
      Stored,
      pixels,
      tile.pixelStride,
    )

  if channel.bytes == sizeof(byte):
    clip(byte)
  else:
    clip(uint16)

proc writeMixed[T: Sample](
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    channels: Channels,
    format: PixelFormat,
    data: openArray[byte],
    tile: Tile,
    rows: var openArray[T],
    indices, dst: var openArray[byte],
) =
  ## Writes a tile of any channels, each one in place. `indices` has room for a row of them if
  ## there is a palette, and is filled again only when another component selects.
  let palette = channels.palette
  for row in 0 ..< tile.height:
    let start = tile.start + row * tile.rowStride
    let stop = start + tile.width * tile.pixelStride
    var indexed = -1 # The component whose indices `indices` holds.
    if tile.transformed:
      undoTransform(planes, row, tile.width, rows)
    for c, source in channels.sources:
      template pixels(): untyped =
        dst.toOpenArray(start + int(format.channels[c].offset), stop - 1)

      if source.column == NoColumn:
        writeDirect(planes, rows, tile, row, source, format.channels[c], pixels())
      else:
        if source.component != indexed:
          let clip = indexClip[T](components[source.component], palette.entries)
          indexed = source.component
          clipComponent(
            planes, rows, tile, indexed, row, clip, uint16, indices, IndexBytes
          )
        let first = int(palette.values.offset)
        lookUpRow(
          indices,
          data.toOpenArray(first, first + int(palette.values.len) - 1),
          int(palette.entryBytes),
          source,
          pixels(),
          tile.pixelStride,
        )

proc writeTile[T: Sample](
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    channels: Channels,
    format: PixelFormat,
    data: openArray[byte],
    tile: Tile,
    rows: var openArray[T],
    bytes, dst: var openArray[byte],
) =
  ## Chooses the loop that writes the tile: once, as a choice for each row costs a narrow tile
  ## a tenth of its time.
  template alike(count: static int) =
    if format.channels[0].bytes == sizeof(byte):
      writeAlike(byte, count, planes, channels.sources, tile, rows, bytes, dst)
    else:
      writeAlike(uint16, count, planes, channels.sources, tile, rows, bytes, dst)

  if channels.sources.len == 1 and not channels.sources.usesPalette:
    alike(1)
  elif not packsApart(format.channels, channels.sources):
    writeMixed(planes, components, channels, format, data, tile, rows, bytes, dst)
  elif channels.sources.len == 2:
    alike(2)
  elif channels.sources.len == 3:
    alike(3)
  else:
    alike(4)

proc emit*[T: Sample](
    scratch: var RowScratch,
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    channels: Channels,
    transform: ComponentTransform,
    output: Rect,
    format: PixelFormat,
    data: openArray[byte],
    budget: var Budget,
    dst: var openArray[byte],
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Writes the rebuilt window of a tile into `dst`, which holds the whole picture. Bytes outside
  ## the window are not touched. `planes` has one entry a component, after `reconstruct`. They
  ## are not changed, so a tile can be emitted again with the same result.
  ##
  ## Each sample is clipped to the depth and sign of its own component, and level shifted when
  ## that is unsigned. A float64 sample is rounded to the nearest whole number, a half to the
  ## one stored as an even value, and NaN gives the lowest value. A transform works on the
  ## first three components, and the others stay as they are.
  ##
  ## Then the `channels` are made from the components, in the order of their sources: what a
  ## channel is, colour or opacity, moves and changes nothing. A channel is a component as it
  ## stands, or the column of the palette's entry that the component's stored value selects,
  ## counted from 0. A value past the last entry selects the last one, and a negative one the
  ## first: the standard gives no rule for either. The palette is read from `data`, the bytes
  ## that `readChannels` had.
  ##
  ## A channel is stored in one byte up to 8 bits and in two up to 16, the low one first,
  ## extended by its sign or by zeros.
  ##
  ## A component that no channel needs may have a plane of any sort. The first three are needed
  ## together when there is a transform.
  ##
  ## All planes share one sample type, so one wavelet. Components of different wavelets come
  ## with COC, which will change this signature.
  ##
  ## `transform` is that of the first component's `Style`. `output` is the picture's rectangle
  ## in the coordinates of the windows, and `format` what `pixelFormat` made of it and of the
  ## sources.
  ##
  ## Charges one work unit a sample written and the memory of `scratchBytes` for the window's width,
  ## after giving back the charge of the call before: call `release` when the next one uses
  ## another budget. Storage of another size is dropped, also for an empty window.
  ##
  ## Returns what `refusal` does, `j2BufferTooSmall` for a `dst` shorter than the picture,
  ## `j2LimitReached` past the budget, and `j2InvalidRequest` for arguments that do not belong
  ## together. Nothing is written then.
  result = scratch.release(budget)
  if result == j2Ok:
    result = refusal(components, channels.sources, transform, feature)
  if result == j2Ok:
    result = checkTarget(channels.sources, output, format)
  if result == j2Ok:
    result = checkSources(components, channels, data.len)
  if result == j2Ok and planes.len != components.len:
    result = j2InvalidRequest
  if result == j2Ok:
    result = checkPlanes(planes, channels.sources, transform, output)
  if result == j2Ok and format.totalBytes > int64(dst.len):
    result = j2BufferTooSmall
  if result == j2Ok:
    # Inside `output`, whose bytes `dst` holds: every size and index below fits an int.
    let window = planes[channels.sources[0].component].rebuilt.window
    let filled = not window.empty
    let width =
      if filled:
        window.x1 - window.x0
      else:
        0'i64
    let height =
      if filled:
        window.y1 - window.y0
      else:
        0'i64
    result = budget.charge(costWork, width * height * int64(channels.sources.len))
    if result == j2Ok:
      result =
        reserve[T](scratch, width, format.channels, channels.sources, transform, budget)
    if result == j2Ok and filled:
      let left = (window.x0 - output.x0) * format.pixelStride
      let top = (window.y0 - output.y0) * format.rowStride
      let tile = Tile(
        transformed: channels.sources.usesTransform(transform),
        width: int(width),
        height: int(height),
        start: int(top + left),
        pixelStride: int(format.pixelStride),
        rowStride: int(format.rowStride),
      )
      when T is SomeSignedInt:
        writeTile(
          planes, components, channels, format, data, tile, scratch.whole,
          scratch.bytes, dst,
        )
      else:
        writeTile(
          planes, components, channels, format, data, tile, scratch.real, scratch.bytes,
          dst,
        )
