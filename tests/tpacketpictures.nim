## Checks the packets of the reference pictures: which are read to their end, which are refused and
## by what name, and what a part of a picture or a cut one gives. The rest of packets.nim and
## packetcounts.nim is checked in tpackets.nim.
## `testComponentSettings` was seen to fail with the QCC of the second component cut out of the
## file, and with the style of the first component resolved for each in layout.nim.
##
## The pictures: each of these was done by hand and failed with the name of the file: a picture
## that is read today refused in checkStyle, as those of several layers were; SOP or EPH let
## through there; BYPASS or TERMALL let through in `severalLengths`, or RESET refused in
## segments.nim; POC, RGN, PPM or PPT let through before the packets; a picture refused by
## another feature, or by a name outside the sets or by none (j2fUnspecified); the last tile of
## a picture left out. A picture taken from the manifest was missed by the count, or by its name
## when a table has it.
## With RLCP refused, four fewer pictures were read to the end of their tiles. Selecting
## the LRCP loop for an RLCP tile made rgb53rlcp.jp2 end with j2BadPacket.
## Reversing order dispatch made rgb53layers.jp2 stop before the end of tile 0.
## The PCRL pictures failed with PCRL refused. The reduced cut test failed with the walk
## restricted to wanted resolutions.

import std/[assertions, sequtils]
import nimJPEG2000io/[coding, grid, layout, order, packets, segments, tables, types]
import decoding, packetstreams, refpics

const
  PicturesRead = 115
    ## Among them are those of the styles RESET, VSC, PTERM and SEGSYM alone, which change
    ## nothing in a packet, and those with a palette, channel definitions or opacity, which
    ## only the wrapper's boxes tell.
  SeveralTiles = {
    "rgb53thin.jp2": 9,
    "rgb53tiles.jp2": 4,
    "grey53offset.jp2": 4,
    "rgb97thin.jp2": 9,
    "rgb97tiles.jp2": 4,
    "grey97offset.jp2": 4,
    "rgb53lrcp.jp2": 4,
    "rgb97lrcp.jp2": 4,
    "rgb53rlcp.jp2": 4,
    "rgb97rlcp.jp2": 4,
    "rgb53rpcl.jp2": 4,
    "rgb97rpcl.jp2": 4,
    "rgb53rpclparts.j2k": 4,
    "rgb53rpclsubtiles.j2k": 4,
    "rgb53pcrl.jp2": 4,
    "rgb97pcrl.jp2": 4,
    "rgb53pcrlsubtiles.j2k": 4,
    "rgb53tpr.j2k": 4,
    "rgb53tpturns.j2k": 4,
    "rgb53tpl.j2k": 4,
    "rgb53sub2x2tiles.j2k": 9,
    "rgb53sub2x1tiles.j2k": 9,
    "rgb53all2x2tiles.j2k": 9,
    "rgb97sub2x2tiles.j2k": 9,
    "rgb97sub2x1tiles.j2k": 9,
    "rgb97all2x2tiles.j2k": 9,
  } ## The tiles of each picture that is read and has more than one.
  RefusedPictures = {
    j2fCprl: @["rgb53cprl.jp2", "rgb97cprl.jp2", "rgb53tpc.j2k"],
    j2fPoc: @["rgb53poc2.j2k", "rgb53poc3.j2k", "rgb53pocmain.j2k"],
    j2fBypass: @[
      "grey53bypass.j2k", "grey53bypass64.j2k", "grey53bypasstermall.j2k",
      "grey53allstyles.j2k", "grey53allstyles64.j2k", "grey53bypasslayers.j2k",
    ],
    j2fTermAll: @[
      "grey53termall.j2k", "grey53resettermall.j2k", "grey53termallcausal.j2k",
      "grey53termallpterm.j2k", "grey53termalllayers.j2k",
    ],
    j2fSop: @["grey53sop.j2k", "grey53sopeph.j2k", "grey53sopephtiles.j2k"],
    j2fEph: @["grey53eph.j2k"],
    j2fPpt:
      @["grey53ppt.j2k", "grey53pptsplit.j2k", "grey53pptparts.j2k", "grey53pptsop.j2k"],
    j2fPpm: @["grey53ppm.j2k"],
    j2fRgn: @[
      "grey53roiwholecomponent.j2k", "grey53roi.j2k", "grey53roitile.j2k",
      "rgb53roi.j2k",
    ],
  } ## The pictures that are not read yet, by the feature that refuses them.

func tilesToRead(file: string): int =
  result = 1
  for (name, tiles) in SeveralTiles:
    if name == file:
      result = tiles

func refusals(file: string): set[J2kFeature] =
  for (feature, files) in RefusedPictures:
    if file in files:
      result.incl feature

