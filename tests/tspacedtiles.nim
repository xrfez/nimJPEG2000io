## Checks the rows of tiles of pictures with components that have fewer samples than there are
## pixels: tiles in any order against one tile, the bytes that a tile leaves alone, and what it
## is charged.
##
## Seen to fail with each of these taken out alone. In spacedoutput.nim: that channels are packed
## only when all cover the same pixels (testTiles), and not when none covers any
## (testTilesWithoutSamples), and that a channel is placed in its own rows only (testTiles). In
## rows.nim: that an empty rectangle widens no other (testTiles). In output.nim: that only the
## first tile writes the zeros of a picture without any sample (testTilesWithoutSamples) and none
## when a channel has samples (testTileWithoutPixels), and the charge for the pixels of the tile
## alone (testTileCharges).

import std/[assertions, math, random]
import nimJPEG2000io/[budget, coding, colour, grid, synthesis, types]
import nimJPEG2000io/output {.all.} # `emitAccepted`
import spacedpictures

func inTile(picture: Picture, c: int, output, tile: Rect): Shown =
  ## The samples that `output` shows and that stand on the pixels of a tile.
  let component = picture.components[c]
  result = picture.shown(c, output)
  if result.window != Rect():
    let
      x = samplesAlong(component.dx div picture.spacing, tile.x0, tile.x1)
      y = samplesAlong(component.dy div picture.spacing, tile.y0, tile.y1)
      own = result.window.clip(rect(x.first, y.first, x.past, y.past))
    result.window =
      if own.x0 < own.x1 and own.y0 < own.y1:
        own
      else:
        Rect()

func tilesOf(whole: Rect, x, y, width, height: int64): seq[Rect] =
  ## The tiles of a grid that starts at `x`, `y`, cut to the picture.
  result = @[]
  for top in countup(y, whole.y1 - 1, height):
    for left in countup(x, whole.x1 - 1, width):
      let tile = rect(left, top, left + width, top + height).clip(whole)
      if tile.x0 < tile.x1 and tile.y0 < tile.y1:
        result.add tile

func shows(picture: Picture, part: Shown, c: int, x, y: int64): bool =
  ## Whether pixel x, y shows a sample of the tile, by the rule as it is worded.
  let
    component = picture.components[c]
    (all, window) = (part.samples, part.window)
  result = window != Rect()
  if result:
    let sx = plainSample(x, component.dx div picture.spacing, all.x0, all.x1)
    let sy = plainSample(y, component.dy div picture.spacing, all.y0, all.y1)
    result = sx in window.x0 ..< window.x1 and sy in window.y0 ..< window.y1

proc checkTiles[T](
    picture: Picture,
    output: Rect,
    tiles: seq[Rect],
    scratch: var RowScratch,
    sample: typedesc[T],
) =
  ## Each tile alone writes the pixels that show its samples, in each channel its own, and leaves
  ## every other byte. One after the other in the order given they are the output of one tile.
  let
    expected = picture.plainBytes(output, T)
    channels = picture.formatOf(output).channels
    name = $output & " of " & $picture.whole & ", " & $picture.components
  var
    together = newSeq[byte](expected.len)
    written = false
  for tile in tiles:
    var
      planes: seq[WaveScratch[T]] = @[]
      parts: seq[Shown] = @[]
      alone = newSeq[byte](expected.len)
      budget = unlimited()
      before = true # As if another tile was written before.
      at = 0
    for c, component in picture.components:
      parts.add picture.inTile(c, output, tile)
      planes.add planeOf[T](parts[c], c, component)
    for item in alone.mitems:
      item = Canary
    doAssert scratch.run(picture, planes, output, budget, alone, before) == j2Ok, name
    for y in output.y0 ..< output.y1:
      for x in output.x0 ..< output.x1:
        for c, channel in channels:
          let component = picture.channels.sources[c].component
          let own = picture.shows(parts[component], component, x, y)
          for _ in 0 ..< channel.bytes:
            let right =
              if own:
                expected[at]
              else:
                Canary
            doAssert alone[at] == right,
              "tile " & $tile & ", channel " & $c & " at " & $(x, y) & ": " & name
            inc at
    doAssert scratch.run(picture, planes, output, budget, together, written) == j2Ok
    doAssert scratch.release(budget) == j2Ok
  doAssert written and together == expected, "together: " & name

