## Checks how refpics.nim compares a picture with its reference, and the tolerance of a lossy one.
##
## Seen failing with each of these removed or broken in refpics.nim: the length check, the exact
## rule, the lossy limit on the largest difference, the one on the mean squared error, and 16-bit
## samples read with their bytes swapped; signed samples of 8 and of 16 bits read as unsigned;
## subsampled channels read as interleaved; the manifest's channel layout ignored; the lossy limits
## scaled by the depth; each of the four lossy limits one step wider or narrower; the deep limits
## used from 14 or from 16 bits up, and those of the first channel for all; `>=` for `>` where the
## channel with the largest difference is chosen.

import std/[assertions, strutils]
import refpics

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

proc replaced(data: seq[byte], i, bits, value: int): seq[byte] =
  ## A copy of `data` in which sample `i`, stored in `bits` bits, is `value`.
  result = data
  let at = i * (bits div 8)
  for k in 0 ..< bits div 8:
    result[at + k] = byte((value shr (8 * k)) and 0xFF)

proc nudged(r: Reference, count, by: int): seq[byte] =
  ## The samples of `r`, a picture of one channel, with the first `count` of them off by exactly
  ## `by`, away from the ends of the stored width.
  result = r.sampleBytes
  let
    samples = planes(result, r)[0]
    middle =
      if r.layout[0].signed:
        0
      else:
        1 shl (r.bits - 1)
  for i in 0 ..< count:
    let value =
      if samples[i] < middle:
        samples[i] + by
      else:
        samples[i] - by
    result = result.replaced(i, r.bits, value)

block signed_samples_compare_as_signed:
  for (file, lowest) in [("grey53s7.j2k", -64), ("grey53s12.j2k", -2048)]:
    let
      r = reference(file, 0)
      c = compare(r.sampleBytes.replaced(0, r.bits, 1), r)
    doAssert c.channels[0].largest == 1 - lowest, file

block subsampled_channels_follow_one_another:
  let
    r = reference("rgb53sub2x1.j2k", 0)
    at = 31 * 23 + 16 * 23 + 3 * 16 + 5 # channel 2, x 5, y 3
    want = r.sampleBytes
    c = compare(want.off(at, 9), r)
  doAssert c.channel == 2
  let worst = c.channels[2]
  doAssert (worst.largest, worst.x, worst.y) == (9, 5, 3)
  doAssert worst.mse == 81 / (16 * 23)
  doAssert c.channels[0].largest == 0 and c.channels[1].largest == 0

block lossy_limits_do_not_grow_with_the_depth:
  # what a decoder that drops the 8 lowest bit-planes gives at 16 bits
  for file in ["grey97u16.j2k", "grey97s16.j2k"]:
    let r = reference(file, 0)
    doAssert not sameSamples(r.nudged(3, 267), r).same, file

block lossy_limits_leave_a_unit_at_low_depths:
  # where a sound decoder may round one sample the other way
  for file in ["grey97u2.j2k", "grey97s2.j2k"]:
    let
      r = reference(file, 0)
      verdict = sameSamples(r.nudged(1, 1), r)
    doAssert verdict.same, verdict.why

block lossy_limits_at_every_depth:
  var depths: set[1 .. 16]
  for r in references():
    let samples = r.width * r.height
    # in a picture of fewer than 34 samples one sample off by 1 alone exceeds the limit on the
    # mean squared error
    if r.kind == kLossy and r.channels == 1 and samples >= 34:
      let
        depth = r.layout[0].depth
        # the most samples off by 1 that keep the mean squared error inside 0.03 or 0.30
        (largest, most) =
          if depth < 15:
            (1, samples * 3 div 100)
          else:
            (2, samples * 3 div 10)
      depths.incl depth
      doAssert sameSamples(r.nudged(1, largest), r).same, r.file
      doAssert not sameSamples(r.nudged(1, largest + 1), r).same, r.file
      doAssert sameSamples(r.nudged(most, 1), r).same, r.file
      let tooNoisy = sameSamples(r.nudged(most + 1, 1), r)
      doAssert not tooNoisy.same, r.file
      doAssert "largest difference 1 " in tooNoisy.why, tooNoisy.why
  doAssert depths == {1, 2, 4, 7, 8, 10, 12, 16}, $depths

block lossy_limits_widen_at_15_bits:
  var r = reference("rgb97.jp2", 0)
  let got = r.sampleBytes.off(2, 2)
  r.layout[2].depth = 14
  doAssert not sameSamples(got, r).same
  r.layout[2].depth = 15
  doAssert sameSamples(got, r).same

block lossy_tolerance_is_each_channels_own:
  var r = reference("rgb97.jp2", 0)
  r.layout[2].depth = 16
  doAssert sameSamples(r.sampleBytes.off(2, 2), r).same
  doAssert not sameSamples(r.sampleBytes.off(0, 2), r).same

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

block compare_names_the_lower_of_two_equal_channels:
  let
    r = reference("rgb53.jp2", 0)
    pixel = (7 * r.width + 5) * 3
    c = compare(r.sampleBytes.off(pixel + 1, 100).off(pixel + 2, 100), r)
  doAssert c.channels[1].largest == 100 and c.channels[2].largest == 100
  doAssert c.channel == 1, $c.channel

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
  doAssert sameSamples(want.off(at, 1), r).same

  let tooFar = sameSamples(want.off(at, 2), r)
  doAssert not tooFar.same
  for part in [
    "rgb97.jp2", "reduction 0", "channel 2", "x 5, y 7", "largest difference 2"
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
