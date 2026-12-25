## What a damaged tile-part costs: the parts of its tile from there on, and no other tile.
## `damagedTiles`, `wrongLengths`, `twoFaults` and `allDamaged` were seen to fail while a bad
## header ended the walk, and each with the checks alone taken out that it is about.
## `usableParts` was seen to fail while a tile was judged only when the walk went on behind its
## damaged part, and with each place alone taken out that counts a usable part or marks a tile.

import std/[assertions, sequtils]
import nimJPEG2000io/[grid, markers, parts, types]
import nimJPEG2000io/coding except Cod # The bytes of one are meant here.
import partstreams

block damagedTiles:
  type Fault = tuple[header: seq[byte], status: J2kStatus, marker: int]
  const Faults: seq[Fault] = @[
    (BadCod, j2BadHeader, 0xFF52),
    (Qcd & BadCod, j2BadHeader, 0xFF52),
    (@[0xFF'u8, 0x91, 0, 4, 0, 0], j2BadHeader, 0xFF91), # SOP has no place there.
    (@[0xFF'u8, 0xD9], j2BadHeader, 0xFFD9),
    (@[0xFF'u8, 0x64, 0, 99], j2BadHeader, 0xFF64), # Longer than the part.
    (@[1'u8, 2], j2BadHeader, 0),
    (Dco, j2UnsupportedFeature, 0xFF70),
    (Dco & BadCod, j2UnsupportedFeature, 0xFF70),
    (rgn(0, 7) & rgn(0, 7), j2BadHeader, 0xFF93), # Told at the header's end.
    (rgn(1, 7), j2BadHeader, 0xFF5E), # No such component.
  ]
  # One tile of four, wherever it stands.
  for fault in Faults:
    for bad in [0, 2, 3]:
      var data: seq[byte]
      for tile in 0 .. 3:
        let header = if tile == bad: fault.header else: Qcd
        data.add part(tile, 0, 1, @[7'u8, 7, 7], header)
      let message = $fault.header & " in tile " & $bad
      let r = read(data & Eoc)
      r.expect(fault.status, 4, fault.marker, message)
      doAssert r.decodable(4) == toSeq(0 .. 3).filterIt(it != bad), message
      doAssert r.unusable == @[bad], message
      doAssert r.index.find(uint16(bad)) == bad, message & ": called missing"
      doAssert r.index.tiles.allIt(it.count == 1 and it.announced == 1), message
      if fault.status == j2UnsupportedFeature:
        doAssert r.index.feature == j2fPart2AnnexB, message
      else:
        doAssert r.index.feature == default(J2kFeature), message
        # Nothing is kept of a header that was not read to its end.
        doAssert r.styles.tiles.mapIt(int(it.id)) == r.decodable(4), message
      var offset = int64(Lead.len)
      for p in r.index.parts:
        doAssert p.header.offset == offset and p.data.offset == offset + p.header.len
        offset = p.data.offset + p.data.len
      doAssert offset == Lead.len + data.len, message & ": bytes left over"
  let whole = part(0, 0, 1, @[7'u8, 7], BadCod)
  doAssert read(whole & Eoc, 1).index.parts[0] ==
    Part(
      flags: {partUnusable},
      header: Span(offset: Lead.len, len: whole.len),
      data: Span(offset: Lead.len + whole.len),
    )

  # The second part of three, with tiles that take turns.
  for (header, status, marker) in [
    (BadCod, j2BadHeader, 0xFF52),
    (Cod, j2BadHeader, 0xFF52), # Sound, but not in a second part.
    (segment(0xFF70, @[0'u8]), j2UnsupportedFeature, 0xFF70),
  ]:
    let r = read(
      part(0, 0, 3) & part(1, 0, 2) & part(0, 1, 3, header = header) & part(1, 1, 2) &
        part(0, 2, 3) & Eoc,
      2,
    )
    r.expect(status, 5, marker, "second part of three")
    doAssert r.decodable(2) == @[1], "a tile with a damaged part"
    # The part before the damage is sound, the one behind it has lost what it follows.
    doAssert r.unusable == @[2, 4], "marks " & $r.unusable
    doAssert toSeq(r.index.partsOf(0)).mapIt(int(it.number)) == @[0, 1, 2]
    doAssert r.index.tiles[0].count == 3 and r.index.tiles[0].announced == 3

  # What is only missing or cut costs no tile what is there.
  let cut = read(part(0, 0, 2) & part(1, 0, 1, @[1'u8, 2])[0 .. 14], 3)
  cut.expect(j2CutData, 2, 0xFF93, "cut")
  doAssert cut.decodable(3) == @[0, 1] and cut.unusable.len == 0
  # The numbers of the parts go on behind a damaged one, and are still checked.
  let wrong = part(0, 0, 3, header = BadCod) & part(0, 2, 3) & Eoc
  read(wrong, 1).expect(j2BadHeader, 1, 0xFF52, "a part number left out")

block wrongLengths:
  # A bad header whose part has a wrong Psot itself. The next part is never searched for.
  proc walk(length: int64, data: seq[byte], tail = part(2, 0, 1) & Eoc): Outcome =
    let bad = sot(1, length, 0, 1) & BadCod & Sod & data
    result = read(part(0, 0, 1) & bad & tail)
    let message = "Psot " & $length
    doAssert result.status == j2BadHeader, message & ": " & $result.status
    doAssert result.index.marker == 0xFF52, message & ": " & $result.index.marker
    doAssert result.index.parts.len >= 1 and result.index.decodable(0), message
    doAssert not result.index.decodable(1), message

  const Data = @[1'u8, 2, 3, 4, 5, 6]
  const Right = 14 + BadCod.len + Data.len
  doAssert walk(Right, Data).decodable(4) == @[0, 2]
  for length in [
    0'i64, # All that is left, so that nothing follows.
    14, # Into the header.
    Right - 6,
    Right - 3, # Into the data.
    Right - 1,
    Right + 1, # Behind the first byte of the next SOT.
    Right + 14, # The next part passed over: EOC stands there.
    Right + 15, # Half of EOC.
    Right + 16, # The end.
    Right + 17,
    0xFFFF_FFFF'i64,
  ]:
    let r = walk(length, Data)
    let there = if length == Right + 14: 2 else: 1
    doAssert r.index.parts.len == there, "Psot " & $length & ": " & $r.index.parts.len
    doAssert r.decodable(4) == @[0], "Psot " & $length
  # Data that looks like an SOT, but is none of the picture's.
  for fake in [
    @[0xFF'u8, 0x90],
    @[0xFF'u8, 0x90, 0, 9, 1, 2, 3, 4, 5, 6, 7, 8],
    sot(4, 14, 0, 1) & Sod, # No such tile.
    sot(0, 14, 0, 1) & Sod, # Found before.
    sot(3, 13, 0, 1) & Sod,
  ]:
    let r = walk(Right, Data & fake & @[0'u8, 0])
    doAssert r.index.parts.len == 2 and r.decodable(4) == @[0], "taken: " & $fake
  # The end of the data is no marker, nor is half of one.
  for tail in [@[], @[0xFF'u8]]:
    doAssert walk(Right, Data, tail).index.parts.len == 1
  # An EOC behind the span is not the codestream's.
  let data = Lead & part(0, 0, 1, header = BadCod) & Eoc
  for (left, parts) in {0: 1, 1: 0, 2: 0}:
    let span = Span(len: data.len - left)
    let r = read(data, span, tiles(1), MainHeader(sot: Lead.len))
    r.expect(j2BadHeader, parts, 0xFF52, "read past the codestream's span")

block twoFaults:
  # The first one names the stream, whatever comes behind it.
  let refused = part(0, 0, 1, header = Dco)
  let damaged = part(1, 0, 1, header = BadCod)
  let misplaced = part(2, 0, 1, header = segment(0xFF55, @[0'u8]))
  for (data, status, marker) in {
    refused & damaged & misplaced: (j2UnsupportedFeature, 0xFF70),
    damaged & refused & misplaced: (j2BadHeader, 0xFF52),
    misplaced & damaged & refused: (j2BadHeader, 0xFF55),
  }.mapIt((it[0], it[1][0], it[1][1])):
    let feature =
      if status == j2BadHeader:
        default(J2kFeature)
      else:
        j2fPart2AnnexB
    for (tail, parts) in {
      part(3, 0, 1) & Eoc: 4, # Sound.
      part(3, 0, 1): 4, # No EOC.
      Eoc: 3, # A tile missing.
      part(3, 0, 1) & @[0'u8, 0]: 4, # Bytes that belong to nothing.
      part(3, 0, 1)[0 .. 8]: 3, # Cut.
      part(3, 0, 1, @[1'u8, 2])[0 .. 14]: 4,
      part(4, 0, 1) & Eoc: 3, # No such tile.
    }:
      let r = read(data & tail)
      r.expect(status, parts, marker, "two faults")
      doAssert r.index.feature == feature, "feature " & $r.index.feature
      doAssert r.decodable(4) == (if parts == 4: @[3] else: @[])

  # A limit ends the walk. Nothing behind it is read, and the first fault stays.
  let r = read(damaged & part(2, 0, 1) & part(3, 0, 1) & Eoc, work = 1 + 1 + 12 + 2)
  r.expect(j2BadHeader, 2, 0xFF52, "a fault, then a limit")
  doAssert r.decodable(4) == @[2]
  # In a header it is no damage, though the next part stands where it should.
  let short = read(part(0, 0, 1, header = Cod) & part(1, 0, 1) & Eoc, work = 2 + 11)
  short.expect(j2LimitReached, 0, 0xFF52, "a limit taken for damage")

block allDamaged:
  const Count = 65535
  let bad = [
    segment(0xFF55, @[]), # Refused at the marker.
    Dco
  ]
  for i, header in bad:
    var data = newSeqOfCap[byte](20 * Count)
    for tile in 0 ..< Count:
      data.add part(tile, 0, 1, header = header)
    data.add Eoc
    # SOT and the marker that is refused, and SOD where the header is read on.
    let work = int64(Count) * (2 + i) + 1
    let r = read(data, Count, memory = 160 * Count, work = work)
    r.expect(
      if i == 0: j2BadHeader else: j2UnsupportedFeature,
      Count,
      if i == 0: 0xFF55 else: 0xFF70,
      "every tile damaged",
    )
    doAssert r.work == work, "work " & $r.work
    doAssert r.index.tiles.len == Count and r.index.parts.allIt(
      partUnusable in it.flags
    )
    for tile in 0 ..< Count:
      doAssert not r.index.decodable(uint16(tile)), "tile " & $tile
  # As many parts as a tile can have.
  var parts: seq[byte]
  for number in 0 .. 254:
    parts.add part(0, number, 255, header = BadCod)
  let r = read(parts & part(1, 0, 1) & Eoc, 2)
  r.expect(j2BadHeader, 256, 0xFF52, "every part damaged")
  doAssert r.decodable(2) == @[1] and r.unusable.len == 255

block usableParts:
  # Two sound parts of tile 0 and one of tile 1, then a third part of tile 0 that is not.
  proc tile0(r: Outcome): tuple[decodable: bool, usable, count: int] =
    let tile = r.index.tiles[r.index.find(0)]
    (r.index.decodable(0), int(tile.usable), int(tile.count))

  let sound =
    part(0, 0, 4, @[1'u8], Qcd) & part(1, 0, 1, @[2'u8]) & part(0, 1, 4, @[3'u8])
  for (header, status, marker) in [
    (BadCod, j2BadHeader, 0xFF52),
    (Cod, j2BadHeader, 0xFF52), # Sound, but not in a third part.
    (rgn(0, 7), j2BadHeader, 0xFF5E), # The same.
    (Dco, j2UnsupportedFeature, 0xFF70),
    (Dco & BadCod, j2UnsupportedFeature, 0xFF70),
  ]:
    let bad = part(0, 2, 4, @[4'u8, 4], header)
    # Where nothing leads on from a damaged header, its part is not in the index.
    let whole = ord(header == Dco)
    for (tail, there) in {
      bad & Eoc: 1,
      bad & part(0, 3, 4) & Eoc: 2,
      bad: whole,
      bad & @[0xFF'u8]: whole, # Half of EOC.
      bad[0 ..< bad.len - 1]: whole, # Cut data.
      bad[0 ..< 12 + header.len]: 0, # Cut before SOD.
      sot(0, 0, 2, 4) & header & Sod: whole, # No length.
    }:
      let r = read(sound & tail, 2)
      let message = $header & " and " & $tail.len & " bytes"
      r.expect(status, 3 + there, marker, message)
      doAssert r.tile0 == (false, 2, 2 + there), message & ": " & $r.tile0
      doAssert r.index.decodable(1), message & ": another tile paid"
      doAssert not r.index.tiles[0].stylesLost and r.styles.tiles.len == 1, message

  # The refused part itself finds no memory: four parts fill the room there is.
  let four = part(0, 0, 3) & part(1, 0, 2) & part(0, 1, 3) & part(1, 1, 2)
  let refusing = four & part(0, 2, 3, header = Dco) & Eoc
  let short = read(refusing, 2, memory = read(four, 2).memory + 2 * sizeof(Part))
  short.expect(j2UnsupportedFeature, 4, 0xFF70, "no memory for a refused part")
  doAssert short.tile0 == (false, 2, 2) and short.index.decodable(1)

  # What is only missing leaves the tile as it is: a part cut before its data, a limit in its
  # header, and an SOT that cannot be believed.
  let third = part(0, 2, 4, header = Com & Com)
  for n in [1, 11, 12, 15, third.len - 1]:
    let r = read(sound & third[0 ..< n], 2)
    doAssert r.status == j2CutData and r.tile0 == (true, 2, 2), "cut after " & $n
  let limited = read(sound & third & Eoc, 2, work = 3 * 2 + 1 + 7 + 2)
  doAssert limited.status == j2LimitReached and limited.tile0 == (true, 2, 2)
  let astray = read(sound & part(0, 3, 4) & Eoc, 2)
  doAssert astray.status == j2BadHeader and astray.tile0 == (true, 2, 2)

  # Nothing can be used of a tile whose first part is damaged.
  let first = read(part(0, 0, 2, header = BadCod) & part(0, 1, 2) & Eoc, 1)
  doAssert first.tile0 == (false, 0, 2)
  doAssert read(sound & Eoc, 2).tile0 == (true, 2, 2)
