## Checks packets from reference pictures with several quality layers (T.800 B.8 to B.10).
## Compares decoded samples and checks the blocks and samples from packet prefixes.

import std/[assertions, math, sequtils]
import nimJPEG2000io/[coding, layout, types]
import packetstreams, refpics, decodedtiles

const Pictures = [
  ("rgb53layers.jp2", 0),
  ("rgb53layers.jp2", 1),
  ("rgb53lrcp.jp2", 0),
  ("rgb53rlcp.jp2", 0),
  ("rgb53rlcp.jp2", 1),
  ("rgb53rlcp.jp2", 2),
  ("rgb97layers.jp2", 0),
  ("rgb97layers.jp2", 1),
  ("rgb97lrcp.jp2", 0),
  ("rgb97rlcp.jp2", 0),
  ("rgb97rlcp.jp2", 1),
  ("rgb97rlcp.jp2", 2),
  ("rgb53rpcl.jp2", 0),
  ("rgb53rpcl.jp2", 1),
  ("rgb53rpcl.jp2", 2),
  ("rgb97rpcl.jp2", 0),
  ("rgb97rpcl.jp2", 1),
  ("rgb97rpcl.jp2", 2),
  ("rgb53rpclparts.j2k", 0),
  ("rgb53rpclparts.j2k", 1),
  ("rgb53rpclparts.j2k", 2),
  ("rgb53rpclsubtiles.j2k", 0),
  ("rgb53rpclsubtiles.j2k", 1),
  ("rgb53rpclsubtiles.j2k", 2),
  ("rgb53pcrl.jp2", 0),
  ("rgb53pcrl.jp2", 1),
  ("rgb53pcrl.jp2", 2),
  ("rgb97pcrl.jp2", 0),
  ("rgb97pcrl.jp2", 1),
  ("rgb97pcrl.jp2", 2),
  ("rgb53pcrlsubtiles.j2k", 0),
  ("rgb53pcrlsubtiles.j2k", 1),
  ("rgb53pcrlsubtiles.j2k", 2),
  ("rgb53cprl.jp2", 0),
  ("rgb53cprl.jp2", 1),
  ("rgb53cprl.jp2", 2),
  ("rgb97cprl.jp2", 0),
  ("rgb97cprl.jp2", 1),
  ("rgb97cprl.jp2", 2),
  ("rgb53cprlsubparts.j2k", 0),
  ("rgb53cprlsubparts.j2k", 1),
  ("rgb53cprlsubparts.j2k", 2),
  ("mixed53.j2k", 0),
  ("mixed53sub.j2k", 0),
  ("rgb53tpl.j2k", 0),
  ("rgb53onetpl.j2k", 0),
  ("rgb53onetpr.j2k", 0),
  ("rgb53poc2.j2k", 0),
  ("rgb53poc3.j2k", 0),
  ("rgb53pocmain.j2k", 0),
  ("grey53bypasslayers.j2k", 0),
  ("grey53termalllayers.j2k", 0),
  ("grey53termallparts.j2k", 0),
  ("grey53termallparts.j2k", 1),
  ("grey53termallparts.j2k", 2),
  ("grey53sopeph.j2k", 0),
  ("grey53sopephtiles.j2k", 0),
  ("grey53ppm.j2k", 0),
  ("grey53ppt.j2k", 0),
  ("grey53pptparts.j2k", 0),
  ("grey53pptsplit.j2k", 0),
  ("grey53pptsop.j2k", 0),
  ("wave539753.j2k", 0),
  ("wave539753.j2k", 1),
  ("wave539753.j2k", 2),
  ("wave975397sub.j2k", 0),
  ("wave975397sub.j2k", 1),
  ("wave975397sub.j2k", 2),
  ("wave53mct97.j2k", 0),
  ("wave53tilecoc.j2k", 0),
  ("wave53tilecoc.j2k", 1),
  ("wave53tilecoc.j2k", 2),
] ## Those of several layers and nothing else that is not built, at each reduction.

