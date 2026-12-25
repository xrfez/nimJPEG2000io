## Without synthesis.nim the import fails. Mirroring at the window's edge (a reach of 0) fails
## everyWindow. Bypassing any one check on the budget, the sizes, the length of the samples, the
## band asked for or the 5/3 bound fails the block of that name. Leaving out a mirrored end, the
## path for a side of one sample, or a row that a step still owes fails roundTrips. Delivering the
## margin of a window fails everyWindow. Leaving a band out of the bound, or counting LL as a detail
## band, fails overflow. Not clearing the coefficients, or any one part of them, fails bandsLeftOut
## or wildStorage. Laying out over a charge that is still held, keeping the places on a failure, or
## losing a charge that another budget could not take back fails otherBudget or
## failuresLeaveNoPlaces. A count that differs from the one charged fails counts. Clearing only
## storage used again fails wildStorage. Not clearing the window of a refused level fails overflow.
## Using held storage of another size again fails heldStorage. A scratch that can be copied fails
## oneOwner.

import std/[assertions, math]
import nimJPEG2000io/[budget, grid, lift53, lift97, synthesis, types]

const
  Alpha = -1.586134342059924
  Beta = -0.052980118572961
  Gamma = 0.882911075530934
  Delta = 0.443506852043971
  K = 1.230174104914001

type
  Plane[T] = object
    ## Samples of `rect`. After `forward`, coefficient (u, v) of a band stands at
    ## (2u + 1, 2v + 1), without the ones on the axes where the band is low-pass.
    rect: Rect
    data: seq[T]

  Pyramid[T] = object ## `planes[n - 1]` holds the bands of decomposition level n.
    tc: Rect
    planes: seq[Plane[T]]
    lowest: Plane[T] ## The LL band.

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func width(r: Rect): int =
  int(r.x1 - r.x0)

func height(r: Rect): int =
  int(r.y1 - r.y0)

func contains(r: Rect, x, y: int64): bool =
  x >= r.x0 and x < r.x1 and y >= r.y0 and y < r.y1

func at[T](p: Plane[T], x, y: int64): T =
  p.data[int(y - p.rect.y0) * p.rect.width + int(x - p.rect.x0)]

proc set[T](p: var Plane[T], x, y: int64, value: T) =
  p.data[int(y - p.rect.y0) * p.rect.width + int(x - p.rect.x0)] = value

proc initPlane[T](rect: Rect): Plane[T] =
  Plane[T](rect: rect, data: newSeq[T](rect.width * rect.height))

proc samplePlane[T](rect: Rect): Plane[T] =
  result = initPlane[T](rect)
  var state = 12345'u32
  for sample in result.data.mitems:
    state = state * 1664525'u32 + 1013904223'u32
    sample = T(int(state shr 24) - 128)
    when T is float64:
      sample += 0.25

func mirror(i, last: int): int =
  let phase = floorMod(i, 2 * last)
  min(phase, 2 * last - phase)

