## Tells which samples of a component the output pixels show. A component spaced wider than the
## pixels has fewer samples than there are pixels, so each is repeated over its spacing.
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
