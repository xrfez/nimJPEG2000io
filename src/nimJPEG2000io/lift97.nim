## One-dimensional irreversible 9/7 synthesis (T.800 F.3.6–F.3.8.2): of one line, or a
## lifting step at a time on samples that lie side by side.

import ./types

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

proc undoLine[T: SomeFloat](line: var openArray[T], first: int, weight: T) =
  ## Undoes one step on every second sample from `first` of a line of two samples or more.
  # Every index below is inside the line, so the checks can stay out of the loop.
  {.push boundChecks: off, overflowChecks: off.}
  let last = line.high
  var i = first
  if i == 0:
    # Reflect about the first and last samples (F.3.7).
    line[0] -= weight * (line[1] + line[1])
    i = 2
  while i < last:
    line[i] -= weight * (line[i - 1] + line[i + 1])
    i += 2
  if i == last:
    line[i] -= weight * (line[i - 1] + line[i - 1])
  {.pop.}

proc scaleLine[T: SomeFloat](line: var openArray[T], first: int, factor: T) =
  {.push boundChecks: off, overflowChecks: off.}
  var i = first
  while i < line.len:
    line[i] *= factor
    i += 2
  {.pop.}

proc line97*[T: SomeFloat](
    line: var openArray[T], origin: int64
): J2kStatus {.raises: [].} =
  ## Rebuilds one line in place. Even grid positions hold low coefficients.
  ## Empty lines and even singletons pass through. Odd singletons are halved.
  ## Returns j2Ok. The caller checks reconstructed values for finiteness before integer conversion.
  let even = int(origin and 1)
  if line.len > 1:
    # F-7: Undo the low and high band scaling before undoing the lifting steps.
    scaleLine(line, even, T(K))
    scaleLine(line, 1 - even, T(1.0 / K))
    for step, weight in Weights:
      undoLine(
        line,
        if (step and 1) == 0:
          even
        else:
          1 - even,
        T(weight),
      )
  elif even == 1:
    halve97(line)
  j2Ok
