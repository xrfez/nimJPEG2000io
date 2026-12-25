## Checks default options, decoding limits, feature names, and status and result messages.
## `limitsInOneCall` was seen to fail with the refusal of a negative limit taken out of
## `limitsInForce`, and with one limit left out of it or given another's default.
## `defaultPages` was seen to fail with `DefaultMaxBytes` at 512 MiB, at its grey page.

import std/[assertions, enumutils]
import nimJPEG2000io
import nimJPEG2000io/types
import decoding

type Holder = object ## Options as a field of a program's own type.
  opts: J2kOptions

proc inForce(opts: J2kOptions): array[5, int64] =
  var limits: J2kLimits
  doAssert limitsInForce(opts, limits) == j2Ok
  [
    limits.maxWidth, limits.maxHeight, limits.maxSamples, limits.maxBytes,
    limits.maxWork,
  ]

proc untouched(): J2kOptions =
  ## Options that are only the implicit result.
  discard

proc statusMessages() =
  const messages: array[J2kStatus, string] = [
    "The operation succeeded.", "This is not a JPEG 2000 image.",
    "The file's wrapper is damaged.", "The image header is damaged.",
    "An encoded part of the image is damaged.", "The file is cut short.",
    "The image data is damaged.",
    "The image uses a feature this decoder does not support.",
    "The requested image settings are invalid.", "The image exceeds a decoding limit.",
    "The output buffer is too small.", "The image data could not be read.",
    "The operation was stopped.",
  ]
  for status in J2kStatus:
    doAssert describe(status) == messages[status],
      "Each status has its own plain sentence: " & $status

proc optionsDefaults() =
  let opts = J2kOptions()
  doAssert opts.region == J2kRect(), "The default region asks for the whole picture"
  doAssert opts.reduce == 0 and opts.stop == nil
  doAssert limitInForce(12, DefaultMaxSamples) == 12
  doAssert limitInForce(-1, DefaultMaxBytes) < 0,
    "A negative limit is an invalid request"

func page(components: int): seq[byte] =
  ## The headers of a picture of 4960 by 7016, an A4 page at 600 dpi, in one tile: the settings
  ## of T.800 J.10, a tile-part without packets, and EOC.
  var data =
    "\xFF\x4F\xFF\x51" & be(38 + 3 * components, 2) & be(0, 2) & be(4960, 4) &
    be(7016, 4) & be(0, 8) & be(4960, 4) & be(7016, 4) & be(0, 8) & be(components, 2)
  for i in 0 ..< components:
    data.add Grey8
  data.add Quant & Coding & "\xFF\x90\x00\x0A\x00\x00" & be(14, 4) &
    "\x00\x01\xFF\x93\xFF\xD9"
  data.toBytes

proc defaultPages() =
  ## Without options a grey page fits and the same page in colour does not, by its samples and
  ## also by its memory.
  let grey = peekJ2k(page(1))
  doAssert grey.status == j2Ok, "a grey page: " & grey.describe
  doAssert peekJ2k(page(3)).status == j2LimitReached, "a page in colour"
  let anySamples = J2kOptions(maxSamples: high(int64))
  doAssert peekJ2k(page(3), anySamples).status == j2LimitReached,
    "the memory of a page in colour"

