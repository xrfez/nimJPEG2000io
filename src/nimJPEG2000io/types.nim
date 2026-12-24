## Status values and byte ranges shared by JPEG 2000 modules.

type J2kStatus* = enum
  ## Outcome of a JPEG 2000 operation.
  j2Ok
  j2NotJpeg2000
  j2BadBox
  j2BadHeader
  j2BadPacket
  j2CutData
  j2DamagedData
  j2UnsupportedFeature
  j2InvalidRequest
  j2LimitReached
  j2BufferTooSmall
  j2IoFailed
  j2Stopped

type Span* = object
  ## A byte range in the caller's buffer, expressed as offset and length.
  offset*, len*: int64

func describe*(status: J2kStatus): string {.raises: [].} =
  ## Returns a short message suitable for showing to the caller.
  case status
  of j2Ok: "Success"
  of j2NotJpeg2000: "Not JPEG 2000"
  of j2BadBox: "Bad box"
  of j2BadHeader: "Bad header"
  of j2BadPacket: "Bad packet"
  of j2CutData: "Cut data"
  of j2DamagedData: "Damaged data"
  of j2UnsupportedFeature: "Unsupported feature"
  of j2InvalidRequest: "Invalid request"
  of j2LimitReached: "Limit reached"
  of j2BufferTooSmall: "Buffer too small"
  of j2IoFailed: "I/O failed"
  of j2Stopped: "Stopped"
