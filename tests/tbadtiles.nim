## Checks header faults confined to a tile, including the status and every output byte.
## Seen to fail with each of these checks removed alone: skipping invalid settings in a picture
## of several tiles, refusing them in a picture of one, keeping the first skipped-tile fault,
## refusing a request whose tiles were all bad, charging the largest usable tile, asking `stop`
## between tile checks, skipping bad tiles before reading packets, and reporting a bad tile
## before a later missing one.

import std/[assertions, sequtils]
import nimJPEG2000io
import decoding
from peeking import least, siz

const
  ShortQuant = "\xFF\x5C\x00\x04\x40\x40" ## One step, where one level needs four.
  Canary = 0xA5'u8

func withHeader(picture: Tiled, tile: int, header: string): Tiled =
  result = picture
  result.parts[tile].header = header

proc recovered(
    decoder: var J2kDecoder,
    picture: Tiled,
    sound: Decoded,
    lost: Slice[int],
    options = J2kOptions(),
    status = j2BadHeader,
) =
  let data = picture.toBytes
  let peek = peekJ2k(data, options)
  doAssert peek.status == status and peek.info == sound.r.info, $peek.status
  let got = decoder.decode(data, options)
  doAssert got.r.status == status, $got.r.status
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
  var rlcp = Coding
  rlcp[5] = '\x01'
  for (bad, other) in [(0, 1), (1, 0)]:
    let damaged = picture.withHeader(bad, ShortQuant)
    damaged.withHeader(other, rlcp).toBytes.refused(
      j2UnsupportedFeature, feature = j2fRlcp
    )
    var flat = Coding
    flat[9] = '\x00'
    damaged.withHeader(other, flat).toBytes.refused(
      j2InvalidRequest, J2kOptions(reduce: 1)
    )
    var missing = damaged
    missing.parts.delete(other)
    let status = if bad < other: j2BadHeader else: j2CutData
    decoder.recovered(missing, sound, 0 .. 1, status = status)
  picture.withHeader(0, ShortQuant).toBytes.refused(
    j2InvalidRequest, J2kOptions(reduce: 2)
  )

proc packetFaultBeforeBadTile() =
  var picture = mosaic([tkPlain, tkPlain, tkPlain], 3).withHeader(1, ShortQuant)
  picture.parts[0].packets = ""
  let data = picture.toBytes
  let peek = peekJ2k(data)
  doAssert peek.status == j2BadHeader
  var dst = newSeqWith(outputSize(peek.info), Canary)
  let got = decodeJ2k(data, dst)
  doAssert got.status == j2CutData and got.written == dst.len,
    "the later header fault hid the first tile's cut packets"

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

proc main*() =
  firstAndLast()
  noSoundTile()
  competingStatuses()
  packetFaultBeforeBadTile()
  badTransform()
  memoryOfSoundTiles()
  workAndStop()

when isMainModule:
  main()
