## Packs the bits of raw coding passes (T.800 D.6), for the tests that read them again.

type RawEncoder* = object
  ## The bytes so far and the one being filled. A fresh one starts a segment.
  output: seq[byte]
  current: byte
  free: int = 8 ## Bits of `current` that are not yet written.

proc emit(enc: var RawEncoder) =
  # A zero bit is stuffed on top of the byte that follows FF.
  enc.output.add enc.current
  enc.free = if enc.current == 0xFF: 7 else: 8
  enc.current = 0

proc put*(enc: var RawEncoder, bit: bool) =
  ## Writes one bit, the most significant of a byte first.
  dec enc.free
  enc.current = enc.current or (byte(bit) shl enc.free)
  if enc.free == 0:
    enc.emit()

proc finish*(enc: var RawEncoder, alternating = false): seq[byte] =
  ## Ends the segment and returns its bytes. What is left of the last byte is filled with
  ## zeros, or as for predictable termination with 0, 1, 0, 1 and on. The last byte is never FF.
  # After FF only seven bits are free, and so the byte with the stuffed bit follows it.
  if enc.free < 8:
    var bit = false
    while enc.free > 0:
      dec enc.free
      enc.current = enc.current or (byte(bit) shl enc.free)
      bit = alternating and not bit
    enc.output.add enc.current
  result = enc.output
  enc = RawEncoder()
