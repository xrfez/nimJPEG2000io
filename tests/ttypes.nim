## The original status messages fail the sentence checks. Without the new records
## the options and result tests fail to compile. Naming the feature unconditionally
## fails the result check for statuses other than j2UnsupportedFeature.
## A var options value and an array element skip field defaults, so their limits
## were 0 while J2kOptions() held the documented numbers.
## describe(result) named j2fUnspecified instead of reading like describe(status).
## Part 2 features were named only "Annex X", so the subject list failed.
## Dropping a name from the written feature list is what this file notices.

import std/[assertions, enumutils]
import nimJPEG2000io/types

proc inForce(opts: J2kOptions): array[5, int64] =
  [
    limitInForce(opts.maxWidth, DefaultMaxWidth),
    limitInForce(opts.maxHeight, DefaultMaxHeight),
    limitInForce(opts.maxSamples, DefaultMaxSamples),
    limitInForce(opts.maxBytes, DefaultMaxBytes),
    limitInForce(opts.maxWork, DefaultMaxWork),
  ]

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
  doAssert inForce(opts) == [
    DefaultMaxWidth, DefaultMaxHeight, DefaultMaxSamples, DefaultMaxBytes,
    DefaultMaxWork,
  ], "Zero means the default limit"
  doAssert limitInForce(0, DefaultMaxWidth) == DefaultMaxWidth
  doAssert limitInForce(12, DefaultMaxSamples) == 12
  doAssert limitInForce(-1, DefaultMaxBytes) < 0,
    "A negative limit is an invalid request"

proc limitsHoweverMade() =
  var bare: J2kOptions
  let constructed = J2kOptions()
  let byDefault = default(J2kOptions)
  var many: array[1, J2kOptions]
  let expected = [
    DefaultMaxWidth, DefaultMaxHeight, DefaultMaxSamples, DefaultMaxBytes,
    DefaultMaxWork,
  ]
  for opts in [bare, constructed, byDefault, many[0]]:
    doAssert opts.maxWidth == bare.maxWidth and opts.maxHeight == bare.maxHeight and
      opts.maxSamples == bare.maxSamples and opts.maxBytes == bare.maxBytes and
      opts.maxWork == bare.maxWork,
      "Limits are stored the same however the options are made"
    doAssert inForce(opts) == expected,
      "var, J2kOptions(), default and an array element give the same limits"

proc featureNames() =
  const required = [
    "j2fUnspecified", "j2fMultipleTiles", "j2fMultipleTileParts", "j2fComponentCount",
    "j2fSampleDepth", "j2fSignedSamples", "j2fMixedDepths", "j2fSubsampling",
    "j2fTileCod", "j2fMultipleLayers", "j2fRlcp", "j2fRpcl", "j2fPcrl", "j2fCprl",
    "j2fPoc", "j2fPrecinctSizes", "j2fBypass", "j2fReset", "j2fTermAll",
    "j2fVerticallyCausal", "j2fPredictableTermination", "j2fSegmentationSymbols",
    "j2fCoc", "j2fRgn", "j2fTileQcd", "j2fDerivedQuantization", "j2fQcc", "j2fTlm",
    "j2fPlm", "j2fPlt", "j2fPpm", "j2fPpt", "j2fSop", "j2fEph", "j2fPalette",
    "j2fComponentMapping", "j2fChannelDefinition", "j2fOpacity",
    "j2fPremultipliedOpacity", "j2fSycc", "j2fIccProfile", "j2fOtherColourSpace",
    "j2fBroadcast", "j2fHighThroughput", "j2fJpx", "j2fPart2AnnexA", "j2fPart2AnnexB",
    "j2fPart2AnnexC", "j2fPart2AnnexD", "j2fPart2AnnexE", "j2fPart2AnnexF",
    "j2fPart2AnnexG", "j2fPart2AnnexH", "j2fPart2AnnexI", "j2fPart2AnnexJ",
    "j2fPart2AnnexK", "j2fPart2AnnexL", "j2fPart2AnnexP", "j2fMotionJpeg2000",
    "j2fJpip", "j2fPart10",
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

proc outputChannels() =
  let channel = J2kOutputChannel(offset: 2, depth: 12, signed: true, bytes: 2)
  doAssert channel.bytes in [1'i64, 2'i64, 4'i64, 8'i64]
  let info = J2kInfo(outputChannels: @[channel], pixelStride: 2)
  doAssert info.outputChannels.len == 1
  doAssert info.outputChannels[0].offset == 2
  doAssert info.outputChannels[0].depth == 12
  doAssert info.outputChannels[0].signed
  doAssert info.outputChannels[0].bytes == 2

proc colourSpec() =
  let colour =
    J2kColourSpace(kind: j2cSrgb, enumCs: 16, precedence: 1'i8, approximation: 0'u8)
  doAssert colour.precedence == 1
  doAssert colour.approximation == 0

proc main*() =
  statusMessages()
  optionsDefaults()
  limitsHoweverMade()
  featureNames()
  part2Subjects()
  resultMessages()
  outputChannels()
  colourSpec()

when isMainModule:
  main()
