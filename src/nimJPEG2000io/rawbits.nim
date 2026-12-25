## Reads the bits of one raw codeword segment, which bypasses the arithmetic coder
## (T.800 D.6).

import ./[source, types]

type RawBits* = object
  ## A borrowed segment and the byte whose bits are being given out. One that was never started
  ## reads as an empty segment.
  data: ptr UncheckedArray[byte]
  next, limit: int ## Offsets of the byte to read next and of the segment's end.
  current: byte
  left: int ## Bits of `current` still to give, its lowest ones.

proc start*(
    raw: var RawBits, data: openArray[byte], span: Span
): J2kStatus {.raises: [].} =
  ## Starts a segment. Returns `j2InvalidRequest` for a negative offset or length and
  ## `j2CutData` for a span that ends outside `data`. Failure leaves `raw` unchanged.
  ## Keep the backing bytes alive, stable, and unchanged through the last bit.
  var cursor: Cursor
  result = initCursor(data, span.offset, span.len, cursor)
  if result == j2Ok:
    raw = RawBits(limit: int(cursor.remaining))
    if raw.limit > 0:
      # initCursor proved offset + limit <= data.len.
      raw.data = cast[ptr UncheckedArray[byte]](addr data[int(cursor.position)])

proc refill(raw: var RawBits) {.raises: [].} =
  # The bit after a byte FF is stuffed: seven are left of the next byte (T.800 D.6).
  raw.left = if raw.current == 0xFF: 7 else: 8
  if raw.next < raw.limit:
    raw.current = raw.data[raw.next]
    inc raw.next
  else:
    raw.current = 0xFF

proc bit*(raw: var RawBits): bool {.inline, raises: [].} =
  ## Returns the next bit, the most significant of a byte first. The one after a byte FF is
  ## dropped, whatever its value. Nothing is read past the segment: after its last byte every
  ## bit is one, as if bytes FF followed for ever (T.800 D.6, note 2, and D.4.1). The caller
  ## supplies the number of bits.
  if raw.left == 0:
    raw.refill()
  dec raw.left
  result = ((raw.current shr raw.left) and 1) == 1
