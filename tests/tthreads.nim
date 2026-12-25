## Checks that decoders in different threads share nothing that changes a result: four threads,
## each with a `J2kDecoder` of its own, decode the same pictures at the same time, each in an order
## of its own, and must get the results and the bytes that one thread gets alone.
## Seen to fail with a global buffer put into a copy of the library, through which every decode
## copied its pixels into the caller's buffer.

import std/[assertions, atomics, random]
import nimJPEG2000io
import refpics

const
  Threads = 4
  Rounds = 40 ## Times each thread decodes every job.

type
  Job = object
    name: string
    data: seq[byte]
    options: J2kOptions

  Outcome = object
    r: J2kResult
    pixels: seq[byte]

  Shared = object ## What the threads read, and nothing that they write but `arrived`.
    jobs: seq[Job]
    alone: seq[Outcome]
    arrived: Atomic[int]

  Worker = object
    shared: ptr Shared
    seed: int
    wrong: string ## The first job whose outcome differed, empty if none did.
    done: int ## Decodes made.

proc fileOf(name: string): seq[byte] =
  reference(name, 0).fileBytes

proc jobs(): seq[Job] =
  let
    cut = fileOf("rgb97mct.jp2")
    window = J2kRect(x: 7, y: 5, width: 29, height: 23)
  @[
    Job(name: "grey 5/3", data: fileOf("grey53.jp2")),
    Job(name: "RGB 5/3", data: fileOf("rgb53mct.jp2")),
    Job(name: "grey 9/7", data: fileOf("grey97.jp2")),
    Job(name: "RGB 9/7", data: fileOf("rgb97mct.jp2")),
    Job(name: "cut", data: cut[0 ..< cut.len * 2 div 3]),
    Job(
      name: "region", data: fileOf("rgb53mct.jp2"), options: J2kOptions(region: window)
    ),
    Job(name: "reduced", data: fileOf("grey97.jp2"), options: J2kOptions(reduce: 2)),
    Job(
      name: "reduced region",
      data: fileOf("rgb97mct.jp2"),
      options: J2kOptions(reduce: 1, region: window),
    ),
  ]

proc decode(decoder: var J2kDecoder, job: Job): Outcome =
  let size = outputSize(peekJ2k(job.data, job.options).info, job.options)
  result = Outcome(pixels: newSeq[byte](size))
  result.r = decoder.decodeJ2k(job.data, result.pixels, job.options)

proc work(worker: ptr Worker) {.thread.} =
  var
    decoder: J2kDecoder
    rng = initRand(worker.seed)
    order: seq[int] = @[]
  let shared = worker.shared
  for i in 0 ..< shared.jobs.len:
    order.add i
  # Nobody starts before all are there, so that the decodes overlap.
  discard shared.arrived.fetchAdd(1)
  while shared.arrived.load < Threads:
    cpuRelax()
  for round in 0 ..< Rounds:
    rng.shuffle(order)
    for i in order:
      let got = decoder.decode(shared.jobs[i])
      if got != shared.alone[i] and worker.wrong.len == 0:
        worker.wrong = shared.jobs[i].name & " in round " & $round
      inc worker.done

proc decodersShareNothing() =
  var shared = Shared(jobs: jobs())
  var decoder: J2kDecoder
  for job in shared.jobs:
    let outcome = decoder.decode(job)
    let expected = if job.name == "cut": j2CutData else: j2Ok
    doAssert outcome.r.status == expected, job.name & ": " & outcome.r.describe
    doAssert outcome.r.written > 0, job.name
    shared.alone.add outcome
  var
    workers: array[Threads, Worker]
    threads: array[Threads, Thread[ptr Worker]]
  for i in 0 ..< Threads:
    workers[i] = Worker(shared: addr shared, seed: i + 1)
    createThread(threads[i], work, addr workers[i])
  joinThreads(threads)
  for i, worker in workers:
    doAssert worker.wrong.len == 0, "thread " & $i & " differs: " & worker.wrong
    doAssert worker.done == Rounds * shared.jobs.len, "thread " & $i

when isMainModule:
  decodersShareNothing()
