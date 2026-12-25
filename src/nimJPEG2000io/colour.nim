## The inverse component transforms of T.800 Annex G, over a row of a picture's first three
## components. Each routine reads Y0, Y1 and Y2 and writes I0, I1 and I2: red, green and blue
## where the components are colours. An output row shares no memory with an input row or with
## another output. All stop at the end of the shortest row.

import ./types

const # T.800 G-12 to G-14.
  RedFromY2 = 1.402
  GreenFromY1 = 0.34413
  GreenFromY2 = 0.71414
  BlueFromY1 = 1.772

proc undoRct*[T: SomeSignedInt](
    y0, y1, y2: openArray[T],
    i0 {.noalias.}, i1 {.noalias.}, i2 {.noalias.}: var openArray[T],
) {.raises: [].} =
  ## Undoes the reversible transform (G-6 to G-8). Exact while no magnitude passes a quarter of
  ## the type's range (2^61 for int64). Larger ones wrap around.
  let count = min(min(y0.len, min(y1.len, y2.len)), min(i0.len, min(i1.len, i2.len)))
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< count:
    let luma = y0[i]
    let blue = y1[i]
    let red = y2[i]
    # `shr` keeps the sign of a signed integer: it rounds down, as the standard's floor does.
    let green = luma -% ((blue +% red) shr 2)
    i0[i] = red +% green
    i1[i] = green
    i2[i] = blue +% green
  {.pop.}

proc undoIct*[T: SomeFloat](
    y0, y1, y2: openArray[T],
    i0 {.noalias.}, i1 {.noalias.}, i2 {.noalias.}: var openArray[T],
) {.raises: [].} =
  ## Undoes the irreversible transform (G-12 to G-14). Infinite samples can give NaN.
  let count = min(min(y0.len, min(y1.len, y2.len)), min(i0.len, min(i1.len, i2.len)))
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< count:
    let luma = y0[i]
    let blue = y1[i]
    let red = y2[i]
    i0[i] = luma + T(RedFromY2) * red
    i1[i] = luma - T(GreenFromY1) * blue - T(GreenFromY2) * red
    i2[i] = luma + T(BlueFromY1) * blue
  {.pop.}
