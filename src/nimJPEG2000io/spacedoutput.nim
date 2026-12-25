## Writes an output whose components have fewer samples than there are pixels: the samples are
## clipped and looked up at their own number, and the values that are stored are then repeated.

import
  ./[
    channelrows, channels, coding, grid, palette, pixels, rows, sampling, synthesis,
    types,
  ]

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

func checkSpacedPlanes*[T: Sample](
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

proc writeSpaced*[T: Sample](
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
