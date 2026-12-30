## Checks every prefix of grey53roi.j2k, a picture with a region of interest and a background
## beside it in one tile and one layer: each prefix is cut data until the last two bytes, and once
## the packet of a resolution is in it, the picture of that size decodes as from the whole file. The
## optimizer is set in tregionprefixes.nims.
## Seen to fail with the shift left out of the planes that packets.nim reads a header with.

import std/assertions
import nimJPEG2000io
import decoding
from packetstreams import bounds, opened

proc main() =
  let
    data = fixture("grey53roi.j2k")
    packets = data.opened.bounds
  var
    decoder: J2kDecoder
    whole: seq[Decoded] # At the size of each resolution, the lowest first.
  for r in 0 .. packets.high:
    whole.add data.decode(J2kOptions(reduce: packets.high - r))
    doAssert whole[r].r.ok, $r & ": " & whole[r].r.describe
  doAssert packets.len == 3 and packets[^1].past == data.len - 2
  for length in 0 .. data.len:
    let got = decoder.decode(data.toOpenArray(0, length - 1))
    if length < data.len - 2:
      doAssert got.r.status == j2CutData, $length & ": " & got.r.describe
    else:
      doAssert got.pixels == whole[^1].pixels, $length
    for r, packet in packets:
      if packet.past == length:
        let small = decoder.decode(
          data.toOpenArray(0, length - 1), J2kOptions(reduce: packets.high - r)
        )
        doAssert small.pixels == whole[r].pixels, "resolution " & $r & " at " & $length

when isMainModule:
  main()
