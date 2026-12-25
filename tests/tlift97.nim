## Skipping the inverse filtering leaves the F.4.8.2 coefficients in place.
## Forcing the length, singleton parity, or reflection branches, or processing the
## last sample in the interior loop, fails the empty, singleton, or worked-example cases.
## Swapping two steps, or a wrong weight or rounding in one, fails steps. Leaving any array out of
## the length of a step fails shortestArray.

import std/[assertions, math, sequtils]
import nimJPEG2000io/[lift97, types]

const
  Alpha = -1.586134342059924
  Beta = -0.052980118572961
  Gamma = 0.882911075530934
  Delta = 0.443506852043971
  K = 1.230174104914001

func mirror(i, last: int): int =
  let phase = floorMod(i, 2 * last)
  min(phase, 2 * last - phase)

proc forward97(line: var openArray[float64], origin: int64) =
  ## T.800 F.4.6 and F.4.8.2, using periodic extension at each step.
  if line.len == 1:
    if origin mod 2 != 0:
      line[0] *= 2
  else:
    for step, weight in [Alpha, Beta, Gamma, Delta]:
      for i in 0 ..< line.len:
        if floorMod(origin + i, 2'i64) == (step + 1) mod 2:
          let left = line[mirror(i - 1, line.high)]
          let right = line[mirror(i + 1, line.high)]
          line[i] += weight * (left + right)
    for i in 0 ..< line.len:
      if (origin + i) mod 2 == 0:
        line[i] /= K
      else:
        line[i] *= K

proc checkSamples(line, samples: openArray[float64], message: string) =
  for i, expected in samples:
    doAssert abs(line[i] - expected) <= abs(expected) * 1e-9, message & ", sample " & $i

block lengthAndParity:
  var empty: array[0, float64]
  doAssert line97(empty, 0) == j2Ok, "9/7 empty line"
  doAssert line97(empty, 1) == j2Ok, "9/7 empty line at odd origin"
  var even = [-7.5]
  var odd = [-7.5]
  doAssert line97(even, low(int64)) == j2Ok
  doAssert even == [-7.5], "9/7 even singleton must pass through"
  doAssert line97(odd, high(int64)) == j2Ok
  doAssert odd == [-3.75], "9/7 odd singleton must halve"

block workedExample:
  # J.10.5 supplies 5/3 coefficients only. Apply F.4.8.2 to its unshifted samples
  # to obtain the 9/7 coefficients below.
  let samples = [-27.0, -25.0, -24.0, -23.0, -32.0, -31.0, -32.0, -26.0, -19.0]
  var line = [
    -26.804283647053463, -0.07144586802817478, -23.218621179924497, 5.301619972942336,
    -29.694900854165873, 2.1686411844288376, -31.187825353133295, -1.3988152893426713,
    -20.99302157849848,
  ]
  doAssert line97(line, 0) == j2Ok
  checkSamples(line, samples, "9/7 J.10.5 samples before level shift")

  # J.4.1, first rows of Tables J.4 and J.5. Retain unrounded coefficients from F.4
  # so the second-level horizontal pass can be compared at full precision.
  var top = [
    1.2981235625266583, -0.05604928698770358, 4.105803957778162, -0.018922921226783233,
    7.935601344124726, -0.3824273222486231, 11.141872785880905,
  ]
  let rounded = [1, 0, 4, 0, 8, 0, 11]
  for i, coefficient in top:
    doAssert int(round(coefficient)) == rounded[i], "9/7 J.4.1 rounded coefficients"
  doAssert line97(top, 0) == j2Ok
  checkSamples(
    top,
    [
      1.0042727519488046, 2.0574835485581624, 4.05960061267278, 5.995483354819829,
      8.071192683110734, 9.979736807497213, 11.714347139160687,
    ],
    "9/7 J.4.1 second-level row",
  )

block roundTrip:
  for origin in [-2'i64, -1, 0, 1]:
    for n in 1 .. 17:
      var samples = newSeq[float64](n)
      for i in 0 ..< n:
        samples[i] = float64((i * i * 13 + n * 17 + i * n * 3) mod 41 - 20) + 0.125
      var line = samples
      forward97(line, origin)
      doAssert line97(line, origin) == j2Ok
      checkSamples(
        line, samples, "9/7 round trip at length " & $n & ", origin " & $origin
      )

block unityGain:
  for origin in 0'i64 .. 1:
    for n in 2 .. 17:
      var line, samples = newSeq[float64](n)
      for i in 0 ..< n:
        samples[i] = -19
        if (origin + i) mod 2 == 0:
          line[i] = -19
      doAssert line97(line, origin) == j2Ok
      checkSamples(line, samples, "9/7 constant low band must have unity gain")

block reach:
  doAssert Lift97Reach == 4
  const center = 7
  for direction in [-1, 1]:
    var outside, inside: array[15, float64]
    outside[center + direction * (Lift97Reach + 1)] = 8
    inside[center + direction * Lift97Reach] = 8
    doAssert line97(outside, 0) == j2Ok
    doAssert line97(inside, 0) == j2Ok
    doAssert outside[center] == 0, "9/7 coefficient outside reach changed the sample"
    doAssert inside[center] != 0,
      "9/7 coefficient at maximum reach must change the sample"

block steps:
  # Whole rows lifted against each other: every column comes out as a line of its own.
  const columns = 11
  for origin in 0 .. 1:
    for rows in 2 .. 9:
      var samples = newSeq[array[columns, float64]](rows)
      for i, row in samples.mpairs:
        for column, sample in row.mpairs:
          let seed = i * columns + column
          sample = float64((seed * seed * 29 + 7 * seed) mod 83 - 41)
      let before = samples
      for i in 0 ..< rows:
        scale97(samples[i], (origin + i) mod 2 == 1)
      for step in 0 ..< Lift97Steps:
        for i in 0 ..< rows:
          if (origin + i + step) mod 2 == 0:
            let above = samples[mirror(i - 1, rows - 1)]
            let below = samples[mirror(i + 1, rows - 1)]
            step97(samples[i], above, below, step)
      for column in 0 ..< columns:
        var line = newSeq[float64](rows)
        for i in 0 ..< rows:
          line[i] = before[i][column]
        doAssert line97(line, origin) == j2Ok
        for i, expected in line:
          doAssert samples[i][column] == expected,
            "9/7 column " & $column & " of " & $rows & " rows, origin " & $origin

block shortestArray:
  # A step stops at the end of the shortest of its arrays.
  for (count, above, below) in [(7, 9, 9), (9, 7, 9), (9, 9, 7)]:
    var target = newSeq[float64](9)
    let neighbours = newSeqWith(9, float64(8))
    for step in 0 ..< Lift97Steps:
      target = newSeq[float64](9)
      step97(
        target.toOpenArray(0, count - 1),
        neighbours.toOpenArray(0, above - 1),
        neighbours.toOpenArray(0, below - 1),
        step,
      )
      for i, sample in target:
        doAssert (sample != 0) == (i < 7), "9/7 step " & $step & " at " & $i

block singletons:
  var samples = [-7'f64, 6, 0]
  halve97(samples)
  doAssert samples == [-3.5'f64, 3, 0]
