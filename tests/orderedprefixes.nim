## The check of every prefix of a picture of four tiles, for the tests of the packet orders:
## tcountprefixes.nim and tpositionprefixes.nim. Not a test of its own, so its name has no `t`.

import std/assertions
import nimJPEG2000io
import decoding
from packetstreams import tilesOf

proc orderedPrefixes*(file: string) =
  ## Decodes every prefix of the fixture `file`, which has four tiles, and checks each one. A prefix
  ## shorter than the file less its two bytes of end marker is cut data. A tile whose last packet
  ## is in the prefix decodes as it does in the whole file.
  let
    data = fixture(file)
    whole = data.decode
    tiles = tilesOf(data).tiles
  doAssert whole.r.ok and tiles.len == 4, file & ": " & whole.r.describe
  var decoder: J2kDecoder
  for length in 0 .. data.len:
    let got = decoder.decode(data.toOpenArray(0, length - 1))
    if length < data.len - 2:
      doAssert got.r.status == j2CutData,
        file & " prefix " & $length & ": " & got.r.describe
    for i, tile in tiles:
      let last = tile.spans[^1]
      if last.offset + last.len <= length:
        doAssert got.ofTile(i) == whole.ofTile(i),
          file & " tile " & $i & " at " & $length
