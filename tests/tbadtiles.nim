## Checks header faults confined to a tile, including the status and every output byte.
## Seen to fail with each of these checks removed alone: skipping invalid settings in a picture
## of several tiles, refusing them in a picture of one, refusing a request with a bad tile and none
## that is usable, giving what else is in its way before that, charging the largest usable tile,
## asking `stop` between tile checks, and skipping bad tiles before reading packets.
## `besideWhatIsCut`, `markerOfDamagedPart` and `randomFiles` were seen to fail with the first fault
## in raster order as the status, with the bad tiles told behind the faults of the tile-parts, and
## with the bad tiles not told at all.
## `shorteningBesideHeaderFault` fails if the first fault's marker is used to tell whether
## the walk reached EOC.

import std/[assertions, random, sequtils, strutils]
import nimJPEG2000io
import decoding
from peeking import least, siz

const
  ShortQuant = "\xFF\x5C\x00\x04\x40\x40" ## One step, where one level needs four.
  BrokenQuant = "\xFF\x5C\x00\x02" ## A segment too short for any QCD.
  Canary = 0xA5'u8

func withHt(cod: string): string =
  ## Sets the bit of the block style that asks for the High-throughput coder (T.814).
  result = cod
  result[12] = char(ord(result[12]) or 0x40)

proc recovered(
    decoder: var J2kDecoder,
    picture: Tiled,
    sound: Decoded,
    lost: Slice[int],
    options = J2kOptions(),
) =
  let data = picture.toBytes
  let peek = peekJ2k(data, options)
  doAssert peek.status == j2BadHeader and peek.info == sound.r.info, $peek.status
  let got = decoder.decode(data, options)
  doAssert got.r.status == j2BadHeader, $got.r.status
  doAssert got.r.written == sound.pixels.len, "sound tiles were left unwritten"
  doAssert got.pixels == sound.withoutTiles(lost, options.reduce),
    "pixels differ outside the skipped tiles or are nonzero inside them"

proc firstAndLast() =
  let picture = tiled("rgb53tiles.jp2")
  var decoder: J2kDecoder
  for options in [
    J2kOptions(),
    J2kOptions(reduce: 1),
    J2kOptions(region: J2kRect(x: 3, y: 2, width: 53, height: 38), reduce: 1),
  ]:
    let sound = decoder.decode(picture.toBytes, options)
    doAssert sound.r.ok and sound.tileCount == picture.parts.len
    for tile in [0, picture.parts.high]:
      decoder.recovered(
        picture.withHeader(tile, ShortQuant), sound, tile .. tile, options
      )
    doAssert decoder.decode(picture.toBytes, options).pixels == sound.pixels,
      "a reused decoder skipped a sound tile"

proc refused(
    data: openArray[byte],
    status: J2kStatus,
    options = J2kOptions(),
    feature = j2fUnspecified,
) =
  let peek = peekJ2k(data, options)
  doAssert peek.status == status and peek.feature == feature,
    $peek.status & " (" & $peek.feature & ") instead of " & $status
  var dst = newSeqWith(outputSize(peek.info, options) + 3, Canary)
  let got = decodeJ2k(data, dst, options)
  doAssert got == peek and dst.allIt(it == Canary),
    "a refused decode changed the buffer"

proc noSoundTile() =
  let only = mosaic([tkPlain], 1).withHeader(0, ShortQuant)
  only.toBytes.refused(j2BadHeader)
  only.toBytes.refused(j2BadHeader, J2kOptions(maxSamples: 1))
  var all = mosaic([tkPlain, tkPlain], 2)
  for part in all.parts.mitems:
    part.header = ShortQuant
  all.toBytes.refused(j2BadHeader)
  var short = [Canary]
  let got = decodeJ2k(all.toBytes, short)
  doAssert got.status == j2BadHeader and got.written == 0 and short == [Canary],
    "the buffer size took precedence when every tile was bad"
  for bad in 0 .. 1:
    var lost = mosaic([tkPlain, tkPlain], 2).withHeader(bad, ShortQuant)
    lost.parts.delete(1 - bad)
    lost.toBytes.refused(j2BadHeader)
  let region = J2kOptions(region: J2kRect(width: Side, height: Side))
  let left = mosaic([tkPlain, tkPlain], 2).withHeader(0, ShortQuant)
  left.toBytes.refused(j2BadHeader, region)
  let right = mosaic([tkPlain, tkPlain], 2).withHeader(1, ShortQuant)
  let sound = mosaic([tkPlain, tkPlain], 2).toBytes.decode(region)
  doAssert right.toBytes.decode(region) == sound, "an untouched bad tile was reported"

