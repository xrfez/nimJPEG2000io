## Turns the decoded coefficients of a code-block into samples of its band (T.800 Annex E): signed
## integers for the reversible wavelet, multiples of the band's step for the irreversible one.
## A call that fails leaves its arguments unchanged, except `feature` on a refusal.

import ./[coding, grid, segments, tables, types]

const
  QuantUnsupportedFeatures* = {j2fPart2AnnexA}
    ## The features this module refuses: quantisation styles beyond T.800 Table A.28.
  MaxPrecision = 38 # T.800 Table A.11.
  MaxExponent = 31 # Five bits (T.800 Table A.30). E-5 takes up to 31 levels off it.
  GainBits: array[SubBand, int] = [LL: 0, HL: 1, LH: 1, HH: 2] # T.800 Table E.1.

  # 1.5 * 2^52. Its bits plus an integer below 2^51, of either sign, are the bits of the float64
  # that is this number plus the integer.
  FloatBias = 6755399441055744.0
  FloatBiasBits = cast[int64](FloatBias)

type
  BandQuant* = object ## What turns the coefficients of one band into samples.
    reversible*: bool ## The samples are int64. If false, they are float64.
    planes*: int ## Mb, as `initBlock` takes it, 0 to `MaxPlanes` (T.800 E-2).
    step*: float64 ## The step size (T.800 E-3), 1 for a reversible band.

  BandPlace* = object ## Where the samples of a band lie in a plane.
    window*: Rect ## The part of the band the plane holds, in the band's coordinates.
    offset*: int64 ## Index of the window's top left sample.
    stride*: int64 ## Samples from one row to the next, at least the window's width.

func stepSize(step: Step, rangeBits: int): float64 =
  # T.800 E-3. Doubling and halving are exact, which a library's `pow` does not promise.
  let exponent = rangeBits - step.exponent
  result = 1.0 + float64(step.mantissa) / 2048.0
  for _ in 1 .. abs(exponent):
    result *= (if exponent > 0: 2.0 else: 0.5)

