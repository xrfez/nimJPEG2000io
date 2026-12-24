## The original status messages fail the sentence checks. Without the new records
## the options and result tests fail to compile. Naming the feature unconditionally
## fails the result check for statuses other than j2UnsupportedFeature.

import std/[assertions, strutils]
import nimJPEG2000io/types

proc main*() =
  block statusMessages:
    const messages: array[J2kStatus, string] = [
      "The operation succeeded.", "This is not a JPEG 2000 image.",
      "The file's wrapper is damaged.", "The image header is damaged.",
      "An encoded part of the image is damaged.", "The file is cut short.",
      "The image data is damaged.",
      "The image uses a feature this decoder does not support.",
      "The requested image settings are invalid.",
      "The image exceeds a decoding limit.", "The output buffer is too small.",
      "The image data could not be read.", "The operation was stopped.",
    ]
    for status in J2kStatus:
      doAssert describe(status) == messages[status],
        "Each status has its own plain sentence: " & $status

  block optionsDefaults:
    let opts = J2kOptions()
    doAssert opts.region == J2kRect(), "The default region asks for the whole picture"
    doAssert opts.reduce == 0 and opts.stop == nil
    doAssert opts.maxWidth == 4_294_967_295'i64
    doAssert opts.maxHeight == 4_294_967_295'i64
    doAssert opts.maxSamples == 67_108_864'i64
    doAssert opts.maxBytes == 536_870_912'i64
    doAssert opts.maxWork == 4_294_967_296'i64

  block featureMessages:
    var names: seq[string] = @[]
    for feature in J2kFeature:
      let name = $feature
      doAssert name.len > 0 and name notin names,
        "Each feature has its own name: " & name
      names.add name
      let outcome = J2kResult(status: j2UnsupportedFeature, feature: feature)
      doAssert outcome.describe == "This decoder does not support " & name & "."
    doAssert $j2fPpt == "packed packet headers in a tile-part (PPT)"
    doAssert $j2fHighThroughput == "High-throughput JPEG 2000 (Part 15)"
    doAssert $j2fJpx == "the JPX file format"
    doAssert $j2fPart2AnnexP == "JPEG 2000 Part 2 Annex P"

  block resultMessages:
    for status in J2kStatus:
      let outcome = J2kResult(status: status, feature: j2fHighThroughput)
      doAssert outcome.ok == (status == j2Ok), "Only success has an OK result"
      if status != j2UnsupportedFeature:
        doAssert outcome.describe == describe(status),
          "Only an unsupported result names a feature: " & $status

when isMainModule:
  main()
