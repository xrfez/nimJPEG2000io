## The reference pictures in tests/fixtures, as manifest.txt lists them: small JPEG 2000 files and
## the samples OpenJPEG decodes from them or, where the manifest says so, that the tool computes,
## with a comparison of decoded samples against those.
## A sample is stored in 1 or 2 bytes, as the manifest says for the picture, the low byte first;
## a signed one is two's complement in that width. Samples are interleaved rows. When a channel
## of a picture is not spaced 1x1, its channels follow one another instead, each in rows of its
## own size. The samples of a picture with a palette or a component mapping are those of its
## channels, in channel order; what a channel means does not move or change them.

import std/[math, os, sequtils, strformat, strutils]

const
  Folder = currentSourcePath().parentDir / "fixtures"
  # Our tolerance against OpenJPEG for lossy pictures, per channel, for this library's decoder
  # (midpoint, float64, a half to the even number, as OpenJPEG). From 8 bits up it does not grow
  # with the depth, as that decoder's rounding does not in these files: it is never more than 2
  # off, with a mean squared error of at most 0.233. A wider limit would hide a decoder that
  # drops the lowest bit-planes. In the four pictures of step 1 without a wavelet level
  # (grey97level0, grey97size1x1, grey97size1x9 and grey97size17x1) it equals OpenJPEG's; any
  # other rounding of a half is refused by at least one of them, as measured with the stand-in.
  LossyLargest = 2
  LossyMse = 0.30
  # Below 8 bits that decoder rounds some samples to the unit beside OpenJPEG's, with a mean
  # squared error below 0.07; without the lowest bit-plane it is 0.26 or more.
  # All of this was measured with a stand-in for this library's decoder; it is to be measured
  # again with the decoder itself when it reads these files.
  LowDepthLargest = 1
  LowDepthMse = 0.10

type
  Kind* = enum
    ## exact or lossy, the comparison the manifest asks for.
    kExact = "exact"
    kLossy = "lossy"

  ChannelInfo* = object ## What the samples of one channel are.
    depth*: int ## bits that count, from 1 to `bits` of the picture
    signed*: bool
    dx*, dy*: int ## spacing on the picture's grid

  MeaningKind* = enum
    ## What a channel is for (T.800 Table I.16), as the manifest writes it.
    mColour = "c"
    mOpacity = "o"
    mPremultiplied = "p"
    mUnspecified = "u"

  Meaning* = object ## What one channel means.
    kind*: MeaningKind
    association*: int ## as T.800 Table I.17: 0 the whole picture, 65535 none

  Reference* = object ## One line of the manifest.
    file*: string ## the JPEG 2000 file, in the fixtures folder
    samples*: string ## the file with its decoded samples
    width*, height*, channels*: int
    bits*: int ## stored a sample: 8 or 16
    layout*: seq[ChannelInfo] ## one a channel
    reduction*: int ## resolution levels left out
    kind*: Kind
    meaning*: seq[Meaning] ## one a channel; empty when the line does not say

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

proc channel(text: string): ChannelInfo =
  ## One channel of the manifest's last field, as `s12@2x1`.
  let
    parts = text[1 .. ^1].split('@')
    spacing = parts[1].split('x')
  result = ChannelInfo(
    depth: parseInt(parts[0]),
    signed: text[0] == 's',
    dx: parseInt(spacing[0]),
    dy: parseInt(spacing[1]),
  )

proc meaning(text: string): Meaning =
  ## One channel of the manifest's field of meanings, as `o0`.
  Meaning(
    kind: parseEnum[MeaningKind](text[0 .. 0]), association: parseInt(text[1 .. ^1])
  )

