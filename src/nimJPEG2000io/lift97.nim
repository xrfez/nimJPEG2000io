## The lifting steps of the irreversible 9/7 synthesis (T.800 F.3.6–F.3.8.2), one at a time on
## samples that lie side by side.

const
  Lift97Steps* = 4 ## Lifting steps of a line. The even ones change its low coefficients.
  Lift97Reach* = 4
    ## Maximum distance from an output sample to an input coefficient on the interleaved grid.
    ## Even outputs reach three positions to either side. Odd outputs reach four.
  # T.800 Table F.4.
  Alpha = -1.586134342059924
  Beta = -0.052980118572961
  Gamma = 0.882911075530934
  Delta = 0.443506852043971
  K = 1.230174104914001
  Weights = [Delta, Gamma, Beta, Alpha]
    ## In the order in which synthesis undoes the steps.

proc scale97*[T: SomeFloat](samples: var openArray[T], isHigh: bool) {.raises: [].} =
  ## Undoes the scaling of low or high coefficients (F-7), which comes before step 0.
  let factor =
    if isHigh:
      T(1.0 / K)
    else:
      T(K)
  for sample in samples.mitems:
    sample *= factor

proc step97*[T: SomeFloat](
    target: var openArray[T], before, after: openArray[T], step: range[0 .. 3]
) {.raises: [].} =
  ## Undoes lifting step `step` on every sample of `target`, whose neighbours on the
  ## interleaved grid are the samples at the same index in `before` and `after`.
  ## Steps 0 and 2 are for low samples, 1 and 3 for high ones. Stops at the end of the
  ## shortest array. Neither neighbour may overlap `target`.
  let weight = T(Weights[step])
  let count = min(target.len, min(before.len, after.len))
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< count:
    target[i] -= weight * (before[i] + after[i])
  {.pop.}

proc halve97*[T: SomeFloat](samples: var openArray[T]) {.raises: [].} =
  ## Rebuilds samples that are each a line of their own at an odd grid position (F.3.6).
  for sample in samples.mitems:
    sample *= T(0.5)
