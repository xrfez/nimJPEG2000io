## Writes the samples of a tile to their place in the caller's buffer: component transform, level
## shift, rounding, clipping and packing (T.800 Annex G).

import ./[budget, coding, colour, grid, pixels, synthesis, types]

const
  OutputUnsupportedFeatures* =
    PixelsUnsupportedFeatures + {j2fPart2AnnexA, j2fPart2AnnexJ}
    ## What `refusal` and `emit` refuse. Annex J defines the component transforms of Part 2.
    ## Annex A stands for a Part 1 transform beside a Part 2 wavelet: which of the two it is
    ## follows from the filter that Annex A's marker segments define.

  # 1.5 * 2^52. A float64 of this size has no fraction bits, so adding a small number rounds
  # that to a whole one, and the low bits of the sum are its two's complement.
  RoundingBias = 6755399441055744.0

type RowScratch* = object
  ## A row of bytes for each channel, used again for every row and tile. Keep one owner.
  bytes: seq[byte]
  charged: int64 ## Bytes charged to the budget of the last `emit`.

func scratchBytes*(width, channels: int64, bytes: var int64): J2kStatus {.raises: [].} =
  ## Counts the memory `emit` needs for tiles of up to `width` samples a row. One channel needs
  ## none. Negative counts return `j2InvalidRequest`, a product beyond int64 `j2LimitReached`,
  ## and both leave `bytes` unchanged.
  result = checkedMul(width, channels, bytes)
  if result == j2Ok and channels == 1:
    bytes = 0

proc release*(scratch: var RowScratch, budget: var Budget): J2kStatus {.raises: [].} =
  ## Returns the memory charge to the budget that `emit` charged. The storage stays for the next
  ## `emit`, which charges it again.
  result = budget.releaseMemory(scratch.charged)
  if result == j2Ok:
    scratch.charged = 0

proc reserve(
    scratch: var RowScratch, width, channels: int64, budget: var Budget
): J2kStatus =
  var needed = 0'i64
  result = scratchBytes(width, channels, needed)
  if result == j2Ok:
    let held = int64(scratch.bytes.len)
    if needed <= held and budget.charge(costMemory, held) == j2Ok:
      scratch.charged = held
    else:
      # Drop the old storage first, so that the two are never live together.
      scratch.bytes = @[]
      result = budget.charge(costMemory, needed)
      if result == j2Ok:
        scratch.charged = needed
        scratch.bytes = newSeq[byte](int(needed))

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
    # T.800 G.2 and G.3: three components with one separation and one bit depth.
    if components.len < 3:
      result = j2BadHeader
    else:
      let first = components[0]
      for c in 1 .. 2:
        let other = components[c]
        if other.dx != first.dx or other.dy != first.dy or
            other.precision != first.precision:
          result = j2BadHeader

