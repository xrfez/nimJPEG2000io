## Checks which samples the output pixels show, along one axis and for a rectangle, against the rule
## as it is worded: a sample stands on each multiple of the repeats, and each pixel shows the last
## one that is not behind it, held within the samples there are.
## Without sampling.nim the import fails. Seen to fail with each of these changed in it alone: the
## first or the last sample not held, a window that starts at the first sample inside the pixels or
## ends one early or late, no test for an empty rectangle of pixels or for a component without
## samples, an empty window put at zero or outside the samples, and the repeats of the two axes
## swapped.
## `footprint` is held to the same rule over random grids of tiles, and `widenRow` to `sampleOf`,
## pixel by pixel. testFootprints was seen to fail with the pixels before the picture's first
## sample left out, and with a footprint not cut to the output on either side; testFootprintEnds
## without the test for no samples and without the bound that keeps a product small. testWiden was seen
## to fail with the first sample repeated as often as the others, and without the pixels that the
## end cuts from the last one.

import std/[assertions, random, sequtils]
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

func alongX(first, past: int64): Rect =
  rect(first, 0, past, 1)

func alongY(first, past: int64): Rect =
  rect(0, first, 1, past)

proc testFootprints() =
  ## Tiles that part the picture part its samples too. Each pixel of any part of the picture lies in
  ## the footprint of one tile, that whose samples have the one it shows, and in no other. The
  ## tiles can be narrower than the spacing, and begin and end between two samples.
  var
    rng = initRand(7)
    without, narrow, before = 0
  for _ in 1 .. 4000:
    let
      # As at a reduced size: all bounds rounded up to every 2^reduce-th point.
      scale = 1'i64 shl rng.rand(0 .. 3)
      repeats = rng.sample([1'i64, 2, 3, 4, 7, 255])
      size = rng.sample([1'i64, 2, 3, 5, 8, 13, 40, 300])
      image = rng.rand(0'i64 .. 600'i64)
      past = image + 1 + rng.rand(0'i64 .. 90'i64)
    func reduced(point: int64): int64 =
      (point + scale - 1) div scale

    let
      start = reduced(image)
      stop = reduced(past)
      all = samplesOn(alongX(start, stop), repeats, 1)
    doAssert samplesOn(alongY(start, stop), 1, repeats) == alongY(all.x0, all.x1)
    for sample in all.x0 - 2 .. all.x1 + 2:
      doAssert (sample * repeats in start ..< stop) == (sample in all.x0 ..< all.x1)
    if start < stop and all.x0 < all.x1:
      let first = rng.rand(start .. stop - 1)
      let output = alongX(first, rng.rand(first + 1 .. stop))
      var seen = newSeq[int](int(output.x1 - output.x0))
      var seam = image - rng.rand(0'i64 .. min(image, size - 1))
      while seam < past:
        let
          low = clamp(reduced(seam), start, stop)
          high = clamp(reduced(seam + size), start, stop)
          samples = samplesOn(alongX(low, high), repeats, 1)
          own = footprint(samples, all, output, repeats, 1)
          down = footprint(
            alongY(samples.x0, samples.x1),
            alongY(all.x0, all.x1),
            alongY(output.x0, output.x1),
            1,
            repeats,
          )
        doAssert down.area == own.area
        if own.area == 0:
          inc without
        else:
          doAssert down == alongY(own.x0, own.x1)
          for pixel in own.x0 ..< own.x1:
            doAssert worded(pixel, repeats, all.x0, all.x1) in samples.x0 ..< samples.x1,
              "Pixel " & $pixel & " of " & $output & ", samples " & $samples & " of " &
                $all & ", " & $repeats & " to a sample"
            inc seen[int(pixel - output.x0)]
        narrow += ord(size < repeats)
        seam += size
      doAssert seen.allIt(it == 1), $seen & ": " & $output & ", " & $repeats
      before += ord(output.x0 < all.x0 * repeats)
  doAssert without > 100 and narrow > 100 and before > 100, $(without, narrow, before)

proc testFootprintEnds() =
  # Pixels 3 to 11 of a picture that begins at 3: sample 2 stands on 4, sample 5 on 10.
  let
    all = alongX(2, 6)
    pixels = alongX(3, 12)
  doAssert footprint(alongX(2, 4), all, pixels, 2, 1) == alongX(3, 8), "the first"
  doAssert footprint(alongX(4, 6), all, pixels, 2, 1) == alongX(8, 12), "the last"
  doAssert footprint(alongX(2, 4), all, alongX(9, 12), 2, 1).area == 0
  doAssert footprint(alongX(4, 6), all, alongX(3, 8), 2, 1).area == 0
  # Without a sample along one axis there is none.
  for none in [Rect(), rect(2, 0, 2, 9), rect(2, 3, 6, 3)]:
    doAssert footprint(none, all, pixels, 2, 1) == Rect()
  # Nothing overflows at the end of the numbers.
  const last = high(int64)
  let far = samplesOn(alongX(last - 200, last), 255, 1)
  doAssert far.area == 1
  doAssert footprint(far, far, alongX(last - 200, last), 255, 1) ==
    alongX(last - 200, last)
  doAssert footprint(alongX(last - 1, last), far, alongX(5, 9), 255, 1).area == 0

proc checkWiden(Stored: typedesc, start, stop, repeats, first, past: int64) =
  ## One row of a picture, from a pixel to another, between canaries.
  const size = sizeof(Stored)
  let window = samplesOf(rect(start, 0, stop, 1), repeats, 1, rect(first, 0, past, 1))
  var samples: seq[byte] = @[]
  for sample in window.x0 ..< window.x1:
    for part in 0 ..< size:
      samples.add byte((sample * 5 + part * 131 + 1) and 0xFF)
  var pixels = newSeq[byte](int(stop - start) * size + 2)
  widenRow(
    Stored, samples, window.x0, start, repeats, pixels.toOpenArray(1, pixels.high - 1)
  )
  doAssert pixels[0] == 0 and pixels[^1] == 0, "Wrote beside the row"
  for pixel in start ..< stop:
    let sample = sampleOf(pixel, repeats, first, past)
    for part in 0 ..< size:
      doAssert pixels[int(pixel - start) * size + part + 1] ==
        byte((sample * 5 + part * 131 + 1) and 0xFF),
        "Pixel " & $pixel & " of " & $start & " ..< " & $stop & ", " & $repeats &
          " to a sample of " & $size

proc testWiden() =
  for repeats in Repeats:
    for (start, stop, first, past) in pictures(repeats):
      if first < past:
        for pixel in start ..< min(stop, start + 2 * repeats + 1):
          checkWiden(byte, pixel, stop, repeats, first, past)
          checkWiden(uint16, pixel, stop, repeats, first, past)
          checkWiden(byte, start, pixel + 1, repeats, first, past)
          checkWiden(uint16, start, pixel + 1, repeats, first, past)
  # Longer than several vectors.
  for start in 0'i64 .. 3:
    checkWiden(byte, start, 203, 2, 0, 102)
    checkWiden(uint16, start, 203, 2, 0, 102)

proc main*() =
  testExamples()
  testPixels()
  testWindows()
  testNothing()
  testLargest()
  testFootprints()
  testFootprintEnds()
  testWiden()

when isMainModule:
  main()
