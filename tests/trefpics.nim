## The reference pictures in tests/fixtures and the helper that reads and compares them.
##
## Seen failing with each of these removed or broken in refpics.nim: the length check, the exact
## rule, the lossy limit on the largest difference, the one on the mean squared error, the
## KeyError of the lookup, and 16-bit samples read with their bytes swapped.

import std/[assertions, os, sets, strutils]
import refpics

const
  Jp2Start = [0x00'u8, 0, 0, 0x0C, 0x6A, 0x50, 0x20, 0x20, 0x0D, 0x0A, 0x87, 0x0A]
  J2kStart = [0xFF'u8, 0x4F, 0xFF, 0x51]

proc off(data: seq[byte], i, by: int): seq[byte] =
  ## A copy of `data` in which byte `i` differs by exactly `by`.
  result = data
  let v = data[i].int
  result[i] = byte(
    if v + by <= 255:
      v + by
    else:
      v - by
  )

block samples_files_have_the_size_the_manifest_gives:
  for r in references():
    doAssert r.bits in [8, 16], r.samples
    let size = r.width * r.height * r.channels * (r.bits div 8)
    doAssert r.sampleBytes.len == size, r.samples

block manifest_and_folder_name_the_same_files:
  var named = ["manifest.txt"].toHashSet
  for r in references():
    named.incl r.file
    named.incl r.samples
  var present: HashSet[string]
  for kind, path in walkDir(currentSourcePath().parentDir / "fixtures"):
    present.incl path.extractFilename
  doAssert named == present,
    "only in the manifest: " & $(named - present) & ", only in the folder: " &
      $(present - named)

block pictures_start_as_their_extension_says:
  for r in references():
    let data = r.fileBytes
    if r.file.endsWith(".jp2"):
      doAssert data.len >= Jp2Start.len and data[0 ..< Jp2Start.len] == Jp2Start, r.file
    else:
      doAssert r.file.endsWith(".j2k"), r.file
      doAssert data.len >= J2kStart.len and data[0 ..< J2kStart.len] == J2kStart, r.file

block lookup:
  let r = reference("grey53.jp2", 2)
  doAssert r.samples == "grey53.r2.raw"
  doAssert (r.width, r.height, r.channels, r.bits) == (16, 11, 1, 8)
  doAssert r.kind == kExact
  doAssert reference("rgb97.jp2", 0).kind == kLossy
  doAssertRaises KeyError:
    discard reference("grey53.jp2", 3)

block compare_finds_one_changed_sample:
  let
    r = reference("rgb53.jp2", 0)
    got = r.sampleBytes.off((7 * r.width + 5) * 3 + 2, 100)
    c = compare(got, r)
  doAssert c.problem == ""
  doAssert c.channel == 2
  let worst = c.channels[2]
  doAssert (worst.largest, worst.x, worst.y) == (100, 5, 7)
  doAssert worst.mse == 10_000 / (61 * 43)
  for other in [0, 1]:
    doAssert c.channels[other].largest == 0
    doAssert c.channels[other].mse == 0

block compare_reads_16_bit_samples_little_endian:
  let r = reference("grey16bit53.jp2", 0)
  var got = r.sampleBytes
  let high = (3 * r.width + 4) * 2 + 1
  got[high] = got[high] xor 1
  let c = compare(got, r)
  doAssert c.channels.len == 1
  let worst = c.channels[0]
  doAssert (worst.largest, worst.x, worst.y) == (256, 4, 3)
  doAssert worst.mse == 65_536 / (61 * 43)

block lossy_tolerance:
  let
    r = reference("rgb97.jp2", 0)
    want = r.sampleBytes
    at = (7 * r.width + 5) * 3 + 2
  doAssert sameSamples(want, r).same
  doAssert sameSamples(want.off(at, 2), r).same

  let tooFar = sameSamples(want.off(at, 3), r)
  doAssert not tooFar.same
  for part in [
    "rgb97.jp2", "reduction 0", "channel 2", "x 5, y 7", "largest difference 3"
  ]:
    doAssert part in tooFar.why, tooFar.why

  var everywhere = want
  for i in 0 ..< want.len:
    everywhere = everywhere.off(i, 1)
  let tooNoisy = sameSamples(everywhere, r)
  doAssert not tooNoisy.same
  doAssert "mean squared error 1.0000" in tooNoisy.why, tooNoisy.why

block exact_allows_no_difference:
  # in the 2x2 picture one unit in one sample is inside the lossy tolerance: only the label
  # tells it apart
  for r in [reference("rgb53.jp2", 0), reference("grey97size2x2.jp2", 0)]:
    doAssert sameSamples(r.sampleBytes, r).same, r.file
    doAssert not sameSamples(r.sampleBytes.off(0, 1), r).same, r.file

block wrong_length_is_reported:
  for r in [reference("rgb53.jp2", 0), reference("rgb97.jp2", 0)]:
    var short = r.sampleBytes
    short.setLen short.len - 1
    for got in [short, r.sampleBytes & @[0'u8]]:
      let c = compare(got, r)
      doAssert c.channels.len == 0
      doAssert $got.len & " bytes" in c.problem, c.problem
      let verdict = sameSamples(got, r)
      doAssert not verdict.same
      doAssert r.file in verdict.why and c.problem in verdict.why, verdict.why
