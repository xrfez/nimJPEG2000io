## Checks the inverse component transforms against the forward ones of T.800 G.2.1 and G.3.1.
## Without colour.nim the import fails. Dividing by four towards zero instead of down fails
## testRctFloor. Swapping two of the outputs, or changing a weight, fails the round trips.
## Checked instead of wrapping sums fail testRctExtremes. Not stopping at the shortest array
## fails testLengths.

import std/[assertions, math]
import nimJPEG2000io/colour

const Levels = [0, 1, 127, 128, 254, 255]

type Pixel[T] = array[3, T]

func forwardRct(p: Pixel[int64]): Pixel[int64] =
  # G-3 to G-5.
  [floorDiv(p[0] + 2 * p[1] + p[2], 4), p[2] - p[1], p[0] - p[1]]

func forwardIct(p: Pixel[float64]): Pixel[float64] =
  # G-9 to G-11.
  [
    0.299 * p[0] + 0.587 * p[1] + 0.114 * p[2],
    -0.16875 * p[0] - 0.33126 * p[1] + 0.5 * p[2],
    0.5 * p[0] - 0.41869 * p[1] - 0.08131 * p[2],
  ]

proc undone[T](pixels: openArray[Pixel[T]]): seq[Pixel[T]] =
  ## Runs the transform for the sample type over a row made of `pixels`.
  var rows: array[3, seq[T]]
  for pixel in pixels:
    for c in 0 .. 2:
      rows[c].add pixel[c]
  var restored: array[3, seq[T]]
  for row in restored.mitems:
    row = newSeq[T](pixels.len)
  when T is int64:
    undoRct(rows[0], rows[1], rows[2], restored[0], restored[1], restored[2])
  else:
    undoIct(rows[0], rows[1], rows[2], restored[0], restored[1], restored[2])
  result = @[]
  for i in 0 ..< pixels.len:
    result.add [restored[0][i], restored[1][i], restored[2][i]]

proc shiftedPixels[T](): seq[Pixel[T]] =
  ## Every combination of `Levels`, level shifted as an encoder does it (G-1).
  result = @[]
  for r in Levels:
    for g in Levels:
      for b in Levels:
        result.add [T(r - 128), T(g - 128), T(b - 128)]

proc testRctRoundTrip() =
  let pixels = shiftedPixels[int64]()
  var coded: seq[Pixel[int64]] = @[]
  var negative = [false, false]
  for pixel in pixels:
    coded.add forwardRct(pixel)
    for c in 1 .. 2:
      negative[c - 1] = negative[c - 1] or coded[^1][c] < 0
  doAssert negative == [true, true], "The pixels reach negative chroma"
  doAssert undone(coded) == pixels, "The reversible transform is exact"

proc testRctFloor() =
  # Worked by hand from G-6 to G-8: I1 = Y0 - floor((Y1 + Y2) / 4), I0 = Y2 + I1, I2 = Y1 + I1.
  for (coded, expected) in {
    [10'i64, -1, 0]: [11'i64, 11, 10], # floor(-1 / 4) = -1
    [10'i64, 0, -1]: [10'i64, 11, 11],
    [10'i64, -3, -2]: [10'i64, 12, 9], # floor(-5 / 4) = -2
    [10'i64, -2, -2]: [9'i64, 11, 9], # exactly -1
    [-10'i64, 3, 0]: [-10'i64, -10, -7], # floor(3 / 4) = 0
  }:
    doAssert undone([coded])[0] == expected, "Wrong pixel for " & $coded

proc testRctExtremes() =
  # Exact while no magnitude passes 2^61.
  const far = 1'i64 shl 61
  doAssert undone([[far, -far, -far]])[0] == [far div 2, far + far div 2, far div 2]
  doAssert undone([[-far, far, far]])[0] == [-far div 2, -far - far div 2, -far div 2]
  # Beyond that sums wrap, without a Defect.
  for y0 in [low(int64), high(int64)]:
    for y1 in [low(int64), high(int64)]:
      for y2 in [low(int64), high(int64)]:
        discard undone([[y0, y1, y2]])

proc testIctRoundTrip() =
  let pixels = shiftedPixels[float64]()
  var coded: seq[Pixel[float64]] = @[]
  for pixel in pixels:
    coded.add forwardIct(pixel)
  let restored = undone(coded)
  for i, pixel in pixels:
    for c in 0 .. 2:
      # The standard's weights are rounded, so the two transforms are not exact inverses.
      doAssert abs(restored[i][c] - pixel[c]) < 0.01,
        "Pixel " & $pixel & " came back as " & $restored[i]

proc testIctWeights() =
  # G-12 to G-14, one input at a time.
  for (coded, expected) in {
    [100.0, 0.0, 0.0]: [100.0, 100.0, 100.0],
    [0.0, -100.0, 0.0]: [0.0, 34.413, -177.2],
    [0.0, 0.0, -100.0]: [-140.2, 71.414, 0.0],
  }:
    let restored = undone([coded])[0]
    for c in 0 .. 2:
      doAssert abs(restored[c] - expected[c]) < 1e-9, "Wrong pixel for " & $coded

proc testLengths() =
  # Longer than any vector register, with a tail. The end of the shortest row, read or
  # written, is the end.
  const count = 37
  for short in 0 .. 5:
    var whole: array[6, seq[int64]]
    var real: array[6, seq[float64]]
    for r in 0 .. 5:
      for i in 0 ..< count - 2 * int(r == short):
        whole[r].add int64(if r < 3: i else: -1)
        real[r].add float64(if r < 3: i else: -1)
    undoRct(whole[0], whole[1], whole[2], whole[3], whole[4], whole[5])
    undoIct(real[0], real[1], real[2], real[3], real[4], real[5])
    for r in 3 .. 5:
      for i in count - 2 ..< whole[r].len:
        doAssert whole[r][i] == -1, "Wrote past the shortest row"
        doAssert real[r][i] == -1.0, "Wrote past the shortest row"
    doAssert whole[4][count - 3] == (count - 3) - (count - 3) div 2,
      "The last whole pixel is transformed"

proc main*() =
  testRctRoundTrip()
  testRctFloor()
  testRctExtremes()
  testIctRoundTrip()
  testIctWeights()
  testLengths()

when isMainModule:
  main()
