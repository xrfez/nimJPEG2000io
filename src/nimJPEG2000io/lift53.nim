## The lifting steps of the reversible 5/3 synthesis (T.800 F.3.6–F.3.8.1), one at a time on
## samples that lie side by side.

const
  Lift53Steps* = 2 ## Lifting steps of a line. The even ones change its low coefficients.
  Lift53Reach* = 2
    ## Maximum distance from an output sample to an input coefficient on the interleaved grid.
    ## Even outputs reach one position to either side. Odd outputs reach two.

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
