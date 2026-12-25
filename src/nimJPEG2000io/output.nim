## Writes the samples of a tile to their place in the caller's buffer: component transform, level
## shift, rounding and clipping (T.800 Annex G), then the palette (I.5.3.4), and packing.
## The samples of a component that stands wider than the pixels are clipped and looked up at their
## own number, and the values that are stored are then repeated.

import std/endians
import
  ./[
    budget, channels, coding, colour, grid, palette, pixels, rows, sampling, synthesis,
    types,
  ]

export RowScratch, release, scratchBytes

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
  Clip[T] = object ## How the samples of a channel become the values that are stored.
    least, most: T ## Ends of the channel's range, before the level shift.
    bias: T
      ## Added to a clipped sample: the level shift, and `RoundingBias` for float64.

  Tile = object ## A tile's window, and where it lies in the caller's buffer.
    transformed: bool ## Whether a component transform is to be undone.
    width, height: int
    start: int ## Index of the first byte.
    pixelStride, rowStride: int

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

func empty(r: Rect): bool =
  r.x0 >= r.x1 or r.y0 >= r.y1

func fits[T: Sample](plane: WaveScratch[T], window: Rect): bool =
  ## Tells whether the plane holds the samples of `window`, which is not empty.
  let place = plane.rebuilt
  if place.window == window:
    let lastRow = int64(place.offset) + (window.y1 - window.y0 - 1) * place.stride
    result = lastRow + (window.x1 - window.x0) <= int64(plane.samples.len)
  else:
    result = false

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

func holdsShown[T: Sample](
    plane: WaveScratch[T], component: Component, output: Rect, pixelSpacing: int64
): bool =
  ## Tells whether the plane holds the samples of its component that `output` shows.
  let
    window = plane.rebuilt.window
    repeats = component.repeats(pixelSpacing)
  result =
    repeats.x > 0 and repeats.y > 0 and window.isShown(output, repeats.x, repeats.y) and
    (window.empty or plane.fits(window))

func checkSpacedPlanes[T: Sample](
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    output: Rect,
    pixelSpacing: int64,
): J2kStatus =
  ## Accepts planes that each hold the samples that `output` shows of their component, in the
  ## sample type of the transform. Those that no channel needs are not looked at.
  const other = when T is SomeSignedInt: ctIrreversible else: ctReversible

  result = j2Ok
  if transform == other:
    result = j2InvalidRequest
  else:
    for source in sources:
      let c = source.component
      if not planes[c].holdsShown(components[c], output, pixelSpacing):
        result = j2InvalidRequest
    if sources.usesTransform(transform):
      for c in 0 .. 2:
        # One row number and one width serve all three.
        if not planes[c].holdsShown(components[c], output, pixelSpacing) or
            planes[c].rebuilt.window != planes[0].rebuilt.window:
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

