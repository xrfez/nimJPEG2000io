## Exercises MQ decoding with libFuzzer. The leading bytes select a subspan.
## The remaining bytes supply both the backing buffer and context/reset choices.
## Build and run from the root of the repository:
##   nim c --cc:clang --noMain:on --panics:on --debugger:native -d:noSignalHandler -d:useMalloc \
##     --passC:-fsanitize=fuzzer,address,undefined --passL:-fsanitize=fuzzer,address,undefined \
##     --path:src -o:bin/fmq tests/fuzz/fmq.nim && bin/fmq -max_len=4096 -max_total_time=60

import nimJPEG2000io/[mq, types]

proc nimMain() {.importc: "NimMain", cdecl, raises: [].}

proc initialize(
    argc: ptr cint, argv: ptr cstringArray
): cint {.cdecl, exportc: "LLVMFuzzerInitialize", raises: [].} =
  nimMain()
  result = 0

proc testOneInput(
    data: ptr UncheckedArray[byte], size: csize_t
): cint {.cdecl, exportc: "LLVMFuzzerTestOneInput", raises: [].} =
  result = 0
  if size >= 2 and size <= csize_t(high(int)):
    let len = int(size)
    let offset = 2 + int(data[0]) mod (len - 1)
    let count = int(data[1]) mod (len - offset + 1)
    var mq: Mq
    mq.resetContexts()
    doAssert mq.start(
      data.toOpenArray(0, len - 1), Span(offset: int64(offset), len: int64(count))
    ) == j2Ok
    for i in 2 ..< len:
      let option = data[i]
      if option == 0xFF:
        mq.resetContexts()
      let context = MqContext(option mod 19)
      for _ in 0 .. int(option shr 5):
        discard mq.decision(context)
