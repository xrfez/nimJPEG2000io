## The marker segments in the headers of a codestream, for the tests that read the reference
## pictures byte by byte.

const
  AfterSoc* = 2
    ## SOC is a marker alone: the first marker segment, SIZ, follows its two bytes
  Siz* = 0xFF51 ## Marker of T.800 Table A.2.
  Sot* = 0xFF90 ## Marker of T.800 Table A.2.

type Segment* = object ## A marker segment of a header.
  marker: int
  body*: seq[byte] ## what follows the length

proc number*(data: openArray[byte], at, count: int): int =
  ## The big-endian number in the `count` bytes from `at`, which `data` must hold.
  result = 0
  for i in at ..< at + count:
    result = result shl 8 or data[i].int

proc segments*(data: openArray[byte], start, last: int): seq[Segment] =
  ## The marker segments from `start` up to, not with, the marker `last`. The header must be
  ## sound: one that ends early raises `IndexDefect` only when bounds checks are on.
  result = @[]
  var at = start
  while data.number(at, 2) != last:
    let next = at + 2 + data.number(at + 2, 2)
    result.add Segment(marker: data.number(at, 2), body: data[at + 4 ..< next])
    at = next

proc bodies*(header: seq[Segment], marker: int): seq[seq[byte]] =
  ## The segments of one kind in a header.
  result = @[]
  for s in header:
    if s.marker == marker:
      result.add s.body
