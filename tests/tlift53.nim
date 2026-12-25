## Swapping the two steps, a wrong rounding in one, or a sum that overflows before it is halved
## fails steps or wideIntermediates. Leaving any array out of the length of a step fails
## shortestArray. Rounding a halved sample toward zero fails singletons.

import std/[assertions, math, sequtils]
import nimJPEG2000io/lift53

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

proc line53(line: var openArray[int64], origin: int64) =
  ## T.800 F.3.6 and F.3.8.1, sample by sample. What the steps of lift53.nim are held to.
  if line.len == 1:
    if origin mod 2 != 0:
      line[0] = floorDiv(line[0], 2'i64)
  else:
    for step in 0 .. 1:
      for i in 0 ..< line.len:
        if floorMod(origin + i, 2'i64) == step:
          let sum = line[mirror(i - 1, line.high)] + line[mirror(i + 1, line.high)]
          if step == 0:
            line[i] -= floorDiv(sum + 2, 4'i64)
          else:
            line[i] += floorDiv(sum, 2'i64)

block workedExample:
  var line = [-26'i64, 1, -22, 5, -30, 1, -32, 0, -19]
  line53(line, 0)
  # T.800 J.10.5 lists the samples after the unsigned level shift of 128.
  doAssert line == [-27'i64, -25, -24, -23, -32, -31, -32, -26, -19],
    "5/3 J.10.5 samples before level shift"

  # J.4.2, first rows of Tables J.11 and J.12. Reconstruct the second-level horizontal pass.
  var top = [0'i64, 0, 4, 0, 8, 0, 12]
  line53(top, 0)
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
        line53(line, origin)
        doAssert line == samples,
          "5/3 round trip at length " & $n & ", origin " & $origin

block unityGain:
  for origin in 0'i64 .. 1:
    for n in 2 .. 17:
      var line = newSeq[int64](n)
      for i in 0 ..< n:
        if (origin + i) mod 2 == 0:
          line[i] = -19
      line53(line, origin)
      for sample in line:
        doAssert sample == -19, "5/3 constant low band must have unity gain"

block wideIntermediates:
  var high0 = [0'i64]
  step53(high0, [high(int64) - 2], [high(int64) - 4], 1)
  doAssert high0 == [high(int64) - 3],
    "5/3 prediction must average before the sum can overflow"
  var low0 = [0'i64]
  step53(low0, [high(int64)], [high(int64)], 0)
  doAssert low0 == [-(1'i64 shl 62)],
    "5/3 update must round before the sum can overflow"

block reach:
  doAssert Lift53Reach == 2
  const center = 7
  for direction in [-1, 1]:
    var outside, inside: array[15, int64]
    outside[center + direction * (Lift53Reach + 1)] = 8
    inside[center + direction * Lift53Reach] = 8
    line53(outside, 0)
    line53(inside, 0)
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
        line53(line, origin)
        for i, expected in line:
          doAssert samples[i][column] == expected,
            "5/3 column " & $column & " of " & $rows & " rows, origin " & $origin

block shortestArray:
  # A step stops at the end of the shortest of its arrays.
  for (count, above, below) in [
    (7, 9, 9), (9, 7, 9), (9, 9, 7), (0, 9, 9), (9, 0, 9), (9, 9, 0)
  ]:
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
        doAssert (sample != 0) == (i < min([count, above, below])),
          "5/3 step " & $step & " at " & $i

block singletons:
  var samples = [-7'i64, 6, 0]
  halve53(samples)
  doAssert samples == [-4'i64, 3, 0]