func refusal*(
    components: openArray[Component],
    transform: ComponentTransform,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Tells from the headers whether `emit` can write a picture. `transform` is that of the first
  ## component's `Style`.
  ##
  ## Returns `j2BadHeader` for a Part 1 transform without three components of the same spacing
  ## and depth to work on, and `j2UnsupportedFeature` for one of `OutputUnsupportedFeatures`,
  ## named in `feature`. Otherwise `feature` is unchanged.
  result = checkTransform(components, transform, feature)
  if result == j2Ok:
    result = refusal(components, feature)

func checkTarget(
    components: openArray[Component], output: Rect, format: PixelFormat
): J2kStatus =
  ## Accepts what `pixelFormat` makes of `output` and `components`. The samples were charged
  ## when the caller asked it, so here they count against no limit.
  var unlimited: Budget
  var expected: PixelFormat
  discard initBudget(0, 0, high(int64), unlimited) # Only a negative limit fails.
  result = pixelFormat(output, components, unlimited, expected)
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

func checkPlanes[T: Sample](
    planes: openArray[WaveScratch[T]], transform: ComponentTransform, output: Rect
): J2kStatus =
  ## Accepts planes that all hold one window inside `output`, or all none, in the sample type
  ## of the transform.
  const other = when T is SomeSignedInt: ctIrreversible else: ctReversible
  let window = planes[0].rebuilt.window
  result = j2Ok
  if transform == other:
    result = j2InvalidRequest
  elif window.empty:
    for plane in planes:
      if not plane.rebuilt.window.empty:
        result = j2InvalidRequest
  elif window.x0 < output.x0 or window.y0 < output.y0 or window.x1 > output.x1 or
      window.y1 > output.y1:
    result = j2InvalidRequest
  else:
    for plane in planes:
      if not plane.fits(window):
        result = j2InvalidRequest

proc clipRow*[T: Sample](
    samples: openArray[T],
    depth: range[1 .. 8],
    signed: bool,
    bytes: var openArray[byte],
) {.raises: [].} =
  ## Turns samples of a component into bytes, up to the end of the shorter row. A sample is
  ## rounded to the nearest whole number, a half to the even one, and clipped to `depth` bits.
  ## An unsigned component is shifted by half its range (T.800 G-2). A signed one is not, and is
  ## stored in two's complement. NaN gives the lowest value, which is byte 0 when unsigned.
  let half = 1 shl (depth - 1)
  let least = T(-half)
  let most = T(half - 1)
  let shift = T(if signed: 0 else: half)
  let count = min(samples.len, bytes.len)
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< count:
    # Clipped before anything is added or converted, so that no value is too large for it. No
    # comparison holds for NaN: the first one has to be the one that keeps the sample.
    let raised =
      if samples[i] > least:
        samples[i]
      else:
        least
    let clipped = if raised < most: raised else: most
    when T is SomeFloat:
      bytes[i] = cast[byte](cast[int64](clipped + (RoundingBias + shift)))
    else:
      bytes[i] = cast[byte](clipped + shift)
  {.pop.}

proc interleave(c0, c1, c2: openArray[byte], pixels: var openArray[byte]) =
  ## Packs three rows of the same length into as many pixels of three bytes.
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< c0.len:
    pixels[3 * i] = c0[i]
    pixels[3 * i + 1] = c1[i]
    pixels[3 * i + 2] = c2[i]
  {.pop.}

func rowStart[T: Sample](plane: WaveScratch[T], row: int): int =
  ## Where a row of the rebuilt window starts. The planes of one window lie at different
  ## places when their level counts differ, so each is asked for its own.
  plane.rebuilt.offset + row * plane.rebuilt.stride

proc undoTransform[T: Sample](
    planes: var openArray[WaveScratch[T]],
    transform: ComponentTransform,
    row, width: int,
) =
  ## Undoes the transform on one row of the first three planes.
  template samples(c: int): untyped =
    planes[c].samples.toOpenArray(
      planes[c].rowStart(row), planes[c].rowStart(row) + width - 1
    )

  if transform != ctNone:
    when T is SomeSignedInt:
      undoRct(samples(0), samples(1), samples(2))
    else:
      undoIct(samples(0), samples(1), samples(2))

proc writeRow[T: Sample](
    scratch: var RowScratch,
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    row, width: int,
    pixels: var openArray[byte],
) =
  ## Writes one row of pixels from the samples of that row in each plane.
  template clip(c: int, bytes: untyped) =
    clipRow(
      planes[c].samples.toOpenArray(
        planes[c].rowStart(row), planes[c].rowStart(row) + width - 1
      ),
      int(components[c].precision),
      components[c].signed,
      bytes,
    )

  template channel(c: int): untyped =
    scratch.bytes.toOpenArray(c * width, (c + 1) * width - 1)

  if planes.len == 1:
    clip(0, pixels)
  else:
    for c in 0 .. 2:
      clip(c, channel(c))
    interleave(channel(0), channel(1), channel(2), pixels)

proc emit*[T: Sample](
    scratch: var RowScratch,
    planes: var openArray[WaveScratch[T]],
    components: openArray[Component],
    transform: ComponentTransform,
    output: Rect,
    format: PixelFormat,
    budget: var Budget,
    dst: var openArray[byte],
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Writes the rebuilt window of a tile into `dst`, which holds the whole picture. Bytes outside
  ## the window are not touched. `planes` has one entry a component, after `reconstruct`. The
  ## component transform overwrites their samples: emit a tile once.
  ##
  ## `transform` is that of the first component's `Style`. `output` is the picture's rectangle
  ## in the coordinates of the windows, and `format` what `pixelFormat` made of it.
  ##
  ## Charges one work unit a sample, and the memory of `scratchBytes`, or what is held already
  ## if that is more, after giving back the charge of the call before: call `release` when the
  ## next one uses another budget.
  ##
  ## Returns what `refusal` does, `j2BufferTooSmall` for a `dst` shorter than the picture,
  ## `j2LimitReached` past the budget, and `j2InvalidRequest` for arguments that do not belong
  ## together. Nothing is written then.
  result = scratch.release(budget)
  if result == j2Ok:
    result = refusal(components, transform, feature)
  if result == j2Ok:
    result = checkTarget(components, output, format)
  if result == j2Ok and planes.len != components.len:
    result = j2InvalidRequest
  if result == j2Ok:
    result = checkPlanes(planes, transform, output)
  if result == j2Ok and format.totalBytes > int64(dst.len):
    result = j2BufferTooSmall
  if result == j2Ok and not planes[0].rebuilt.window.empty:
    # Inside `output`, whose bytes `dst` holds: every size and index below fits an int.
    let place = planes[0].rebuilt
    let width = place.window.x1 - place.window.x0
    let height = place.window.y1 - place.window.y0
    result = budget.charge(costWork, width * height * int64(planes.len))
    if result == j2Ok:
      result = scratch.reserve(width, int64(planes.len), budget)
    if result == j2Ok:
      let left = (place.window.x0 - output.x0) * format.pixelStride
      let top = (place.window.y0 - output.y0) * format.rowStride
      for row in 0 ..< int(height):
        let start = int(top + left) + row * int(format.rowStride)
        let stop = start + int(width * format.pixelStride)
        planes.undoTransform(transform, row, int(width))
        scratch.writeRow(
          planes, components, row, int(width), dst.toOpenArray(start, stop - 1)
        )
