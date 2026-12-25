## Drives one header reader and one tag tree through operations taken from the input: seven bytes
## of options, three bytes for each step, then the bytes of the header.
## Build with Clang, --noMain:on --panics:on -d:noSignalHandler -d:useMalloc,
## and -fsanitize=fuzzer,address,undefined in both --passC and --passL.

import std/assertions
import nimJPEG2000io/[budget, packetbits, types]

proc NimMain() {.importc, cdecl, raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr cstringArray
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  NimMain()
  result = 0

proc fuzz(data: openArray[byte]) =
  const Options = 7
  if data.len >= Options:
    let
      steps = min(int(data[6]), (data.len - Options) div 3)
      start = Options + 3 * steps
      offset = int64(start) + int64(data[4] and 0x0F)
      length = int64(data[5])
      span = Span(offset: offset, len: length)
      width =
        if data[0] == 0xFF:
          high(int64)
        else:
          int64(data[0]) - 1
      height =
        if data[1] == 0xFF:
          high(int64)
        else:
          int64(data[1]) - 1
    var
      b: Budget
      bits: Bits
      tree: Tree
      never: Questions # Asks nobody.
    discard initBudget(int64(data[2]) * 128, int64(data[3]) * 8, 0, b)
    discard initBits(data, span, bits)
    discard initTree(width, height, b, never, tree)
    for step in 0 ..< steps:
      let
        i = Options + 3 * step
        a = int(data[i + 1]) - 1
        n = int(data[i + 2]) - 1
      var
        one: bool
        number: uint64
        next: int64
        value: int
      case data[i] and 7
      of 0:
        discard bit(bits, data, b, one)
      of 1:
        discard readBits(bits, data, n, b, number)
      of 2:
        if finish(bits, data, b, next) == j2Ok:
          doAssert next >= 0 and next <= data.len
      of 3:
        if below(bits, tree, data, a, n, b, one) == j2Ok:
          # The answer is known now: asking again reads nothing, so no input is needed for it.
          var
            again = not one
            none: Bits
          let status = below(none, tree, [], a, n, b, again)
          doAssert status == j2LimitReached or (status == j2Ok and again == one)
      of 4:
        if readValue(bits, tree, data, a, n, b, value) == j2Ok:
          doAssert value >= 0 and value < n
      of 5:
        discard clear(tree, b, never)
      of 6:
        discard initBits(data, Span(offset: offset + int64(a), len: int64(n)), bits)
      else:
        discard releaseTree(tree, b)
        discard initTree(int64(a), int64(n), b, never, tree)

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  if size > 0 and size <= csize_t(high(int)):
    fuzz(data.toOpenArray(0, int(size) - 1))
  result = 0
