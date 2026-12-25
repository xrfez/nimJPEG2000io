## Writes packets for tpacketprecincts.nim and tpacketlayers.nim. The places of precincts and
## blocks are worked out here a second time, from the equations of T.800 B.5 to B.7, and the codes
## of a packet header (B.10) by a coder that shares nothing with the reader.

import std/strutils
import nimJPEG2000io/[grid, tables]

const
  Planes* = 37 ## Mb of every band of a made tile.
  FirstLengthBits* = 3 ## Lblock of a block that no packet has included (T.800 B.10.7.1).

type
  Item* = object ## What a packet brings of a block. Without passes it is left out.
    passes*, zeroPlanes*: int
    length*: int64

  Part* = object ## A precinct in one band: its blocks, row by row.
    band*: SubBand
    columns*: int
    blocks*: seq[Rect]
    items*: seq[Item]

  Packet* = object
    resolution*: int
    parts*: seq[Part]
    empty*: bool ## The first bit says that nothing follows (T.800 B.10.3).

  Layout* = object ## A tile of one component.
    image*: Rect
    levels*: int
    precincts*: seq[(int, int)] ## PPx and PPy, the lowest resolution first.
    blockSize*: int ## The exponent of the width and height.

func rect*(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

# The geometry of T.800 B.5 to B.7, written plainly.

func ceilDiv(a, b: int64): int64 =
  # For values of either sign: B-15 takes half a cell from a coordinate that may be zero.
  if a >= 0:
    (a + b - 1) div b
  else:
    -(-a div b) # `div` cuts towards zero.

func bandRect(image: Rect, depth: int, band: SubBand): Rect =
  ## T.800 B-15.
  let
    size = 1'i64 shl depth
    dx =
      if band in {HL, HH}:
        size div 2
      else:
        0
    dy =
      if band in {LH, HH}:
        size div 2
      else:
        0
  rect(
    ceilDiv(image.x0 - dx, size),
    ceilDiv(image.y0 - dy, size),
    ceilDiv(image.x1 - dx, size),
    ceilDiv(image.y1 - dy, size),
  )

func cut(cell, bounds: Rect): Rect =
  rect(
    max(cell.x0, bounds.x0),
    max(cell.y0, bounds.y0),
    min(cell.x1, bounds.x1),
    min(cell.y1, bounds.y1),
  )

func partOf(precinct: Rect, band: SubBand, width, height: int64): Part =
  ## The blocks of a precinct, whose bounds are those of the band already.
  result = Part(band: band)
  if precinct.x0 < precinct.x1 and precinct.y0 < precinct.y1:
    for y in precinct.y0 div height .. (precinct.y1 - 1) div height:
      result.columns = 0
      for x in precinct.x0 div width .. (precinct.x1 - 1) div width:
        let cell = rect(x * width, y * height, (x + 1) * width, (y + 1) * height)
        result.blocks.add cell.cut(precinct)
        inc result.columns
  result.items.setLen(result.blocks.len)

func packetsOf*(layout: Layout): seq[Packet] =
  ## Every packet of the tile in LRCP order (T.800 B.12.1.1), its blocks left out.
  for r in 0 .. layout.levels:
    let
      whole = bandRect(layout.image, layout.levels - r, LL) # T.800 B-14.
      (ppx, ppy) = layout.precincts[r]
      (width, height) = (1'i64 shl ppx, 1'i64 shl ppy)
      half = if r == 0: 1 else: 2
      depth =
        if r == 0:
          layout.levels
        else:
          layout.levels - r + 1
      # T.800 B-17 and B-18.
      blockWidth = min(1'i64 shl layout.blockSize, width div half)
      blockHeight = min(1'i64 shl layout.blockSize, height div half)
    if whole.x0 < whole.x1 and whole.y0 < whole.y1:
      for y in whole.y0 div height ..< ceilDiv(whole.y1, height): # T.800 B-16.
        for x in whole.x0 div width ..< ceilDiv(whole.x1, width):
          var packet = Packet(resolution: r)
          for band in (if r == 0: @[LL] else: @[HL, LH, HH]):
            let
              cell = rect(x * width, y * height, (x + 1) * width, (y + 1) * height)
              inBand = rect(
                cell.x0 div half, cell.y0 div half, cell.x1 div half, cell.y1 div half
              )
              bounds = bandRect(layout.image, depth, band)
            packet.parts.add partOf(inBand.cut(bounds), band, blockWidth, blockHeight)
          result.add packet

# The coder of a header.

type TagTree* = object ## T.800 B.10.2, each level a row-major array, the leaves first.
  widths: seq[int]
  values, lower: seq[seq[int]]
  known: seq[seq[bool]]

func tagTree*(columns: int, leaves: seq[int]): TagTree =
  var
    width = columns
    values = leaves
  while true:
    let height = values.len div width
    result.widths.add width
    result.values.add values
    result.lower.add newSeq[int](values.len)
    result.known.add newSeq[bool](values.len)
    if values.len == 1:
      break
    let half = (width + 1) div 2
    var parents = newSeq[int](half * ((height + 1) div 2))
    for parent in parents.mitems:
      parent = high(int)
    for i, value in values:
      let at = i div width div 2 * half + i mod width div 2
      parents[at] = min(parents[at], value)
    width = half
    values = parents

proc code*(tree: var TagTree, leaf, threshold: int): string =
  ## The bits that say whether the leaf is below the threshold.
  var low = 0
  let (x, y) = (leaf mod tree.widths[0], leaf div tree.widths[0])
  for level in countdown(tree.widths.high, 0):
    let at = (y shr level) * tree.widths[level] + (x shr level)
    low = max(low, tree.lower[level][at])
    while low < threshold and not tree.known[level][at]:
      if tree.values[level][at] > low:
        result.add '0'
        inc low
      else:
        result.add '1'
        tree.known[level][at] = true
    tree.lower[level][at] = low

func passCode*(passes: int): string =
  ## T.800 Table B.4.
  case passes
  of 1:
    "0"
  of 2:
    "10"
  of 3 .. 5:
    "11" & toBin(passes - 3, 2)
  of 6 .. 36:
    "1111" & toBin(passes - 6, 5)
  else:
    "111111111" & toBin(passes - 37, 7)

func lengthCode*(passes: int, length: int64, lengthBits: var int): string =
  ## Raises `lengthBits`, the block's Lblock, as far as the length needs, and writes the length
  ## (T.800 B-19).
  var passBits, needed = 0
  while passes shr (passBits + 1) > 0:
    inc passBits
  while length shr needed > 0:
    inc needed
  let raised = max(lengthBits, needed - passBits)
  result = repeat('1', raised - lengthBits) & "0" & toBin(length, raised + passBits)
  lengthBits = raised

proc packed*(bits: string): seq[byte] =
  ## Header bits as bytes, with a zero bit stuffed after each FF (T.800 B.10.1). Blanks mean
  ## nothing.
  var
    current = 0'u8
    free = 8
  for c in bits:
    if c != ' ':
      dec free
      current = current or (uint8(c == '1') shl free)
      if free == 0:
        result.add current
        free = if current == 0xFF: 7 else: 8
        current = 0
  if free != 8:
    result.add current

func layoutOf*(image: Rect, precincts: openArray[(int, int)], blockSize = 2): Layout =
  Layout(
    image: image, levels: precincts.len - 1, precincts: @precincts, blockSize: blockSize
  )
