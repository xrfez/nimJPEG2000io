## The rows that a tile's samples pass through on their way to the caller's buffer: how many a
## picture needs, how large they are, and their storage. What is in them is for `emit`.

import ./[budget, channels, coding, grid, palette, pixels, sampling, synthesis, types]

type
  RowScratch* = object
    ## The rows `emit` works in, used again for every row and tile: for two to four channels
    ## of one width a row of bytes each, or for a palette one row of indices, and for a
    ## component transform three rows of samples. When a component is spaced wider than the
    ## pixels: a row of the tile's pixels for each channel, one of samples and one of indices.
    ## Keep one owner.
    bytes*: seq[byte]
      ## Channels to be packed, or palette indices, or as `spacedRows` says.
    whole*: seq[int64] ## Transformed rows of the reversible transform.
    real*: seq[float64] ## Transformed rows of the irreversible one.
    charged: int64 ## Bytes charged to the budget of the last `emit`.

  RowCounts = object ## The sizes of the rows of a `RowScratch`.
    bytes, samples: int64

func usesPalette*(sources: openArray[ChannelSource]): bool =
  ## Whether a channel is a column of the palette.
  result = false
  for source in sources:
    if source.column != NoColumn:
      return true

func alike*(channels: openArray[J2kOutputChannel]): bool =
  ## Tells whether these are two to four channels of one width, which `interleave` packs.
  result = channels.len in 2 .. 4
  if result:
    for channel in channels:
      result = result and channel.bytes == channels[0].bytes

func packsApart*(
    channels: openArray[J2kOutputChannel], sources: openArray[ChannelSource]
): bool =
  ## Tells whether `emit` clips a picture's channels into rows of their own and then packs
  ## those, which is fastest for two to four channels of one width. All others are written
  ## in place, and so are those of a palette, whose values are looked up one at a time.
  ## Only for channels that all have a sample for each pixel.
  channels.alike and not sources.usesPalette

func isSpaced*(
    components: openArray[Component],
    sources: openArray[ChannelSource],
    pixelSpacing: int64,
): bool =
  ## Whether a channel comes from a component that has fewer samples than there are pixels.
  result = false
  for source in sources:
    if components[source.component].repeats(pixelSpacing) != (1'i64, 1'i64):
      return true

func channelPixels*(
    component: Component, window, image, output: Rect, pixelSpacing: int64
): Rect {.inline.} =
  ## The pixels of `output` that show the samples `window` of a component, those of one tile.
  ## `image` is the whole picture in pixels. `Rect()` without a sample, and for a spacing that is
  ## no multiple of `pixelSpacing`.
  let repeats = component.repeats(pixelSpacing)
  if repeats.x == 0 or repeats.y == 0:
    result = Rect()
  else:
    result = footprint(
      window, image.samplesOn(repeats.x, repeats.y), output, repeats.x, repeats.y
    )

func add*(pixels: var Rect, more: Rect) =
  ## Widens `pixels` to the smallest rectangle that holds `more` as well. An empty one adds
  ## nothing.
  if more.x0 < more.x1 and more.y0 < more.y1:
    if pixels.x0 < pixels.x1 and pixels.y0 < pixels.y1:
      pixels = Rect(
        x0: min(pixels.x0, more.x0),
        y0: min(pixels.y0, more.y0),
        x1: max(pixels.x1, more.x1),
        y1: max(pixels.y1, more.y1),
      )
    else:
      pixels = more

func hasNoSample*(
    components: openArray[Component],
    sources: openArray[ChannelSource],
    image: Rect,
    pixelSpacing: int64,
): bool =
  ## Tells whether no channel has a sample in the whole picture, `image` in pixels. All of its
  ## pixels are then zero, and no tile has any of its own.
  result = true
  for source in sources:
    let repeats = components[source.component].repeats(pixelSpacing)
    if repeats.x > 0 and repeats.y > 0:
      let all = image.samplesOn(repeats.x, repeats.y)
      if all.x0 < all.x1 and all.y0 < all.y1:
        return false

func denseRows(
    width: int64,
    channels: openArray[J2kOutputChannel],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    rows: var RowCounts,
): J2kStatus =
  ## Counts the rows of a picture whose channels have a sample for each pixel.
  var perSample = 0'i64 # Bytes of all rows together for one sample of each.
  result = j2Ok
  if sources.usesPalette:
    perSample = IndexBytes
  elif packsApart(channels, sources):
    result = checkedMul(int64(channels.len), channels[0].bytes, perSample)
  if result == j2Ok:
    result = checkedMul(width, perSample, rows.bytes)
  if result == j2Ok and transform != ctNone:
    result = checkedMul(width, 3, rows.samples)

func shownWidth(output: Rect, repeats: int64): int64 =
  ## The most samples that a row of `output` shows. There is one less when the picture begins
  ## between two samples: its first pixels then show the same one as those behind them.
  const all = Rect(x1: high(int64), y1: high(int64))
  let shown = samplesOf(output, repeats, 1, all)
  shown.x1 - shown.x0

