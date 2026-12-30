## Makes one row of one channel out of the planes of a tile: component transform, level shift,
## rounding and clipping (T.800 Annex G), then the palette (I.5.3.4). It also answers what both
## writers ask of a plane before they use it.

import std/endians
import ./[channels, coding, colour, grid, palette, synthesis, types]

const
  # 1.5 * 2^52. A float64 of this size has no fraction bits, so adding a small number rounds
  # that to a whole one, and the low bits of the sum are its two's complement.
  RoundingBias = 6755399441055744.0

type
  Clip*[T] = object ## How the samples of a channel become the values that are stored.
    least, most: T ## Ends of the channel's range, before the level shift.
    bias: T
      ## Added to a clipped sample: the level shift, and `RoundingBias` for float64.

  Tile* = object ## A tile's window, and where it lies in the caller's buffer.
    transformed*: bool ## Whether a component transform is to be undone.
    width*, height*: int
    start*: int ## Index of the first byte.
    pixelStride*, rowStride*: int

func empty*(r: Rect): bool {.inline.} =
  ## Tells whether the rectangle holds no sample.
  r.x0 >= r.x1 or r.y0 >= r.y1

func fits*[T: Sample](plane: WaveScratch[T], window: Rect): bool =
  ## Tells whether the plane holds the samples of `window`, which is not empty.
  let place = plane.rebuilt
  if place.window == window:
    let lastRow = int64(place.offset) + (window.y1 - window.y0 - 1) * place.stride
    result = lastRow + (window.x1 - window.x0) <= int64(plane.samples.len)
  else:
    result = false

func usesTransform*(
    sources: openArray[ChannelSource], transform: ComponentTransform
): bool {.inline.} =
  ## Whether a channel comes from the three components that the transform is for.
  result = false
  if transform != ctNone:
    for source in sources:
      if source.component < 3:
        return true

func levelShift(depth: int64, signed: bool): int64 =
  ## An unsigned component is shifted by half its range (T.800 G-2), a signed one is not.
  if signed:
    0
  else:
    1'i64 shl (depth - 1)

func clipOf*[T: Sample](depth: int64, signed: bool): Clip[T] =
  ## What a component stores for a sample of 1 to 38 bits.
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

func storedValue[T: Sample](
    clip: Clip[T], sample: T, Stored: typedesc
): int64 {.inline.} =
  ## Returns the stored value of a sample in the low bits of the result.
  # Clipped before anything is added or converted, so that no value is too large for it. No
  # comparison holds for NaN: the first one has to be the one that keeps the sample.
  let raised = if sample > clip.least: sample else: clip.least
  let clipped = if raised < clip.most: raised else: clip.most
  when T is SomeFloat:
    # Even at 38 bits the shifted value stays within the bias's unit-spaced binade.
    # The bias contributes no low 32 bits. Eight-byte output also needs the high bits.
    result = cast[int64](clipped + clip.bias)
    when Stored is uint64:
      result = result -% cast[int64](RoundingBias)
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
    let value = cast[Stored](clip.storedValue(samples[i], Stored))
    when Stored is byte:
      bytes[i * step] = value
    elif Stored is uint16:
      littleEndian16(addr bytes[i * step], addr value) # Also right at an odd address.
    elif Stored is uint32:
      littleEndian32(addr bytes[i * step], addr value)
    else:
      littleEndian64(addr bytes[i * step], addr value)
  {.pop.}

proc carryRow*(
    samples: openArray[int64], component: Component, carried: var openArray[float64]
) =
  ## Turns rebuilt samples into those that `clipRow` stores the same from a float64 plane. Both
  ## arrays have one length.
  # Any int64 has a nearest float64, and up to 2^53 it is the value itself. Only damaged data
  # give larger ones. They stay far outside the 38 bits of a component and are clipped alike.
  for i in 0 ..< samples.len:
    carried[i] = float64(samples[i])

proc carryRow*(
    samples: openArray[float64], component: Component, carried: var openArray[int64]
) =
  ## The other way round: each sample is clipped and rounded here as `clipRow` would, which then
  ## finds the whole number to be stored, but for the level shift.
  let
    clip = clipOf[float64](component.precision, component.signed)
    shift = levelShift(component.precision, component.signed)
  for i in 0 ..< samples.len:
    carried[i] = clip.storedValue(samples[i], uint64) -% shift

proc interleave*(
    Stored: typedesc,
    count: static int,
    rows: openArray[byte],
    width: int,
    pixels: var openArray[byte],
) {.inline.} =
  ## Packs `count` rows of `width` values as large as `Stored` into pixels. It checks nothing
  ## itself: `rows` and `pixels` must have room for all of them.
  const size = sizeof(Stored)
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< width:
    for c in 0 ..< count:
      copyMem(
        addr pixels[(count * i + c) * size], addr rows[(c * width + i) * size], size
      )
  {.pop.}

func rowStart[T: Sample](plane: WaveScratch[T], row: int): int {.inline.} =
  ## Where a row of the rebuilt window starts. The planes of one window lie at different
  ## places when their level counts differ, so each is asked for its own.
  plane.rebuilt.offset + row * plane.rebuilt.stride

template storedRow(plane, row, width: untyped): untyped =
  ## The samples of a component, as `reconstruct` left them.
  plane.samples.toOpenArray(plane.rowStart(row), plane.rowStart(row) + width - 1)

template transformedRow(rows, component, width: untyped): untyped =
  ## The samples of one of the first three components after the component transform.
  rows.toOpenArray(component * width, (component + 1) * width - 1)

proc undoTransform*[T: Sample](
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

proc clipComponent*[T: Sample](
    planes: openArray[WaveScratch[T]],
    rows: openArray[T],
    tile: Tile,
    component, row: int,
    clip: Clip[T],
    Stored: typedesc,
    bytes: var openArray[byte],
    step: int,
) {.inline.} =
  ## Runs `clipRow` on a row of a component, transformed if the transform is for it. It checks
  ## nothing itself: the plane must hold the row, and the bytes written to must have room for it.
  if tile.transformed and component < 3:
    clipRow(transformedRow(rows, component, tile.width), clip, Stored, bytes, step)
  else:
    clipRow(storedRow(planes[component], row, tile.width), clip, Stored, bytes, step)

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
  elif channel.bytes == sizeof(uint16):
    clip(uint16)
  elif channel.bytes == sizeof(uint32):
    clip(uint32)
  else:
    clip(uint64)

proc writeChannel*[T: Sample](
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
