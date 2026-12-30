## Checks every prefix of grey53termallparts.j2k and grey53bypasstiles.j2k, pictures of four tiles
## whose blocks have several codeword segments, with `orderedPrefixes` of orderedprefixes.nim: each
## prefix is cut data until the last two bytes, and a tile whose last packet is in it decodes as in
## the whole. The tiles of the first have a part for each of two layers. The optimizer is set in
## tsegmentprefixes.nims.
## Seen to fail with TERMALL and BYPASS refused in packetcounts.nim.

import orderedprefixes

proc main() =
  orderedPrefixes("grey53termallparts.j2k")
  orderedPrefixes("grey53bypasstiles.j2k")

when isMainModule:
  main()
