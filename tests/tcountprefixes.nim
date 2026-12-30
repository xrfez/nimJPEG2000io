## Checks every prefix of rgb53rlcp.jp2 and rgb53rpcl.jp2, pictures of four tiles whose packets
## come in the RLCP and RPCL orders, with `orderedPrefixes` of orderedprefixes.nim: each prefix is
## cut data until the last two bytes, and a tile whose last packet is in it decodes as in the whole.
## Its own file, with tpositionprefixes.nim, because the prefixes were the slow part of tdecodeends.nim
## (about 300 of its 334 seconds of CPU in a debug build). The optimizer set in
## tcountprefixes.nims, not the split alone, keeps it under the runner's limit of 300 seconds.
## Seen to fail: with the status of prefix 3256 of rgb53rlcp.jp2 expected j2Ok, in a scratch copy.

import orderedprefixes

proc main() =
  orderedPrefixes("rgb53rlcp.jp2")
  orderedPrefixes("rgb53rpcl.jp2")

when isMainModule:
  main()