proc competingStatuses() =
  let picture = mosaic([tkPlain, tkPlain, tkPlain], 3)
  var decoder: J2kDecoder
  let sound = decoder.decode(picture.toBytes)
  let ht = Coding.withHt
  for (bad, other) in [(0, 1), (1, 0)]:
    let damaged = picture.withHeader(bad, ShortQuant)
    damaged.withHeader(other, ht).toBytes.refused(
      j2UnsupportedFeature, feature = j2fHighThroughput
    )
    var flat = Coding
    flat[9] = '\x00'
    damaged.withHeader(other, flat).toBytes.refused(
      j2InvalidRequest, J2kOptions(reduce: 1)
    )
    var missing = damaged
    missing.parts.delete(other)
    decoder.recovered(missing, sound, 0 .. 1)
  picture.withHeader(0, ShortQuant).toBytes.refused(
    j2InvalidRequest, J2kOptions(reduce: 2)
  )

proc told(data: openArray[byte], marker = 0'u16): Decoded =
  ## Expects `j2BadHeader` of a peek and of a decode that writes the picture.
  let peek = peekJ2k(data)
  doAssert peek.status == j2BadHeader, "the peek says " & $peek.status
  result = data.decode
  doAssert result.r.status == j2BadHeader, "the decode says " & $result.r.status
  doAssert result.r.written > 0, "the usable tiles were left unwritten"
  doAssert peek.marker == marker and result.r.marker == marker,
    "the marker is another's"

proc halfThere(picture: Tiled, tile: int): Tiled =
  ## The picture with a tile that announces a second part, which is not in the file.
  result = picture
  result.parts[tile].count = 2

proc besideWhatIsCut() =
  let row = mosaic([tkPlain, tkPlain, tkPlain], 3)
  let bad = row.withHeader(1, ShortQuant)
  let sound = row.toBytes.decode
  # The packets of tile 0 are complete, and only an empty part of it is not there.
  doAssert bad.halfThere(0).toBytes.told.pixels == sound.withoutTiles(1 .. 1)
  var half = tiled("rgb53tiles.jp2").withHeader(2, ShortQuant).halfThere(0)
  half.parts[0].packets.setLen(half.parts[0].packets.len div 2)
  discard half.toBytes.told
  var noPackets = bad
  noPackets.parts[0].packets = ""
  discard noPackets.toBytes.told
  let backwards =
    Tiled(lead: bad.lead, parts: @[bad.parts[2], bad.parts[1], bad.parts[0]])
  let whole = backwards.toBytes
  discard whole[0 ..< whole.len - 5].told
  # A wrapper whose jp2c is longer than the file.
  var wrapped = fixture("rgb53tiles.jp2").mapIt(char(it)).join
  wrapped.setLen(wrapped.find("\xFF\x4F\xFF\x51"))
  wrapped = wrapped[0 ..< wrapped.len - 8] & be(1 shl 20, 4) & "jp2c"
  let tiles = tiled("rgb53tiles.jp2")
  let cut = wrapped.toBytes & tiles.toBytes
  doAssert cut.decode.r.status == j2CutData
  discard (wrapped.toBytes & tiles.withHeader(1, ShortQuant).toBytes).told

proc markerOfDamagedPart() =
  ## The marker of a damaged part header is told only when no tile is bad.
  let damaged = mosaic([tkPlain, tkPlain, tkPlain], 3).withHeader(2, BrokenQuant)
  discard damaged.toBytes.told(marker = 0xFF5C)
  discard damaged.withHeader(0, ShortQuant).toBytes.told

proc shorteningBesideHeaderFault() =
  ## A fault's marker can stay even when the walk reaches EOC.
  let picture = mosaic([tkPlain, tkPlain, tkPlain], 3)
  var short = picture
  short.parts[0].packets.setLen 5
  let damaged = short.withHeader(1, BrokenQuant)
  var missing = short
  missing.parts.delete(1)
  var decoder: J2kDecoder
  discard decoder.decode(picture.toBytes)
  for (other, status) in [(damaged, j2BadHeader), (missing, j2CutData)]:
    let got = decoder.decode(other.toBytes)
    doAssert got.r.status == status and got.r.info.incomplete,
      "short tile beside a header fault: " & got.r.describe

proc badTransform() =
  var picture = mosaic([tkPlain, tkPlain], 2)
  picture.lead =
    siz(4, 2, @[Grey8, "\x07\x02\x01", Grey8], tileWidth = 2) & Quant & Coding
  for part in picture.parts.mitems:
    part.packets = "\0\0\0\0\0\0" # One empty packet per component and resolution.
  var decoder: J2kDecoder
  let sound = decoder.decode(picture.toBytes)
  doAssert sound.r.ok
  var transform = Coding
  transform[8] = '\x01'
  let bad = picture.withHeader(0, transform)
  decoder.recovered(bad, sound, 0 .. 0)
  let mixedWavelet =
    "\xFF\x53\x00\x09\x01\x00\x01\x04\x04\x00\x00" &
    "\xFF\x5D\x00\x0C\x01\x42\x48\x00\x48\x00\x48\x00\x48\x00"
  decoder.recovered(picture.withHeader(0, transform & mixedWavelet), sound, 0 .. 0)
  var missing = picture
  missing.parts.delete(0)
  var questions = 0
  let options = J2kOptions(
    stop: proc(): bool {.gcsafe, raises: [].} =
      inc questions
  )
  discard decoder.decode(missing.toBytes, options)
  let forSoundTile = questions
  questions = 0
  discard decoder.decode(bad.toBytes, options)
  doAssert questions == forSoundTile,
    "the bad tile entered the packet or wavelet stages"

proc memoryOfSoundTiles() =
  # Empty packets need no block spans, so all the memory is known from the headers.
  let picture = Tiled(
    lead: siz(5, 9, @[Grey8], tileWidth = 4) & Quant & Coding,
    parts: @[
      TilePart(tile: 0, count: 1, packets: "\0\0"),
      TilePart(tile: 1, count: 1, packets: "\0\0"),
    ],
  )
  let sound = picture.toBytes
  let data = picture.withHeader(0, ShortQuant).toBytes
  let
    allBytes = least(
      proc(bytes: int64): bool =
        peekJ2k(sound, J2kOptions(maxBytes: bytes)).ok
    )
    someBytes = least(
      proc(bytes: int64): bool =
        peekJ2k(data, J2kOptions(maxBytes: bytes)).status == j2BadHeader
    )
  doAssert someBytes < allBytes, "the memory of the bad tile was counted"
  data.refused(j2LimitReached, J2kOptions(maxBytes: someBytes - 1))
  var decoder: J2kDecoder
  decoder.recovered(
    picture.withHeader(0, ShortQuant),
    sound.decode,
    0 .. 0,
    J2kOptions(maxBytes: someBytes),
  )

proc workAndStop() =
  var picture = mosaic(newSeqWith(6000, tkPlain), 120)
  for part in picture.parts.mitems:
    part.header = ShortQuant
    part.packets = ""
  let data = picture.toBytes
  let enough = least(
    proc(work: int64): bool =
      peekJ2k(data, J2kOptions(maxWork: work)).status == j2BadHeader
  )
  doAssert enough > 1 shl 20, "the work of the bad tiles was not charged"
  data.refused(j2LimitReached, J2kOptions(maxWork: enough - 1))
  data.refused(j2LimitReached, J2kOptions(maxSamples: 1))
  data.refused(
    j2Stopped,
    J2kOptions(
      stop: proc(): bool {.gcsafe, raises: [].} =
        true
    ),
  )
  data.refused(
    j2Stopped,
    J2kOptions(
      maxSamples: 1,
      stop: proc(): bool {.gcsafe, raises: [].} =
        true,
    ),
  )

type
  TileState = enum
    tsSound
    tsMissing
    tsHalfThere ## A second part is announced and not there. The packets are complete.
    tsDamaged ## The header of its part cannot be read.
    tsBad ## Its settings cannot be right.

  Request = object ## What is asked of a picture whose tiles are all sound.
    options: J2kOptions
    sound: Decoded
    touched: seq[bool] ## For each tile, whether the request needs it.

proc request(picture: Tiled, options: J2kOptions): Request =
  ## A tile is touched when a feature that is refused in it refuses the request.
  let at = picture.lead.find("\xFF\x52")
  let ht = picture.lead[at ..< at + Coding.len].withHt
  result = Request(options: options, sound: picture.toBytes.decode(options))
  doAssert result.sound.r.ok
  for tile in 0 .. picture.parts.high:
    let peek = peekJ2k(picture.withHeader(tile, ht).toBytes, options)
    result.touched.add (peek.status, peek.feature) ==
      (j2UnsupportedFeature, j2fHighThroughput)

proc inStates(picture: Tiled, states: openArray[TileState]): Tiled =
  result = Tiled(lead: picture.lead)
  for tile, state in states:
    var part = picture.parts[tile]
    case state
    of tsSound, tsMissing:
      discard
    of tsHalfThere:
      part.count = 2
    of tsDamaged:
      part.header = BrokenQuant
    of tsBad:
      part.header = ShortQuant
    if state != tsMissing:
      result.parts.add part

proc expected(request: Request, states: openArray[TileState]): (J2kStatus, uint16) =
  ## The status, and its marker where that is certain.
  result = (j2Ok, 0'u16)
  for tile, state in states:
    if state == tsBad and request.touched[tile]:
      return (j2BadHeader, 0'u16)
  if tsDamaged in states:
    result = (j2BadHeader, 0xFF5C'u16)
  elif tsMissing in states or tsHalfThere in states:
    result[0] = j2CutData

proc pixels(request: Request, states: openArray[TileState]): seq[byte] =
  ## Those of the sound picture, with zero for each tile that is lost.
  var left = request.sound
  for tile, state in states:
    if state in {tsMissing, tsDamaged, tsBad}:
      left.pixels = left.withoutTiles(tile .. tile, request.options.reduce)
  left.pixels

proc randomFiles() =
  ## Tiles in any state and any order in the file: the status is as `expected` says, in a peek and in
  ## a decode, and every tile that can be read is shown.
  const Mix =
    [tsSound, tsSound, tsSound, tsSound, tsMissing, tsHalfThere, tsDamaged, tsBad]
    ## Half of the tiles are sound, or no file would be.
  var
    random = initRand(30)
    decoder: J2kDecoder
    seen: array[J2kStatus, int]
  # Two thousand in all, most of them of the picture that decodes fastest.
  for (picture, files) in [
    (mosaic(newSeqWith(6, tkPlain), 3), 1840),
    (tiled("rgb53tiles.jp2"), 80),
    (tiled("rgb97sub2x2tiles.j2k"), 80),
  ]:
    let image = peekJ2k(picture.toBytes).info.image
    var requests =
      @[picture.request(J2kOptions()), picture.request(J2kOptions(reduce: 1))]
    for _ in 1 .. 6:
      let (x, y) = (random.rand(image.width - 1), random.rand(image.height - 1))
      let region = J2kRect(
        x: x,
        y: y,
        width: 1 + random.rand(image.width - x - 1),
        height: 1 + random.rand(image.height - y - 1),
      )
      requests.add picture.request(J2kOptions(region: region))
    for _ in 1 .. files:
      let request = random.sample(requests)
      let states = newSeqWith(picture.parts.len, random.sample(Mix))
      var file = picture.inStates(states)
      if file.parts.len > 0:
        # A picture without any tile-part is refused by its main header.
        random.shuffle(file.parts)
        let data = file.toBytes
        let (status, marker) = request.expected(states)
        let peek = peekJ2k(data, request.options)
        let got = decoder.decode(data, request.options)
        doAssert peek.status == status and got.r.status == status,
          $states & ": " & $peek.status & " and " & $got.r.status & " for " & $status
        if status == j2BadHeader:
          doAssert peek.marker == marker and got.r.marker == marker, $states
        if got.r.written > 0:
          doAssert got.pixels == request.pixels(states), $states
        else:
          doAssert request.pixels(states).allIt(it == 0), "a tile was not shown"
        inc seen[status]
  for status in [j2Ok, j2CutData, j2BadHeader]:
    doAssert seen[status] > 0, $status

proc main*() =
  firstAndLast()
  noSoundTile()
  competingStatuses()
  besideWhatIsCut()
  markerOfDamagedPart()
  shorteningBesideHeaderFault()
  badTransform()
  memoryOfSoundTiles()
  workAndStop()
  randomFiles()

when isMainModule:
  main()
