## Checks every prefix of grey53pptparts.j2k, four tiles whose packet headers stand in PPT segments,
## with `orderedPrefixes` of orderedprefixes.nim: each prefix is cut data until the last two bytes,
## and a tile whose last packet is in it decodes as in the whole. The optimizer is set in
## tpackedprefixes.nims.
## Seen to fail with these headers refused in layout.nim.

import orderedprefixes

proc main() =
  orderedPrefixes("grey53pptparts.j2k")

when isMainModule:
  main()
