## Tells which samples of a component the output pixels show. A component spaced wider than the
## pixels has fewer samples than there are pixels, so each is repeated over its spacing.
##
## `footprint` tells the other way round which pixels show the samples of a tile.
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

func samplesOn(pixel, pastPixel, repeats: int64): tuple[first, past: int64] =
  ## The samples that stand on the pixels `pixel ..< pastPixel`, along one axis.
  func roundUp(at: int64): int64 =
    at div repeats + ord(at mod repeats != 0)

  (roundUp(pixel), roundUp(pastPixel))

func samplesOn*(pixels: Rect, xRepeat, yRepeat: int64): Rect {.raises: [].} =
  ## Returns the samples that stand on `pixels`. On the pixels of the whole picture these are all
  ## that the component has. The repeats are at least 1, and the bounds of `pixels` are ordered and
  ## not negative.
  let x = samplesOn(pixels.x0, pixels.x1, xRepeat)
  let y = samplesOn(pixels.y0, pixels.y1, yRepeat)
  Rect(x0: x.first, y0: y.first, x1: x.past, y1: y.past)

func footprint(
    sample, pastSample, firstOfAll, pixel, pastPixel, repeats: int64
): tuple[first, past: int64] =
  ## The pixels among `pixel ..< pastPixel` that show the samples `sample ..< pastSample`, along
  ## one axis.
  func start(sample: int64): int64 =
    ## The pixel that the sample stands on, at most `pastPixel`: so no product overflows.
    if sample > pastPixel div repeats:
      pastPixel
    else:
      sample * repeats

  let past = start(pastSample)
  let first =
    if sample <= firstOfAll:
      pixel # Nothing stands before it that the pixels there could show.
    else:
      max(start(sample), pixel)
  result = (min(first, past), past)

func footprint*(
    samples, all, pixels: Rect, xRepeat, yRepeat: int64
): Rect {.raises: [].} =
  ## Returns those of `pixels` that show one of `samples`, which are a part of `all` that the
  ## component has in the picture: the reverse of `samplesOf`. When the samples are parted into
  ## rectangles, as by tiles, their footprints part the pixels: each lies in exactly one.
  ##
  ## Sample n covers the pixels from n * repeats up to where the next one stands. The first of the
  ## picture also covers those before it.
  ##
  ## `Rect()` when there is no sample. The repeats are at least 1, and all bounds are ordered and
  ## not negative.
  if samples.x0 >= samples.x1 or samples.y0 >= samples.y1:
    result = Rect()
  else:
    let x = footprint(samples.x0, samples.x1, all.x0, pixels.x0, pixels.x1, xRepeat)
    let y = footprint(samples.y0, samples.y1, all.y0, pixels.y0, pixels.y1, yRepeat)
    result = Rect(x0: x.first, y0: y.first, x1: x.past, y1: y.past)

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
  ## Checks nothing itself. There is at least one pixel, and the samples are those that `samplesOf`
  ## gives for the pixels.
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
