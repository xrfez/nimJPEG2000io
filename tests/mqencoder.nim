## Codes the binary decisions of one arithmetic segment (T.800 C.2), for the tests that decode
## them again.

import nimJPEG2000io/[mq, tables]

type Encoder* = object
  ## Arithmetic registers, the bytes so far and the 19 adaptive contexts.
  interval, code: uint32
  bits: int
  output: seq[byte]
  states: array[MqContext, uint8]
  mps: array[MqContext, bool]

proc resetContexts*(enc: var Encoder) =
  ## Resets the probability states and MPS values to T.800 Table D.7.
  enc.states = InitialMqStates
  enc.mps = default(typeof(enc.mps))

proc start*(enc: var Encoder) =
  ## Starts a segment with the current contexts.
  # C.2.8: the byte before the first output is a dummy carry destination.
  enc.interval = 0x8000
  enc.code = 0
  enc.bits = 12
  enc.output = @[0'u8]

proc byteOut(enc: var Encoder) =
  # C.2.7: propagate a carry before deciding how many bits fit in the next byte.
  if enc.output[^1] != 0xFF and enc.code >= 0x08000000:
    inc enc.output[^1]
    enc.code = enc.code and 0x07FFFFFF
  if enc.output[^1] == 0xFF:
    enc.output.add byte(enc.code shr 20)
    enc.code = enc.code and 0x000FFFFF
    enc.bits = 7
  else:
    enc.output.add byte(enc.code shr 19)
    enc.code = enc.code and 0x0007FFFF
    enc.bits = 8

proc encode*(enc: var Encoder, context: MqContext, bit: bool) =
  ## Codes one decision.
  # C.2.4–C.2.6: code in the smaller interval for an LPS and normalize.
  let state = MqStates[enc.states[context]]
  let qe = uint32(state.qe)
  enc.interval -= qe
  if bit == enc.mps[context]:
    if enc.interval >= 0x8000:
      enc.code += qe
    else:
      if enc.interval < qe:
        enc.interval = qe
      else:
        enc.code += qe
      enc.states[context] = state.nextMps
  else:
    if enc.interval < qe:
      enc.code += qe
    else:
      enc.interval = qe
    if state.switchMps:
      enc.mps[context] = bit
    enc.states[context] = state.nextLps
  while enc.interval < 0x8000:
    enc.interval = enc.interval shl 1
    enc.code = enc.code shl 1
    dec enc.bits
    if enc.bits == 0:
      enc.byteOut()

proc finish*(enc: var Encoder): seq[byte] =
  ## Ends the segment and returns its bytes.
  # C.2.9: choose a point in the final interval with an all-ones suffix.
  let upper = enc.code + enc.interval
  enc.code = enc.code or 0xFFFF
  if enc.code >= upper:
    enc.code -= 0x8000
  for _ in 1 .. 2:
    enc.code = enc.code shl enc.bits
    enc.byteOut()
  if enc.output[^1] == 0xFF:
    enc.output.setLen(enc.output.len - 1)
  result = enc.output[1 ..^ 1]