proc writeChannel[T: Sample](
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    palette: Palette,
    data: openArray[byte],
    rows: openArray[T],
    tile: Tile,
    row: int,
    source: ChannelSource,
    channel: J2kOutputChannel,
    indexed: var int,
    indices, pixels: var openArray[byte],
) {.inline.} =
  ## Writes a row of any channel. `pixels` starts at its first sample. `indices` has room for a
  ## row of them if the channel is a column of the palette, and is filled only when it does not
  ## hold those of the channel's component, which `indexed` names.
  if source.column == NoColumn:
    writeDirect(planes, rows, tile, row, source, channel, pixels)
  else:
    if source.component != indexed:
      let clip = indexClip[T](components[source.component], palette.entries)
      indexed = source.component
      clipComponent(planes, rows, tile, indexed, row, clip, uint16, indices, IndexBytes)
    let first = int(palette.values.offset)
    lookUpRow(
      indices,
      data.toOpenArray(first, first + int(palette.values.len) - 1),
      int(palette.entryBytes),
      source,
      pixels,
      tile.pixelStride,
    )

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
  ## there is a palette.
  for row in 0 ..< tile.height:
    let start = tile.start + row * tile.rowStride
    let stop = start + tile.width * tile.pixelStride
    var indexed = -1 # The component whose indices `indices` holds.
    if tile.transformed:
      undoTransform(planes, row, tile.width, rows)
    for c, source in channels.sources:
      writeChannel(
        planes,
        components,
        channels.palette,
        data,
        rows,
        tile,
        row,
        source,
        format.channels[c],
        indexed,
        indices,
        dst.toOpenArray(start + int(format.channels[c].offset), stop - 1),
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

func nextRow(window, output: Rect, y, repeats: int64): int =
  ## The row of `window` that pixel row `y` shows, or -1 when what was made of a row still
  ## stands: the pixel row above shows the same one, or there is no sample at all.
  result = -1
  if not window.empty:
    let shown = sampleOf(y, repeats, window.y0, window.y1)
    if y == output.y0 or shown != sampleOf(y - 1, repeats, window.y0, window.y1):
      result = int(shown - window.y0)

proc place(
    Stored: typedesc, row: openArray[byte], pixels: var openArray[byte], step: int
) =
  ## Writes the values of a row to a channel's place in each pixel, one every `step` bytes.
  const size = sizeof(Stored)
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< row.len div size:
    copyMem(addr pixels[i * step], addr row[i * size], size)
  {.pop.}

proc packRow(format: PixelFormat, rows: openArray[byte], pixels: var openArray[byte]) =
  ## Packs the rows of all channels, which stand one after the other in `rows`, into pixels.
  let width = int(format.width)
  template pack(count: static int) =
    if format.channels[0].bytes == sizeof(byte):
      interleave(byte, count, rows, width, pixels)
    else:
      interleave(uint16, count, rows, width, pixels)

  if not format.channels.alike:
    for channel in format.channels:
      let start = int(channel.offset) * width
      template put(Stored: typedesc) =
        place(
          Stored,
          rows.toOpenArray(start, start + width * sizeof(Stored) - 1),
          pixels.toOpenArray(int(channel.offset), pixels.high),
          int(format.pixelStride),
        )

      if channel.bytes == sizeof(byte):
        put(byte)
      else:
        put(uint16)
  elif format.channels.len == 2:
    pack(2)
  elif format.channels.len == 3:
    pack(3)
  else:
    pack(4)

proc fillRow[T: Sample](
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    channels: Channels,
    format: PixelFormat,
    data: openArray[byte],
    transformed: bool,
    rows: openArray[T],
    c, row: int,
    firstPixel, repeats: int64,
    indexed: var int,
    bytes: var openArray[byte],
) =
  ## Fills the row of pixels that channel `c` has in `bytes`, whose layout `spacedRows` tells, from
  ## a row of the samples of its component, each of them shown by `repeats` pixels.
  let
    source = channels.sources[c]
    channel = format.channels[c]
    window = planes[source.component].rebuilt.window
    samples = int(window.x1 - window.x0)
    size = int(channel.bytes)
    pixels = int(channel.offset * format.width) # Where the row of pixels starts.
    # Where the row of samples is written: when each is repeated, behind the rows of pixels, which
    # take one rowStride together.
    start =
      if repeats == 1:
        pixels
      else:
        int(format.rowStride)
    indexBytes =
      if source.column == NoColumn:
        0
      else:
        samples * IndexBytes
  writeChannel(
    planes,
    components,
    channels.palette,
    data,
    rows,
    Tile(transformed: transformed, width: samples, pixelStride: size),
    row,
    source,
    channel,
    indexed,
    bytes.toOpenArray(bytes.len - indexBytes, bytes.high),
    bytes.toOpenArray(start, start + samples * size - 1),
  )
  if repeats > 1:
    template widen(Stored: typedesc) =
      widenRow(
        Stored,
        bytes.toOpenArray(start, start + samples * size - 1),
        window.x0,
        firstPixel,
        repeats,
        bytes.toOpenArray(pixels, pixels + int(format.width) * size - 1),
      )

    if size == sizeof(byte):
      widen(byte)
    else:
      widen(uint16)

proc writeSpaced[T: Sample](
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    channels: Channels,
    output: Rect,
    pixelSpacing: int64,
    transformed: bool,
    format: PixelFormat,
    data: openArray[byte],
    rows: var openArray[T],
    bytes, dst: var openArray[byte],
) =
  ## Writes all of `output`, which is not empty, when a channel has fewer samples than pixels.
  ## Each channel has a row of pixels in `bytes` that stays for as many pixel rows as show the
  ## same samples.
  let rowStride = int(format.rowStride)
  zeroMem(addr bytes[0], rowStride) # What a component without samples shows.
  for y in output.y0 ..< output.y1:
    var indexed = -1 # The component whose indices stand at the end of `bytes`.
    if transformed:
      let window = planes[0].rebuilt.window
      let row = window.nextRow(output, y, components[0].repeats(pixelSpacing).y)
      if row >= 0:
        undoTransform(planes, row, int(window.x1 - window.x0), rows)
    for c, source in channels.sources:
      let repeats = components[source.component].repeats(pixelSpacing)
      let row = planes[source.component].rebuilt.window.nextRow(output, y, repeats.y)
      if row >= 0:
        fillRow(
          planes, components, channels, format, data, transformed, rows, c, row,
          output.x0, repeats.x, indexed, bytes,
        )
    let first = int(y - output.y0) * rowStride
    packRow(format, bytes, dst.toOpenArray(first, first + rowStride - 1))

proc emitAccepted[T: Sample](
    scratch: var RowScratch,
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    channels: Channels,
    transform: ComponentTransform,
    output: Rect,
    pixelSpacing: int64,
    format: PixelFormat,
    data: openArray[byte],
    budget: var Budget,
    dst: var openArray[byte],
    emitted: var bool,
): J2kStatus =
  ## The part of `emit` that follows `refusal`.
  let spaced = components.isSpaced(channels.sources, pixelSpacing)
  result = j2Ok
  if not format.describes(output, components, channels.sources, pixelSpacing):
    result = j2InvalidRequest
  if result == j2Ok:
    result = checkSources(components, channels, data.len)
  if result == j2Ok and planes.len != components.len:
    result = j2InvalidRequest
  if result == j2Ok:
    result =
      if spaced:
        checkSpacedPlanes(
          planes, components, channels.sources, transform, output, pixelSpacing
        )
      else:
        checkPlanes(planes, channels.sources, transform, output)
  if result == j2Ok and format.totalBytes > int64(dst.len):
    result = j2BufferTooSmall
  if result == j2Ok:
    # Inside `output`, whose bytes `dst` holds: every size and index below fits an int.
    let pixels =
      if spaced:
        output
      else:
        planes[channels.sources[0].component].rebuilt.window
    let filled = not pixels.empty
    let (width, height) =
      if filled:
        (pixels.x1 - pixels.x0, pixels.y1 - pixels.y0)
      else:
        (0'i64, 0'i64)
    result = budget.charge(costWork, width * height * int64(channels.sources.len))
    if result == j2Ok:
      result = reserve[T](
        scratch, pixels, pixelSpacing, components, format.channels, channels.sources,
        transform, budget,
      )
    if result == j2Ok and filled:
      if not emitted: # There are pixels, so `dst` has a first byte.
        zeroMem(addr dst[0], int(format.totalBytes))
        emitted = true
      let left = (pixels.x0 - output.x0) * format.pixelStride
      let top = (pixels.y0 - output.y0) * format.rowStride
      let tile = Tile(
        transformed: channels.sources.usesTransform(transform),
        width: int(width),
        height: int(height),
        start: int(top + left),
        pixelStride: int(format.pixelStride),
        rowStride: int(format.rowStride),
      )
      template write(rows: untyped) =
        if spaced:
          writeSpaced(
            planes, components, channels, output, pixelSpacing, tile.transformed,
            format, data, rows, scratch.bytes, dst,
          )
        else:
          writeTile(
            planes, components, channels, format, data, tile, rows, scratch.bytes, dst
          )

      when T is SomeSignedInt:
        write(scratch.whole)
      else:
        write(scratch.real)

proc emit*[T: Sample](
    scratch: var RowScratch,
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    channels: Channels,
    transform: ComponentTransform,
    output: Rect,
    pixelSpacing: int64,
    format: PixelFormat,
    data: openArray[byte],
    budget: var Budget,
    dst: var openArray[byte],
    emitted: var bool,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Writes the pixels of `output` that lie in a tile into `dst`, which holds the whole picture.
  ## `emitted` tells whether a tile of it was written before. The first one that has pixels sets
  ## it, and all other pixels to zero; later the bytes of other pixels are not touched.
  ## `planes` has one entry a component, after `reconstruct`. They are not changed, so a tile
  ## can be emitted again with the same result.
  ##
  ## When each channel's component has a sample for every pixel, all planes hold one window of
  ## `output`, and that is written. When one has fewer, the tile is the whole picture: each
  ## plane holds the samples of its component that `output` shows, and each sample is written to
  ## all pixels whose `sampleOf` it is. A component without any sample gives zeros.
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
  ## in pixels, `pixelSpacing` that of the canvas, and `format` what `pixelFormat` made of
  ## `output` and of the sources.
  ##
  ## Charges one work unit a source of `channels`, before they are looked at and also for an
  ## empty window, one a value written, and the memory of `scratchBytes` for the pixels written,
  ## after giving back the charge of the call before: call `release` when the next one uses
  ## another budget. Storage of another size is dropped, also for an empty window. The list in
  ## `format` was charged by `pixelFormat`, and no second one is made.
  ##
  ## Returns what `refusal` does, `j2BufferTooSmall` for a `dst` shorter than the picture,
  ## `j2LimitReached` past the budget, and `j2InvalidRequest` for arguments that do not belong
  ## together. Nothing is written then.
  result = scratch.release(budget)
  if result == j2Ok:
    # A file can name very many sources, and every tile has them walked.
    result = budget.charge(costWork, int64(channels.sources.len))
  if result == j2Ok:
    result = refusal(components, channels.sources, transform, feature)
  if result == j2Ok:
    result = scratch.emitAccepted(
      planes, components, channels, transform, output, pixelSpacing, format, data,
      budget, dst, emitted,
    )
