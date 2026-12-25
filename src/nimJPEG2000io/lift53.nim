## One-dimensional reversible 5/3 synthesis (T.800 F.3.6–F.3.8.1): of one line, or a lifting
## step at a time on samples that lie side by side.

import ./types

const
  Lift53Steps* = 2 ## Lifting steps of a line. The even ones change its low coefficients.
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

func undone[T: SomeSignedInt](
    sample, before, after: T, step: static int
): T {.inline.} =
  let mean = floorMean(before, after)
  when step == 0:
    # F-5: floor((left + right + 2)/4) equals ceil(floor((left + right)/2)/2).
    sample -% ((mean shr 1) +% (mean and T(1)))
  else:
    # F-6
    sample +% mean

proc step53*[T: SomeSignedInt](
    target: var openArray[T], before, after: openArray[T], step: range[0 .. 1]
) {.raises: [].} =
  ## Undoes lifting step `step` on every sample of `target`, whose neighbours on the
  ## interleaved grid are the samples at the same index in `before` and `after`.
  ## Step 0 is (F-5) for low samples, step 1 is (F-6) for high ones. Stops at the end of the
  ## shortest array. Neither neighbour may overlap `target`.
  let count = min(target.len, min(before.len, after.len))
  {.push boundChecks: off, overflowChecks: off.}
  if step == 0:
    for i in 0 ..< count:
      target[i] = undone(target[i], before[i], after[i], 0)
  else:
    for i in 0 ..< count:
      target[i] = undone(target[i], before[i], after[i], 1)
  {.pop.}

proc halve53*[T: SomeSignedInt](samples: var openArray[T]) {.raises: [].} =
  ## Rebuilds samples that are each a line of their own at an odd grid position (F.3.6).
  for sample in samples.mitems:
    sample = sample shr 1

proc undoLine[T: SomeSignedInt](line: var openArray[T], first: int, step: static int) =
  ## Undoes one step on every second sample from `first` of a line of two samples or more.
  # Every index below is inside the line, so the checks can stay out of the loop.
  {.push boundChecks: off, overflowChecks: off.}
  let last = line.high
  var i = first
  if i == 0:
    # Reflect about the first and last samples (F.3.7).
    line[0] = undone(line[0], line[1], line[1], step)
    i = 2
  while i < last:
    line[i] = undone(line[i], line[i - 1], line[i + 1], step)
    i += 2
  if i == last:
    line[i] = undone(line[i], line[i - 1], line[i - 1], step)
  {.pop.}

proc line53*[T: SomeSignedInt](
    line: var openArray[T], origin: int64
): J2kStatus {.raises: [].} =
  ## Rebuilds one line in place. Even grid positions hold low coefficients.
  ## Empty lines and even singletons pass through. Odd singletons are halved with floor rounding.
  ## The caller must ensure that every lifted value fits T before calling. For int64,
  ## check all original band coefficients against ±MaxLift53Coefficient for up to 32
  ## row-and-column levels, or establish a tighter bound for the data being synthesized.
  ## Returns j2Ok. Coefficient overflow outside the caller's bound wraps.
  let even = int(origin and 1)
  if line.len > 1:
    undoLine(line, even, 0)
    undoLine(line, 1 - even, 1)
  elif even == 1:
    halve53(line)
  j2Ok
