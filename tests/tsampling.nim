## Checks which samples the output pixels show, along one axis and for a rectangle, against the rule
## as it is worded: a sample stands on each multiple of the repeats, and each pixel shows the last
## one that is not behind it, held within the samples there are.
## Without sampling.nim the import fails. Seen to fail with each of these changed in it alone: the
## first or the last sample not held, a window that starts at the first sample inside the pixels or
## ends one early or late, no test for an empty rectangle of pixels or for a component without
## samples, an empty window put at zero or outside the samples, and the repeats of the two axes
## swapped.

import std/assertions
import nimJPEG2000io/[grid, sampling]

const
  Repeats = [1'i64, 2, 3, 4, 255]
  MaxSide = (1'i64 shl 32) - 1

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func area(r: Rect): int64 =
  (r.x1 - r.x0) * (r.y1 - r.y0)

func worded(pixel, repeats, first, past: int64): int64 =
  ## Walks to the last sample at or before the pixel. Without one the first is shown.
  result = first
  for sample in first ..< past:
    if sample * repeats <= pixel:
      result = sample

iterator pictures(repeats: int64): tuple[pixel, pastPixel, first, past: int64] =
  ## Pictures along one axis that begin on, before and behind a multiple of `repeats`, with the
  ## samples that stand in them.
  for start in [0'i64, 1, repeats - 1, repeats, repeats + 1, 5 * repeats + 2]:
    for length in [1'i64, 2, repeats, repeats + 1, 3 * repeats + 1]:
      var first = 0'i64
      while first * repeats < start:
        inc first
      var past = first
      while past * repeats < start + length:
        inc past
      yield (start, start + length, first, past)

proc testPixels() =
  for repeats in Repeats:
    for (start, stop, first, past) in pictures(repeats):
      if first < past:
        # Two pixels more on each side are held as well.
        for pixel in max(0, start - 2) .. stop + 2:
          let got = sampleOf(pixel, repeats, first, past)
          doAssert got == worded(pixel, repeats, first, past),
            "Pixel " & $pixel & " shows " & $got & " of " & $first & " ..< " & $past &
              ", " & $repeats & " pixels to a sample"

proc testExamples() =
  doAssert sampleOf(1, 2, 0, 4) == 0, "between two samples"
  doAssert sampleOf(2, 2, 0, 4) == 1, "on a sample"
  doAssert sampleOf(1, 2, 1, 4) == 1, "before the first sample"
  doAssert sampleOf(100, 2, 0, 4) == 3, "past the last sample"
  doAssert sampleOf(-7, 2, 0, 4) == 0, "before the grid"

  doAssert samplesOf(rect(1, 1, 2, 2), 2, 2, rect(0, 0, 4, 4)) == rect(0, 0, 1, 1)
  doAssert samplesOf(rect(1, 5, 7, 6), 2, 3, rect(0, 0, 4, 4)) == rect(0, 1, 4, 2)
  doAssert samplesOf(rect(1, 1, 2, 2), 2, 2, rect(1, 1, 4, 4)) == rect(1, 1, 2, 2)

proc checkAxis(pixel, pastPixel, repeats, first, past: int64) =
  ## The window holds what the pixels show and no more, on either axis.
  var lowest = past
  var highest = first - 1
  for p in pixel ..< pastPixel:
    let sample = worded(p, repeats, first, past)
    lowest = min(lowest, sample)
    highest = max(highest, sample)
    if p > pixel:
      doAssert sample - worded(p - 1, repeats, first, past) in 0 .. 1, "one was skipped"
  let message =
    "Pixels " & $pixel & " ..< " & $pastPixel & " of samples " & $first & " ..< " & $past &
    ", " & $repeats & " to a sample: "
  # The other axis is dense, and its window is the pixels.
  let across =
    samplesOf(rect(pixel, 7, pastPixel, 9), repeats, 1, rect(first, 0, past, 20))
  doAssert across == rect(lowest, 7, highest + 1, 9), message & $across
  let down =
    samplesOf(rect(7, pixel, 9, pastPixel), 1, repeats, rect(0, first, 20, past))
  doAssert down == rect(7, lowest, 9, highest + 1), message & $down

proc testWindows() =
  for repeats in Repeats:
    for (start, stop, first, past) in pictures(repeats):
      if first < past:
        checkAxis(start, stop, repeats, first, past)
        for pixel in start ..< stop:
          checkAxis(pixel, pixel + 1, repeats, first, past)
          if repeats < 255:
            for pastPixel in pixel + 1 .. stop:
              checkAxis(pixel, pastPixel, repeats, first, past)

proc testNothing() =
  for repeats in Repeats:
    let samples = rect(1, 1, 5, 5)
    for pixels in [rect(3, 3, 3, 3), rect(3, 2, 3, 9), rect(2, 3, 9, 3), Rect()]:
      let none = samplesOf(pixels, repeats, repeats, samples)
      doAssert none.area == 0, "No pixel shows a sample: " & $none
    for samples in [rect(3, 3, 3, 3), rect(3, 1, 3, 5), rect(1, 3, 5, 3), Rect()]:
      let none = samplesOf(rect(1, 1, 9, 9), repeats, repeats, samples)
      doAssert none.area == 0, "There is no sample to show: " & $none
  # A dense component keeps the place of an empty window.
  doAssert samplesOf(rect(3, 2, 3, 9), 1, 1, rect(1, 1, 12, 12)) == rect(3, 2, 3, 9)
  # An empty window stands among the samples, wherever the pixels are.
  doAssert samplesOf(rect(0, 9, 0, 9), 1, 1, rect(2, 2, 5, 5)) == rect(2, 5, 2, 5)

proc testLargest() =
  for repeats in Repeats:
    let samples = (MaxSide + repeats - 1) div repeats
    let all = rect(0, 0, samples, samples)
    doAssert samplesOf(rect(0, 0, MaxSide, MaxSide), repeats, repeats, all) == all
    let last = samplesOf(rect(MaxSide - 1, 0, MaxSide, 1), repeats, repeats, all)
    doAssert last == rect(samples - 1, 0, samples, 1), "The last pixel: " & $last
    # Nothing overflows for pixels that no canvas has.
    const far = rect(low(int64), low(int64), high(int64), high(int64))
    doAssert samplesOf(far, repeats, repeats, all) == all
    doAssert samplesOf(rect(low(int64), 0, low(int64), 1), repeats, repeats, all).area ==
      0
    doAssert samplesOf(rect(high(int64), 0, high(int64), 1), repeats, repeats, all).area ==
      0

proc main*() =
  testExamples()
  testPixels()
  testWindows()
  testNothing()
  testLargest()

when isMainModule:
  main()
