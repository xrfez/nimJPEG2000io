## Checks every prefix of rgb53pcrl.jp2 and rgb53cprl.jp2, pictures of four tiles whose packets
## come in the PCRL and CPRL orders, with `orderedPrefixes` of orderedprefixes.nim: each prefix is
## cut data until the last two bytes, and a tile whose last packet is in it decodes as in the whole.
## Its own file, with tcountprefixes.nim, because the prefixes were the slow part of tdecodeends.nim
## (about 300 of its 334 seconds of CPU in a debug build). The optimizer set in
## tpositionprefixes.nims, not the split alone, keeps it under the runner's limit of 300 seconds.
## Seen to fail: `orderedPrefixes` for rgb53cprl.jp2, with its order refused.

import orderedprefixes

proc main() =
  orderedPrefixes("rgb53pcrl.jp2")
  orderedPrefixes("rgb53cprl.jp2")

when isMainModule:
  main()
