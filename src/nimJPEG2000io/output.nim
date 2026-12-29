## Writes the samples of a tile to their place in the caller's buffer: what `emit` refuses and
## accepts, and the loops for components that have a sample for every pixel. `channelrows` makes
## the rows of the channels, and `spacedoutput` writes components that have fewer samples.

import
  ./[
    budget, channelrows, channels, coding, grid, palette, pixels, rows, spacedoutput,
    synthesis, types,
  ]

export RowScratch, release, scratchBytes

const OutputUnsupportedFeatures* = {j2fPart2AnnexA, j2fPart2AnnexJ}
  ## What `refusal` and `emit` refuse. Annex J defines the component transforms of Part 2.
  ## Annex A stands for a Part 1 transform beside a Part 2 wavelet: which of the two it is
  ## follows from the filter that Annex A's marker segments define.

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
    for source in sources:
      if source.component notin 0 ..< components.len:
        return j2InvalidRequest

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
          component.precision in 1 .. 38 and source.fits(channels.palette)
      if not sound:
        result = j2InvalidRequest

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
    elif format.channels[0].bytes == sizeof(uint16):
      writeAlike(uint16, count, planes, channels.sources, tile, rows, bytes, dst)
    elif format.channels[0].bytes == sizeof(uint32):
      writeAlike(uint32, count, planes, channels.sources, tile, rows, bytes, dst)
    else:
      writeAlike(uint64, count, planes, channels.sources, tile, rows, bytes, dst)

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

proc emitAccepted[T: Sample](
    scratch: var RowScratch,
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    channels: Channels,
    transform: ComponentTransform,
    image, output: Rect,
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
          planes, components, channels.sources, transform, image, output, pixelSpacing
        )
      else:
        checkPlanes(planes, channels.sources, transform, output)
  if result == j2Ok and format.totalBytes > int64(dst.len):
    result = j2BufferTooSmall
  if result == j2Ok:
    # Inside `output`, whose bytes `dst` holds: every size and index below fits an int.
    var area = SpacedArea()
    if spaced:
      area =
        spacedArea(planes, components, channels.sources, image, output, pixelSpacing)
      if area.pixels.empty and not emitted and
          components.hasNoSample(channels.sources, image, pixelSpacing):
        area.pixels = output # Zeros, which no tile would write.
    else:
      area.pixels = planes[channels.sources[0].component].rebuilt.window
    let pixels = area.pixels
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
            planes, components, channels, area, image, output, pixelSpacing, tile,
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
    image, output: Rect,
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
  ## `output`, and that is written. When one has fewer, each plane holds the samples of its
  ## component that lie in the tile and that `output` shows, and each sample is written to all
  ## pixels whose `sampleOf` it is: the `footprint` of the plane. The footprints of two channels can
  ## differ, as a sample beside the seam of two tiles covers pixels behind it. No byte of a channel
  ## outside its footprint is touched, so the tiles can come in any order. A component without any
  ## sample in the picture leaves its channels zero.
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
  ## A channel is stored in one byte up to 8 bits, two up to 16, four up to 32 and eight up
  ## to 38. Multi-byte samples are little-endian, extended by their sign or by zeros.
  ##
  ## A component that no channel needs may have a plane of any sort. The first three are needed
  ## together when there is a transform.
  ##
  ## All planes share one sample type, so one wavelet. Components of different wavelets come
  ## with COC, which will change this signature.
  ##
  ## `transform` is that of the first component's `Style`. `image` is the whole picture in pixels
  ## and `output` the part of it that is wanted, `pixelSpacing` that of the canvas, and `format`
  ## what `pixelFormat` made of `output` and of the sources.
  ##
  ## Charges one work unit a source of `channels`, before they are looked at and also for an
  ## empty window, one for each source and pixel of the smallest rectangle that holds the pixels
  ## written, and the memory of `scratchBytes` for that rectangle, after giving back the charge of
  ## the call before: call `release` when the next one uses another budget. Storage of another size
  ## is dropped, also for an empty window. The list in `format` was charged by `pixelFormat`, and
  ## no second one is made.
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
      planes, components, channels, transform, image, output, pixelSpacing, format,
      data, budget, dst, emitted,
    )
