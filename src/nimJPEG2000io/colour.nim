## The inverse component transforms of T.800 Annex G, over a row of a picture's first three
## components. Each routine overwrites Y0, Y1 and Y2 with I0, I1 and I2: red, green and blue
## where the components are colours. All stop at the end of the shortest row.

import ./types

const # T.800 G-12 to G-14.
  RedFromY2 = 1.402
  GreenFromY1 = 0.34413
  GreenFromY2 = 0.71414
  BlueFromY1 = 1.772

proc undoRct*[T: SomeSignedInt](c0, c1, c2: var openArray[T]) {.raises: [].} =
  ## Undoes the reversible transform (G-6 to G-8). Exact while no magnitude passes a quarter of
  ## the type's range (2^61 for int64). Larger ones wrap around.
  let count = min(c0.len, min(c1.len, c2.len))
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< count:
    let y1 = c1[i]
    let y2 = c2[i]
    # `shr` keeps the sign of a signed integer: it rounds down, as the standard's floor does.
    let green = c0[i] -% ((y1 +% y2) shr 2)
    c0[i] = y2 +% green
    c1[i] = green
    c2[i] = y1 +% green
  {.pop.}

proc undoIct*[T: SomeFloat](c0, c1, c2: var openArray[T]) {.raises: [].} =
  ## Undoes the irreversible transform (G-12 to G-14). Infinite samples can give NaN.
  let count = min(c0.len, min(c1.len, c2.len))
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< count:
    let y0 = c0[i]
    let y1 = c1[i]
    let y2 = c2[i]
    c0[i] = y0 + T(RedFromY2) * y2
    c1[i] = y0 - T(GreenFromY1) * y1 - T(GreenFromY2) * y2
    c2[i] = y0 + T(BlueFromY1) * y1
  {.pop.}
