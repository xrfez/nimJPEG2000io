## What the tests of palettes and mappings share: the pixels that the boxes of a file make of its
## components, worked out one sample at a time from the numbers in the boxes, and files made of a
## bare codestream and boxes. The library's own reading of the boxes is not used.

import std/[assertions, strutils]
import nimJPEG2000io
import decoding

type Entry = object ## One channel, as an entry of cmap makes it.
  component: int
  column: int ## Of the palette, or -1 for the component as it stands.

func number(text: string, at, width: int): int =
  ## A big-endian number.
  result = 0
  for i in 0 ..< width:
    result = result shl 8 or int(text[at + i])

func toText*(data: openArray[byte]): string =
  result = newString(data.len)
  for i, value in data:
    result[i] = char(value)

func contentAt*(file, kind: string): Slice[int] =
  ## Where the content of the first box of a kind lies. Empty at 0 when there is none.
  let at = file.find(kind)
  result = 0 .. -1
  if at >= 4:
    result = at + 4 ..< at - 4 + file.number(at - 4, 4)

func content(file, kind: string): string =
  file[file.contentAt(kind)]

func codestream*(file: string): string =
  ## The bare codestream in a file, whose box may have no length of its own.
  file[file.find("jp2c") + 4 .. ^1]

func entries(cmap: string, components: int): seq[Entry] =
  result = @[]
  for i in 0 ..< cmap.len div 4:
    let way = cmap.number(4 * i + 2, 1)
    result.add Entry(
      component: cmap.number(4 * i, 2),
      column:
        if way == 1:
          cmap.number(4 * i + 3, 1)
        else:
          -1,
    )
  if cmap.len == 0:
    for c in 0 ..< components:
      result.add Entry(component: c, column: -1)

func columnValue(pclr: string, index, column: int): seq[byte] =
  ## The value of a column in the entry that `index` selects, held within the entries: in one
  ## byte or two, the low one first, extended by its sign.
  let
    count = pclr.number(0, 2)
    columns = pclr.number(2, 1)
  var at, size, entryBytes = 0
  for c in 0 ..< columns:
    if c == column:
      at = entryBytes
    entryBytes += ((pclr.number(3 + c, 1) and 0x7F) + 8) div 8
  let
    depth = (pclr.number(3 + column, 1) and 0x7F) + 1
    signed = pclr.number(3 + column, 1) > 0x7F
  size = (depth + 7) div 8
  var value =
    pclr.number(3 + columns + clamp(index, 0, count - 1) * entryBytes + at, size)
  value = value and ((1 shl depth) - 1)
  if signed and value >= 1 shl (depth - 1):
    value -= 1 shl depth
  result = @[]
  for i in 0 ..< size:
    result.add byte(value shr (8 * i) and 0xFF)

func throughBoxes*(components: Decoded, file: string): seq[byte] =
  ## The pixels of `file`, when `components` are those of its bare codestream for the same request.
  let
    info = components.r.info
    pclr = file.content("pclr")
    list = file.content("cmap").entries(info.components.len)
  result = @[]
  for pixel in countup(0, components.pixels.len - 1, int(info.pixelStride)):
    for entry in list:
      let
        channel = info.outputChannels[entry.component]
        first = pixel + int(channel.offset)
        stored = components.pixels[first ..< first + int(channel.bytes)]
      if entry.column < 0:
        result.add stored
      else:
        var index = 0
        for i, value in stored:
          index = index or int(value) shl (8 * i)
        if channel.signed and stored[^1] >= 0x80:
          index -= 1 shl (8 * stored.len)
        result.add pclr.columnValue(index, entry.column)

func palette*(entries: int, depths: openArray[int], signed = false): string =
  ## A pclr box of values that differ from entry to entry and from column to column.
  result = be(entries, 2) & be(depths.len, 1)
  for depth in depths:
    result.add be(depth - 1 + (if signed: 0x80 else: 0), 1)
  for entry in 0 ..< entries:
    for column, depth in depths:
      let value = (entry * 37 + column * 101 + 5) and ((1 shl depth) - 1)
      result.add be(value, (depth + 7) div 8)
  result = box("pclr", result)

func mapping*(entries: openArray[(int, int)]): string =
  ## A cmap box: the component of each channel, and its column of the palette or -1.
  result = ""
  for (component, column) in entries:
    result.add be(component, 2) &
      (if column < 0: "\x00\x00" else: "\x01" & be(column, 1))
  result = box("cmap", result)

func definitions*(rows: openArray[(int, int, int)]): string =
  ## A cdef box: channel, type and association of each row.
  result = be(rows.len, 2)
  for (channel, kind, association) in rows:
    result.add be(channel, 2) & be(kind, 2) & be(association, 2)
  result = box("cdef", result)
