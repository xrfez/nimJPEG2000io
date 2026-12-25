## Checks how the coefficients of a block become samples of its band: the step (T.800 E-2 to
## E-4), the reconstruction (E-6 to E-8), the worked example J.10, and the part of a block that
## lies in the window.
## Without quant.nim the import fails. Seen to fail with each condition of `initBandQuant`, `fits`,
## `describes` and `restore` taken out alone, with the gain, the half unit, the sign, the zero or
## the limit on missing planes left out, and with one row treated as if its planes were all alike.
## Subtracting the ends of a window before they are compared fails refused_blocks.
## plane_table was seen to fail with `coding.bitPlanes` made one too large, and plane_bounds with
## the bound on the exponent and the bound on the planes each taken out alone.

import std/assertions
import nimJPEG2000io/[budget, coding, grid, quant, segments, tables, types]

type Sample = int64 | float64

proc makeStyle(
    kind: Quantiser, guardBits: uint8, steps: openArray[Step], levels = 1
): Style =
  result.coding.levels = levels
  result.coding.wavelet = if kind == quantNone: wave53 else: wave97
  result.quant = Quantisation(kind: kind, guardBits: guardBits, count: steps.len)
  for i, step in steps:
    result.quant.steps[i] = step

proc makeQuant(style: Style, r: int, band: SubBand, precision = 8'i64): BandQuant =
  var feature: J2kFeature
  doAssert initBandQuant(style, r, band, precision, result, feature) == j2Ok

proc makeCoeff[T: int | int64](
    width, height: int, values: openArray[T], known: openArray[int]
): Coeff =
  ## A single entry of `known` counts for all.
  result = Coeff(width: width, height: height)
  for i, value in values:
    result.negative.add value < 0
    result.magnitude.add abs(value)
    result.known.setLen(i + 1)
    result.known[i] = typeof(result.known[i])(known[if known.len == 1: 0 else: i])

func rect(x0, y0, x1, y1: int64): Rect =
  Rect(x0: x0, y0: y0, x1: x1, y1: y1)

func whole(coeff: Coeff): Rect =
  rect(0, 0, coeff.width, coeff.height)

proc restored[T: Sample](coeff: Coeff, quant: BandQuant, _: typedesc[T]): seq[T] =
  result = newSeq[T](coeff.width * coeff.height)
  let place = BandPlace(window: coeff.whole, stride: coeff.width)
  doAssert restore(coeff, coeff.whole, quant, place, result) == j2Ok

block worked_example:
  # T.800 J.10: two guard bits, exponents 8, 9, 9, 10, no quantisation.
  let style = makeStyle(
    quantNone,
    2,
    [Step(exponent: 8), Step(exponent: 9), Step(exponent: 9), Step(exponent: 10)],
  )
  let low = makeQuant(style, 0, LL)
  let high = makeQuant(style, 1, LH)
  doAssert low.reversible and low.planes == 9
  doAssert high.reversible and high.planes == 10
  doAssert makeQuant(style, 1, HH).planes == 11
  # Both bands in one plane: the high one below the low one.
  var plane = newSeq[int64](9)
  let lowBlock = makeCoeff(1, 5, [-26, -22, -30, -32, -19], [9])
  let highBlock = makeCoeff(1, 4, [1, 5, 1, 0], [10])
  let lowPlace = BandPlace(window: rect(0, 0, 1, 5), offset: 0, stride: 1)
  let highPlace = BandPlace(window: rect(0, 0, 1, 4), offset: 5, stride: 1)
  doAssert restore(lowBlock, lowBlock.whole, low, lowPlace, plane) == j2Ok
  doAssert restore(highBlock, highBlock.whole, high, highPlace, plane) == j2Ok
  doAssert plane == @[-26'i64, -22, -30, -32, -19, 1, 5, 1, 0]

block steps_by_hand:
  # E-3 and E-4 worked out on paper: 2^(depth + gain - exponent) * (1 + mantissa / 2048).
  for (precision, band, exponent, mantissa, expected) in [
    (8'i64, LL, 8, 0, 1.0),
    (8, HL, 8, 0, 2.0),
    (8, LH, 8, 0, 2.0),
    (8, HH, 8, 0, 4.0),
    (8, HL, 10, 1024, 0.75), # 2^-1 * 1.5
    (8, HH, 13, 512, 0.15625), # 2^-3 * 1.25
    (1, LL, 0, 2047, 3.9990234375), # 2 * 4095/2048
    (1, LL, 31, 0, 9.313225746154785e-10), # 2^-30
    (16, LH, 14, 256, 9.0), # 2^3 * 1.125
    (38, HH, 0, 0, 1099511627776.0), # 2^40
    (38, HH, -31, 0, 2361183241434822606848.0), # 2^71, a derived exponent
  ]:
    var steps: array[4, Step]
    steps[ord(band)] = Step(exponent: int16(exponent), mantissa: uint16(mantissa))
    let r = if band == LL: 0 else: 1
    let quant = makeQuant(makeStyle(quantExpounded, 1, steps), r, band, precision)
    doAssert not quant.reversible
    doAssert quant.step == expected, $precision & " " & $band & " " & $quant.step

block step_order:
  # Steps stand as LL, then HL, LH, HH from the deepest level up (T.800 F.3.1).
  var steps: array[7, Step]
  for i in 0 .. steps.high:
    steps[i].exponent = int16(10 + i)
  for kind in [quantNone, quantDerived, quantExpounded]:
    let style = makeStyle(kind, 1, steps, 2)
    doAssert makeQuant(style, 0, LL).planes == 10
    for r in 1 .. 2:
      for band in [HL, LH, HH]:
        doAssert makeQuant(style, r, band).planes == 10 + 3 * (r - 1) + ord(band)

block plane_counts:
  # E-2: Mb = guard bits + exponent - 1. Below zero it means no planes, as in `initBlock`.
  for (guardBits, exponent, expected) in [
    (0'u8, 1'i16, 0), (0, 0, 0), (0, -31, 0), (1, 1, 1), (7, 31, 37)
  ]:
    let style = makeStyle(quantExpounded, guardBits, [Step(exponent: exponent)], 0)
    doAssert makeQuant(style, 0, LL).planes == expected

block plane_table:
  # E-2 for every number of guard bits and every exponent a marker segment can signal.
  for kind in [quantNone, quantDerived, quantExpounded]:
    for guardBits in 0 .. 7:
      for exponent in 0 .. 31:
        let step = Step(exponent: int16(exponent))
        let style = makeStyle(kind, uint8(guardBits), [step], 0)
        let sum = guardBits + exponent - 1
        doAssert makeQuant(style, 0, LL).planes == (if sum < 0: 0 else: sum),
          $kind & ", guard " & $guardBits & ", exponent " & $exponent

block plane_bounds:
  # A hand-made style can hold what no marker signals: exponents go from -31 to 31, and a band
  # has at most 37 planes.
  for (guardBits, exponent, status, planes) in [
    (0'u8, 31'i16, j2Ok, 30),
    (0, 32, j2InvalidRequest, 0),
    (0, -31, j2Ok, 0),
    (0, -32, j2InvalidRequest, 0),
    (7, 31, j2Ok, 37),
    (8, 31, j2InvalidRequest, 0),
    (38, 0, j2Ok, 37),
    (39, 0, j2InvalidRequest, 0),
    (255, -31, j2InvalidRequest, 0),
    (255, high(int16), j2InvalidRequest, 0),
    (0, low(int16), j2InvalidRequest, 0),
  ]:
    let style = makeStyle(quantExpounded, guardBits, [Step(exponent: exponent)], 0)
    var
      quant: BandQuant
      feature: J2kFeature
    let got = initBandQuant(style, 0, LL, 8, quant, feature)
    doAssert got == status and quant.planes == planes,
      "guard " & $guardBits & ", exponent " & $exponent & ": " & $got

block missing_planes:
  # The magnitude 96 has its five lowest planes empty, so that they can be unknown.
  for (unknown, exact, middle) in [(0, 96'i64, 96.5), (1, 97, 97.0), (5, 112, 112.0)]:
    # One row whose planes are all alike, and one where the last coefficient differs.
    for last in [10 - unknown, 10]:
      let values = [96'i64, -96, 0, 96, -96, 0, -96, 0, 96]
      var known: array[9, int]
      for i in 0 .. 8:
        known[i] =
          if i == 8:
            last
          else:
            10 - unknown
      let coeff = makeCoeff(9, 1, values, known)
      let whole = coeff.restored(BandQuant(reversible: true, planes: 10), int64)
      let real = coeff.restored(BandQuant(planes: 10, step: 0.75), float64)
      for i, value in values:
        let sign =
          if value < 0:
            -1
          elif value > 0:
            1
          else:
            0
        let allKnown = known[i] == 10
        doAssert whole[i] == sign * (if allKnown: 96'i64 else: exact)
        doAssert real[i] == float64(sign) * (if allKnown: 96.5 else: middle) * 0.75
        doAssert value != 0 or 1 / real[i] > 0, "A zero without a sign"

block planes_differ:
  let coeff = makeCoeff(4, 1, [96, -96, 96, -96], [10, 9, 5, 3])
  doAssert coeff.restored(BandQuant(reversible: true, planes: 10), int64) ==
    @[96'i64, -97, 112, -160]
  doAssert coeff.restored(BandQuant(planes: 10, step: 2.0), float64) ==
    @[193.0, -194.0, 224.0, -320.0]

block extreme_planes:
  for quant in [BandQuant(reversible: true), BandQuant(step: 1.0)]:
    let coeff = makeCoeff(2, 1, [0, 0], [0])
    if quant.reversible:
      doAssert coeff.restored(quant, int64) == @[0'i64, 0]
    else:
      doAssert coeff.restored(quant, float64) == @[0.0, 0]
  const Largest = (1'i64 shl 37) - 1
  const Top = 1'i64 shl 36
  let one = makeCoeff(2, 1, [1, -1], [1])
  doAssert one.restored(BandQuant(reversible: true, planes: 1), int64) == @[1'i64, -1]
  doAssert one.restored(BandQuant(planes: 1, step: 1.0), float64) == @[1.5, -1.5]
  for (known, value, whole, real) in [
    (37, Largest, Largest, 137438953471.5), (1, Top, Top + Top div 2, 103079215104.0)
  ]:
    let coeff = makeCoeff(2, 1, [value, -value], [known])
    doAssert coeff.restored(BandQuant(reversible: true, planes: 37), int64) ==
      @[whole, -whole]
    doAssert coeff.restored(BandQuant(planes: 37, step: 1.0), float64) == @[real, -real]

block more_known_than_planes:
  # Cannot come from a block of this band. It counts as all planes known.
  for known in [[12, 12], [12, 11]]:
    let coeff = makeCoeff(2, 1, [5, -5], known)
    doAssert coeff.restored(BandQuant(reversible: true, planes: 10), int64) ==
      @[5'i64, -5]
    doAssert coeff.restored(BandQuant(planes: 10, step: 1.0), float64) == @[5.5, -5.5]

proc checkWindow[T: Sample](quant: BandQuant, half: T) =
  ## Puts a block of 5 by 4 at every place around a window of 7 by 6, larger and smaller than it.
  const
    Untouched = T(-1000)
    Offset = 3
    Stride = 11
  for window in [rect(6, 5, 13, 11), rect(6, 5, 8, 7)]:
    let place = BandPlace(window: window, offset: Offset, stride: Stride)
    for y in 0'i64 .. 12:
      for x in 0'i64 .. 14:
        var values: array[20, int64]
        for i in 0 .. values.high:
          values[i] = i + 1
        let coeff = makeCoeff(5, 4, values, [8])
        var plane = newSeq[T](80)
        for sample in plane.mitems:
          sample = Untouched
        var expected = plane
        for v in window.y0 ..< window.y1:
          for u in window.x0 ..< window.x1:
            if u in x ..< x + 5 and v in y ..< y + 4:
              expected[Offset + (v - window.y0) * Stride + u - window.x0] =
                T((v - y) * 5 + u - x + 1) + half
        doAssert restore(coeff, rect(x, y, x + 5, y + 4), quant, place, plane) == j2Ok
        doAssert plane == expected, "block at " & $x & ", " & $y

block window_edges:
  checkWindow[int64](BandQuant(reversible: true, planes: 8), 0)
  checkWindow[float64](BandQuant(planes: 8, step: 1.0), 0.5)

block nothing_to_write:
  let quant = BandQuant(reversible: true, planes: 8)
  let coeff = makeCoeff(2, 1, [7, 7], [8])
  var plane = @[1'i64]
  doAssert restore(coeff, coeff.whole, quant, BandPlace(), plane) == j2Ok
  doAssert restore(Coeff(), Rect(), quant, BandPlace(), plane) == j2Ok
  doAssert plane == @[1'i64]

block from_the_block_record:
  # The arrays of `start` are larger than the block.
  var
    budget: Budget
    spec: BlockSpec
    feature: J2kFeature
    coeff: Coeff
    plane = newSeq[int64](6)
  doAssert initBudget(1_000_000, 0, 0, budget) == j2Ok
  doAssert initBlock(3, 2, LL, 9, spec, feature) == j2Ok
  doAssert spec.setZeroPlanes(4) == j2Ok
  doAssert coeff.start(spec, budget) == j2Ok
  coeff.magnitude[4] = 16
  coeff.known[4] = 5
  coeff.negative[4] = true
  let place = BandPlace(window: rect(0, 0, 3, 2), stride: 3)
  let quant = BandQuant(reversible: true, planes: 9)
  doAssert restore(coeff, rect(0, 0, 3, 2), quant, place, plane) == j2Ok
  doAssert plane == @[0'i64, 0, 0, 0, -24, 0]

block refused_steps:
  let good = makeStyle(quantExpounded, 1, [Step(exponent: 8), Step(), Step(), Step()])
  var feature = j2fUnspecified
  proc refused(style: Style, r: int, band: SubBand, precision: int64): bool =
    var quant = BandQuant(planes: 5, step: 7.0)
    result =
      initBandQuant(style, r, band, precision, quant, feature) == j2InvalidRequest
    doAssert quant == BandQuant(planes: 5, step: 7.0), "Changed on failure"

  doAssert refused(good, 0, LL, 0), "depth 0"
  doAssert refused(good, 0, LL, 39), "depth 39"
  doAssert refused(good, 0, HL, 8), "a detail band at resolution 0"
  doAssert refused(good, 1, LL, 8), "LL above resolution 0"
  doAssert refused(good, -1, HL, 8), "negative resolution"
  doAssert refused(good, 2, HL, 8), "a band without a step"
  doAssert refused(good, high(int), HL, 8), "a resolution beyond any index"
  for exponent in [-32'i16, 32, low(int16), high(int16)]:
    doAssert refused(
      makeStyle(quantExpounded, 0, [Step(exponent: exponent)], 0), 0, LL, 8
    )
  doAssert refused(makeStyle(quantExpounded, 8, [Step(exponent: 31)], 0), 0, LL, 8),
    "38 planes"
  doAssert feature == j2fUnspecified, "Nothing is named without a refusal"

block unsupported_quantiser:
  var
    quant = BandQuant(planes: 5)
    feature = j2fUnspecified
  let style = Style(quant: Quantisation(kind: quantPart2, kindId: 3))
  doAssert initBandQuant(style, 0, LL, 8, quant, feature) == j2UnsupportedFeature
  doAssert feature == j2fPart2AnnexA
  doAssert QuantUnsupportedFeatures == {j2fPart2AnnexA}
  doAssert quant == BandQuant(planes: 5)

block refused_blocks:
  const Far = high(int64)
  let
    quant = BandQuant(reversible: true, planes: 8)
    coeff = makeCoeff(2, 2, [1, 2, 3, 4], [8])
    bounds = coeff.whole
    place = BandPlace(window: bounds, offset: 1, stride: 3)
  var plane = newSeq[int64](6) # Exactly enough: 1 + 3 + 2.
  proc refused(coeff: Coeff, bounds: Rect, quant: BandQuant, place: BandPlace): bool =
    result = restore(coeff, bounds, quant, place, plane) == j2InvalidRequest
    doAssert plane == newSeq[int64](6), "Written on failure"

  # The kind of plane, and the planes of the band.
  doAssert refused(coeff, bounds, BandQuant(planes: 8, step: 1.0), place)
  doAssert refused(coeff, bounds, BandQuant(reversible: true, planes: -1), place)
  doAssert refused(coeff, bounds, BandQuant(reversible: true, planes: 38), place)
  var reals = newSeq[float64](6)
  doAssert restore(coeff, bounds, quant, place, reals) == j2InvalidRequest

  # Bounds that are not those of the block.
  for wrong in [
    rect(0, 0, 3, 2),
    rect(0, 0, 2, 3),
    rect(-1, 0, 1, 2),
    rect(0, -1, 2, 1),
    rect(5, 0, low(int64), 2),
    rect(0, 5, 2, low(int64)),
  ]:
    doAssert refused(coeff, wrong, quant, place), $wrong
  # Arrays shorter than the block.
  for array in 0 .. 2:
    var short = coeff
    case array
    of 0:
      short.magnitude.setLen(3)
    of 1:
      short.negative.setLen(3)
    else:
      short.known.setLen(3)
    doAssert refused(short, bounds, quant, place), $array
  let huge = Coeff(width: high(int), height: high(int))
  doAssert refused(huge, rect(0, 0, Far, Far), quant, place)

  # A window that does not fit in the plane.
  for wrong in [
    BandPlace(window: bounds, offset: -1, stride: 3),
    BandPlace(window: bounds, offset: 2, stride: 3),
    BandPlace(window: bounds, offset: 7, stride: 3),
    BandPlace(window: bounds, offset: Far, stride: 3),
    BandPlace(window: bounds, offset: 1, stride: 4),
    BandPlace(window: bounds, offset: 1, stride: 1),
    BandPlace(window: bounds, offset: 1, stride: 0),
    BandPlace(window: bounds, offset: 1, stride: low(int64)),
    BandPlace(window: rect(0, 0, 6, 1), offset: 1, stride: 6),
    BandPlace(window: rect(0, 0, 2, Far), offset: 1, stride: Far),
    BandPlace(window: rect(0, 0, Far, 1), offset: Far, stride: Far),
    BandPlace(window: rect(-1, 0, 1, 2), offset: 1, stride: 3),
    BandPlace(window: rect(0, -1, 2, 1), offset: 1, stride: 3),
    BandPlace(window: rect(low(int64), 0, Far, 2), offset: 1, stride: 3),
  ]:
    doAssert refused(coeff, bounds, quant, wrong), $wrong
  doAssert restore(coeff, bounds, quant, place, plane) == j2Ok
  doAssert plane == @[0'i64, 1, 2, 0, 3, 4]
  # A window that ends before it starts is empty, however far before: nothing is written.
  for empty in [rect(0, 0, low(int64), 2), rect(0, 0, 2, low(int64))]:
    let far = BandPlace(window: empty, offset: 1, stride: 3)
    doAssert restore(coeff, rect(5, 5, 7, 7), quant, far, plane) == j2Ok
    doAssert plane == @[0'i64, 1, 2, 0, 3, 4], $empty