proc initBandQuant*(
    style: Style,
    r: int,
    band: SubBand,
    precision: int64,
    quant: var BandQuant,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Works out how to restore one band of resolution `r`. Once a band is enough, for all its
  ## blocks. `style` comes from `resolve`, `precision` is the component's. A quantiser of Part 2
  ## returns `j2UnsupportedFeature` with its name in `feature`.
  # LL first, then HL, LH and HH of each resolution (T.800 F.3.1).
  let index =
    if r in 1 .. MaxDecompositionLevels:
      3 * (r - 1) + ord(band)
    else:
      0
  if style.quant.kind == quantPart2:
    # T.801 Annex A extends the marker segment. Which style a number means is not in T.800.
    feature = j2fPart2AnnexA
    result = j2UnsupportedFeature
  elif precision notin 1'i64 .. int64(MaxPrecision) or
      r notin 0 .. MaxDecompositionLevels or (r == 0) != (band == LL) or
      index >= style.quant.count:
    result = j2InvalidRequest
  else:
    let step = style.quant.steps[index]
    let planes = style.quant.bitPlanes(index)
    if step.exponent notin -MaxExponent .. MaxExponent or planes > MaxPlanes:
      result = j2InvalidRequest
    else:
      let reversible = style.quant.kind == quantNone
      quant = BandQuant(
        reversible: reversible,
        planes: planes,
        step:
          if reversible:
            1.0
          else:
            stepSize(step, int(precision) + GainBits[band]),
      )
      result = j2Ok

func describes(bounds: Rect, coeff: Coeff): bool =
  ## True if `bounds` has the size of the block, and the arrays hold that many coefficients.
  let entries = min([coeff.magnitude.len, coeff.negative.len, coeff.known.len])
  # The order keeps the differences from overflowing.
  bounds.x0 >= 0 and bounds.y0 >= 0 and bounds.x1 >= bounds.x0 and bounds.y1 >= bounds.y0 and
    bounds.x1 - bounds.x0 == coeff.width and bounds.y1 - bounds.y0 == coeff.height and
    (coeff.height == 0 or coeff.width <= entries div coeff.height)

func fits(place: BandPlace, len: int): bool =
  ## True if every sample of the window has an index of its own below `len`.
  let window = place.window
  if window.x1 <= window.x0 or window.y1 <= window.y0:
    result = true
  elif window.x0 < 0 or window.y0 < 0 or place.offset < 0 or place.offset > len:
    result = false
  else:
    let
      width = window.x1 - window.x0
      room = len - place.offset - width # After the first row.
    result =
      room >= 0 and place.stride >= width and
      window.y1 - window.y0 - 1 <= room div place.stride

func alike[K](known: openArray[K]): bool =
  ## True if all entries are equal. Without an early exit, so that it vectorises.
  var differing = K(0)
  for entry in known:
    differing = differing or (entry xor known[0])
  differing == 0

template lastPlane(planes, known: int): int64 =
  ## The weight of the lowest decoded plane, 2^(Mb - Nb).
  1'i64 shl max(planes - known, 0)

template signed(magnitude: int64, negative: bool, added: int64): int64 =
  ## `magnitude + added` with its sign. Zero stays zero.
  let size =
    if magnitude == 0:
      0'i64
    else:
      magnitude +% added
  # All ones for a negative one, which turns the next line into a negation. Widened by way of
  # a signed int32, because GCC does not vectorise a bool widened to 64 bits.
  let sign = int64(-int32(negative))
  (size xor sign) -% sign

template toFloat(value: int64): float64 =
  ## The same as `float64(value)` below 2^51. AVX2 has no instruction for that conversion.
  cast[float64](value +% FloatBiasBits) - FloatBias

template sample(
    T: typedesc, magnitude: int64, negative: bool, unit: int64, halfStep: float64
): untyped =
  ## The middle of the interval the decoded planes leave open, r = 1/2 in T.800 E-6 and E-8.
  ##
  ## OpenJPEG does the same: its block decoder carries one bit below plane 0 and sets the bit
  ## under the lowest decoded plane. It drops the extra bit for the reversible wavelet, so that
  ## a fully decoded coefficient is exact (E-7), and otherwise multiplies by half the step.
  ## What differs is that it computes in float32, and applies the gain of the band in the
  ## wavelet. Both leave errors far below one grey level. The limits of the comparison in
  ## tests/refpics.nim are provisional and judge this library's decoder, not any other.
  when T is int64:
    signed(magnitude, negative, unit shr 1)
  else:
    # Twice the value is an integer, also when the unit is 1.
    toFloat(signed(magnitude shl 1, negative, unit)) * halfStep

proc restoreRow[K: SomeUnsignedInt, T: int64 | float64](
    magnitude: openArray[int64],
    negative: openArray[bool],
    known: openArray[K],
    planes: int,
    halfStep: float64,
    line: var openArray[T],
) =
  ## The four arrays have the same length, at least 1.
  # The first loop vectorises for AVX2, the second does not. Nanoseconds a sample of a 64 by 64
  # block, gcc 12.2, -d:danger -march=x86-64-v3: 0.57 (int64) and 0.69 (float64) where the
  # planes are alike, 1.79 and 2.14 to 2.27 where they differ.
  let same = alike(known)
  {.push boundChecks: off, overflowChecks: off.}
  if same:
    let unit = lastPlane(planes, int(known[0]))
    for i in 0 ..< line.len:
      line[i] = sample(T, magnitude[i], negative[i], unit, halfStep)
  else:
    for i in 0 ..< line.len:
      let unit = lastPlane(planes, int(known[i]))
      line[i] = sample(T, magnitude[i], negative[i], unit, halfStep)
  {.pop.}

proc restore*[T: int64 | float64](
    coeff: Coeff,
    bounds: Rect,
    quant: BandQuant,
    place: BandPlace,
    plane: var openArray[T],
): J2kStatus {.raises: [].} =
  ## Writes the samples of one block that lie in the window of its band, and no others.
  ## `bounds` is the block's rectangle in the band's coordinates, and `coeff` was decoded with
  ## `quant.planes` planes. A reversible band takes an int64 plane, any other a float64 plane.
  ## Magnitudes must lie below 2^`quant.planes`. The block decoder has to guarantee that.
  ## It is not checked: a larger one gives a wrong sample, which can be NaN in a float64 plane.
  ## Charges nothing: the caller charges the block's area once, together with its decode.
  ## Returns `j2InvalidRequest` when the block or the window does not fit its arrays.
  if quant.reversible != (T is int64) or quant.planes notin 0 .. MaxPlanes or
      not bounds.describes(coeff) or not place.fits(plane.len):
    result = j2InvalidRequest
  else:
    let
      window = place.window
      x0 = max(bounds.x0, window.x0)
      x1 = min(bounds.x1, window.x1)
    # An empty window can end anywhere, so the difference is safe only after this check.
    if x1 > x0:
      for y in max(bounds.y0, window.y0) ..< min(bounds.y1, window.y1):
        let
          source = int((y - bounds.y0) * coeff.width + x0 - bounds.x0)
          target = int(place.offset + (y - window.y0) * place.stride + x0 - window.x0)
          last = int(x1 - x0) - 1
        restoreRow(
          coeff.magnitude.toOpenArray(source, source + last),
          coeff.negative.toOpenArray(source, source + last),
          coeff.known.toOpenArray(source, source + last),
          quant.planes,
          quant.step / 2,
          plane.toOpenArray(target, target + last),
        )
    result = j2Ok
