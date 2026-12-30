## Checks every prefix of a picture of four tiles whose packets change their order (T.800
## B.12.2), and every prefix of rgb53poc2.j2k with `orderedPrefixes` of orderedprefixes.nim: each
## prefix is cut data until the last two bytes, and a tile whose last packet is in it decodes as in
## the whole. The packets are put in their order by changedorders.nim, in volumes that overlap.
## Seen to fail with every packet given that a volume comes to, also those given before.

import std/[assertions, sequtils]
import nimJPEG2000io/[coding, types]
import changedorders, orderedprefixes, packetstreams

proc testPacketEnds() =
  # The tile alone: what was read ends with the last packet that is whole.
  let
    source = sources()[0]
    volumes: seq[Volume] = @[
      (0, 0, 1, 2, 2, progRpcl),
      (0, 1, 2, 3, 3, progPcrl),
      (1, 0, 2, 3, 3, progCprl),
      (0, 0, 2, 3, 3, progRlcp),
    ]
    tile = source.reordered(volumes)
  var ends = @[0]
  for packet in source.packetsIn(volumes).concat:
    ends.add ends[^1] + packet.len
  doAssert ends.len == 95 and ends[^1] == tile.data.len
  var at = 0
  for length in 0 .. tile.data.len:
    if ends[min(at + 1, ends.high)] <= length:
      at = min(at + 1, ends.high)
    var cut = tile
    cut.data.setLen(length)
    cut.span.len = length
    let got = cut.read()
    doAssert got.status == (if at == ends.high: j2Ok else: j2CutData), $length
    doAssert got.past == ends[at], $length & ": " & $got.past

testPacketEnds()
orderedPrefixes("rgb53poc2.j2k")
