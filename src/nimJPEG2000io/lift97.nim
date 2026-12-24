## One-dimensional irreversible 9/7 synthesis (T.800 F.3.6–F.3.8.2).

import ./types

const
  Lift97Reach* = 4
    ## Maximum distance from an output sample to an input coefficient on the interleaved grid.
    ## Even outputs reach three positions to either side. Odd outputs reach four.
  # T.800 Table F.4.
  Alpha = -1.586134342059924
  Beta = -0.052980118572961
  Gamma = 0.882911075530934
  Delta = 0.443506852043971
  K = 1.230174104914001

proc undoStep[T: SomeFloat](line: var openArray[T], first: int, weight: T) =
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

proc line97*[T: SomeFloat](
    line: var openArray[T], origin: int64
): J2kStatus {.raises: [].} =
  ## Rebuilds one line in place. Even grid positions hold low coefficients.
  ## Empty lines and even singletons pass through. Odd singletons are halved.
  ## Returns j2Ok. The caller checks reconstructed values for finiteness before integer conversion.
  let even = int(origin and 1)
  let odd = 1 - even
  if line.len > 1:
    # F-7: Undo the low and high band scaling before undoing the lifting steps.
    for j in 0 .. (line.high - even) div 2:
      line[2 * j + even] *= T(K)
    for j in 0 .. (line.high - odd) div 2:
      line[2 * j + odd] *= T(1.0 / K)
    undoStep(line, even, T(Delta))
    undoStep(line, odd, T(Gamma))
    undoStep(line, even, T(Beta))
    undoStep(line, odd, T(Alpha))
  elif line.len == 1 and even == 1:
    line[0] *= T(0.5)
  j2Ok