proc testTiles() =
  ## Tiles in any order, that begin and end between samples and are narrower than the spacing.
  let
    whole = rect(3, 1, 30, 14)
    (dense, half) = (component(1, 1), component(2, 2))
  var
    scratch: RowScratch
    rng = initRand(11)
  for picture in [
    picture(whole, [dense, half, half]),
    picture(whole, [dense, component(2, 1), component(2, 1, 12)]),
    picture(whole, [component(2, 2, 16), component(3, 3, 16), component(1, 4, 16)]),
    picture(whole, [half, half, half, dense], ctReversible),
    picture(whole, [half, half, half, component(5, 1, 12)], ctIrreversible),
    picture(whole, [half, half, half], ctReversible),
    picture(whole, [half, component(4, 4), component(4, 4)], spacing = 2),
    picture(whole, [dense, component(40, 1)]), # One without samples.
    paletted(whole, half, [dense]),
    paletted(whole, component(3, 1), [component(2, 3)]),
  ]:
    for (x, y, width, height) in [
      (0'i64, 0'i64, 64'i64, 64'i64), # One tile.
      (0'i64, 0'i64, 8'i64, 8'i64), # Alike for spacings of 2 and 4.
      (2'i64, 0'i64, 7'i64, 5'i64),
      (3'i64, 1'i64, 9'i64, 3'i64),
      (1'i64, 1'i64, 1'i64, 64'i64),
      (3'i64, 0'i64, 64'i64, 1'i64),
      (0'i64, 1'i64, 3'i64, 2'i64),
    ]:
      var tiles = whole.tilesOf(x, y, width, height)
      for output in [whole, rect(6, 3, 17, 12), rect(5, 6, 14, 7)]:
        rng.shuffle(tiles)
        if picture.transform != ctIrreversible:
          picture.checkTiles(output, tiles, scratch, int64)
        if picture.transform != ctReversible:
          picture.checkTiles(output, tiles, scratch, float64)

proc testTileCharges() =
  ## A tile is charged for the smallest rectangle that holds its pixels in all channels.
  let
    whole = rect(0, 0, 40, 10)
    spaced = picture(whole, [component(1, 1), component(2, 2)])
    # Column 7 lies in the next tile, but shows the sample of column 6.
    tile = rect(3, 0, 7, 5)
    area = rect(3, 0, 8, 6)
  var planes: seq[WaveScratch[int64]] = @[]
  for c, component in spaced.components:
    planes.add planeOf[int64](spaced.inTile(c, whole, tile), c, component)
  let
    memory = 2 * 5'i64 + 3 # Two rows of pixels, which show up to three samples.
    work = 2 * 5'i64 * 6
  var needed = 0'i64
  let format = spaced.formatOf(whole)
  doAssert scratchBytes(
    area, 1, spaced.components, format.channels, spaced.channels.sources, ctNone, needed
  ) == j2Ok
  doAssert needed == memory, $needed
  for (bytes, units, status) in [
    (memory - 1, work, j2LimitReached),
    (memory, work - 1, j2LimitReached),
    (memory, work, j2Ok),
  ]:
    var
      scratch: RowScratch
      budget: Budget
      dst = newSeq[byte](int(format.totalBytes))
    doAssert initBudget(bytes, units, 0, budget) == j2Ok
    doAssert scratch.run(spaced, planes, whole, budget, dst) == status

proc testTilesWithoutSamples() =
  ## Column 1 shows no sample of any channel. The first tile sets all to zero, and the others
  ## do and cost nothing.
  let
    whole = rect(1, 0, 2, 9)
    none = picture(whole, [component(2, 2), component(3, 3)])
    planes = planesOf[int64](none, whole)
  var
    scratch: RowScratch
    budget: Budget
    dst: array[19, byte]
    written = false
  # Rows of the same size, with samples in them, are there already.
  doAssert picture(whole, [component(1, 1), component(2, 2)]).emitted(
    whole, scratch, int64
  ) != newSeq[byte](18)
  for item in dst.mitems:
    item = Canary
  doAssert initBudget(1 shl 10, 2 * 9, 0, budget) == j2Ok
  for _ in 1 .. 3:
    doAssert scratch.run(none, planes, whole, budget, dst, written) == j2Ok
    doAssert written
    for i, value in dst:
      doAssert value == (if i < 18: 0'u8 else: Canary), $i

proc testTileWithoutPixels() =
  ## No pixel shows a sample of the first tile, but others have some: it writes and costs nothing,
  ## and the output is not cleared for it.
  let
    whole = rect(1, 0, 3, 9)
    spaced = picture(whole, [component(2, 2), component(3, 3)])
    tile = rect(1, 0, 2, 9)
  var
    planes: seq[WaveScratch[int64]] = @[]
    scratch: RowScratch
    budget: Budget
    dst: array[2 * 18, byte]
    written = false
  for c, component in spaced.components:
    planes.add planeOf[int64](spaced.inTile(c, whole, tile), c, component)
  for item in dst.mitems:
    item = Canary
  doAssert initBudget(0, 0, 0, budget) == j2Ok
  doAssert scratch.run(spaced, planes, whole, budget, dst, written) == j2Ok
  doAssert not written
  for value in dst:
    doAssert value == Canary

proc main() =
  testTiles()
  testTileCharges()
  testTilesWithoutSamples()
  testTileWithoutPixels()

when isMainModule:
  main()
