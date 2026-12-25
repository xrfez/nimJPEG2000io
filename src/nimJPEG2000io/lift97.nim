## One-dimensional irreversible 9/7 synthesis (T.800 F.3.6–F.3.8.2),
## of one line or of several neighbouring columns at a time.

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

proc undoStep[T: SomeFloat](
    strip: var openArray[T], lanes: static int, first: int, weight: T
) =
  # Every index below is under rows * lanes, so the checks can stay out of the inner loop.
  {.push boundChecks: off, overflowChecks: off.}
  template lift(row, above, below: int) =
    for lane in 0 ..< lanes:
      strip[row * lanes + lane] -=
        weight * (strip[above * lanes + lane] + strip[below * lanes + lane])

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

proc scaleRows[T: SomeFloat](
    strip: var openArray[T], lanes: static int, first: int, factor: T
) =
  {.push boundChecks: off, overflowChecks: off.}
  let rows = strip.len div lanes
  var i = first
  while i < rows:
    for lane in 0 ..< lanes:
      strip[i * lanes + lane] *= factor
    i += 2
  {.pop.}

proc columns97*[T: SomeFloat](
    strip: var openArray[T], lanes: static int, origin: int64
) {.raises: [].} =
  ## Rebuilds `lanes` neighbouring columns in place, each as `line97` rebuilds a line.
  ## Sample `i` of column `c` is `strip[i * lanes + c]`, and `origin` is the grid position of
  ## row zero. Samples after the last whole row are left alone.
  let even = int(origin and 1)
  let odd = 1 - even
  let rows = strip.len div lanes
  if rows > 1:
    # F-7: Undo the low and high band scaling before undoing the lifting steps.
    scaleRows(strip, lanes, even, T(K))
    scaleRows(strip, lanes, odd, T(1.0 / K))
    undoStep(strip, lanes, even, T(Delta))
    undoStep(strip, lanes, odd, T(Gamma))
    undoStep(strip, lanes, even, T(Beta))
    undoStep(strip, lanes, odd, T(Alpha))
  elif rows == 1 and even == 1:
    for lane in 0 ..< lanes:
      strip[lane] *= T(0.5)

proc line97*[T: SomeFloat](
    line: var openArray[T], origin: int64
): J2kStatus {.raises: [].} =
  ## Rebuilds one line in place. Even grid positions hold low coefficients.
  ## Empty lines and even singletons pass through. Odd singletons are halved.
  ## Returns j2Ok. The caller checks reconstructed values for finiteness before integer conversion.
  columns97(line, 1, origin)
  j2Ok