proc forwardLine(line: var seq[int64], origin: int64) =
  ## T.800 F.4.8.1.
  for step in 0 .. 1:
    for i in 0 .. line.high:
      if (origin + i) mod 2 == 1 - step:
        let sum = line[mirror(i - 1, line.high)] + line[mirror(i + 1, line.high)]
        if step == 0:
          line[i] -= floorDiv(sum, 2'i64)
        else:
          line[i] += floorDiv(sum + 2, 4'i64)

proc forwardLine(line: var seq[float64], origin: int64) =
  ## T.800 F.4.8.2.
  for step, weight in [Alpha, Beta, Gamma, Delta]:
    for i in 0 .. line.high:
      if (origin + i) mod 2 == (step + 1) mod 2:
        line[i] +=
          weight * (line[mirror(i - 1, line.high)] + line[mirror(i + 1, line.high)])
  for i in 0 .. line.high:
    line[i] =
      if (origin + i) mod 2 == 0:
        line[i] / K
      else:
        line[i] * K

proc forward[T](p: var Plane[T]) =
  ## One level of T.800 F.4.2 left interleaved: all columns, then all rows.
  template transform(line: var seq[T], origin: int64) =
    if line.len > 1:
      forwardLine(line, origin)
    elif line.len == 1 and origin mod 2 == 1:
      line[0] *= T(2)

  var line: seq[T]
  for x in p.rect.x0 ..< p.rect.x1:
    line.setLen 0
    for y in p.rect.y0 ..< p.rect.y1:
      line.add p.at(x, y)
    transform(line, p.rect.y0)
    for i, value in line:
      p.set(x, p.rect.y0 + i, value)
  for y in p.rect.y0 ..< p.rect.y1:
    line.setLen 0
    for x in p.rect.x0 ..< p.rect.x1:
      line.add p.at(x, y)
    transform(line, p.rect.x0)
    for i, value in line:
      p.set(p.rect.x0 + i, y, value)

proc analyse[T](samples: Plane[T], levels: int): Pyramid[T] =
  result = Pyramid[T](tc: samples.rect, lowest: samples)
  for n in 1 .. levels:
    var plane = result.lowest
    plane.forward()
    let r = plane.rect
    let half =
      rect((r.x0 + 1) div 2, (r.y0 + 1) div 2, (r.x1 + 1) div 2, (r.y1 + 1) div 2)
    result.lowest = initPlane[T](half)
    for v in half.y0 ..< half.y1:
      for u in half.x0 ..< half.x1:
        result.lowest.set(u, v, plane.at(2 * u, 2 * v))
    result.planes.add plane

func coefficient[T](p: Pyramid[T], resolution, band: int, u, v: int64): T =
  if resolution == 0:
    p.lowest.at(u, v)
  else:
    # Bands 0 to 2 are HL, LH and HH.
    let plane = p.planes[p.planes.len - resolution]
    plane.at(2 * u + int64(band != 1), 2 * v + int64(band != 0))

proc fill[T](
    scratch: var WaveScratch[T],
    p: Pyramid[T],
    resolution: int,
    leftOut = (resolution: -1, band: -1),
) =
  ## Writes the coefficients of every band but `leftOut`.
  for r in 0 .. resolution:
    for band in 0 .. (if r == 0: 0 else: 2):
      let place =
        if (r, band) == leftOut:
          Place()
        else:
          scratch.place(r, band)
      for v in place.window.y0 ..< place.window.y1:
        for u in place.window.x0 ..< place.window.x1:
          let row = int(v - place.window.y0)
          let column = int(u - place.window.x0)
          scratch.samples[place.offset + row * place.stride + column] =
            p.coefficient(r, band, u, v)

proc taken[T](scratch: WaveScratch[T]): Plane[T] =
  let place = scratch.rebuilt
  result = initPlane[T](place.window)
  for row in 0 ..< place.window.height:
    for column in 0 ..< place.window.width:
      result.data[row * place.window.width + column] =
        scratch.samples[place.offset + row * place.stride + column]

proc plenty(): Budget =
  doAssert initBudget(high(int64), high(int64), 0, result) == j2Ok

proc rebuild[T](
    scratch: var WaveScratch[T], p: Pyramid[T], resolution: int, window: Rect
): Plane[T] =
  ## Dirties every sample the caller does not write, then rebuilds the window.
  var budget = plenty()
  doAssert scratch.layOut(p.tc, p.planes.len, resolution, window, budget) == j2Ok
  for sample in scratch.samples.mitems:
    sample = T(1'i64 shl 60)
  scratch.fill(p, resolution)
  doAssert scratch.reconstruct() == j2Ok
  result = scratch.taken
  doAssert scratch.release(budget) == j2Ok

proc checkSame[T](actual, expected: Plane[T], message: string) =
  ## Every sample of `actual` equals the one at its place in `expected`, bit for bit.
  for y in actual.rect.y0 ..< actual.rect.y1:
    for x in actual.rect.x0 ..< actual.rect.x1:
      doAssert actual.at(x, y) == expected.at(x, y), message & " at " & $x & ", " & $y

proc checkClose(actual, expected: Plane[float64], message: string) =
  doAssert actual.rect == expected.rect, message
  for i, value in expected.data:
    doAssert abs(actual.data[i] - value) <= 1e-6, message & " at index " & $i

const Everything = Rect(x1: high(int64), y1: high(int64))

block workedExampleJ10:
  # J.10.5: one column of nine samples. The coefficients are those tlift53 lifts as a line.
  let samples = Plane[int64](
    rect: rect(0, 0, 1, 9), data: @[-27'i64, -25, -24, -23, -32, -31, -32, -26, -19]
  )
  var scratch: WaveScratch[int64]
  var budget = plenty()
  doAssert scratch.layOut(samples.rect, 1, 1, Everything, budget) == j2Ok
  let lowest = scratch.place(0, 0)
  for i, value in [-26'i64, -22, -30, -32, -19]:
    scratch.samples[lowest.offset + i * lowest.stride] = value
  let vertical = scratch.place(1, 1)
  doAssert vertical.window == rect(0, 0, 1, 4)
  for i, value in [1'i64, 5, 1, 0]:
    scratch.samples[vertical.offset + i * vertical.stride] = value
  doAssert scratch.reconstruct() == j2Ok
  checkSame(scratch.taken, samples, "J.10.5")

const
  SourceJ3 = [
    # T.800 Table J.3.
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12],
    [1, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12],
    [2, 2, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12],
    [3, 3, 3, 4, 5, 5, 6, 7, 8, 9, 10, 11, 12],
    [4, 4, 4, 5, 5, 6, 7, 8, 8, 9, 10, 11, 12],
    [5, 5, 5, 5, 6, 7, 7, 8, 9, 10, 11, 12, 13],
    [6, 6, 6, 6, 7, 7, 8, 9, 10, 10, 11, 12, 13],
    [7, 7, 7, 7, 8, 8, 9, 9, 10, 11, 12, 13, 13],
    [8, 8, 8, 8, 8, 9, 10, 10, 11, 12, 12, 13, 14],
    [9, 9, 9, 9, 9, 10, 10, 11, 12, 12, 13, 14, 15],
    [10, 10, 10, 10, 10, 11, 11, 12, 12, 13, 14, 14, 15],
    [11, 11, 11, 11, 11, 12, 12, 13, 13, 14, 14, 15, 16],
    [12, 12, 12, 12, 12, 13, 13, 13, 14, 15, 15, 16, 16],
    [13, 13, 13, 13, 13, 13, 14, 14, 15, 15, 16, 17, 17],
    [14, 14, 14, 14, 14, 14, 15, 15, 16, 16, 17, 17, 18],
    [15, 15, 15, 15, 15, 15, 16, 16, 17, 17, 18, 18, 19],
    [16, 16, 16, 16, 16, 16, 17, 17, 17, 18, 18, 19, 20],
  ]
  # T.800 Tables J.11 to J.17, the bands in codestream order.
  LowestJ4 = @[0, 4, 8, 12, 4, 5, 8, 12, 8, 8, 11, 15, 12, 12, 14, 18, 16, 16, 18, 20]
  DetailsJ4 = [
    [
      @[0, 0, 0, 0, 1, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0],
      @[0, 0, 0, 0, 0, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0],
      @[-1, 0, 0, 0, -1, 0, 0, 1, 0, 0, 0, 0],
    ],
    [
      @[
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, -1, 1, 0, 0,
        0, 0, 1, 1, 0, 0, 1, 1, 0, -1, 0, 0, 1, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0,
      ],
      @[
        0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 0, 0, 1,
        1, 0, 0, 0, 0, 1, 0, 2, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1,
        1, 0,
      ],
      @[
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0,
        0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, -1, 0,
      ],
    ],
  ]

block workedExampleJ4:
  var scratch: WaveScratch[int64]
  var budget = plenty()
  proc write(place: Place, values: seq[int]) =
    doAssert place.window.width * place.window.height == values.len
    for i, value in values:
      let row = i div place.window.width
      let column = i mod place.window.width
      scratch.samples[place.offset + row * place.stride + column] = value

  let bounds = rect(0, 0, 13, 17)
  doAssert scratch.layOut(bounds, 2, 2, Everything, budget) == j2Ok
  write(scratch.place(0, 0), LowestJ4)
  for r in 1 .. 2:
    for band in 0 .. 2:
      write(scratch.place(r, band), DetailsJ4[r - 1][band])
  doAssert scratch.reconstruct() == j2Ok
  let actual = scratch.taken
  doAssert actual.rect == bounds
  for y, row in SourceJ3:
    for x, value in row:
      doAssert actual.at(x, y) == value, "J.4.2 at " & $x & ", " & $y

proc checkRoundTrips[T]() =
  var scratch: WaveScratch[T]
  for height in 1'i64 .. 17:
    for width in 1'i64 .. 17:
      for corner in 0'i64 .. 15:
        let x = corner mod 4
        let y = corner div 4
        let samples = samplePlane[T](rect(x, y, x + width, y + height))
        for levels in 0 .. 5:
          let actual = scratch.rebuild(samples.analyse(levels), levels, Everything)
          let message = $levels & " levels of " & $samples.rect
          doAssert actual.rect == samples.rect, message
          when T is float64:
            checkClose(actual, samples, message)
          else:
            checkSame(actual, samples, message)

proc checkLargeSides[T]() =
  ## Sides long enough for whole vectors, with and without samples left over.
  var scratch: WaveScratch[T]
  for (width, height) in [(64'i64, 21'i64), (128, 3), (3, 128), (131, 40)]:
    let samples = samplePlane[T](rect(3, 1, 3 + width, 1 + height))
    let actual = scratch.rebuild(samples.analyse(4), 4, Everything)
    when T is float64:
      checkClose(actual, samples, $samples.rect)
    else:
      doAssert actual == samples, $samples.rect

block roundTrips:
  checkRoundTrips[int64]()
  checkRoundTrips[float64]()
  checkLargeSides[int64]()
  checkLargeSides[float64]()

iterator windowsOf(r: Rect): Rect =
  for y0 in r.y0 ..< r.y1:
    for y1 in y0 + 1 .. r.y1:
      for x0 in r.x0 ..< r.x1:
        for x1 in x0 + 1 .. r.x1:
          yield rect(x0, y0, x1, y1)

proc checkWindows[T]() =
  var scratch: WaveScratch[T]
  let samples = samplePlane[T](rect(1, 2, 14, 13))
  let p = samples.analyse(3)
  for resolution in 0 .. 3:
    let all = scratch.rebuild(p, resolution, Everything)
    let expected = samples.analyse(3 - resolution).lowest
    when T is float64:
      checkClose(all, expected, "9/7 at resolution " & $resolution)
    else:
      doAssert all == expected, "5/3 at resolution " & $resolution
    for window in windowsOf(all.rect):
      let part = scratch.rebuild(p, resolution, window)
      doAssert part.rect == window
      checkSame(part, all, "window " & $window & " at resolution " & $resolution)

block everyWindow:
  checkWindows[int64]()
  checkWindows[float64]()

proc checkOutside[T]() =
  ## Coefficients that `layOut` does not ask for cannot reach the window.
  var scratch: WaveScratch[T]
  var budget = plenty()
  let window = rect(9, 8, 12, 10)
  var p = samplePlane[T](rect(1, 2, 24, 23)).analyse(3)
  let expected = scratch.rebuild(p, 3, window)
  doAssert scratch.layOut(p.tc, 3, 3, window, budget) == j2Ok
  var spoiled = 0
  for r in 1 .. 3:
    let n = p.planes.len - r
    for band in 0 .. 2:
      let needed = scratch.place(r, band).window
      let highX = int64(band != 1)
      let highY = int64(band != 0)
      let bounds = p.planes[n].rect
      for y in bounds.y0 ..< bounds.y1:
        for x in bounds.x0 ..< bounds.x1:
          if x mod 2 == highX and y mod 2 == highY and
              not needed.contains(x div 2, y div 2):
            p.planes[n].set(x, y, T(1'i64 shl 40))
            inc spoiled
  doAssert spoiled > 200
  doAssert scratch.release(budget) == j2Ok
  let all = scratch.rebuild(p, 3, Everything)
  checkSame(expected, all, "a coefficient outside the band windows")

block outsideTheWindow:
  checkOutside[int64]()
  checkOutside[float64]()

block bandsLeftOut:
  # Coefficients nobody writes are zero, also in storage used before.
  var scratch: WaveScratch[int64]
  let samples = samplePlane[int64](rect(0, 0, 9, 9))
  discard scratch.rebuild(samples.analyse(2), 2, Everything)
  var budget = plenty()
  doAssert scratch.layOut(samples.rect, 2, 2, Everything, budget) == j2Ok
  doAssert scratch.reconstruct() == j2Ok
  for sample in scratch.taken.data:
    doAssert sample == 0, "coefficients from the component before"

func wild[T](): T =
  ## Spreads to every sample computed from it, or is refused as an overflow.
  when T is float64:
    NaN
  else:
    high(int64)

proc without[T](p: Pyramid[T], resolution, band: int): Pyramid[T] =
  ## The same with one band zero.
  result = p
  if resolution == 0:
    result.lowest = initPlane[T](p.lowest.rect)
  else:
    let n = p.planes.len - resolution
    let r = p.planes[n].rect
    for y in r.y0 ..< r.y1:
      for x in r.x0 ..< r.x1:
        if x mod 2 == int64(band != 1) and y mod 2 == int64(band != 0):
          result.planes[n].set(x, y, T(0))

proc fromWild[T](
    held: int, p: Pyramid[T], resolution: int, window: Rect, leftOut: (int, int)
): Plane[T] =
  ## Rebuilds in a scratch that holds `held` wild samples. Never writes the band `leftOut`.
  var scratch = WaveScratch[T](samples: newSeq[T](held))
  for sample in scratch.samples.mitems:
    sample = wild[T]()
  var budget = plenty()
  doAssert scratch.layOut(p.tc, p.planes.len, resolution, window, budget) == j2Ok
  scratch.fill(p, resolution, leftOut)
  doAssert scratch.reconstruct() == j2Ok, "a wild value read"
  scratch.taken

proc checkWildStorage[T]() =
  var scratch: WaveScratch[T]
  let p = samplePlane[T](rect(1, 2, 14, 13)).analyse(3)
  for resolution in 0 .. 3:
    for r in 0 .. resolution:
      for band in 0 .. (if r == 0: 0 else: 2):
        # Here every coefficient is written, the zeros too.
        let all = scratch.rebuild(p.without(r, band), resolution, Everything)
        let b = all.rect
        for window in [
          Everything,
          rect(b.x0, b.y0, b.x0 + 1, b.y0 + 1),
          rect(b.x1 - 1, b.y1 - 1, b.x1, b.y1),
          rect((b.x0 + b.x1) div 2, b.y0, b.x1, (b.y0 + b.y1 + 1) div 2),
        ]:
          var budget = plenty()
          var fresh: WaveScratch[T]
          doAssert fresh.layOut(p.tc, 3, resolution, window, budget) == j2Ok
          let count = fresh.samples.len
          # Exactly enough is used again. Any other size is freed, and the new storage can be
          # the same.
          for held in [count + 5, count, count - 1, count - 2]:
            let part = fromWild(max(held, 0), p, resolution, window, (r, band))
            let message =
              $held & " held for " & $count & ", without band " & $band & " of " & $r
            doAssert part.rect.width > 0 and part.rect.height > 0, message
            checkSame(part, all, message)

block wildStorage:
  checkWildStorage[int64]()
  checkWildStorage[float64]()

block emptyBandsAndWindows:
  var scratch: WaveScratch[int64]
  var budget = plenty()
  # One odd column: the low-pass bands LL and LH are empty.
  doAssert scratch.layOut(rect(3, 0, 4, 6), 1, 1, Everything, budget) == j2Ok
  doAssert scratch.place(0, 0).window == rect(2, 0, 2, 3)
  doAssert scratch.place(1, 0).window == rect(1, 0, 2, 3)
  doAssert scratch.place(1, 1).window == rect(2, 0, 2, 3)
  doAssert scratch.release(budget) == j2Ok
  doAssert scratch.layOut(rect(3, 0, 4, 6), 1, 1, Everything, budget) == j2Ok
  # Bands and resolutions that are not there.
  for (r, band) in [(-1, 0), (0, 1), (1, -1), (1, 3), (2, 0), (33, 0)]:
    doAssert scratch.place(r, band) == Place(), "band " & $band & " of " & $r
  for window in [rect(0, 0, 0, 9), rect(2, 3, 9, 3), rect(50, 50, 60, 60)]:
    for resolution in 0 .. 2:
      doAssert scratch.release(budget) == j2Ok
      doAssert scratch.layOut(rect(0, 0, 9, 9), 2, resolution, window, budget) == j2Ok
      doAssert scratch.reconstruct() == j2Ok
      doAssert scratch.taken.data.len == 0, "empty window " & $window
  # An empty window costs nothing, however long its other side is.
  const Side = 1'i64 shl 25
  var small: Budget
  doAssert initBudget(0, 0, 0, small) == j2Ok
  for tc in [rect(0, 7, Side, 7), rect(7, 0, 7, Side)]:
    for resolution in [0, 1, 32]:
      var fresh: WaveScratch[int64]
      doAssert fresh.layOut(tc, resolution, resolution, Everything, small) == j2Ok
      doAssert fresh.reconstruct() == j2Ok
      doAssert fresh.rebuilt == Place(window: tc), "an empty window has no rows"

block refusals:
  var scratch: WaveScratch[int64]
  var budget = plenty()
  let tc = rect(0, 0, 9, 9)
  doAssert scratch.reconstruct() == j2Ok, "nothing laid out, nothing to do"
  doAssert scratch.layOut(tc, 33, 0, Everything, budget) == j2InvalidRequest
  doAssert scratch.layOut(tc, 2, 3, Everything, budget) == j2InvalidRequest
  doAssert scratch.layOut(tc, 2, 1, rect(4, 0, 3, 9), budget) == j2InvalidRequest
  doAssert scratch.layOut(tc, 2, 2, Everything, budget) == j2Ok
  scratch.samples.setLen scratch.samples.len - 1
  doAssert scratch.reconstruct() == j2InvalidRequest, "samples cut short"

block memory:
  # 9 by 9 at one level: the plane of the bands and the one of the result.
  const
    Samples = 9 * 9 + 9 * 9
    Bytes = Samples * 8
  let tc = rect(0, 0, 9, 9)
  var scratch: WaveScratch[int64]
  var budget: Budget
  doAssert initBudget(Bytes - 1, 3 * Samples, 0, budget) == j2Ok
  doAssert scratch.layOut(tc, 1, 1, Everything, budget) == j2LimitReached
  doAssert scratch.samples.len == 0, "allocated after a refusal"
  doAssert scratch.place(1, 0) == Place()
  doAssert initBudget(1 shl 20, Samples - 1, 0, budget) == j2Ok
  doAssert scratch.layOut(tc, 1, 1, Everything, budget) == j2LimitReached, "work limit"

  doAssert initBudget(Bytes, 3 * Samples, 0, budget) == j2Ok
  doAssert scratch.layOut(tc, 1, 1, Everything, budget) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "memory not charged"
  # The storage is used again.
  let storage = addr scratch.samples[0]
  doAssert scratch.release(budget) == j2Ok
  doAssert scratch.layOut(tc, 1, 1, Everything, budget) == j2Ok
  doAssert storage == addr scratch.samples[0], "storage not used again"
  doAssert scratch.release(budget) == j2Ok
  doAssert budget.charge(costMemory, Bytes) == j2Ok, "memory not given back"
  doAssert scratch.release(budget) == j2Ok
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "given back twice"

  # Storage of another size is dropped, so that it does not count against a tighter limit.
  doAssert initBudget(3 * 8, 3, 0, budget) == j2Ok
  doAssert scratch.layOut(rect(0, 0, 3, 1), 0, 0, Everything, budget) == j2Ok
  doAssert scratch.samples.len == 3, "storage over the limit kept"

block heldStorage:
  # What is charged is the count, whatever the scratch held before.
  const
    Limit = 1'i64 shl 23
    Bytes = 9472'i64 * 8 # 64 x 64 at 3 levels
  var scratch: WaveScratch[int64]
  var budget: Budget
  doAssert initBudget(Limit, Limit, 0, budget) == j2Ok
  doAssert scratch.layOut(rect(0, 0, 512, 512), 3, 3, Everything, budget) == j2Ok
  doAssert scratch.release(budget) == j2Ok
  let small = rect(0, 0, 64, 64)
  doAssert scratch.layOut(small, 3, 3, Everything, budget) == j2Ok
  doAssert budget.charge(costMemory, Limit - Bytes) == j2Ok, "held storage charged"
  doAssert budget.charge(costMemory, 1) == j2LimitReached, "memory not charged"
  doAssert budget.releaseMemory(Limit - Bytes) == j2Ok
  doAssert scratch.release(budget) == j2Ok
  # The next tile of this size allocates nothing.
  let storage = addr scratch.samples[0]
  doAssert scratch.layOut(small, 3, 3, Everything, budget) == j2Ok
  doAssert storage == addr scratch.samples[0], "storage not used again"
  doAssert scratch.release(budget) == j2Ok
  # A refusal keeps storage of the count, and leaves none of another size behind.
  var none: Budget
  doAssert initBudget(0, Limit, 0, none) == j2Ok
  doAssert scratch.layOut(small, 3, 3, Everything, none) == j2LimitReached
  doAssert scratch.samples.len == 9472, "storage of the count dropped"
  doAssert scratch.layOut(rect(0, 0, 8, 8), 0, 0, Everything, none) == j2LimitReached
  doAssert scratch.samples.len == 0, "storage of another size kept"
  doAssert scratch.layOut(small, 3, 3, Everything, budget) == j2Ok
  doAssert scratch.release(budget) == j2Ok
  doAssert scratch.layOut(small, 3, 3, rect(4, 4, 4, 9), budget) == j2Ok
  doAssert budget.charge(costMemory, Limit) == j2Ok, "an empty window charged"
  doAssert scratch.samples.len == 0, "storage kept for an empty window"

block oneOwner:
  var scratch, other: WaveScratch[int64]
  # The hook is asked for by name: whether an assignment copies is settled after `compiles`.
  doAssert not compiles(`=copy`(other, scratch)), "a copy of a scratch"
  # A move takes the storage and the charge with it.
  var budget = plenty()
  doAssert scratch.layOut(rect(0, 0, 9, 9), 1, 1, Everything, budget) == j2Ok
  let storage = addr scratch.samples[0]
  other = move(scratch)
  doAssert storage == addr(other.samples[0]), "a move allocated"
  doAssert other.samples.len == 162
  doAssert scratch.samples.len == 0
  doAssert other.layOut(rect(0, 0, 9, 9), 1, 1, Everything, budget) == j2InvalidRequest,
    "the charge stayed behind"
  # The samples alone can still be copied.
  var samples = other.samples
  samples[0] = 7
  doAssert samples.len == 162 and other.samples.len == 162
  doAssert other.release(budget) == j2Ok
  var taken = move(other)
  doAssert taken.layOut(rect(0, 0, 9, 9), 1, 1, Everything, budget) == j2Ok
  doAssert taken.reconstruct() == j2Ok

func isForgotten[T](scratch: WaveScratch[T]): bool =
  scratch.place(0, 0) == Place() and scratch.place(1, 0) == Place() and
    scratch.rebuilt == Place()

block otherBudget:
  # A charge goes back to the budget that was charged, and to no other.
  const Bytes = 162 * 8
  let tc = rect(0, 0, 9, 9)
  var scratch: WaveScratch[int64]
  var first, second: Budget
  doAssert initBudget(Bytes, 162, 0, first) == j2Ok
  # The second budget holds enough for something else to give that back by mistake.
  doAssert initBudget(3 * Bytes, 162, 0, second) == j2Ok
  doAssert second.charge(costMemory, 2 * Bytes) == j2Ok
  doAssert scratch.layOut(tc, 1, 1, Everything, first) == j2Ok
  doAssert scratch.layOut(tc, 1, 1, Everything, second) == j2InvalidRequest,
    "a charge given back to the wrong budget"
  doAssert scratch.isForgotten, "places after a failure"
  doAssert scratch.reconstruct() == j2Ok, "nothing laid out, nothing to do"
  doAssert second.charge(costMemory, Bytes) == j2Ok, "charged on failure"
  doAssert second.charge(costMemory, 1) == j2LimitReached, "given back on failure"
  doAssert second.releaseMemory(Bytes) == j2Ok
  # A budget that never saw a charge cannot take one back, and the scratch still holds it.
  var never: Budget
  doAssert scratch.release(never) == j2InvalidRequest
  doAssert scratch.layOut(tc, 1, 1, Everything, second) == j2InvalidRequest
  doAssert scratch.release(first) == j2Ok
  doAssert first.charge(costMemory, Bytes) == j2Ok, "memory not given back"
  doAssert scratch.layOut(tc, 1, 1, Everything, second) == j2Ok
  doAssert second.charge(costMemory, 1) == j2LimitReached, "memory not charged"

block failuresLeaveNoPlaces:
  # An empty window charges nothing, so that its places are still there for the next call.
  let tc = rect(0, 0, 9, 9)
  for failure in 0 .. 2:
    var scratch: WaveScratch[int64]
    var budget: Budget
    doAssert initBudget(8 * int64(failure == 1), 1000 * int64(failure == 2), 0, budget) ==
      j2Ok
    doAssert scratch.layOut(tc, 1, 1, rect(2, 3, 9, 3), budget) == j2Ok
    doAssert scratch.rebuilt.window == rect(2, 3, 9, 3)
    let levels = if failure == 0: 33 else: 1
    doAssert scratch.layOut(tc, levels, 1, Everything, budget) ==
      (if failure == 0: j2InvalidRequest else: j2LimitReached)
    doAssert scratch.isForgotten, "places after failure " & $failure

proc checkCount[T]() =
  ## The count is what `layOut` allocates and charges.
  let tc = rect(1, 2, 40, 33)
  for resolution in 0 .. 3:
    for window in [Everything, rect(3, 3, 4, 4), rect(5, 6, 9, 20), rect(2, 3, 9, 3)]:
      var count = -1'i64
      doAssert T.sampleCount(tc, 3, resolution, window, count) == j2Ok
      let message = $count & " samples, " & $window & " at resolution " & $resolution
      var scratch: WaveScratch[T]
      var budget: Budget
      doAssert initBudget(count * 8, count, 0, budget) == j2Ok
      doAssert scratch.layOut(tc, 3, resolution, window, budget) == j2Ok, message
      doAssert scratch.samples.len == count, message
      doAssert budget.charge(costMemory, 1) == j2LimitReached, message
      doAssert budget.charge(costWork, 1) == j2LimitReached, message

block counts:
  checkCount[int64]()
  checkCount[float64]()
  var count = 0'i64
  for (side, levels, expected) in [
    (9'i64, 0, 81'i64),
    (9, 1, 81 + 81),
    (9, 2, 81 + 81 + 25),
    (2048, 5, 9_781_248), # 2.332 times the window
  ]:
    doAssert int64.sampleCount(
      rect(0, 0, side, side), levels, levels, Everything, count
    ) == j2Ok
    doAssert count == expected, $side & " at " & $levels & " levels"
  # The margins of 9/7 are wider.
  let window = rect(500, 500, 510, 510)
  var wider = 0'i64
  doAssert int64.sampleCount(rect(0, 0, 2048, 2048), 5, 5, window, count) == j2Ok
  doAssert float64.sampleCount(rect(0, 0, 2048, 2048), 5, 5, window, wider) == j2Ok
  doAssert wider > count
  # A failure leaves the count alone.
  const Longest = (1'i64 shl 32) - 1
  count = -7
  doAssert int64.sampleCount(rect(0, 0, 9, 9), 2, 3, Everything, count) ==
    j2InvalidRequest
  doAssert int64.sampleCount(rect(0, 0, 9, 9), 2, 1, rect(4, 0, 3, 9), count) ==
    j2InvalidRequest
  doAssert int64.sampleCount(rect(0, 0, Longest, Longest), 32, 32, Everything, count) ==
    j2LimitReached
  doAssert count == -7, "changed on failure"

block hugeTile:
  # The largest tile costs what its window needs, and as a whole it is refused.
  const Longest = (1'i64 shl 32) - 1
  let tc = rect(0, 0, Longest, Longest)
  var scratch: WaveScratch[float64]
  var budget: Budget
  doAssert initBudget(1 shl 20, 1 shl 20, 0, budget) == j2Ok
  let window = rect(Longest - 20, Longest - 20, Longest, Longest)
  doAssert scratch.layOut(tc, 32, 32, window, budget) == j2Ok
  doAssert scratch.reconstruct() == j2Ok
  doAssert scratch.rebuilt.window == window
  doAssert scratch.release(budget) == j2Ok
  doAssert scratch.layOut(tc, 32, 32, tc, budget) == j2LimitReached
  var limitless = plenty()
  doAssert scratch.layOut(tc, 32, 32, tc, limitless) == j2LimitReached,
    "sample count over int64"
  doAssert limitless.charge(costWork, high(int64)) == j2Ok,
    "work charged for a sample count over int64"
  limitless = plenty()
  doAssert scratch.layOut(rect(0, 0, Longest, Longest div 2), 0, 0, tc, limitless) ==
    j2LimitReached, "byte count over int64"

block overflow:
  # LL at L and every detail at C are safe while L + 3C fits (F-5 and F-6).
  const C = 1'i64 shl 60
  const L = high(int64) - 3 * C
  proc status(lowest, detail: int64, levels = 1): J2kStatus =
    var scratch: WaveScratch[int64]
    var budget = plenty()
    doAssert scratch.layOut(rect(0, 0, 8, 8), levels, levels, Everything, budget) == j2Ok
    scratch.samples[scratch.place(0, 0).offset] = lowest
    let last = scratch.place(levels, 2)
    scratch.samples[last.offset + 3 * last.stride + 3] = detail
    scratch.reconstruct()

  for sign in [1'i64, -1]:
    doAssert status(L * sign, C) == j2Ok
    doAssert status(L, C * sign) == j2Ok
    doAssert status((L + 1) * sign, C) == j2DamagedData, "LL over the bound"
    doAssert status(L, (C + 1) * sign) == j2DamagedData, "detail over the bound"
  doAssert status(0, low(int64)) == j2DamagedData
  doAssert status(low(int64), 1) == j2DamagedData
  doAssert status(low(int64), 0) == j2Ok
  doAssert status(low(int64), 0, levels = 0) == j2Ok, "no lifting, no bound"

  # Each detail band counts, wherever it lies in the plane.
  for band in 0 .. 2:
    var scratch: WaveScratch[int64]
    var budget = plenty()
    doAssert scratch.layOut(rect(0, 0, 8, 8), 1, 1, Everything, budget) == j2Ok
    scratch.samples[scratch.place(1, band).offset] = high(int64) div 3 + 1
    doAssert scratch.reconstruct() == j2DamagedData, "band " & $band & " over the bound"

  # The bound grows with every level: C at two levels asks for 6C.
  var scratch: WaveScratch[int64]
  var budget = plenty()
  for (value, expected) in [
    (high(int64) div 6, j2Ok), (high(int64) div 6 + 1, j2DamagedData)
  ]:
    doAssert scratch.layOut(rect(0, 0, 8, 8), 2, 2, Everything, budget) == j2Ok
    for r in 1 .. 2:
      scratch.samples[scratch.place(r, 0).offset] = value
    doAssert scratch.reconstruct() == expected, "two levels of " & $value
    doAssert scratch.release(budget) == j2Ok

  # A level that is refused before the last one leaves no old samples in the window.
  for sample in scratch.samples.mitems:
    sample = 77
  doAssert scratch.layOut(rect(0, 0, 8, 8), 2, 2, Everything, budget) == j2Ok
  scratch.samples[scratch.place(1, 0).offset] = high(int64)
  doAssert scratch.reconstruct() == j2DamagedData
  for sample in scratch.taken.data:
    doAssert sample == 0, "samples from the component before"
