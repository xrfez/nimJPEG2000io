## Skipping both lifting steps leaves the J.10.5 coefficients in place.
## Forcing the length, singleton parity, or reflection branches, or processing the
## last sample in the interior loop, fails the empty, singleton, or worked-example cases.
## Swapping two steps, or a wrong weight or rounding in one, fails steps. Leaving any array out of
## the length of a step fails shortestArray.

import std/[assertions, math, sequtils]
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

block steps:
  # Whole rows lifted against each other: every column comes out as a line of its own.
  const columns = 11
  for origin in 0 .. 1:
    for rows in 2 .. 9:
      var samples = newSeq[array[columns, int64]](rows)
      for i, row in samples.mpairs:
        for column, sample in row.mpairs:
          let seed = i * columns + column
          sample = int64((seed * seed * 29 + 7 * seed) mod 83 - 41)
      let before = samples
      for step in 0 ..< Lift53Steps:
        for i in 0 ..< rows:
          if (origin + i + step) mod 2 == 0:
            let above = samples[mirror(i - 1, rows - 1)]
            let below = samples[mirror(i + 1, rows - 1)]
            step53(samples[i], above, below, step)
      for column in 0 ..< columns:
        var line = newSeq[int64](rows)
        for i in 0 ..< rows:
          line[i] = before[i][column]
        doAssert line53(line, origin) == j2Ok
        for i, expected in line:
          doAssert samples[i][column] == expected,
            "5/3 column " & $column & " of " & $rows & " rows, origin " & $origin

block shortestArray:
  # A step stops at the end of the shortest of its arrays.
  for (count, above, below) in [(7, 9, 9), (9, 7, 9), (9, 9, 7)]:
    var target = newSeq[int64](9)
    let neighbours = newSeqWith(9, int64(8))
    for step in 0 ..< Lift53Steps:
      target = newSeq[int64](9)
      step53(
        target.toOpenArray(0, count - 1),
        neighbours.toOpenArray(0, above - 1),
        neighbours.toOpenArray(0, below - 1),
        step,
      )
      for i, sample in target:
        doAssert (sample != 0) == (i < 7), "5/3 step " & $step & " at " & $i

block singletons:
  var samples = [-7'i64, 6, 0]
  halve53(samples)
  doAssert samples == [-4'i64, 3, 0]
