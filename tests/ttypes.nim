## Without types.nim this test fails to import the status module.

import std/assertions
import nimJPEG2000io/types

proc main*() =
  const messages: array[J2kStatus, string] = [
    "Success", "Not JPEG 2000", "Bad box", "Bad header", "Bad packet", "Cut data",
    "Damaged data", "Unsupported feature", "Invalid request", "Limit reached",
    "Buffer too small", "I/O failed", "Stopped",
  ]
  for status in J2kStatus:
    doAssert describe(status) == messages[status],
      "Each status has its own user-visible message"

when isMainModule:
  main()
