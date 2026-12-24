## The reference pictures in tests/fixtures, as manifest.txt lists them: small JPEG 2000 files and
## the samples OpenJPEG decodes from them, with a comparison of decoded samples against those.
## Samples are interleaved rows; a 16-bit sample is two bytes, the low one first.

import std/[os, strformat, strutils]

const
  Folder = currentSourcePath().parentDir / "fixtures"
  # Our tolerance against OpenJPEG for lossy pictures of 8 bits, per channel.
  LossyLargest = 2
  LossyMse = 0.30

type
  Kind* = enum
    ## exact or lossy, the comparison the manifest asks for.
    kExact = "exact"
    kLossy = "lossy"

  Reference* = object ## One line of the manifest.
    file*: string ## the JPEG 2000 file, in the fixtures folder
    samples*: string ## the file with its decoded samples
    width*, height*, channels*: int
    bits*: int ## stored a sample: 8 or 16
    reduction*: int ## resolution levels left out
    kind*: Kind

  Difference* = object ## How far one channel is from its reference.
    largest*: int ## the largest absolute difference of a sample
    x*, y*: int ## where `largest` first occurs; 0, 0 when the channel is equal
    mse*: float ## mean squared error

  Comparison* = object ## Differences per channel, or why nothing was compared.
    problem*: string ## why nothing was compared; empty otherwise
    channels*: seq[Difference] ## empty when there is a `problem`
    channel*: int ## the first channel with the largest difference of all

  Verdict* = object ## Whether samples are close enough to the reference.
    same*: bool
    why*: string ## the picture and what differs; empty when `same`

iterator references*(): Reference =
  ## Every line of the manifest, in its order.
  for line in lines(Folder / "manifest.txt"):
    if not line.startsWith('#'):
      let f = line.splitWhitespace
      yield Reference(
        file: f[0],
        samples: f[1],
        width: parseInt(f[2]),
        height: parseInt(f[3]),
        channels: parseInt(f[4]),
        bits: parseInt(f[5]),
        reduction: parseInt(f[6]),
        kind: parseEnum[Kind](f[7]),
      )

proc reference*(file: string, reduction: int): Reference =
  ## The line for `file` read at `reduction`. Raises `KeyError` when there is none.
  var found = false
  for r in references():
    if r.file == file and r.reduction == reduction:
      result = r
      found = true
      break
  if not found:
    raise newException(KeyError, &"no reference for {file} at reduction {reduction}")

proc bytesOf(name: string): seq[byte] =
  let text = readFile(Folder / name)
  result = @(text.toOpenArrayByte(0, text.high))

proc fileBytes*(r: Reference): seq[byte] =
  ## The bytes of the JPEG 2000 file.
  bytesOf(r.file)

proc sampleBytes*(r: Reference): seq[byte] =
  ## The bytes of the decoded samples.
  bytesOf(r.samples)

proc sample(data: openArray[byte], i, bits: int): int =
  if bits == 16:
    data[2 * i].int or (data[2 * i + 1].int shl 8)
  else:
    data[i].int

proc differences(got, want: openArray[byte], r: Reference): seq[Difference] =
  ## One `Difference` a channel; `got` and `want` both hold the whole picture.
  result = newSeq[Difference](r.channels)
  var i = 0
  for y in 0 ..< r.height:
    for x in 0 ..< r.width:
      for c in 0 ..< r.channels:
        let d = abs(got.sample(i, r.bits) - want.sample(i, r.bits))
        if d > result[c].largest:
          result[c].largest = d
          result[c].x = x
          result[c].y = y
        result[c].mse += float(d * d)
        inc i
  for channel in result.mitems:
    channel.mse /= float(r.width * r.height)

proc compare*(got: openArray[byte], r: Reference): Comparison =
  ## Compares the bytes of a decoded picture with `r`'s samples, sample by sample. A `got` of
  ## the wrong length is told in `problem`.
  let size = r.width * r.height * r.channels * (r.bits div 8)
  if got.len != size:
    result = Comparison(problem: &"{got.len} bytes where {size} are expected")
  else:
    result = Comparison(channels: differences(got, r.sampleBytes, r))
    for c in 1 ..< result.channels.len:
      if result.channels[c].largest > result.channels[result.channel].largest:
        result.channel = c

proc sameSamples*(got: openArray[byte], r: Reference): Verdict =
  ## Whether `got` is close enough to `r`'s samples: equal for an exact reference; for a lossy
  ## one, in every channel a largest difference of at most 2 and a mean squared error of at
  ## most 0.30. `why` names the first channel that is not.
  let
    comparison = compare(got, r)
    name = &"{r.file} (reduction {r.reduction}, {r.kind})"
  if comparison.problem.len > 0:
    result = Verdict(why: &"{name}: {comparison.problem}")
  else:
    result = Verdict(same: true)
    for c, d in comparison.channels:
      let close =
        case r.kind
        of kExact:
          d.largest == 0
        of kLossy:
          d.largest <= LossyLargest and d.mse <= LossyMse
      if not close:
        result = Verdict(
          why:
            &"{name}: channel {c}: largest difference {d.largest} at x {d.x}, y {d.y}, " &
            &"mean squared error {d.mse:.4f}"
        )
        break