proc testPicturesFound() =
  # No picture of several layers that can be read is missing above. tpacketpictures.nim holds
  # each of them to the end of its tiles.
  var seen: seq[string]
  for r in references():
    if r.file notin seen:
      seen.add r.file
      let tiles = tilesOf(r.fileBytes, name = r.file).tiles
      if tiles.len > 0 and tiles[0].components[0].style.packets.layers > 1 and
          tiles[0].read().status == j2Ok:
        doAssert Pictures.anyIt(it[0] == r.file), r.file

proc testSamples() =
  for (file, reduction) in Pictures:
    let
      r = reference(file, reduction)
      tiles = tilesOf(r.fileBytes, J2kOptions(reduce: reduction)).tiles
    doAssert tiles[0].components[0].style.packets.layers > 1
    let verdict = sameSamples(r.pictureOf(tiles), r)
    doAssert verdict.same, verdict.why

proc testPrefixesOfAPicture(file: string, layers: uint16) =
  # Every span that starts before the end is there, with the bytes that are.
  let
    whole = opened(reference(file, 0).fileBytes)
    all = whole.read().blocks.pieces
  doAssert whole.components[0].style.packets.layers == layers, file
  var cut = whole
  for length in 0'i64 ..< whole.span.len:
    cut.span.len = length
    let
      got = cut.read()
      past = whole.span.offset + length
      kept = got.blocks.pieces
    doAssert got.status == j2CutData and kept.len <= all.len
    for i, piece in all:
      var want = piece
      want.spans = @[]
      for part in piece.spans:
        if part.offset < past:
          want.spans.add span(part.offset, min(part.len, past - part.offset))
      if i < kept.len:
        doAssert kept[i].passes <= piece.passes
        want.passes = kept[i].passes
        doAssert kept[i] == want, "Block " & $i & " of the first " & $length & " bytes"
      else:
        doAssert want.spans.len == 0,
          "Block " & $i & " lacks from " & $length & " bytes"

func distance(a, b: seq[byte]): int =
  ## The sum of the squares.
  for i in 0 ..< a.len:
    result += (int(a[i]) - int(b[i])) ^ 2

proc testNearerWithEveryResolution() =
  # Whatever whole packets bring takes the picture nearer to the whole one, or no further from
  # it than a rounding: a unit of one sample in four. That is looked at when all three
  # components have a resolution, for colours mix them. A cut inside a block is left out: the
  # block decoder then makes up the bytes that its passes lack.
  for file in ["rgb53layers.jp2", "rgb97layers.jp2"]:
    let
      r = reference(file, 0)
      tiles = tilesOf(r.fileBytes).tiles
      whole = r.pictureOf(tiles)
    var
      ends = @[0'i64]
      cut = tiles[0]
    while ends[^1] < tiles[0].span.len:
      # The next packet ends where the reader first says so.
      var
        short = ends[^1]
        enough = tiles[0].span.len
      while enough - short > 1:
        let middle = (short + enough) div 2
        cut.span.len = middle
        if cut.read().past - cut.span.offset > ends[^1]:
          enough = middle
        else:
          short = middle
      ends.add enough
    # Six resolutions of three components in three layers.
    doAssert ends.len == 1 + 6 * 3 * 3, file & ": " & $ends.len
    let first = distance(r.pictureOf(tiles, 0), whole)
    var last = first
    for i in countup(3, ends.high, 3):
      let far = distance(r.pictureOf(tiles, ends[i]), whole)
      doAssert far <= last + whole.len div 4,
        file & ", " & $ends[i] & " bytes: " & $far & " after " & $last
      last = far
    doAssert first > 1_000_000 and last == 0, file & ": " & $first & " to " & $last

testPicturesFound()
testSamples()
testPrefixesOfAPicture("rgb53layers.jp2", 3)
testPrefixesOfAPicture("rgb53rlcp.jp2", 2)
testPrefixesOfAPicture("rgb53rpcl.jp2", 2)
testPrefixesOfAPicture("rgb53pcrl.jp2", 2)
testPrefixesOfAPicture("grey53bypasslayers.j2k", 2)
testPrefixesOfAPicture("grey53termalllayers.j2k", 2)
testNearerWithEveryResolution()
