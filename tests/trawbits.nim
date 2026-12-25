## Checks the reader of raw bits (T.800 D.6) against bits written out by hand and against a
## packer that runs the clause forwards.
## Seen to fail before the module was there, and with each of these taken out alone: the bit
## dropped after FF, the ones after the last byte, the end of the segment, the refusals of
## `start`, and what `start` forgets of the segment before.

import std/[assertions, random]
import nimJPEG2000io/[rawbits, types]
import ./rawencoder

proc opened(data: openArray[byte]): RawBits =
  doAssert result.start(data, Span(len: data.len)) == j2Ok

proc check(data: openArray[byte], expected: string) =
  ## The bits of the segment, blanks aside, and ones after them for as long as one asks.
  var
    raw = opened(data)
    at = 0
  for c in expected:
    if c != ' ':
      doAssert raw.bit() == (c == '1'), $data & ", bit " & $at
      inc at
  for i in 0 ..< 100:
    doAssert raw.bit(), $data & ", bit " & $i & " after the end"

block most_significant_first:
  check([0b1010_0110'u8, 0b0000_0001], "10100110 00000001")

block bit_after_ff:
  # Dropped also when it is one, which no encoder writes, and after FF made by such a byte.
  check([0xFF'u8, 0x2A, 0x80], "11111111 0101010 10000000")
  check([0xFF'u8, 0xAA, 0x80], "11111111 0101010 10000000")
  check([0xFF'u8, 0xFF, 0x80, 0x01], "11111111 1111111 0000000 00000001")
  check([0xFF'u8, 0x90, 0x00], "11111111 0010000 00000000")

block after_the_last_byte:
  check([], "")
  check([0x00'u8], "00000000")
  check([0x12'u8, 0xFF], "00010010 11111111")

block never_started:
  var raw: RawBits
  for _ in 0 ..< 20:
    doAssert raw.bit()

block inside_other_bytes:
  # Neither the FF before the segment nor the zeros after it count.
  let data = [0xFF'u8, 0xC1, 0xFF, 0x00, 0x00]
  var raw: RawBits
  for (span, expected) in [
    (Span(offset: 1, len: 1), "11000001 1111111111111111"),
    (Span(offset: 1, len: 2), "11000001 11111111 1111111111111111"),
    (Span(offset: 3, len: 1), "00000000 1111111111111111"),
    (Span(offset: 5, len: 0), "1111111111111111"),
  ]:
    doAssert raw.start(data, span) == j2Ok
    for c in expected:
      if c != ' ':
        doAssert raw.bit() == (c == '1'), $span

block refused_spans:
  let data = [0x00'u8, 0x0F]
  var raw = opened(data)
  for _ in 0 ..< 12:
    doAssert not raw.bit()
  doAssert raw.start(data, Span(offset: -1, len: 1)) == j2InvalidRequest
  doAssert raw.start(data, Span(len: -1)) == j2InvalidRequest
  doAssert raw.start(data, Span(offset: 1, len: 2)) == j2CutData
  doAssert raw.start(data, Span(offset: high(int64), len: 1)) == j2CutData
  for _ in 0 ..< 4:
    doAssert raw.bit(), "a refusal leaves the reader where it was"

block round_trip:
  var
    rng = initRand(20261226)
    stuffed = 0
  for count in [0, 1, 7, 8, 9, 15, 16, 17, 1000, 1001, 1007]:
    for percent in [2, 50, 98, 100]:
      for alternating in [false, true]:
        var
          enc = RawEncoder()
          bits: seq[bool]
        for _ in 0 ..< count:
          bits.add rng.rand(99) < percent
          enc.put(bits[^1])
        let data = enc.finish(alternating)
        doAssert data.len == 0 or data[^1] != 0xFF, "FF never ends a segment"
        for i in 1 ..< data.len:
          stuffed += int(data[i - 1] == 0xFF)
        var raw = opened(data)
        for i, bit in bits:
          doAssert raw.bit() == bit, $count & " bits, bit " & $i
  doAssert stuffed > 0
