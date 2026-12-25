## Writes the samples of a tile to their place in the caller's buffer: component transform, level
## shift, rounding, clipping and packing (T.800 Annex G).

import std/endians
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

type
  RowScratch* = object
    ## The rows `emit` works in, used again for every row and tile: for three channels of one
    ## width a row of bytes each, and for a component transform three rows of samples. Keep one
    ## owner.
    bytes: seq[byte]
    whole: seq[int64] ## Transformed rows of the reversible transform.
    real: seq[float64] ## Transformed rows of the irreversible one.
    charged: int64 ## Bytes charged to the budget of the last `emit`.

  Clip[T] = object ## How the samples of a channel become the values that are stored.
    least, most: T ## Ends of the channel's range, before the level shift.
    bias: T
      ## Added to a clipped sample: the level shift, and `RoundingBias` for float64.

func packsThree(channels: openArray[J2kOutputChannel]): bool =
  ## Tells whether `emit` clips a picture's channels into rows of their own and then packs
  ## those, which is fastest for three channels of one width. All others are written in place.
  channels.len == 3 and channels[1].bytes == channels[0].bytes and
    channels[2].bytes == channels[0].bytes

func scratchBytes*(
    width: int64,
    channels: openArray[J2kOutputChannel],
    transform: ComponentTransform,
    bytes: var int64,
): J2kStatus {.raises: [].} =
  ## Counts the memory `emit` needs for tiles of up to `width` samples a row, with `channels`
  ## as `pixelFormat` lists them: a row of bytes for each of three channels that take the same
  ## number of bytes, none for any other picture, and with a `transform` other than `ctNone`
  ## three rows of eight-byte samples, which hold the transformed values. Negative counts
  ## return `j2InvalidRequest`, a count beyond int64 `j2LimitReached`, and both leave `bytes`
  ## unchanged.
  var column = 0'i64 # Bytes for one sample of each row.
  result = j2Ok
  if packsThree(channels):
    result = checkedMul(3, channels[0].bytes, column)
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
    transform: ComponentTransform,
    budget: var Budget,
): J2kStatus =
  ## Charges the count of `scratchBytes` and makes the rows exactly that large. Larger storage
  ## is not used again, as no budget would see what it holds beyond the count.
  var needed = 0'i64
  result = scratchBytes(width, channels, transform, needed)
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
    # T.800 G.2 and G.3: three components with one separation and one bit depth. We take the
    # sign as part of the depth, whose field it shares (Table A.11).
    if components.len < 3:
      result = j2BadHeader
    else:
      let first = components[0]
      for c in 1 .. 2:
        let other = components[c]
        let sameSpacing = other.dx == first.dx and other.dy == first.dy
        let sameDepth =
          other.precision == first.precision and other.signed == first.signed
        if not (sameSpacing and sameDepth):
          result = j2BadHeader

