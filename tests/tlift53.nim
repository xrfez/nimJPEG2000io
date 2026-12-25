## Skipping both lifting steps leaves the J.10.5 coefficients in place.
## Forcing the length, singleton parity, or reflection branches, or processing the
## last sample in the interior loop, fails the empty, singleton, or worked-example cases.
## Lifting a strip's lanes with one another, or its unfinished last row, fails columns.

import std/[assertions, math]
import nimJPEG2000io/[lift53, types]

func mirror(i, last: int): int =
  let phase = floorMod(i, 2 * last)
  min(phase, 2 * last - phase)

proc forward53(line: var openArray[int64], origin: int64) =
  ## T.800 F.4.6 and F.4.8.1, using periodic extension at each step.
  if line.len == 1:
    if origin mod 2 != 0:
      line[0] *= 2
  else:
    for i in 0 ..< line.len:
      if (origin + i) mod 2 != 0:
        let left = line[mirror(i - 1, line.high)]
        let right = line[mirror(i + 1, line.high)]
        line[i] -= floorDiv(left + right, 2'i64)
    for i in 0 ..< line.len:
      if (origin + i) mod 2 == 0:
        let left = line[mirror(i - 1, line.high)]
        let right = line[mirror(i + 1, line.high)]
        line[i] += floorDiv(left + right + 2, 4'i64)

block lengthAndParity:
  var empty: array[0, int64]
  doAssert line53(empty, 0) == j2Ok, "5/3 empty line"
  doAssert line53(empty, 1) == j2Ok, "5/3 empty line at odd origin"
  var even = [-7'i64]
  var odd = [-7'i64]
  doAssert line53(even, low(int64)) == j2Ok
  doAssert even == [-7'i64], "5/3 even singleton must pass through"
  doAssert line53(odd, high(int64)) == j2Ok
  doAssert odd == [-4'i64], "5/3 odd singleton must halve toward negative infinity"

block workedExample:
  var line = [-26'i64, 1, -22, 5, -30, 1, -32, 0, -19]
  doAssert line53(line, 0) == j2Ok
  # T.800 J.10.5 lists the samples after the unsigned level shift of 128.
  doAssert line == [-27'i64, -25, -24, -23, -32, -31, -32, -26, -19],
    "5/3 J.10.5 samples before level shift"

  # J.4.2, first rows of Tables J.11 and J.12. Reconstruct the second-level horizontal pass.
  var top = [0'i64, 0, 4, 0, 8, 0, 12]
  doAssert line53(top, 0) == j2Ok
  doAssert top == [0'i64, 2, 4, 6, 8, 10, 12], "5/3 J.4.2 second-level row"

block roundTrip:
  for origin in [-2'i64, -1, 0, 1]:
    for n in 1 .. 17:
      for scale in [1'i64, (1'i64 shl 53) + 1]:
        var samples = newSeq[int64](n)
        for i in 0 ..< n:
          samples[i] = int64((i * i * 13 + n * 17 + i * n * 3) mod 41 - 20) * scale
        var line = samples
        forward53(line, origin)
        doAssert line53(line, origin) == j2Ok
        doAssert line == samples,
          "5/3 round trip at length " & $n & ", origin " & $origin

block unityGain:
  for origin in 0'i64 .. 1:
    for n in 2 .. 17:
      var line = newSeq[int64](n)
      for i in 0 ..< n:
        if (origin + i) mod 2 == 0:
          line[i] = -19
      doAssert line53(line, origin) == j2Ok
      for sample in line:
        doAssert sample == -19, "5/3 constant low band must have unity gain"

block wideIntermediates:
  doAssert MaxLift53Coefficient == 95_086_309_658_296_657'i64
  var lows = [high(int64) - 2, 0'i64, high(int64) - 4]
  doAssert line53(lows, 0) == j2Ok
  doAssert lows == [high(int64) - 2, high(int64) - 3, high(int64) - 4],
    "5/3 prediction must average before the sum can overflow"
  var highs = [0'i64, high(int64), 0'i64]
  doAssert line53(highs, 0) == j2Ok
  doAssert highs == [-(1'i64 shl 62), (1'i64 shl 62) - 1, -(1'i64 shl 62)],
    "5/3 update must round before the sum can overflow"

block reach:
  doAssert Lift53Reach == 2
  const center = 7
  for direction in [-1, 1]:
    var outside, inside: array[15, int64]
    outside[center + direction * (Lift53Reach + 1)] = 8
    inside[center + direction * Lift53Reach] = 8
    doAssert line53(outside, 0) == j2Ok
    doAssert line53(inside, 0) == j2Ok
    doAssert outside[center] == 0, "5/3 coefficient outside reach changed the sample"
    doAssert inside[center] != 0,
      "5/3 coefficient at maximum reach must change the sample"

block columns:
  # Every lane is lifted as a line of its own, and an unfinished row is not touched.
  const lanes = 3
  for origin in 0'i64 .. 1:
    for rows in 0 .. 9:
      var strip = newSeq[int64](rows * lanes + 2)
      for i, sample in strip.mpairs:
        sample = int64((i * i * 29 + 7 * i) mod 83 - 41)
      let before = strip
      columns53(strip, lanes, origin)
      for lane in 0 ..< lanes:
        var line = newSeq[int64](rows)
        for i in 0 ..< rows:
          line[i] = before[i * lanes + lane]
        doAssert line53(line, origin) == j2Ok
        for i, expected in line:
          doAssert strip[i * lanes + lane] == expected,
            "5/3 lane " & $lane & " of " & $rows & " rows, origin " & $origin
      doAssert strip[rows * lanes .. ^1] == before[rows * lanes .. ^1],
        "5/3 samples after the last row"