proc testPictures() =
  # Each tile ends with its last packet, so one wrong length anywhere misses the end. A
  # picture that needs a feature not built yet is refused by the name of that feature.
  const Refusable =
    PacketsUnsupportedFeatures + OrderUnsupportedFeatures + SegmentsUnsupportedFeatures
  var
    seen: seq[string]
    pictures = 0
  for r in references():
    if r.file notin seen:
      seen.add r.file
      let file = tilesOf(r.fileBytes, name = r.file)
      var
        features = file.refused
        read = 0
      for i, stream in file.tiles:
        let
          got = stream.read()
          name = r.file & ", tile " & $i
        if got.status == j2UnsupportedFeature:
          doAssert got.feature in Refusable, name & ": " & $got.feature
          features.incl got.feature
        else:
          doAssert got.status == j2Ok, name & ": " & $got.status
          let last = stream.spans[^1]
          doAssert got.past == last.offset + last.len, name & " to its end"
          doAssert got.inSpan == stream.spans.high, name & ", its last part"
          inc read
      let known = r.file.refusals
      doAssert features == known,
        r.file & ": refused for " & $features & ", in the table for " & $known
      let tiles = if known == {}: r.file.tilesToRead else: 0
      doAssert read == tiles, r.file & ": " & $read & " tiles read, not " & $tiles
      if read > 0:
        inc pictures
  for (_, files) in RefusedPictures:
    for file in files:
      doAssert file in seen, file & " is not in the manifest"
  for (file, _) in SeveralTiles:
    doAssert file in seen, file & " is not in the manifest"
  doAssert pictures == PicturesRead, $pictures & " pictures read, not " & $PicturesRead

proc testCutInUnwantedPacket() =
  let
    data = reference("rgb53pcrlsubtiles.j2k", 0).fileBytes
    options = J2kOptions(reduce: 2, region: J2kRect(width: 44, height: 37))
    full = opened(data).read()
    reduced = opened(data, options)
    complete = reduced.read()
  doAssert full.status == j2Ok, "full PCRL tile: " & $full.status
  doAssert complete.status == j2Ok and
    complete.past == reduced.span.offset + reduced.span.len,
    "reduced PCRL reads to the tile's end"
  let higher = full.blocks.pieces.filterIt(
    it.resolution > 0 and it.spans.len > 0 and it.spans[0].len > 1
  )
  doAssert higher.len > 0
  let endOfData = higher[0].spans[0].offset + 1
  doAssert complete.blocks.pieces.anyIt(
    it.spans.len > 0 and it.spans[0].offset > endOfData
  ), "a wanted packet follows the cut in the unwanted packet"
  var cut = reduced
  cut.span.len = endOfData - cut.span.offset
  let got = cut.read()
  doAssert got.status == j2CutData and got.past < endOfData,
    "reduced PCRL reports an interior packet cut"
  doAssert decode(data.toOpenArray(0, int(endOfData) - 1), options).r.status == j2CutData

proc testComponentSettings() =
  # The components of mixed53.j2k have 8, 12 and 5 bits and steps of their own: the last two by
  # a QCC each.
  const Gains: array[SubBand, int] = [LL: 0, HL: 1, LH: 1, HH: 2] # T.800 Table E.1.
  let got = opened(reference("mixed53.j2k", 0).fileBytes).read()
  doAssert got.status == j2Ok
  var blocks: array[3, int]
  for p in got.blocks.pieces:
    # T.800 E-2 with two guard bits, and E-4.
    let planes = 2 + [8, 12, 5][p.component] + Gains[p.band] - 1
    doAssert p.planes == planes, "Component " & $p.component & ", " & $p.band
    inc blocks[p.component]
  doAssert 0 notin blocks, $blocks

proc testPartsOfPictures() =
  # A smaller request keeps the blocks of the whole one that lie in its windows, no others.
  for file in ["grey53blocks.jp2", "rgb53.jp2", "rgb97mct.jp2", "grey53offset.jp2"]:
    let
      data = reference(file, 0).fileBytes
      all = opened(data).read().blocks.pieces
    for options in [
      J2kOptions(reduce: 1),
      J2kOptions(reduce: 2),
      J2kOptions(region: J2kRect(x: 40, y: 30, width: 1, height: 1)),
      J2kOptions(reduce: 1, region: J2kRect(x: 3, y: 5, width: 9, height: 20)),
    ]:
      let
        stream = opened(data, options)
        got = stream.read()
      var want: seq[Piece]
      for piece in all:
        let
          window =
            stream.components[piece.component].windowOf(piece.resolution, piece.band)
          b = piece.bounds
        if max(b.x0, window.x0) < min(b.x1, window.x1) and
            max(b.y0, window.y0) < min(b.y1, window.y1):
          want.add piece
      doAssert got.status == j2Ok
      # The packets of the resolutions that a reduced size leaves out are not read.
      let tileEnd = stream.span.offset + stream.span.len
      doAssert (got.past < tileEnd) == (options.reduce > 0), file
      doAssert options.reduce == 0 or want.len < all.len, "Fewer levels, fewer blocks"
      doAssert got.blocks.pieces == want, file

proc testPrefixesOfAPicture() =
  let
    stream = opened(reference("grey53blocks.jp2", 0).fileBytes)
    whole = stream.read().blocks.pieces
  for length in 0'i64 ..< stream.span.len:
    var cut = stream
    cut.span.len = length
    let
      got = cut.read()
      kept = got.blocks.pieces
    doAssert got.status == j2CutData, $length
    doAssert kept.len <= whole.len
    for i, piece in kept:
      var want = whole[i]
      if i == kept.high and piece.size < want.size:
        doAssert want.spans[0].offset + piece.size == stream.span.offset + length
        want.spans[0].len = piece.size
      doAssert piece == want, "Block " & $i & " of the first " & $length & " bytes"

testPictures()
testCutInUnwantedPacket()
testComponentSettings()
testPartsOfPictures()
testPrefixesOfAPicture()
