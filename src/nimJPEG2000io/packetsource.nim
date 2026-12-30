## Tells where the next packet of a tile is read from: its header and its body, one behind the
## other in the tile-parts, or the header elsewhere when the headers stand apart from their
## packets, in PPM or PPT segments (T.800 A.7.4 and A.7.5).

import ./[packetbits, packetmarkers, source, types]

type
  PacketPlace* = object ## A place between two packets of a tile.
    span*: int ## Which of the spans that hold the packets, from zero.
    offset*: int64 ## The byte in the data, inside that span or at its end.
    lacksHeader*: bool
      ## The headers that stand apart end before that of the packet behind this place does.

  PacketSource* = object
    ## The bytes of a tile that no packet has taken yet. The caller supplies the data and the
    ## headers on each call: for headers in the packets, the data twice.
    apart: bool ## The headers stand apart.
    inHeader: bool ## A header was started and not ended yet.
    span: int ## The span that `body` lies in.
    body*: Cursor
      ## In the data: the next packet as a whole, or its body alone when the headers stand apart
      ## or `endHeader` is done.
    header: Cursor ## In the headers that stand apart. Else empty.

func initSource*(headers: openArray[byte], apart: bool): PacketSource {.raises: [].} =
  ## Starts before the first span: `moveOn` comes before the first packet.
  result = PacketSource(apart: apart, span: -1)
  if apart:
    discard initCursor(headers, 0, headers.len, result.header) # All of it cannot fail.

func place*(source: PacketSource): PacketPlace {.raises: [].} =
  ## Where the next packet starts, or its body when the headers stand apart.
  PacketPlace(span: source.span, offset: source.body.position)

func moveOn*(
    source: var PacketSource, data: openArray[byte], spans: openArray[Span]
) {.raises: [].} =
  ## Leaves a span that is used up for the next one that has bytes, or for the last one (T.800
  ## B.11: a packet lies in one tile-part). All `spans` lie inside `data`.
  ## Where the headers stand apart, packets without a body can belong to a part without data.
  ## They take no bytes, so it makes no difference from which part they are read.
  while source.body.remaining == 0 and source.span < spans.high:
    inc source.span
    let next = spans[source.span]
    discard initCursor(data, next.offset, next.len, source.body)

func isUsedUp*(source: PacketSource): bool {.raises: [].} =
  ## Whether no byte is left, after `moveOn`, neither of the data nor of headers that stand apart.
  source.body.remaining == 0 and source.header.remaining == 0

func lacksHeader*(source: PacketSource): bool {.raises: [].} =
  ## After `j2CutData`: whether headers that stand apart ended, and not the data.
  source.apart and source.inHeader

func headerCursor(source: var PacketSource): var Cursor {.inline.} =
  if source.apart:
    result = source.header
  else:
    result = source.body

proc startHeader*(
    source: var PacketSource,
    data, headers: openArray[byte],
    sop: bool,
    packet: int64,
    bits: var Bits,
): J2kStatus {.raises: [].} =
  ## Opens the header of the packet with the number `packet` in its tile. With `sop` an SOP may
  ## stand before it, which is stepped over on the terms of `skipSop`. One before a body alone is
  ## left for `startBody`.
  result = j2Ok
  source.inHeader = true
  if sop and not source.apart:
    result = source.body.skipSop(data, packet)
  if result == j2Ok:
    let own = source.headerCursor
    result = initBits(headers, Span(offset: own.position, len: own.remaining), bits)

proc endHeader*(
    source: var PacketSource, headers: openArray[byte], past: int64, eph: bool
): J2kStatus {.raises: [].} =
  ## Goes on behind a header that ends before the byte `past`, and with `eph` behind the EPH that
  ## has to follow it, on the terms of `skipEph`.
  let taken = past - source.headerCursor.position
  result = source.headerCursor.skip(taken)
  if result == j2Ok and eph:
    result = source.headerCursor.skipEph(headers)
  if result == j2Ok:
    source.inHeader = false

proc startBody*(
    source: var PacketSource, data: openArray[byte], packet: int64, isEmpty: bool
): J2kStatus {.raises: [].} =
  ## Steps over an SOP that stands before the body of a packet whose header stands apart, on the
  ## terms of `skipSop`. A packet may lack its SOP (T.800 A.8.1), and one whose body `isEmpty`
  ## then leaves nothing in the data: what stands there is left for the packets behind it.
  var ahead = source.body
  result = ahead.skipSop(data, packet)
  if result == j2Ok:
    source.body = ahead
  elif isEmpty:
    result = j2Ok
