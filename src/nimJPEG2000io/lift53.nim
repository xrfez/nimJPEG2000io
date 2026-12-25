## One-dimensional reversible 5/3 synthesis (T.800 F.3.6–F.3.8.1),
## of one line or of several neighbouring columns at a time.

import ./types

const
  Lift53Reach* = 2
    ## Maximum distance from an output sample to an input coefficient on the interleaved grid.
    ## Even outputs reach one position to either side. Odd outputs reach two.
  MaxLift53Coefficient* = high(int64) div (1 + 3 * 32)
    ## Largest int64 band magnitude under the uniform 32-level synthesis bound.
    ## A line with low and high magnitudes bounded by L and H yields magnitudes at most L + H.
    ## In (F-5), the update magnitude is at most ceil(H/2). For an odd coefficient d, each
    ## neighbouring update lies between floor((d-H+2)/4) and floor((d+H+2)/4).
    ## In (F-6), subtracting these bounds from d gives monotone functions of d,
    ## whose extreme values on [-H,H] are -H and H.
    ## With all input bands bounded by C, horizontal passes give bounds L+C and 2C
    ## for vertical low and high rows. Each 2D level therefore adds at most 3C to L.

func floorMean[T: SomeSignedInt](a, b: T): T {.inline.} =
  # Common bits account for twice their weight in the sum. Halve the differing bits.
  # The mean lies between a and b, so the unchecked sum never wraps.
  (a and b) +% ((a xor b) shr 1)

proc undoStep[T: SomeSignedInt](
    strip: var openArray[T], lanes: static int, first: int, update: static bool
) =
  # Every index below is under rows * lanes, so the checks can stay out of the inner loop.
  {.push boundChecks: off, overflowChecks: off.}
  template lift(row, above, below: int) =
    for lane in 0 ..< lanes:
      let mean = floorMean(strip[above * lanes + lane], strip[below * lanes + lane])
      when update:
        # F-5: floor((left + right + 2)/4) equals ceil(floor((left + right)/2)/2).
        let correction = (mean shr 1) +% (mean and T(1))
        strip[row * lanes + lane] = strip[row * lanes + lane] -% correction
      else:
        # F-6
        strip[row * lanes + lane] = strip[row * lanes + lane] +% mean

  let last = strip.len div lanes - 1
  var i = first
  if i == 0:
    # Reflect about the first and last samples (F.3.7).
    lift(0, 1, 1)
    i = 2
  while i < last:
    lift(i, i - 1, i + 1)
    i += 2
  if i == last:
    lift(i, i - 1, i - 1)
  {.pop.}

proc columns53*[T: SomeSignedInt](
    strip: var openArray[T], lanes: static int, origin: int64
) {.raises: [].} =
  ## Rebuilds `lanes` neighbouring columns in place, each as `line53` rebuilds a line.
  ## Sample `i` of column `c` is `strip[i * lanes + c]`, and `origin` is the grid position of
  ## row zero. Samples after the last whole row are left alone.
  let even = int(origin and 1)
  let rows = strip.len div lanes
  if rows > 1:
    undoStep(strip, lanes, even, true)
    undoStep(strip, lanes, 1 - even, false)
  elif rows == 1 and even == 1:
    for lane in 0 ..< lanes:
      strip[lane] = strip[lane] shr 1

proc line53*[T: SomeSignedInt](
    line: var openArray[T], origin: int64
): J2kStatus {.raises: [].} =
  ## Rebuilds one line in place. Even grid positions hold low coefficients.
  ## Empty lines and even singletons pass through. Odd singletons are halved with floor rounding.
  ## The caller must ensure that every lifted value fits T before calling. For int64,
  ## check all original band coefficients against ±MaxLift53Coefficient for up to 32
  ## row-and-column levels, or establish a tighter bound for the data being synthesized.
  ## Returns j2Ok. Coefficient overflow outside the caller's bound wraps.
  columns53(line, 1, origin)
  j2Ok
