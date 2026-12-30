## Writes a tile of an output whose components have fewer samples than there are pixels: the
## samples are clipped and looked up at their own number, and the values that are stored are then
## repeated over the pixels that show them.

import
  ./[
    channelrows, channels, coding, grid, palette, pixels, rows, sampling, synthesis,
    types,
  ]

type SpacedArea* = object ## The pixels that a tile writes.
  pixels*: Rect ## The smallest rectangle that holds those of all channels.
  alike*: bool ## Whether each channel has all of them.

func holdsShown[T: Sample](
    plane: WaveScratch[T],
    component: Component,
    image, output: Rect,
    pixelSpacing: int64,
): bool =
  ## Tells whether the plane holds samples of its component that `output` shows, and no others.
  let
    window = plane.rebuilt.window
    repeats = component.repeats(pixelSpacing)
  if repeats.x == 0 or repeats.y == 0:
    result = false
  elif window.empty:
    result = true
  else:
    let all = image.samplesOn(repeats.x, repeats.y)
    let shown = samplesOf(output, repeats.x, repeats.y, all)
    result = window.clip(shown) == window and plane.fits(window)

func checkSpacedPlanes*[T: Sample](
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    image, output: Rect,
    pixelSpacing: int64,
): J2kStatus =
  ## Accepts planes that each hold samples that `output` shows of their component, or none, in the
  ## sample type of the transform. Those that no channel needs are not looked at.
  const other = when T is SomeSignedInt: ctIrreversible else: ctReversible

  result = j2Ok
  if transform == other:
    result = j2InvalidRequest
  else:
    for source in sources:
      let c = source.component
      if not planes[c].holdsShown(components[c], image, output, pixelSpacing):
        result = j2InvalidRequest
    if sources.usesTransform(transform):
      for c in 0 .. 2:
        # One row number and one width serve all three.
        if not planes[c].holdsShown(components[c], image, output, pixelSpacing) or
            planes[c].rebuilt.window != planes[0].rebuilt.window:
          result = j2InvalidRequest

func spacedArea*[T: Sample](
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    sources: openArray[ChannelSource],
    image, output: Rect,
    pixelSpacing: int64,
): SpacedArea =
  ## Tells what `writeSpaced` writes of planes that `checkSpacedPlanes` has accepted.
  result = SpacedArea(alike: true)
  var first = Rect()
  for i, source in sources:
    let c = source.component
    let own =
      components[c].channelPixels(planes[c].rebuilt.window, image, output, pixelSpacing)
    if i == 0:
      first = own
    result.alike = result.alike and own == first and not own.empty
    result.pixels.add own

func nextRow(window, pixels: Rect, y, repeats: int64): int =
  ## The row of `window` that row `y` of `pixels`, its footprint, shows, or -1 when what was made of
  ## a row still stands: the pixel row above shows the same one, `y` lies beside the footprint, or
  ## there is no sample at all.
  result = -1
  if not window.empty:
    let shown = sampleOf(y, repeats, window.y0, window.y1)
    if y == pixels.y0 or shown != sampleOf(y - 1, repeats, window.y0, window.y1):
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

proc placeChannel(
    channel: J2kOutputChannel,
    rows: openArray[byte],
    rowWidth, start, width: int,
    pixelStride: int,
    pixels: var openArray[byte],
) =
  ## Writes the row of a channel in `rows`, which holds `width` values, to `pixels` from pixel
  ## `start` on. The bytes between them stay as they are.
  let first = int(channel.offset) * rowWidth
  template put(Stored: typedesc) =
    place(
      Stored,
      rows.toOpenArray(first, first + width * sizeof(Stored) - 1),
      pixels.toOpenArray(start * pixelStride + int(channel.offset), pixels.high),
      pixelStride,
    )

  if channel.bytes == sizeof(byte):
    put(byte)
  elif channel.bytes == sizeof(uint16):
    put(uint16)
  elif channel.bytes == sizeof(uint32):
    put(uint32)
  else:
    put(uint64)

