## Steps over the two markers that can stand among the packets of a tile (T.800 A.8): SOP, which
## may stand before a packet, and EPH, which ends every packet header. The caller asks only where
## Scod signals them. SOP stands with the body of its packet and EPH with the header, also where
## the headers stand apart, so each has a cursor of its own.

from ./markers import MarkerEph, MarkerSop
import ./[source, types]

const SopLength = 4'u16 # Lsop: that of itself and of Nsop.

proc expect(cursor: var Cursor, data: openArray[byte], value: uint16): J2kStatus =
  ## Reads two bytes that can only be `value`. The first alone can already be another's, also
  ## where the data end behind it.
  result = j2Ok
  for wanted in [uint8(value shr 8), uint8(value and 0xFF)]:
    if result == j2Ok:
      var found: uint8
      result = cursor.readU8(data, found)
      if result == j2Ok and found != wanted:
        result = j2BadPacket

proc skipSop*(
    cursor: var Cursor, data: openArray[byte], packet: int64
): J2kStatus {.raises: [].} =
  ## Steps over the SOP before the packet with the number `packet` in its tile, from zero and
  ## counted for packets without a marker too. Leaves the cursor where it is when there is none.
  ## Returns `j2BadPacket` for a length or a counter that is not this packet's and `j2CutData`
  ## where the data end inside the marker. The cursor is then somewhere in it.
  var
    ahead = cursor
    marker: uint16
  result = j2Ok
  # No header starts with these bytes: a zero bit follows its FF (T.800 B.10.1). That is also why
  # an FF with nothing behind it can be left to the header, which is cut there as the marker is.
  # Before a body whose header stands apart, where T.800 B.10.7 rules out a lone FF, `startBody`
  # has refused it before it asks here.
  if ahead.readU16(data, marker) == j2Ok:
    if marker == MarkerSop:
      cursor = ahead
      result = cursor.expect(data, SopLength)
      if result == j2Ok:
        # Nsop has 16 bits and starts again at zero.
        result = cursor.expect(data, uint16(packet and 0xFFFF))

proc skipEph*(
    cursor: var Cursor, data: openArray[byte]
): J2kStatus {.inline, raises: [].} =
  ## Steps over the EPH that has to stand right behind a packet header. Returns `j2BadPacket`
  ## where something else stands and `j2CutData` where the data end before the marker does.
  cursor.expect(data, MarkerEph)