func spacedRows(
    output: Rect,
    pixelSpacing: int64,
    components: openArray[Component],
    channels: openArray[J2kOutputChannel],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    rows: var RowCounts,
): J2kStatus =
  ## Counts the rows of a picture with a channel that has fewer samples than pixels: those of
  ## pixels for each channel, in their order, then one for the values of a channel before
  ## they are repeated, and last one for the indices of a component. These two have room for the
  ## longest that is needed.
  var pixelBytes, values, indices = 0'i64
  result = j2Ok
  for c, source in sources:
    let repeats = components[source.component].repeats(pixelSpacing)
    if repeats.x == 0 or repeats.y == 0:
      return j2InvalidRequest
    let shown = shownWidth(output, repeats.x)
    var needed = 0'i64
    if repeats.x > 1:
      result = checkedMul(shown, channels[c].bytes, needed)
      values = max(values, needed)
    if result == j2Ok and source.column != NoColumn:
      result = checkedMul(shown, IndexBytes, needed)
      indices = max(indices, needed)
    if result == j2Ok:
      result = checkedAdd(pixelBytes, channels[c].bytes, pixelBytes)
    if result != j2Ok:
      return
  result = checkedMul(output.x1 - output.x0, pixelBytes, rows.bytes)
  for more in [values, indices]:
    if result == j2Ok:
      result = checkedAdd(rows.bytes, more, rows.bytes)
  if result == j2Ok and transform != ctNone:
    let repeats = components[0].repeats(pixelSpacing) # The three have one spacing.
    if repeats.x == 0:
      result = j2InvalidRequest
    else:
      result = checkedMul(shownWidth(output, repeats.x), 3, rows.samples)

func countRows(
    pixels: Rect,
    pixelSpacing: int64,
    components: openArray[Component],
    channels: openArray[J2kOutputChannel],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    rows: var RowCounts,
): J2kStatus =
  ## Counts the rows of `scratchBytes`.
  let written =
    if pixels.y0 >= pixels.y1:
      Rect()
    else:
      pixels # Without rows no width.
  if components.isSpaced(sources, pixelSpacing):
    result =
      spacedRows(written, pixelSpacing, components, channels, sources, transform, rows)
  else:
    result = denseRows(written.x1 - written.x0, channels, sources, transform, rows)

func total(rows: RowCounts, bytes: var int64): J2kStatus =
  ## Adds up the bytes of all rows.
  var sampleBytes = 0'i64
  result = checkedMul(rows.samples, sizeof(int64), sampleBytes)
  if result == j2Ok:
    result = checkedAdd(rows.bytes, sampleBytes, bytes)

func scratchBytes*(
    pixels: Rect,
    pixelSpacing: int64,
    components: openArray[Component],
    channels: openArray[J2kOutputChannel],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    bytes: var int64,
): J2kStatus {.raises: [].} =
  ## Counts the memory `emit` needs to write `pixels`, the smallest rectangle that holds all that a
  ## tile has of the output, with `channels` as `pixelFormat` lists them for `sources`. The
  ## components of these are there. `pixelSpacing` is that of the canvas.
  ##
  ## When every channel has a sample for each pixel, that is a row of two bytes a pixel when a
  ## source is a column of the palette, or else a row of bytes for each of two to four channels
  ## that take the same number of bytes, or else none. When one has fewer samples, it is a row of
  ## pixels for each channel, one of stored values for the longest row of samples that is
  ## repeated along it, and one of two bytes a sample for the palette. A `transform` other than
  ## `ctNone` adds three rows of eight-byte samples, which hold the transformed values.
  ##
  ## Nothing is needed without pixels. Negative counts, and a spacing that is no multiple of
  ## `pixelSpacing`, return `j2InvalidRequest`, a count beyond int64 `j2LimitReached`, and both
  ## leave `bytes` unchanged.
  var rows: RowCounts
  result =
    countRows(pixels, pixelSpacing, components, channels, sources, transform, rows)
  if result == j2Ok:
    result = rows.total(bytes)

proc release*(scratch: var RowScratch, budget: var Budget): J2kStatus {.raises: [].} =
  ## Returns the memory charge to the budget that `emit` charged. The storage stays for an
  ## `emit` of the same count, which charges it again.
  result = budget.releaseMemory(scratch.charged)
  if result == j2Ok:
    scratch.charged = 0

proc reserve*[T: Sample](
    scratch: var RowScratch,
    pixels: Rect,
    pixelSpacing: int64,
    components: openArray[Component],
    channels: openArray[J2kOutputChannel],
    sources: openArray[ChannelSource],
    transform: ComponentTransform,
    budget: var Budget,
): J2kStatus =
  ## Charges the count of `scratchBytes` and makes the rows exactly that large. Larger storage
  ## is not used again, as no budget would see what it holds beyond the count.
  var needed = 0'i64
  var rows: RowCounts
  result =
    countRows(pixels, pixelSpacing, components, channels, sources, transform, rows)
  if result == j2Ok:
    result = rows.total(needed)
  if result == j2Ok:
    let wholeCount = when T is SomeSignedInt: rows.samples else: 0'i64
    let realCount = when T is SomeFloat: rows.samples else: 0'i64
    let same =
      scratch.bytes.len == rows.bytes and scratch.whole.len == wholeCount and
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
        scratch.bytes = newSeq[byte](int(rows.bytes))
        scratch.whole = newSeq[int64](int(wholeCount))
        scratch.real = newSeq[float64](int(realCount))