proc packRow(
    channels: openArray[J2kOutputChannel],
    rows: openArray[byte],
    width: int,
    pixels: var openArray[byte],
) =
  ## Packs the rows of all channels, which are `alike` and stand one after the other in `rows`,
  ## into `width` pixels.
  template pack(count: static int) =
    if channels[0].bytes == sizeof(byte):
      interleave(byte, count, rows, width, pixels)
    elif channels[0].bytes == sizeof(uint16):
      interleave(uint16, count, rows, width, pixels)
    elif channels[0].bytes == sizeof(uint32):
      interleave(uint32, count, rows, width, pixels)
    else:
      interleave(uint64, count, rows, width, pixels)

  if channels.len == 2:
    pack(2)
  elif channels.len == 3:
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
    c, row, rowWidth: int,
    own: Rect,
    repeats: int64,
    indexed: var int,
    bytes: var openArray[byte],
) =
  ## Fills the row that channel `c` has in `bytes`, whose layout `spacedRows` tells for rows of
  ## `rowWidth` pixels, from a row of the samples of its component, each of them shown by
  ## `repeats` pixels. The row starts with the first of `own`, the channel's pixels.
  let
    source = channels.sources[c]
    channel = format.channels[c]
    window = planes[source.component].rebuilt.window
    samples = int(window.x1 - window.x0)
    size = int(channel.bytes)
    pixels = int(channel.offset) * rowWidth # Where the row of pixels starts.
    # Where the row of samples is written: when each is repeated, behind the rows of pixels.
    start =
      if repeats == 1:
        pixels
      else:
        int(format.pixelStride) * rowWidth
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
        own.x0,
        repeats,
        bytes.toOpenArray(pixels, pixels + int(own.x1 - own.x0) * size - 1),
      )

    if size == sizeof(byte):
      widen(byte)
    elif size == sizeof(uint16):
      widen(uint16)
    elif size == sizeof(uint32):
      widen(uint32)
    else:
      widen(uint64)

proc writeSpaced*[T: Sample](
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    channels: Channels,
    area: SpacedArea,
    image, output: Rect,
    pixelSpacing: int64,
    tile: Tile,
    format: PixelFormat,
    data: openArray[byte],
    rows: var openArray[T],
    bytes, dst: var openArray[byte],
) =
  ## Writes `area`, which is not empty, when a channel has fewer samples than pixels: of each
  ## channel the pixels that show the samples in its plane, and no other byte. `tile` tells where
  ## the area lies in `dst`.
  ##
  ## Each channel has a row of pixels in `bytes` that stays for as many pixel rows as show the
  ## same samples. When all channels have the same pixels their rows are packed, and else each is
  ## put in its place by itself.
  template pixelsOf(c: int): Rect =
    if area.alike:
      area.pixels
    else:
      components[c].channelPixels(planes[c].rebuilt.window, image, output, pixelSpacing)

  let packed = area.alike and format.channels.alike
  for y in area.pixels.y0 ..< area.pixels.y1:
    let first = tile.start + int(y - area.pixels.y0) * tile.rowStride
    let past = first + tile.width * tile.pixelStride
    var indexed = -1 # The component whose indices stand at the end of `bytes`.
    if tile.transformed:
      let window = planes[0].rebuilt.window
      let row = window.nextRow(pixelsOf(0), y, components[0].repeats(pixelSpacing).y)
      if row >= 0:
        undoTransform(planes, row, int(window.x1 - window.x0), rows)
    for c, source in channels.sources:
      let
        own = pixelsOf(source.component)
        repeats = components[source.component].repeats(pixelSpacing)
        row = planes[source.component].rebuilt.window.nextRow(own, y, repeats.y)
      if row >= 0:
        fillRow(
          planes, components, channels, format, data, tile.transformed, rows, c, row,
          tile.width, own, repeats.x, indexed, bytes,
        )
      if not packed:
        if y in own.y0 ..< own.y1:
          format.channels[c].placeChannel(
            bytes,
            tile.width,
            int(own.x0 - area.pixels.x0),
            int(own.x1 - own.x0),
            tile.pixelStride,
            dst.toOpenArray(first, past - 1),
          )
    if packed:
      packRow(format.channels, bytes, tile.width, dst.toOpenArray(first, past - 1))
