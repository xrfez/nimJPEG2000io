## Decodes the binary decisions of one JPEG 2000 arithmetic segment (T.800 Annex C).

import std/bitops
import ./[source, tables, types]

type
  MqContext* = range[0 .. 18] ## Context labels from T.800 Annex D.

  Estimate = object
    ## A Table C.2 state and its MPS, stored in the low bit of `nextMps`.
    qe: uint16
    nextMps, nextLps: uint8 ## Transition indices in `Estimates`.

func estimates(): array[2 * MqStates.len, Estimate] =
  # Entry 2*i+m holds state i with MPS m. An LPS can change both.
  for i, state in MqStates:
    for mps in 0'u8 .. 1:
      result[2 * i + int(mps)] = Estimate(
        qe: state.qe,
        nextMps: 2 * state.nextMps + mps,
        nextLps: 2 * state.nextLps + (mps xor uint8(state.switchMps)),
      )

const Estimates = estimates()

func initialEstimates(): array[MqContext, Estimate] =
  for context, state in InitialMqStates:
    result[context] = Estimates[2 * int(state)]

const InitialEstimates = initialEstimates()

type Mq* = object
  ## Arithmetic registers, a borrowed segment, and the 19 adaptive contexts. `Mq()` has the
  ## contexts of a new code-block; after `var mq: Mq` alone, call `resetContexts`. The private
  ## fields name the registers of T.800 C.3 (Table C.3, BYTEIN).
  data: ptr UncheckedArray[byte]
  next, limit: int ## Offsets of B1, the byte after B, and of the segment's end.
  code: uint32 ## C, with Chigh in the upper half.
  interval: uint32 = 0x8000 ## A.
  previous: byte ## B, the byte read last.
  bits: int32 ## CT, the shifts left until the next byte is needed.
  states: array[MqContext, Estimate] = InitialEstimates
    ## Those of T.800 Table D.7, so that a new decoder is ready for its first segment.

proc resetContexts*(mq: var Mq) {.raises: [].} =
  ## Resets the probability states and MPS values to T.800 Table D.7.
  ## Call before another code-block and when the coding style calls for a reset.
  mq.states = InitialEstimates

# These two run without the compiler's checks, on ranges that T.800 C.3 gives. `byteIn` compares
# `next` with `limit` before it reads, and `next` stops there. `bits` is 7 or 8 after `byteIn`,
# 0 or 1 after `start`, and never below 0, as `renormalize` takes at most `bits` from it. The
# code register is unsigned: what a shift drops from it is meant to go.
{.push boundChecks: off, overflowChecks: off, rangeChecks: off.}

proc byteIn(mq: var Mq) {.inline, raises: [].} =
  # T.800 C.3.4 and D.4.1. Only real non-marker bytes advance the offset.
  # start validates the span and sets limit to its length, which fits in int.
  mq.bits = 8
  if mq.next < mq.limit:
    let next = mq.data[mq.next]
    if mq.previous != 0xFF:
      mq.code += uint32(next) shl 8
      mq.previous = next
      inc mq.next
    elif next <= 0x8F:
      # The stuffed position may carry into Chigh.
      mq.code += uint32(next) shl 9
      mq.bits = 7
      mq.previous = next
      inc mq.next
    else:
      mq.code += 0xFF00
  else:
    mq.code += 0xFF00

proc renormalize(mq: var Mq) {.inline, raises: [].} =
  # T.800 C.3.3. A lies in 1..0x7FFF, so at most 15 shifts restore its leading bit.
  # Shift C in chunks ending at byte boundaries, where BYTEIN inserts the next byte.
  # The loop body runs once for each byte brought in, not once a bit, and the shift after it
  # does the rest: that saves mispredictions.
  var shifts = int32(countLeadingZeroBits(mq.interval) - 16)
  mq.interval = mq.interval shl shifts
  while shifts > mq.bits:
    mq.code = mq.code shl mq.bits
    shifts -= mq.bits
    mq.byteIn()
  mq.code = mq.code shl shifts
  mq.bits -= shifts

{.pop.}

proc start*(mq: var Mq, data: openArray[byte], span: Span): J2kStatus {.raises: [].} =
  ## Starts a segment with the current contexts. Returns `j2InvalidRequest` for a negative
  ## offset or length and `j2CutData` for a span that ends outside `data`. Failure leaves `mq`
  ## unchanged.
  ## Keep the backing bytes alive, stable, and unchanged through the last decision.
  ## An empty span supplies padding immediately.
  var cursor: Cursor
  result = initCursor(data, span.offset, span.len, cursor)
  if result == j2Ok:
    mq.data = nil
    mq.limit = int(cursor.remaining)
    mq.next = 0
    mq.previous = 0xFF
    if mq.limit > 0:
      # initCursor proved offset + limit <= data.len.
      mq.data = cast[ptr UncheckedArray[byte]](addr data[int(cursor.position)])
      mq.previous = mq.data[0]
      mq.next = 1
    # T.800 C.3.5. BYTEIN supplies at least seven bits.
    mq.code = uint32(mq.previous) shl 16
    mq.byteIn()
    mq.code = mq.code shl 7
    mq.bits -= 7
    mq.interval = 0x8000

proc decision*(mq: var Mq, context: MqContext): bool {.inline, raises: [].} =
  ## Decodes one bit from the current segment. Call after a successful `start`.
  ## The caller supplies the decision count. A marker or span end supplies ones.
  # Context indices are typed. Every transition in Estimates names another entry in Estimates.
  {.push boundChecks: off.}
  let
    state = mq.states[context]
    mps = (state.nextMps and 1) != 0
    qe = uint32(state.qe)

  template finish(lps: bool): bool =
    let next = if lps: state.nextLps else: state.nextMps
    mq.states[context] = Estimates[next]
    mq.renormalize()
    mps xor lps

  # T.800 C.3.2. A is normalized on entry, so subtracting Qe leaves it positive.
  # The upper interval is the MPS unless it is smaller than the lower interval.
  mq.interval -= qe
  if (mq.code shr 16) < qe:
    let lps = mq.interval >= qe
    mq.interval = qe
    result = finish(lps)
  else:
    mq.code -= qe shl 16
    if mq.interval < 0x8000:
      let lps = mq.interval < qe
      result = finish(lps)
    else:
      result = mps
  {.pop.}