func refusal*(
    components: openArray[Component],
    transform: ComponentTransform,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Tells from the headers whether `emit` can write a picture. `transform` is that of the first
  ## component's `Style`.
  ##
  ## Returns `j2BadHeader` for a Part 1 transform when there are no three components or the
  ## first three differ in spacing, depth or sign, and `j2UnsupportedFeature` for one of
  ## `OutputUnsupportedFeatures`, named in `feature`. Otherwise `feature` is unchanged.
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

func clipOf[T: Sample](channel: J2kOutputChannel): Clip[T] =
  ## An unsigned channel is shifted by half its range (T.800 G-2), a signed one is not.
  let half = 1'i64 shl (channel.depth - 1)
  let shift = T(if channel.signed: 0'i64 else: half)
  let bias =
    when T is SomeFloat:
      RoundingBias + shift
    else:
      shift
  result = Clip[T](least: T(-half), most: T(half - 1), bias: bias)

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
    channel: J2kOutputChannel,
    bytes: var openArray[byte],
    step: int,
) =
  ## Writes the samples of a channel as `emit` stores them, one every `step` bytes from the
  ## start of `bytes`, which has room for all.
  let clip = clipOf[T](channel)

  template writeEach(Stored: typedesc, step: int) =
    for i in 0 ..< samples.len:
      let value = cast[Stored](clip.storedValue(samples[i]))
      when Stored is byte:
        bytes[i * step] = value
      else:
        littleEndian16(addr bytes[i * step], addr value) # Also right at an odd address.

  # The kind is chosen here, outside the loops. A distance that the compiler knows lets it write
  # whole vectors.
  {.push boundChecks: off, overflowChecks: off.}
  if channel.bytes == sizeof(byte):
    if step == sizeof(byte):
      writeEach(byte, sizeof(byte))
    else:
      writeEach(byte, step)
  else:
    if step == sizeof(uint16):
      writeEach(uint16, sizeof(uint16))
    else:
      writeEach(uint16, step)
  {.pop.}

proc interleave(
    Stored: typedesc, c0, c1, c2: openArray[byte], pixels: var openArray[byte]
) =
  ## Packs three rows of the same length, of values as large as `Stored`, into pixels.
  const size = sizeof(Stored)
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< c0.len div size:
    copyMem(addr pixels[3 * i * size], addr c0[i * size], size)
    copyMem(addr pixels[(3 * i + 1) * size], addr c1[i * size], size)
    copyMem(addr pixels[(3 * i + 2) * size], addr c2[i * size], size)
  {.pop.}

func rowStart[T: Sample](plane: WaveScratch[T], row: int): int =
  ## Where a row of the rebuilt window starts. The planes of one window lie at different
  ## places when their level counts differ, so each is asked for its own.
  plane.rebuilt.offset + row * plane.rebuilt.stride

proc writeRow[T: Sample](
    scratch: var RowScratch,
    planes: openArray[WaveScratch[T]],
    format: PixelFormat,
    transform: ComponentTransform,
    row, width: int,
    pixels: var openArray[byte],
) =
  ## Writes one row of pixels from the samples of that row in each plane.
  template stored(c: int): untyped =
    planes[c].samples.toOpenArray(
      planes[c].rowStart(row), planes[c].rowStart(row) + width - 1
    )

  template transformed(c: int): untyped =
    when T is SomeSignedInt:
      scratch.whole.toOpenArray(c * width, (c + 1) * width - 1)
    else:
      scratch.real.toOpenArray(c * width, (c + 1) * width - 1)

  template clip(c: int, bytes: untyped, step: int) =
    if transform != ctNone and c < 3:
      clipRow(transformed(c), format.channels[c], bytes, step)
    else:
      clipRow(stored(c), format.channels[c], bytes, step)

  if transform != ctNone:
    # Read from the planes and written here in one pass, so that the planes stay as they are.
    when T is SomeSignedInt:
      undoRct(
        stored(0), stored(1), stored(2), transformed(0), transformed(1), transformed(2)
      )
    else:
      undoIct(
        stored(0), stored(1), stored(2), transformed(0), transformed(1), transformed(2)
      )
  if packsThree(format.channels):
    let size = int(format.channels[0].bytes)
    template packed(c: int): untyped =
      scratch.bytes.toOpenArray(c * width * size, (c + 1) * width * size - 1)

    for c in 0 .. 2:
      clip(c, packed(c), size)
    if size == sizeof(byte):
      interleave(byte, packed(0), packed(1), packed(2), pixels)
    else:
      interleave(uint16, packed(0), packed(1), packed(2), pixels)
  else:
    for c in 0 ..< format.channels.len:
      let first = int(format.channels[c].offset)
      clip(c, pixels.toOpenArray(first, pixels.high), int(format.pixelStride))

proc emit*[T: Sample](
    scratch: var RowScratch,
    planes: openArray[WaveScratch[T]],
    components: openArray[Component],
    transform: ComponentTransform,
    output: Rect,
    format: PixelFormat,
    budget: var Budget,
    dst: var openArray[byte],
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Writes the rebuilt window of a tile into `dst`, which holds the whole picture. Bytes outside
  ## the window are not touched. `planes` has one entry a component, after `reconstruct`. They
  ## are not changed, so a tile can be emitted again with the same result.
  ##
  ## Each sample is clipped to the depth and sign of its own component, and level shifted when
  ## that is unsigned. It is stored in one byte up to 8 bits and in two up to 16, the low one
  ## first, extended by its sign or by zeros. A float64 sample is rounded to the nearest whole
  ## number, a half to the one stored as an even value, and NaN gives the lowest value.
  ##
  ## A transform works on the first three components, and the others are written as they are.
  ##
  ## All planes share one sample type, so one wavelet. Components of different wavelets come
  ## with COC, which will change this signature.
  ##
  ## `transform` is that of the first component's `Style`. `output` is the picture's rectangle
  ## in the coordinates of the windows, and `format` what `pixelFormat` made of it.
  ##
  ## Charges one work unit a sample and the memory of `scratchBytes` for the window's width,
  ## after giving back the charge of the call before: call `release` when the next one uses
  ## another budget. Storage of another size is dropped, also for an empty window.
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
  if result == j2Ok:
    # Inside `output`, whose bytes `dst` holds: every size and index below fits an int.
    let window = planes[0].rebuilt.window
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
    result = budget.charge(costWork, width * height * int64(planes.len))
    if result == j2Ok:
      result = reserve[T](scratch, width, format.channels, transform, budget)
    if result == j2Ok and filled:
      let left = (window.x0 - output.x0) * format.pixelStride
      let top = (window.y0 - output.y0) * format.rowStride
      for row in 0 ..< int(height):
        let start = int(top + left) + row * int(format.rowStride)
        let stop = start + int(width * format.pixelStride)
        scratch.writeRow(
          planes, format, transform, row, int(width), dst.toOpenArray(start, stop - 1)
        )
