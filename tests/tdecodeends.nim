## Checks what `decodeJ2k` leaves behind when it ends early, or with a fault: the whole output or
## nothing, in two buffers of other contents. `decode` of decoding.nim checks that for every call.
## Seen to fail with each of these taken out alone: that a tile with a fault is still rebuilt and
## that the fault is told; each of the three places that ask `stop`, that `readPackets` is given
## it, and that nothing goes on after it; the check of the buffer before the decode; that a limit
## or a stop comes in place of a fault and takes its marker away; and that `written` follows the
## pixels and not the status.
## `damagedBoxes` was seen to fail with a palette's index not held to its entries, and with a row of
## cdef for a channel that is not there let in.
## `wrongSymbols` was seen to fail with a wrong symbol that ended the tile, and with one not told.
## Those of several tiles were seen to fail without the clearing of the output, `stopsBetweenTiles`
## with it cleared before the first tile is decoded and with a decode that goes on after a stop,
## `missingTiles` with a missing tile that ends the decode, and `firstFaultStays` with the last fault
## told. With the channels of a tile taken to cover the same pixels, `missingSpacedTiles`,
## `stopsBetweenTiles` and `workBetweenTiles` fail for the tiles of spaced channels.
## `memoryLimits` was seen to fail with the planes of a tile not given back.
## `shortenedTile` failed when a shortened JP2 was still reported as cut and when the EOC
## requirement was removed, and when `incomplete` was told for a decode that wrote nothing.

import std/[assertions, sequtils, strutils]
import nimJPEG2000io
import channelmodel, decoding, refpics
from packetstreams import read, tilesOf

const
  Small = ["grey53size2x2.jp2", "grey97u2.j2k", "grey53s1.j2k"]
  Later = [
    "grey53prec.j2k", "grey53prectiny.j2k", "grey53reset.j2k", "grey53causal.j2k",
    "grey53segsym.j2k",
  ] ## Several precincts, and the styles of the blocks.
  SixParts = "rgb53onetpr.j2k"
    ## One tile in as many tile-parts. Its blocks come in two layers, whose bytes are joined, so
    ## it needs more than a peek counts and the first piece of spans.
  Spaced = [
    "rgb53sub2x2.j2k", "rgb53sub2x1.j2k", "rgb53sub1x2.j2k", "rgb53all2x2.j2k",
    "rgb97sub2x2.j2k", "rgb97sub2x2even.j2k",
  ]
    ## Components spaced wider than the pixels. Not mixed53sub: like mixed53, which is not
    ## spaced, it needs more than the first piece of spans.
  Mapped = [
    "pal53rgb.jp2", "pal53depths.jp2", "pal53direct.jp2", "rgb53bgr.jp2",
    "rgb53alpha.jp2",
  ] ## Channels that are not the components in their order, or hold opacity.
  Tiles = [
    "grey53offset.jp2", "grey97offset.jp2", "rgb53tiles.jp2", "rgb97tiles.jp2",
    "rgb53thin.jp2", "rgb53sub2x2tiles.j2k", "rgb53sub2x1tiles.j2k",
    "rgb53all2x2tiles.j2k", "rgb97sub2x2tiles.j2k", "rgb97sub2x1tiles.j2k",
    "rgb97all2x2tiles.j2k",
  ]
    ## Several tiles, of other sizes. Not rgb53tpl, whose layers are joined as in `SixParts`.

proc least(isEnough: proc(limit: int64): bool): int64 =
  ## The smallest limit that is enough.
  var short = 0'i64
  result = 1'i64 shl 30
  while result - short > 1:
    let middle = (short + result) div 2
    if isEnough(middle):
      result = middle
    else:
      short = middle

proc prefixes() =
  ## A cut picture is written once the header of its tile is there, and is whole near its end.
  ## The larger files are cut at every 29th byte.
  for name in @Small & @Later & @[SixParts]:
    let
      data = fixture(name)
      whole = data.decode
    var written, changes = 0
    var before: seq[byte]
    let step = if name in Small: 1 else: 29
    for length in countup(data.len mod step, data.len, step):
      let got = decode(data.toOpenArray(0, length - 1))
      if length < data.len - 2: # EOC can be missing.
        doAssert got.r.status == j2CutData, $got.r.status
      if written > 0:
        doAssert got.pixels.len > 0, name & ": nothing is left at " & $length
      if got.pixels.len > 0:
        inc written
        if got.pixels != before:
          inc changes
        before = got.pixels
    doAssert before == whole.pixels
    doAssert written * step in 10 ..< data.len - 60 and changes > 1,
      name & " " & $written