iterator references*(): Reference =
  ## Every line of the manifest, in its order.
  for line in lines(Folder / "manifest.txt"):
    if not line.startsWith('#'):
      let
        f = line.splitWhitespace
        channels = parseInt(f[4])
        bits = parseInt(f[5])
        layout =
          if f.len > 8:
            f[8].split(':').mapIt(channel(it))
          else:
            newSeqWith(channels, ChannelInfo(depth: bits, dx: 1, dy: 1))
        meanings =
          if f.len > 9:
            f[9].split(':').mapIt(meaning(it))
          else:
            @[]
      yield Reference(
        file: f[0],
        samples: f[1],
        width: parseInt(f[2]),
        height: parseInt(f[3]),
        channels: channels,
        bits: bits,
        layout: layout,
        reduction: parseInt(f[6]),
        kind: parseEnum[Kind](f[7]),
        meaning: meanings,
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

proc channelSize*(r: Reference, c: int): tuple[width, height: int] =
  ## How many samples channel `c` has across and down.
  (ceilDiv(r.width, r.layout[c].dx), ceilDiv(r.height, r.layout[c].dy))

proc byteLen*(r: Reference): int =
  ## The length of the picture's samples in bytes.
  for c in 0 ..< r.channels:
    let size = r.channelSize(c)
    result += size.width * size.height * (r.bits div 8)

proc sample(data: openArray[byte], i, bits: int, signed: bool): int =
  if bits == 16:
    let v = data[2 * i].uint16 or (data[2 * i + 1].uint16 shl 8)
    result =
      if signed:
        int(cast[int16](v))
      else:
        int(v)
  else:
    result =
      if signed:
        int(cast[int8](data[i]))
      else:
        int(data[i])

proc planes*(data: openArray[byte], r: Reference): seq[seq[int]] =
  ## The samples of each channel in rows of its own, from the `r.byteLen` bytes of a picture.
  let interleaved = r.layout.allIt(it.dx == 1 and it.dy == 1)
  var start = 0 # the channel's first sample, when the channels follow one another
  for c in 0 ..< r.channels:
    let size = r.channelSize(c)
    var plane = newSeq[int](size.width * size.height)
    for i in 0 ..< plane.len:
      let at =
        if interleaved:
          i * r.channels + c
        else:
          start + i
      plane[i] = data.sample(at, r.bits, r.layout[c].signed)
    start += plane.len
    result.add plane

proc difference(got, want: seq[int], width: int): Difference =
  ## How far the rows of one channel, `width` samples each, are from the reference's.
  result = Difference()
  for i in 0 ..< want.len:
    let d = abs(got[i] - want[i])
    if d > result.largest:
      result.largest = d
      result.x = i mod width
      result.y = i div width
    result.mse += float(d * d)
  result.mse /= float(want.len)

proc compare*(got: openArray[byte], r: Reference): Comparison =
  ## Compares the bytes of a decoded picture with `r`'s samples, sample by sample. A `got` of
  ## the wrong length is told in `problem`.
  if got.len != r.byteLen:
    result = Comparison(problem: &"{got.len} bytes where {r.byteLen} are expected")
  else:
    let
      mine = planes(got, r)
      theirs = planes(r.sampleBytes, r)
    result = Comparison()
    for c in 0 ..< r.channels:
      result.channels.add difference(mine[c], theirs[c], r.channelSize(c).width)
      if result.channels[c].largest > result.channels[result.channel].largest:
        result.channel = c

proc closeEnough(d: Difference, kind: Kind, depth: int): bool =
  ## Whether a channel of `depth` bits is as near its reference as `kind` asks.
  case kind
  of kExact:
    d.largest == 0
  of kLossy:
    if depth < 8:
      d.largest <= LowDepthLargest and d.mse <= LowDepthMse
    else:
      d.largest <= LossyLargest and d.mse <= LossyMse

proc sameSamples*(got: openArray[byte], r: Reference): Verdict =
  ## Whether `got` is close enough to `r`'s samples: equal for an exact reference; for a lossy
  ## one, in every channel a largest difference of at most 2 and a mean squared error of at most
  ## 0.30, or 1 and 0.10 when the channel's depth is below 8 bits. `why` names the first channel
  ## that is not.
  let
    comparison = compare(got, r)
    name = &"{r.file} (reduction {r.reduction}, {r.kind})"
  if comparison.problem.len > 0:
    result = Verdict(why: &"{name}: {comparison.problem}")
  else:
    result = Verdict(same: true)
    for c, d in comparison.channels:
      if not d.closeEnough(r.kind, r.layout[c].depth):
        result = Verdict(
          why:
            &"{name}: channel {c}: largest difference {d.largest} at x {d.x}, y {d.y}, " &
            &"mean squared error {d.mse:.4f}"
        )
        break
