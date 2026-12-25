## Tells which samples of a component the output pixels show. A component spaced wider than the
## pixels has fewer samples than there are pixels, so each is repeated over its spacing.
##
## `widenRow` repeats the stored values of such a row along it.
##
## Positions are absolute: pixel 0 and sample 0 both stand on the origin of the grid, wherever the
## picture or the wanted part of it begins. The pixels before the first sample repeat that one.

import ./grid

func sampleOf*(pixel, repeats, first, past: int64): int64 {.raises: [].} =
  ## Returns the sample that `pixel` shows, along one axis: the last one that stands at or before
  ## it, held within the component's samples `first ..< past`. Sample n stands on pixel
  ## n * `repeats`.
  ## `repeats` is at least 1, `first` is not negative, and there is at least one sample.
  clamp(pixel div repeats, first, past - 1)

func shown(pixel, pastPixel, repeats, first, past: int64): tuple[first, past: int64] =
  ## The samples that the pixels `pixel ..< pastPixel` show, along one axis.
  if pixel < pastPixel and first < past:
    # The sample never falls from one pixel to the next and never skips one, so those of the
    # two ends hold all between them.
    result = (
      sampleOf(pixel, repeats, first, past),
      sampleOf(pastPixel - 1, repeats, first, past) + 1,
    )
  else:
    let at = clamp(pixel div repeats, first, past)
    result = (at, at)

func samplesOf*(
    pixels: Rect, xRepeat, yRepeat: int64, samples: Rect
): Rect {.raises: [].} =
  ## Returns the samples that `pixels` show: `sampleOf` of each of them, and no others. `samples`
  ## are all that the component has in the picture, at the resolution of the pixels.
  ## Empty when there is no pixel or no sample. The repeats are at least 1, and the bounds of
  ## `samples` are ordered and not negative; `pixels` may lie anywhere.
  let x = shown(pixels.x0, pixels.x1, xRepeat, samples.x0, samples.x1)
  let y = shown(pixels.y0, pixels.y1, yRepeat, samples.y0, samples.y1)
  Rect(x0: x.first, y0: y.first, x1: x.past, y1: y.past)

func isShown(pixel, pastPixel, repeats, first, past: int64): bool =
  ## Tells whether some picture has the samples `first ..< past` for these pixels, which are at
  ## least one and not negative, along one axis.
  let before = pixel div repeats
  # The first pixel can lie before the first sample of the picture, which is then the next one.
  let begins = first == before or (first == before + 1 and pixel mod repeats != 0)
  begins and past == max((pastPixel - 1) div repeats, first) + 1

func hasSample(pixel, pastPixel, repeats: int64): bool =
  ## Tells whether a sample stands on one of these pixels, along one axis.
  pixel mod repeats == 0 or (pastPixel - 1) div repeats > pixel div repeats

func isShown*(samples, pixels: Rect, xRepeat, yRepeat: int64): bool {.raises: [].} =
  ## Tells whether `samples` can be what `samplesOf` gives for `pixels`, whichever samples the
  ## component has in the picture. Without samples that takes pixels on which none stands.
  ## The repeats are at least 1, and the bounds of `pixels` are ordered and not negative.
  let none = samples.x0 >= samples.x1 or samples.y0 >= samples.y1
  if pixels.x0 == pixels.x1 or pixels.y0 == pixels.y1:
    result = none
  elif none:
    result = not (
      hasSample(pixels.x0, pixels.x1, xRepeat) and
      hasSample(pixels.y0, pixels.y1, yRepeat)
    )
  else:
    result =
      isShown(pixels.x0, pixels.x1, xRepeat, samples.x0, samples.x1) and
      isShown(pixels.y0, pixels.y1, yRepeat, samples.y0, samples.y1)

proc repeatEach(
    Stored: typedesc,
    repeats: int | static int,
    samples: openArray[byte],
    pixels: var openArray[byte],
) {.inline.} =
  ## Writes each value `repeats` times, for all of `samples`. A number that the compiler knows
  ## lets it write whole vectors.
  const size = sizeof(Stored)
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< samples.len div size:
    for k in 0 ..< repeats:
      copyMem(addr pixels[(i * repeats + k) * size], addr samples[i * size], size)
  {.pop.}

proc widenRow*(
    Stored: typedesc,
    samples: openArray[byte],
    first, pixel, repeats: int64,
    pixels: var openArray[byte],
) {.raises: [].} =
  ## Fills `pixels`, the row from `pixel` on, from `samples`, the row from sample `first` on: each
  ## gets the value of its `sampleOf`. The values take as many bytes as `Stored`.
  ##
  ## Checks nothing itself. There is at least one pixel, and `isShown` has accepted the samples
  ## for the pixels.
  const size = sizeof(Stored)
  let
    width = pixels.len div size
    # The first sample has the pixels before it as well, and may have lost some of its own.
    led = min(width, int((first + 1 - pixel div repeats) * repeats - pixel mod repeats))
    whole = (width - led) div int(repeats) # Samples with all their pixels.
    past = led + whole * int(repeats)

  template widen(count: untyped, sample, samplesPast, start, stop: int) =
    repeatEach(
      Stored,
      count,
      samples.toOpenArray(sample * size, samplesPast * size - 1),
      pixels.toOpenArray(start * size, stop * size - 1),
    )

  widen(led, 0, 1, 0, led)
  if repeats == 2:
    widen(2, 1, 1 + whole, led, past)
  else:
    widen(int(repeats), 1, 1 + whole, led, past)
  if past < width:
    widen(width - past, 1 + whole, 2 + whole, past, width)