proc cutJpxFiles() =
  ## A JPX file that ends behind its codestream gives the picture as soon as a header tells its
  ## size, with the word that it is cut unless it ends between two boxes.
  let whole = Example.toBytes.decode.pixels
  for data in ownHeaders(Example):
    var full, sound = 0
    for length in 0 .. data.len:
      let got = data[0 ..< length].toBytes.decode
      if got.r.status == j2UnsupportedFeature:
        # It looks like a whole file that has no image header.
        doAssert got.r.feature == j2fJpx and full == 0
      else:
        doAssert got.r.status in {j2Ok, j2CutData}, $got.r.status
      if full > 0:
        doAssert got.pixels == whole, "nothing is left at " & $length
      if got.pixels == whole:
        inc full
        if got.r.ok:
          inc sound
    doAssert full > 0 and sound in 1 .. 4, $full & " " & $sound

proc damagedBytes() =
  ## Every byte with four other values. The limits keep a header that claims much from taking long.
  let
    data = fixture("grey97u2.j2k")
    options = J2kOptions(maxBytes: 4 shl 20, maxSamples: 1 shl 16, maxWork: 1 shl 22)
  var
    decoder: J2kDecoder
    seen, written: set[J2kStatus]
  for i in 0 ..< data.len:
    for flip in [0x01'u8, 0x10, 0x80, 0xFF]:
      var bad = data
      bad[i] = bad[i] xor flip
      let got = decoder.decode(bad, options)
      seen.incl got.r.status
      if got.pixels.len > 0:
        written.incl got.r.status
  doAssert written == {j2Ok, j2BadHeader, j2BadPacket, j2CutData}, $written
  doAssert {j2UnsupportedFeature, j2NotJpeg2000} <= seen, $seen

proc damagedBoxes() =
  ## Every byte of the boxes that make the channels, their lengths and types too, with other
  ## values. A value that cannot be is a bad box, and nothing is written; every other gives
  ## the whole picture, as the boxes now make it of the same components. `decode` checks the
  ## buffer.
  const Head = 8
  var
    decoder: J2kDecoder
    seen: set[J2kStatus]
    changed = 0
  for name in ["pal53depths.jp2", "pal53direct.jp2", "pal53bgr.jp2", "rgb53alpha.jp2"]:
    let
      data = fixture(name)
      text = data.toText
      components = text.codestream.toBytes.decode
      whole = components.throughBoxes(text)
    for kind in ["pclr", "cmap", "cdef"]:
      let content = text.contentAt(kind)
      if content.len > 0:
        for i in content.a - Head .. content.b:
          for flip in [0x01'u8, 0x02, 0x10, 0x80, 0xFF]:
            var bad = data
            bad[i] = bad[i] xor flip
            let
              got = decoder.decode(bad)
              place = name & ", " & kind & " at " & $(i - content.a)
            seen.incl got.r.status
            if got.r.ok:
              for row in got.r.info.channels:
                doAssert row.index in 0 ..< got.r.info.outputChannels.len, place
              doAssert got.pixels == components.throughBoxes(bad.toText), place
              if got.pixels != whole:
                inc changed
            else:
              doAssert got.r.status == j2BadBox and got.pixels.len == 0,
                place & ": " & got.r.describe
  doAssert seen == {j2Ok, j2BadBox}, $seen
  doAssert changed > 100, $changed

proc damageStaysInItsBlock() =
  ## A changed byte near the end lies in the last block, and the others are decoded as before.
  let
    r = reference("grey53blocks.jp2", 0)
    data = r.fileBytes
    whole = data.decode
  var bad = data
  bad[^12] = bad[^12] xor 0x55
  let got = bad.decode
  doAssert got.r.ok, "the arithmetic decoder does not notice"
  var differing = 0
  for i in 0 ..< whole.pixels.len:
    if got.pixels[i] != whole.pixels[i]:
      inc differing
  doAssert differing in 1 .. 150, $differing

proc wrongSymbols() =
  ## A wrong segmentation symbol is told, and spoils no more of the picture than its block does.
  ## Each changed byte lies inside one block of the highest resolution: `First` in one of the top
  ## rows, `Last` in one of the bottom right corner. What a block keeps is checked in ttilepictures.nim.
  const
    RowBytes = 2 * 31
    First = 697
    Last = 1950
  let
    data = fixture("grey53segsym.j2k")
    whole = data.decode.pixels

  proc damaged(places: openArray[int], length = data.len): Decoded =
    var bad = data[0 ..< length]
    for at in places:
      bad[at] = bad[at] xor 0x55
    bad.decode

  let
    first = damaged([First])
    last = damaged([Last])
    both = damaged([First, Last])
  for got in [first, last, both]:
    doAssert got.r.status == j2DamagedData, $got.r.status
    doAssert got.pixels.len == whole.len and got.pixels != whole
  for i in 0 ..< whole.len:
    let (row, column) = (i div RowBytes, i mod RowBytes)
    if row >= 10:
      doAssert first.pixels[i] == whole[i], "another block changed, at " & $i
      doAssert both.pixels[i] == last.pixels[i]
    if row < 30 or column < RowBytes div 2:
      doAssert last.pixels[i] == whole[i], "another block changed, at " & $i
      doAssert both.pixels[i] == first.pixels[i]
  # The headers tell that the file is cut, before any block is decoded.
  let cut = damaged([First], length = data.len - 30)
  doAssert cut.r.status == j2CutData and cut.pixels.len == whole.len
  doAssert cut.pixels != damaged([], length = data.len - 30).pixels

proc questions() =
  ## J.10 has a block in each of two bands, one component and one tile: four questions.
  var asked = 0
  let options = J2kOptions(
    stop: proc(): bool {.gcsafe, raises: [].} =
      inc asked
  )
  var dst: array[9, byte]
  doAssert decodeJ2k(Example.toBytes, dst, options).ok
  doAssert asked == 4, $asked

proc stops() =
  ## `stop` says true the nth time, for every n. It is never asked again, nor with a pixel written.
  for name in [
    "grey53size2x2.jp2", "rgb97mct.jp2", "grey53blocks.jp2", "grey53prec.j2k",
    "grey53segsym.j2k", SixParts,
  ]:
    let
      data = fixture(name)
      size = outputSize(peekJ2k(data).info)
    var decoder: J2kDecoder

    proc decodeUntil(limit: int): tuple[r: J2kResult, asked: int] =
      var asked = 0
      var dst = newSeqWith(size, 0xA5'u8)
      let options = J2kOptions(
        stop: proc(): bool {.gcsafe, raises: [].} =
          inc asked
          for value in dst:
            doAssert value == 0xA5, "asked after the pixels were written"
          result = asked == limit
      )
      # By way of a view: the closure above has captured the buffer itself.
      let view = cast[ptr UncheckedArray[byte]](addr dst[0])
      result.r = decoder.decodeJ2k(data, view.toOpenArray(0, size - 1), options)
      result.asked = asked
      if result.r.status == j2Stopped:
        doAssert dst == newSeqWith(size, 0xA5'u8)

    let whole = decodeUntil(0)
    doAssert whole.r.ok and whole.asked > 2
    # One question for each component's wavelet, one before the pixels, the others for blocks.
    if name == "grey53blocks.jp2":
      doAssert whole.asked > 40, $whole.asked
    for n in 1 .. whole.asked:
      let got = decodeUntil(n)
      doAssert got.r.status == j2Stopped and got.r.written == 0
      doAssert got.asked == n, "asked again after it said true"
    doAssert decodeUntil(whole.asked + 1).r.ok

func walkingTrees(layers: int): seq[byte] =
  ## A grey picture of 4096 by 4096 in blocks of 4 by 4, one precinct and no wavelet level. The
  ## one byte of each packet brings no block, but has the tag trees walked for all of them.
  let packets = "\xC0" & "\x80".repeat(layers - 1)
  toBytes(
    "\xFF\x4F\xFF\x51" & be(41, 2) & be(0, 2) & be(4096, 4) & be(4096, 4) & be(0, 8) &
      be(4096, 4) & be(4096, 4) & be(0, 8) & be(1, 2) & Grey8 &
      "\xFF\x52\x00\x0C\x00\x00" & be(layers, 2) & "\x00\x00\x00\x00\x00\x01" &
      "\xFF\x5C\x00\x04\x40\x40" & "\xFF\x90\x00\x0A\x00\x00" & be(14 + packets.len, 4) &
      "\x00\x01\xFF\x93" & packets & "\xFF\xD9"
  )

proc stopsInThePackets() =
  ## 281 bytes that take many seconds: `stop` is asked once for each 2^20 units of work. The
  ## limit ends the decode that nobody stops, after 8 questions.
  let
    data = walkingTrees(200)
    small = fixture("grey53size2x2.jp2")
    wanted = small.decode.pixels
  doAssert data.len == 281, $data.len
  var decoder: J2kDecoder

  proc decodeUntil(last: int): tuple[status: J2kStatus, asked: int] =
    var
      asked = 0
      dst = newSeqWith(64, 0xA5'u8)
    let
      options = J2kOptions(
        region: J2kRect(width: 8, height: 8),
        maxWork: 17 shl 19,
        stop: proc(): bool {.gcsafe, raises: [].} =
          inc asked
          asked == last,
      )
      r = decoder.decodeJ2k(data, dst, options)
    doAssert peekJ2k(data, options).ok and outputSize(r.info, options) == dst.len
    doAssert r.written == 0 and dst == newSeqWith(64, 0xA5'u8)
    (r.status, asked)

  let whole = decodeUntil(0)
  doAssert whole.status == j2LimitReached and whole.asked in 7 .. 9, $whole
  for n in [1, 2, whole.asked - 1]:
    doAssert decodeUntil(n) == (j2Stopped, n), "Question " & $n
    doAssert decoder.decode(small).pixels == wanted, "after a stop at " & $n

proc tilesWritten(got, whole: Decoded): int =
  ## Counts the tiles of a decode that ended early. They come in raster order and are as in the
  ## whole picture, and those behind them are zero.
  result = 0
  if got.pixels.len > 0:
    result = whole.tileCount
    while result > 0 and got.pixels != whole.withoutTiles(result ..< whole.tileCount):
      dec result
    doAssert result > 0,
      "written without a tile, or a tile that was not reached is not zero"

proc stopsBetweenTiles(name: string) =
  ## `stop` says true at every question of a picture of several tiles. Nothing is touched before the
  ## first tile is written; after it the picture is whole and new.
  var
    decoder: J2kDecoder
    asked, last = 0
  let
    data = fixture(name)
    whole = data.decode
    count = whole.tileCount
    options = J2kOptions(
      stop: proc(): bool {.gcsafe, raises: [].} =
        inc asked
        result = asked == last
    )

  proc ask(at: int): Decoded =
    ## `decode` calls twice, and either call has to end at the same question.
    result.pixels = newSeqWith(whole.pixels.len, 0xA5'u8)
    var second = newSeqWith(whole.pixels.len, 0x5A'u8)
    let untouched = [result.pixels, second]
    last = at
    asked = 0
    result.r = decoder.decodeJ2k(data, result.pixels, options)
    let questions = asked
    asked = 0
    doAssert decodeJ2k(data, second, options) == result.r and asked == questions
    if result.r.written == 0:
      doAssert [result.pixels, second] == untouched
      result.pixels = @[]
    else:
      doAssert result.r.written == whole.pixels.len and second == result.pixels

  doAssert ask(0).pixels == whole.pixels
  let questions = asked
  var seen = newSeq[int](count + 1)
  var before = 0
  for n in 1 .. questions:
    let got = ask(n)
    doAssert got.r.status == j2Stopped and asked == n, "asked again after it said true"
    let written = got.tilesWritten(whole)
    doAssert written >= before
    before = written
    inc seen[written]
    doAssert decoder.decode(data).pixels == whole.pixels, "after a stop at " & $n
  # Each tile has at least a block, a wavelet and its pixels to ask for, and the last is written
  # after the last question.
  for written in 0 ..< count:
    doAssert seen[written] >= 3, $seen
  doAssert seen[count] == 0, $seen
  doAssert ask(questions + 1).r.ok

proc workBetweenTiles() =
  ## The least work that writes one tile more, and one unit less, for each tile.
  let small = mosaic([tkPlain, tkFlat, tkLossy, tkPlain, tkPlain, tkLossy], 3).toBytes
  var decoder: J2kDecoder
  for item in [
    small,
    fixture("grey53offset.jp2"),
    fixture("rgb97tiles.jp2"),
    fixture("rgb53sub2x1tiles.j2k"),
  ]:
    let data = item # What a loop lends cannot be captured.
    let whole = data.decode
    let count = whole.tileCount
    var before = 0'i64
    for tiles in 1 .. count:
      let enough = least(
        proc(limit: int64): bool =
          let got = data.decode(J2kOptions(maxWork: limit))
          got.r.ok or got.tilesWritten(whole) >= tiles
      )
      doAssert enough > before
      before = enough
      for (work, written) in [(enough - 1, tiles - 1), (enough, tiles)]:
        let got = decoder.decode(data, J2kOptions(maxWork: work))
        doAssert got.tilesWritten(whole) == written, $got.r.status
        if written < count:
          doAssert got.r.status == j2LimitReached
        else:
          doAssert got.r.ok
        doAssert decoder.decode(data).pixels == whole.pixels, "after a limit"

proc missingTiles() =
  ## Each tile in turn is not there, or its header cannot be read: it is zero, the others are as
  ## they were, and it is told. With one tile left the picture is still written, with none not.
  let
    picture = tiled("rgb53tiles.jp2")
    whole = picture.toBytes.decode
    count = whole.tileCount
  var decoder: J2kDecoder
  for lost in 0 ..< count:
    var gone, bad = picture
    gone.parts.delete(lost)
    bad.parts[lost].header = "\xFF\x52\x00\x03\x00" # A COD without its settings.
    for (other, status) in [(gone, j2CutData), (bad, j2BadHeader)]:
      let got = decoder.decode(other.toBytes)
      doAssert got.r.status == status, $lost & ": " & got.r.describe
      doAssert got.pixels.len == whole.pixels.len, "nothing is written without " & $lost
      for tile in 0 ..< count:
        if tile == lost:
          doAssert got.ofTile(tile).isBlack, "tile " & $tile
        else:
          doAssert got.ofTile(tile) == whole.ofTile(tile), "tile " & $tile
      doAssert decoder.decode(picture.toBytes).pixels == whole.pixels
      let nothing = decoder.decode(
        other.toBytes,
        J2kOptions(
          region:
            J2kRect(x: 32 * (lost mod 2), y: 24 * (lost div 2), width: 9, height: 9)
        ),
      )
      doAssert nothing.r.status == status and nothing.r.written == 0
    var only = picture
    only.parts = @[picture.parts[lost]]
    let one = decoder.decode(only.toBytes)
    doAssert one.r.status == j2CutData and one.ofTile(lost) == whole.ofTile(lost)
    for tile in 0 ..< count:
      doAssert tile == lost or one.ofTile(tile).isBlack

proc missingSpacedTiles() =
  ## Each tile in turn is not there: its samples are zero wherever they are shown, in each channel
  ## at its own pixels, and no other byte changes.
  var decoder: J2kDecoder
  for name in Tiles:
    if "2x" in name:
      let picture = tiled(name)
      for reduce in 0 .. 2:
        let
          options = J2kOptions(reduce: reduce)
          whole = decoder.decode(picture.toBytes, options)
        doAssert whole.r.ok and whole.tileCount == 9
        for lost in 0 ..< whole.tileCount:
          var rest = picture
          rest.parts.delete(lost)
          let
            got = decoder.decode(rest.toBytes, options)
            expected = whole.withoutTiles(lost .. lost, reduce)
          doAssert got.r.status == j2CutData, got.r.describe
          doAssert got.pixels == expected, name & " at " & $reduce & " without " & $lost
          doAssert expected != whole.pixels, name & " at " & $reduce

proc firstFaultStays() =
  ## A tile with a bad packet and one that is cut: the one that comes first in the picture is told,
  ## and what ends the decode is told in place of either.
  let picture = mosaic([tkPlain, tkPlain, tkPlain], 3)
  var bad, cut, both, swapped = picture
  bad.parts[1].packets = "\xFF\xFF" & bad.parts[1].packets
  cut.parts[2].packets.setLen 5
  cut.parts[2].count = 2
  cut.parts.add TilePart(tile: 2, number: 1, count: 2)
  both.parts[1] = bad.parts[1]
  both.parts[2] = cut.parts[2]
  both.parts.add cut.parts[^1]
  swapped.parts[1] = cut.parts[2]
  swapped.parts[1].tile = 1
  swapped.parts[2].packets = bad.parts[1].packets
  swapped.parts.add TilePart(tile: 1, number: 1, count: 2)
  doAssert bad.toBytes.decode.r.status == j2BadPacket
  doAssert cut.toBytes.decode.r.status == j2CutData
  doAssert both.toBytes.decode.r.status == j2BadPacket
  doAssert swapped.toBytes.decode.r.status == j2CutData
  var decoder: J2kDecoder
  discard decoder.decode(picture.toBytes)
  for (other, status) in [
    (bad, j2BadPacket), (cut, j2CutData), (both, j2BadPacket), (swapped, j2CutData)
  ]:
    var mixed = other
    mixed.parts[0].packets.setLen 5
    let got = decoder.decode(mixed.toBytes)
    doAssert got.r.status == status and got.r.info.incomplete,
      "short tile beside " & $status & ": " & got.r.describe
  let whole = both.toBytes.decode
  let work = least(
    proc(limit: int64): bool =
      both.toBytes.decode(J2kOptions(maxWork: limit)).r.status == j2BadPacket
  )
  let short = both.toBytes.decode(J2kOptions(maxWork: work - 1))
  doAssert short.r.status == j2LimitReached and short.tilesWritten(whole) == 2

proc shortenedTile() =
  ## The same prefix of packets in a shortened JP2 and in a cut codestream gives the same pixels.
  let
    whole = tiled("rgb53.jp2")
    wrapped = fixture("rgb53.jp2").mapIt(char(it)).join
    jp2c = wrapped.find("jp2c")
    wrapper = wrapped[0 ..< jp2c - 4].toBytes
    bare = whole.toBytes
    part = whole.parts[0]
  var decoder: J2kDecoder
  let sound = decoder.decode(bare)
  for n in countup(1, part.packets.len, 97):
    var shortened = whole
    shortened.parts[0].packets.setLen(part.packets.len - n)
    let
      data = shortened.toBytes
      jp2 = wrapper & (be(8 + data.len, 4) & "jp2c").toBytes & data
      crop = J2kOptions(reduce: 1, region: J2kRect(x: 4, y: 6, width: 28, height: 24))
    for options in [J2kOptions(), crop]:
      let
        cut = decoder.decode(bare[0 ..< bare.len - 2 - n], options)
        got = decoder.decode(jp2, options)
      doAssert cut.r.status == j2CutData and not cut.r.info.incomplete,
        "unchanged Psot: " & cut.r.describe
      doAssert got.r.ok and got.pixels == cut.pixels, "short JP2: " & got.r.describe
      if options.reduce == 0:
        doAssert got.r.info.incomplete, "short JP2 lost incomplete"
      else:
        doAssert got.r.info.incomplete ==
          (decoder.decode(data[0 ..< data.len - 2], options).r.status == j2CutData),
          "reduced region must report only wanted packets"
    let withoutEoc = decoder.decode(data[0 ..< data.len - 2])
    doAssert withoutEoc.r.status == j2CutData and not withoutEoc.r.info.incomplete,
      "without EOC: " & withoutEoc.r.describe
    shortened.parts[0].count = 2
    let missing = decoder.decode(shortened.toBytes)
    doAssert missing.r.status == j2CutData and not missing.r.info.incomplete,
      "announced part missing: " & missing.r.describe
    doAssert decoder.decode(bare) == sound and not sound.r.info.incomplete,
      "incomplete stayed in a used decoder"
  var toEoc = bare[0 ..< bare.len - part.packets.len div 2]
  let at = whole.lead.len + 6
  toEoc[at ..< at + 4] = @[0'u8, 0, 0, 0]
  let withoutEoc = decoder.decode(toEoc)
  doAssert withoutEoc.r.status == j2CutData and not withoutEoc.r.info.incomplete
  toEoc.add [0xFF'u8, 0xD9]
  let withEoc = decoder.decode(toEoc)
  doAssert withEoc.r.ok and withEoc.r.info.incomplete, "short Psot zero with EOC"
  doAssert withEoc.pixels == withoutEoc.pixels
  # The packets are read, but no pixel is written.
  let work = least(
    proc(limit: int64): bool =
      toEoc.decode(J2kOptions(maxWork: limit)).r.ok
  )
  let ended = decoder.decode(toEoc, J2kOptions(maxWork: work - 1))
  doAssert ended.r.status == j2LimitReached and not ended.r.info.incomplete,
    "incomplete without a picture: " & ended.r.describe

proc prefixesOfTiles() =
  ## Every prefix of a file of six tiles: the tiles before the cut are there, that at the cut has
  ## what its bytes gave, and the others are zero.
  let
    picture = mosaic([tkPlain, tkFlat, tkLossy, tkPlain, tkLossy, tkPlain], 3)
    data = picture.toBytes
    whole = data.decode
  var
    decoder: J2kDecoder
    ends = @[picture.lead.len] # Where each tile starts, and the last one ends.
    most = 0
  for part in picture.parts:
    let past = ends[^1] + part.segment.len
      # Not in the `add`: that reads a list being moved.
    ends.add past
  doAssert ends[^1] == data.len - 2 and whole.r.ok
  for length in 0 ..< data.len:
    let
      got = decoder.decode(data.toOpenArray(0, length - 1))
      complete = ends.countIt(it <= length) - 1
    if length < ends[^1]: # EOC can be missing.
      doAssert not got.r.ok, "at " & $length
    if complete > 0:
      doAssert got.pixels.len == whole.pixels.len, "at " & $length
    if got.pixels.len > 0:
      for tile in 0 ..< whole.tileCount:
        if tile < complete:
          doAssert got.ofTile(tile) == whole.ofTile(tile), $tile & " at " & $length
        elif tile > complete:
          doAssert got.ofTile(tile).isBlack, $tile & " at " & $length
    most = max(most, complete)
    if length mod 16 == 0:
      doAssert decoder.decode(data).pixels == whole.pixels, "after a cut at " & $length
  doAssert most == whole.tileCount

proc cutAfterWantedPackets(file: string) =
  # A cut inside the first tile-part is still told even if its wanted packets all arrived.
  let
    data = fixture(file)
    options = J2kOptions(reduce: 1, region: J2kRect(x: 0, y: 0, width: 40, height: 40))
    first = tilesOf(data, options).tiles[0]
    read = first.read()
    reduced = data.decode(options)
    cut = decode(data.toOpenArray(0, int(read.past) - 1), options)
  doAssert read.status == j2Ok and read.past < first.spans[0].offset + first.spans[0].len
  doAssert reduced.r.ok and cut.r.status == j2CutData and cut.pixels == reduced.pixels

proc workLimits() =
  ## From the least that a peek accepts upward, one by one or in steps.
  for (name, step) in [
    ("grey53size2x2.jp2", 1'i64),
    ("grey53s1.j2k", 41),
    ("rgb97mct.jp2", 1009),
    ("pal53direct.jp2", 31),
  ]:
    let data = fixture(name)
    let peeked = least(
      proc(limit: int64): bool =
        peekJ2k(data, J2kOptions(maxWork: limit)).ok
    )
    let whole = data.decode
    var
      work = peeked
      refused = 0
      ended = false
    while not ended:
      let got = data.decode(J2kOptions(maxWork: work))
      if got.r.ok:
        doAssert got.pixels == whole.pixels
        ended = true
      else:
        doAssert got.r.status == j2LimitReached, $got.r.status
        inc refused
      work += step
    doAssert refused > 10, name & " " & $refused

proc memoryLimits() =
  ## A peek counts all but the list of the blocks' spans, 24 bytes each: the first piece holds
  ## 64 of them, and each next one is twice as large. Also with the rows of spaced channels. Of
  ## several tiles the largest needs as much, and what it took is there again for the next.
  for name in @["grey53.jp2", "rgb53mct.jp2", "rgb97.jp2", "grey53size2x2.jp2"] & @Later &
      @Spaced & @Mapped & @Tiles:
    let data = fixture(name)
    let peeked = least(
      proc(limit: int64): bool =
        peekJ2k(data, J2kOptions(maxBytes: limit)).ok
    )
    doAssert data.decode(J2kOptions(maxBytes: peeked)).r.status == j2LimitReached, name
    let spans = if name == "grey53prectiny.j2k": 256 else: 64
    doAssert data.decode(J2kOptions(maxBytes: peeked + spans * 24)).r.ok, name

proc whatEndsItIsTold() =
  ## A limit, a stop or a short buffer comes in place of a fault that the peek told.
  let
    data = fixture("rgb53.jp2")
    cut = data[0 ..< data.len div 2]
  doAssert cut.decode.r.status == j2CutData
  let always = J2kOptions(
    stop: proc(): bool {.gcsafe, raises: [].} =
      true
  )
  let stopped = cut.decode(always)
  doAssert stopped.r.status == j2Stopped and stopped.r.marker == 0
  let work = least(
    proc(limit: int64): bool =
      peekJ2k(data, J2kOptions(maxWork: limit)).ok
  )
  doAssert cut.decode(J2kOptions(maxWork: work)).r.status == j2LimitReached
  # Behind the header of the tile nothing is known: the middle of the range.
  let tone = Example.toBytes[0 ..< Example.len - 18].decode
  doAssert tone.r.status == j2CutData and tone.pixels == newSeqWith(9, 128'u8)
  # Bytes behind the tile-part are damage that costs no pixel.
  var junk = Example.toBytes
  junk[^1] = 0
  let got = junk.decode
  doAssert got.r.status == j2BadHeader and got.pixels == Example.toBytes.decode.pixels
  # A header of the tile that cannot be read leaves nothing to decode.
  var lost = Example.toBytes
  lost[^19] = 0 # The second byte of SOD.
  doAssert lost.decode.r.written == 0 and not lost.decode.r.ok

proc shortBuffers() =
  let data = fixture("rgb53.jp2")
  let size = 61 * 43 * 3
  var dst = newSeqWith(size, 0xA5'u8)
  let untouched = dst
  for bytes in [data, data[0 ..< data.len - 300]]:
    for length in [0, 1, size - 1]:
      let r = decodeJ2k(bytes, dst.toOpenArray(0, length - 1))
      doAssert r.status == j2BufferTooSmall and r.written == 0 and r.marker == 0
      doAssert outputSize(r.info) == size and dst == untouched
  var asked = false
  let options = J2kOptions(
    stop: proc(): bool {.gcsafe, raises: [].} =
      asked = true
  )
  doAssert decodeJ2k(data, dst.toOpenArray(0, size - 2), options).status ==
    j2BufferTooSmall
  doAssert not asked, "decoded for nothing"
  doAssert decodeJ2k(data, dst).ok and dst != untouched
  # A region between the points of the reduced grid has no pixels, and needs no buffer.
  let none = J2kOptions(region: J2kRect(x: 1, y: 1, width: 1, height: 1), reduce: 2)
  var nothing: seq[byte]
  let r = decodeJ2k(data, nothing, none)
  doAssert r.ok and r.written == 0

proc decoderIsUsedAgain() =
  ## Large, small and large again, of either wavelet, after each way that a decode can end.
  let
    large = fixture("rgb53mct.jp2")
    small = fixture("grey53size2x2.jp2")
    lossy = fixture("rgb97.jp2")
    wanted = [large, small, large, lossy, large].mapIt(it.decode.pixels)
  var asked = 0
  let late = J2kOptions(
    stop: proc(): bool {.gcsafe, raises: [].} =
      inc asked
      asked mod 8 == 0
  )
  let work = least(
    proc(limit: int64): bool =
      peekJ2k(large, J2kOptions(maxWork: limit)).ok
  )

  proc leastMemory(data: seq[byte]): int64 =
    least(
      proc(limit: int64): bool =
        peekJ2k(data, J2kOptions(maxBytes: limit)).ok
    )

  let
    memory = large.leastMemory
    little = J2kOptions(maxBytes: small.leastMemory + 64 * 24)
  var refused = large
  refused.highThroughput
  var decoder: J2kDecoder
  for (data, options, status) in [
    (large, J2kOptions(), j2Ok),
    (large, late, j2Stopped),
    (large, J2kOptions(maxWork: work + 9000), j2LimitReached),
    (large, J2kOptions(maxBytes: memory), j2LimitReached),
    (large[0 ..< 900], J2kOptions(), j2CutData),
    (refused, J2kOptions(), j2UnsupportedFeature),
    (@[1'u8, 2, 3], J2kOptions(), j2NotJpeg2000),
  ]:
    asked = 0
    doAssert decoder.decode(data, options).r.status == status, $status
    for i, next in [large, small, large, lossy, large]:
      doAssert decoder.decode(next).pixels == wanted[i], "after " & $status
    doAssert decoder.decode(small, little).r.ok, "charged for the larger picture"

proc main*() =
  shortenedTile()
  prefixes()
  cutJpxFiles()
  damagedBytes()
  damagedBoxes()
  damageStaysInItsBlock()
  wrongSymbols()
  questions()
  stops()
  stopsInThePackets()
  stopsBetweenTiles("grey53offset.jp2")
  stopsBetweenTiles("rgb53sub2x2tiles.j2k")
  workBetweenTiles()
  missingTiles()
  missingSpacedTiles()
  firstFaultStays()
  prefixesOfTiles()
  cutAfterWantedPackets("rgb53rlcp.jp2")
  cutAfterWantedPackets("rgb53rpcl.jp2")
  workLimits()
  memoryLimits()
  whatEndsItIsTold()
  shortBuffers()
  decoderIsUsedAgain()

when isMainModule:
  main()