proc limitsHoweverMade() =
  var bare: J2kOptions
  let constructed = J2kOptions()
  let byDefault = default(J2kOptions)
  var many: array[1, J2kOptions]
  let expected =
    [4294967295'i64, 4294967295'i64, 67108864'i64, 1073741824'i64, 4294967296'i64]
  for opts in [
    bare,
    constructed,
    byDefault,
    many[0],
    newSeq[J2kOptions](1)[0],
    untouched(),
    Holder().opts,
  ]:
    doAssert opts.maxWidth == bare.maxWidth and opts.maxHeight == bare.maxHeight and
      opts.maxSamples == bare.maxSamples and opts.maxBytes == bare.maxBytes and
      opts.maxWork == bare.maxWork,
      "Limits are stored the same however the options are made"
    doAssert inForce(opts) == expected,
      "All forms of default options give the documented limits"

proc limitsInOneCall() =
  let own =
    J2kOptions(maxWidth: 1, maxHeight: 2, maxSamples: 3, maxBytes: 4, maxWork: 5)
  doAssert inForce(own) == [1'i64, 2, 3, 4, 5]
  for i in 0 ..< 5:
    var opts = own
    let field = [
      addr opts.maxWidth,
      addr opts.maxHeight,
      addr opts.maxSamples,
      addr opts.maxBytes,
      addr opts.maxWork,
    ][i]
    field[] = -1
    var limits = J2kLimits(maxWidth: 7)
    doAssert limitsInForce(opts, limits) == j2InvalidRequest, "negative limit " & $i
    doAssert limits == J2kLimits(maxWidth: 7), "a refusal leaves the limits alone"

proc featureNames() =
  const required = [
    "j2fUnspecified", "j2fMultipleTiles", "j2fMultipleTileParts", "j2fSampleDepth",
    "j2fSubsampling", "j2fMultipleLayers", "j2fRlcp", "j2fRpcl", "j2fPcrl", "j2fCprl",
    "j2fPoc", "j2fBypass", "j2fTermAll", "j2fCoc", "j2fRgn", "j2fPpm", "j2fPpt",
    "j2fSop", "j2fEph", "j2fPalette", "j2fComponentMapping", "j2fChannelDefinition",
    "j2fOpacity", "j2fPremultipliedOpacity", "j2fBroadcast", "j2fHighThroughput",
    "j2fJpx", "j2fPart2AnnexA", "j2fPart2AnnexB", "j2fPart2AnnexC", "j2fPart2AnnexD",
    "j2fPart2AnnexE", "j2fPart2AnnexF", "j2fPart2AnnexG", "j2fPart2AnnexH",
    "j2fPart2AnnexI", "j2fPart2AnnexJ", "j2fPart2AnnexK", "j2fPart2AnnexL",
    "j2fPart2AnnexP", "j2fMotionJpeg2000", "j2fJpip", "j2fPart10",
  ]
  doAssert ord(J2kFeature.high) + 1 == required.len, "A feature was added or deleted"
  var names: seq[string] = @[]
  var i = 0
  for feature in J2kFeature:
    doAssert symbolName(feature) == required[i],
      "A feature name is missing: " & required[i]
    inc i
    let name = $feature
    doAssert name.len > 0 and name notin names, "Each feature has its own name: " & name
    names.add name
    let outcome = J2kResult(status: j2UnsupportedFeature, feature: feature)
    if feature == j2fUnspecified:
      doAssert outcome.describe == describe(j2UnsupportedFeature),
        "An unspecified feature reads like the status"
    else:
      doAssert outcome.describe == "This decoder does not support " & name & "."

proc part2Subjects() =
  doAssert $j2fSampleDepth == "sample depths of more than 16 bits"
  doAssert $j2fPpt == "packed packet headers in a tile-part (PPT)"
  doAssert $j2fHighThroughput == "High-throughput JPEG 2000 (Part 15)"
  doAssert $j2fJpx == "the JPX file format"
  doAssert $j2fPart2AnnexA == "extended marker segments (JPEG 2000 Part 2, Annex A)"
  doAssert $j2fPart2AnnexB == "variable DC offsets (JPEG 2000 Part 2, Annex B)"
  doAssert $j2fPart2AnnexC == "variable scalar quantisation (JPEG 2000 Part 2, Annex C)"
  doAssert $j2fPart2AnnexD == "trellis-coded quantisation (JPEG 2000 Part 2, Annex D)"
  doAssert $j2fPart2AnnexE == "visual masking (JPEG 2000 Part 2, Annex E)"
  doAssert $j2fPart2AnnexF == "custom wavelet decompositions (JPEG 2000 Part 2, Annex F)"
  doAssert $j2fPart2AnnexG ==
    "custom wavelet filters, whole-sample symmetric (JPEG 2000 Part 2, Annex G)"
  doAssert $j2fPart2AnnexH ==
    "custom wavelet filters, arbitrary (JPEG 2000 Part 2, Annex H)"
  doAssert $j2fPart2AnnexI == "single-sample overlap (JPEG 2000 Part 2, Annex I)"
  doAssert $j2fPart2AnnexJ == "multiple component transforms (JPEG 2000 Part 2, Annex J)"
  doAssert $j2fPart2AnnexK == "non-linear point transforms (JPEG 2000 Part 2, Annex K)"
  doAssert $j2fPart2AnnexL ==
    "regions of interest by scaling (JPEG 2000 Part 2, Annex L)"
  doAssert $j2fPart2AnnexP == "block coder extensions (JPEG 2000 Part 2, Annex P)"

proc resultMessages() =
  for status in J2kStatus:
    let outcome = J2kResult(status: status, feature: j2fHighThroughput)
    doAssert outcome.ok == (status == j2Ok), "Only success has an OK result"
    if status != j2UnsupportedFeature:
      doAssert outcome.describe == describe(status),
        "Only an unsupported result names a feature: " & $status
  let unnamed = J2kResult(status: j2UnsupportedFeature, feature: j2fUnspecified)
  doAssert unnamed.describe == describe(j2UnsupportedFeature),
    "j2fUnspecified reads like describe(status)"
  let other = J2kResult(status: j2CutData, feature: j2fUnspecified)
  doAssert other.describe == describe(j2CutData)

proc main*() =
  statusMessages()
  optionsDefaults()
  limitsHoweverMade()
  limitsInOneCall()
  defaultPages()
  featureNames()
  part2Subjects()
  resultMessages()

when isMainModule:
  main()
