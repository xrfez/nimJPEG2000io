## Without the walk over a JPX file every file here is refused. Broken on purpose, one at a time,
## each seen to fail here: a fragment table, each box that a layer or a codestream may not have,
## a cross-reference to one that counts, the number and the count of the codestreams of a layer,
## the pixel formats, the compression type of each header, a missing ihdr or jp2h, the first of
## each header box, the walk past the codestream and its end, the faults there, those of a
## layer's header, a cut one and that it is told, the limit, and the dropped codestream.
## Of what the first layer and codestream say themselves: each box type that takes the place of
## jp2h's, the first of each, the colours of the group and the walk over them, the cdef that an
## opct makes void, each type of opct, and what a cut in them leaves.
## Of one colour on several channels: the rule of one holder left on for a JPX file. Of cut
## files, each removed alone: a cut creg or pxfm, the type of a cut cref, each box that is
## needed, both sorts of half a palette, a cut box and a part of a box header behind the
## codestream, and the resolution that a cref stands for.

import std/[assertions, strutils]
import nimJPEG2000io/[budget, channels, grid, jp2, jpx, types]

const
  # T.800 J.10 prints these bytes in hexadecimal and each row offset in octal.
  Example =
    "\xFF\x4F\xFF\x51\x00\x29\x00\x00\x00\x00\x00\x01\x00\x00\x00\x09" &
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x00\x00\x00\x09" &
    "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x07\x01\x01\xFF\x5C\x00" &
    "\x07\x40\x40\x48\x48\x50\xFF\x52\x00\x0C\x00\x00\x00\x01\x00\x01" &
    "\x04\x04\x00\x01\xFF\x90\x00\x0A\x00\x00\x00\x00\x00\x1E\x00\x01" &
    "\xFF\x93\xC7\xD4\x0C\x01\x8F\x0D\xC8\x75\x5D\xC0\x7C\x21\x80\x0F" &
    "\xB1\x76\xFF\xD9"
  Signature = "\x00\x00\x00\x0CjP  \x0D\x0A\x87\x0A"
  AmpleWork = 1000
  JpxBrand = 0x6A707820'u32

func be(value: uint64, width: int): string =
  result = ""
  for i in countdown(width - 1, 0):
    result.add char((value shr (i * 8)) and 0xFF)

func box(kind, content: string): string =
  be(uint64(8 + content.len), 4) & kind & content

func lastBox(kind, content: string): string =
  ## A box that runs to the end of the file.
  be(0, 4) & kind & content

func imageHeader(compression = 7): string =
  box("ihdr", be(9, 4) & be(1, 4) & be(1, 2) & "\x07" & char(compression) & "\0\0")

func enumerated(number: uint32): string =
  box("colr", "\x01\x00\x00" & be(number, 4))

func registration(streams: varargs[int]): string =
  ## A codestream registration box, each codestream at the scale and place of the layer.
  result = be(1, 2) & be(1, 2)
  for stream in streams:
    result.add be(uint64(stream), 2) & "\x01\x01\x00\x00"
  result = box("creg", result)

func formats(values: varargs[int]): string =
  ## A pixel format box.
  result = be(uint64(values.len), 2)
  for i, value in values:
    result.add be(uint64(i), 2) & be(uint64(value), 2)
  result = box("pxfm", result)

func crossReference(kind: string): string =
  box("cref", kind & box("flst", "\0\0"))

const
  FileType = box("ftyp", "jpx " & be(0, 4) & "jpx jpxb")
  Start = Signature & FileType
  Grey = enumerated(17)
  Header = box("jp2h", imageHeader() & Grey)
  Stream = box("jp2c", Example)
  OtherStream = box("jp2c", "another codestream")
  Fragments = box("ftbl", box("flst", "\0\0"))
  Label = box("lbl ", "a name")
  Definitions = box("cdef", be(1, 2) & be(0, 2) & be(0, 2) & be(1, 2))
  ColourGroup = box("cgrp", Grey)
  Palette = box("pclr", "\0\1\1\7\0")
  Mapping = box("cmap", "\0\0\1\0")
  ChromaKey = box("opct", "\2\1\0")
  FloatFormat = 0x400A # T.801 Table M.35ter.
  # Boxes that refuse the file in the header of a layer and in that of a codestream.
  NotPlain = [
    Grey,
    formats(0, FloatFormat),
    formats(FloatFormat, 0),
    imageHeader(11),
    crossReference("cgrp"),
    crossReference("colr"),
    crossReference("cdef"),
    crossReference("pclr"),
    crossReference("cmap"),
    crossReference("opct"),
    crossReference("creg"),
    crossReference("pxfm"),
    crossReference("ihdr"),
  ]
  # And those that do so in one of the two: a codestream has no colours, and a layer no palette.
  NotPlainStream =
    @NotPlain &
    @[ColourGroup, Definitions, box("opct", "\0"), box("opct", "\1"), ChromaKey]
  NotPlainLayer =
    @NotPlain &
    @[Palette, Mapping, ChromaKey, box("opct", "\3"), box("opct", "\xFF\1\0")]

proc unwrapped(data: string, wrapper: var Wrapper, work = int64(AmpleWork)): J2kStatus =
  var budget: Budget
  doAssert initBudget(0, work, 0, budget) == j2Ok
  result = unwrap(data.toOpenArrayByte(0, data.high), budget, wrapper)

func text(data: string, span: Span): string =
  data[int(span.offset) ..< int(span.offset + span.len)]

proc sound(data: string, message = ""): Wrapper =
  ## Unwraps a JPX file that must give the whole worked example.
  result = default(Wrapper)
  let got = data.unwrapped(result)
  doAssert got == j2Ok, message & " " & $got
  doAssert data.text(result.codestream) == Example, message
  doAssert not result.cut and result.form == j2wJpx and result.brand == JpxBrand
  doAssert result.header.height == 9 and result.header.compression == 7, message
  doAssert result.colour == Colour(kind: ckEnumerated, number: 17), message

proc stopped(data: string, status: J2kStatus, message = ""): Wrapper =
  result = default(Wrapper)
  let got = data.unwrapped(result)
  doAssert got == status, message & " " & $got & " instead of " & $status
  doAssert result.codestream == Span() and not result.cut,
    "no codestream beside a refusal"
  doAssert result.form == j2wJpx and result.brand == JpxBrand, message

proc refused(data: string, message = "") =
  ## A file that is refused as JPX, with jp2h read all the same (D10).
  let got = stopped(data, j2UnsupportedFeature, message)
  doAssert got.header.height == 9 and got.colour.number == 17, message

block oneCodestream:
  for list in ["jpx ", "jpx jpxb", "jpxbjpx "]:
    discard sound(Signature & box("ftyp", "jpx " & be(0, 4) & list) & Header & Stream)
  # What the file says it needs is not judged: the codestream's markers tell.
  let requirements = box("rreq", "\x01\xFF\xFF\0\0\0\0")
  discard sound(Start & requirements & Header & Stream)
  discard sound(Start & Header & lastBox("jp2c", Example))
  doAssert JpxUnsupportedFeatures == {j2fJpx}

block compatibleWithJp2:
  # The same boxes in a file that names 'jp2 ' are read as in any JP2 file (D13).
  let start = Signature & box("ftyp", "jpx " & be(0, 4) & "jpx jp2 jpxb")
  for own in NotPlainStream & NotPlainLayer:
    let data =
      start & Fragments & Header & box("jpch", own) & box("jplh", own) & Stream &
      be(3, 4) & "jplh"
    var wrapper: Wrapper
    doAssert data.unwrapped(wrapper) == j2Ok
    doAssert wrapper.form == j2wJp2 and data.text(wrapper.codestream) == Example
  let header = box("jp2h", imageHeader(11) & formats(FloatFormat) & Grey)
  var wrapper: Wrapper
  doAssert (start & header & Stream).unwrapped(wrapper) == j2Ok
  doAssert wrapper.header.compression == 11
  let shortFormats = box("jp2h", imageHeader() & box("pxfm", "\0"))
  doAssert (start & shortFormats & Stream).unwrapped(wrapper) == j2Ok, "not of JP2"
  doAssert (start & box("jp2h", Grey) & Stream).unwrapped(wrapper) == j2BadBox
  doAssert (start & Stream & Header).unwrapped(wrapper) == j2BadBox

block plainLayers:
  # Boxes of a layer or a codestream that leave the picture as jp2h describes it.
  for own in [
    "",
    Label,
    registration(0),
    Label & registration(0) & box("res ", ""),
    formats(0),
    formats(),
    box("uuid", "x"),
    crossReference("lbl "),
    crossReference("res "),
    imageHeader(),
    box("bpcc", "\7"),
  ]:
    for kind in ["jplh", "jpch"]:
      let header = box(kind, own)
      discard sound(Start & Header & header & Stream, own.escape)
      discard sound(Start & Header & Stream & header, own.escape)

block notPlain:
  for (kind, boxes) in [("jpch", NotPlainStream), ("jplh", NotPlainLayer)]:
    for own in boxes:
      for header in [box(kind, own), box(kind, Label & own & Label)]:
        refused(Start & Header & header & Stream, kind & own.escape)
        refused(Start & header & Header & Stream, "before jp2h " & kind & own.escape)
        refused(Start & Header & Stream & header, "behind " & kind & own.escape)
      # The last box may lack a length, and so may the one in it.
      let last = lastBox(kind, lastBox(own[4 .. 7], own[8 .. ^1]))
      refused(Start & Header & Stream & last, "last " & kind & own.escape)

block registrations:
  for streams in [@[1], @[0, 1], @[1, 0], @[0, 0], @[256], @[0, 1, 2]]:
    refused(Start & Header & box("jplh", registration(streams)) & Stream, $streams)
    refused(
      Start & Header & Stream & OtherStream & box("jplh", registration(streams)),
      $streams,
    )

block laterLayers:
  # Only the first header of each sort is the picture's.
  let both = Start & Header & box("jpch", "") & box("jplh", registration(0))
  for own in NotPlainStream & NotPlainLayer:
    let later = box("jpch", imageHeader(11) & own) & box("jplh", registration(1) & own)
    discard sound(both & later & Stream & OtherStream, own.escape)
    discard sound(both & Stream & later & OtherStream, own.escape)
    discard sound(both & Stream & OtherStream & later & Fragments, own.escape)
  # In whatever order the two come.
  let apart =
    Start & Header & Stream & box("jplh", "") & box("jplh", Grey) & OtherStream
  discard sound(apart & box("jpch", ""))
  refused(apart & box("jpch", Grey), "the first codestream header is the picture's")
  refused(
    Start & Header & Stream & box("jpch", "") & box("jpch", Grey) &
      box("jplh", ChromaKey),
    "the first layer is the picture's",
  )

block fragments:
  refused(Start & Header & Fragments & Stream, "before the codestream")
  refused(Start & Header & Fragments, "and no other codestream")
  refused(Start & Fragments & Header & Stream)
  discard sound(Start & Header & Stream & Fragments, "a later codestream")

block compression:
  for kind in [0, 5, 6, 8, 11, 255]:
    let got = stopped(
      Start & box("jp2h", imageHeader(kind) & Grey) & Stream, j2UnsupportedFeature
    )
    doAssert got.header.compression == uint8(kind) and got.colour.number == 17
    for header in [box("jpch", imageHeader(kind)), box("jplh", imageHeader(kind))]:
      refused(Start & Header & header & Stream, $kind)

block headerFormats:
  # Samples that are no integers, told in jp2h itself.
  for (format, plain) in [(0, true), (FloatFormat, false), (0x3008, false)]:
    let data = Start & box("jp2h", imageHeader() & Grey & formats(format)) & Stream
    if plain:
      discard sound(data)
    else:
      refused(data, $format)
  for bad in ["", "\0", "\0\1", "\0\1\0\0\0"]:
    let header = box("jp2h", imageHeader() & Grey & box("pxfm", bad))
    discard stopped(Start & header & Stream, j2BadBox)

block headerElsewhere:
  # The codestream's own ihdr will do, wherever it stands.
  let
    noImageHeader = box("jp2h", Grey & Definitions)
    own = box("jpch", Label & imageHeader())
  for data in [
    Start & noImageHeader & own & Stream,
    Start & own & noImageHeader & Stream,
    Start & noImageHeader & Stream & own,
  ]:
    doAssert data.text(sound(data).channelDefinitions) == Definitions[8 .. ^1]
  # Without one nothing says that the codestream is JPEG 2000.
  for data in [
    Start & noImageHeader & Stream,
    Start & noImageHeader & box("jpch", Label) & Stream,
    Start & noImageHeader & box("jplh", imageHeader()) & Stream,
    Start & noImageHeader & Stream & box("jpch", "") & box("jpch", imageHeader()),
  ]:
    let got = stopped(data, j2UnsupportedFeature)
    doAssert got.colour.number == 17 and got.channelDefinitions.len > 0
    doAssert got.header == ImageHeader()
  discard stopped(Start & noImageHeader, j2CutData, "no codestream either")

  refused(Start & Stream & Header, "jp2h behind the codestream")
  let none = stopped(Start & own & Stream, j2UnsupportedFeature)
  doAssert none.header.height == 9 and none.colour == Colour(), "without jp2h"
  # The first jp2h counts.
  discard sound(Start & Header & box("jp2h", imageHeader(11)) & Stream)

block faults:
  # Before the codestream they are the file's, as in a JP2 file.
  let bad = be(7, 4) & "free"
  discard stopped(Start & Header & bad & Stream, j2BadBox)
  discard stopped(Start & Header & Label, j2CutData, "no codestream")
  discard stopped(Start & box("jp2h", ""), j2BadBox)
  # Behind it they are not.
  discard sound(Start & Header & Stream & bad)
  # A cut is told: a header of the first layer or codestream may have been lost in it.
  for rest in ["\0", "\0\0\0\x09jpl", be(200, 4) & "free", "\0".repeat(7)]:
    var wrapper: Wrapper
    let data = Start & Header & Stream & rest
    doAssert data.unwrapped(wrapper) == j2Ok and wrapper.cut, rest.escape
  # What the picture's own boxes say must be sound wherever they stand.
  for own in [
    bad,
    box("creg", ""),
    box("creg", be(1, 2) & be(1, 2)),
    box("creg", be(1, 2) & be(1, 2) & be(0, 2) & "\1\1\0"),
    box("creg", be(1, 2) & be(1, 2) & be(0, 2) & "\1\1\0\0\0"),
    box("cref", "lbl"),
    box("pxfm", "\0\2\0\0\0\0"),
    box("ihdr", ""),
    be(200, 4) & "lbl ",
    lastBox("lbl ", ""),
  ]:
    for kind in ["jplh", "jpch"]:
      discard stopped(Start & Header & box(kind, own) & Stream, j2BadBox, own.escape)
      discard stopped(Start & Header & Stream & box(kind, own), j2BadBox, own.escape)
  for own in [
    box("opct", ""),
    box("cgrp", bad),
    box("cgrp", box("colr", "\1\0\0")),
    box("cgrp", lastBox("colr", Grey[8 .. ^1])),
  ]:
    discard stopped(Start & Header & box("jplh", own) & Stream, j2BadBox, own.escape)
    discard stopped(Start & Header & Stream & box("jplh", own), j2BadBox, own.escape)
  # A refusal by name stays the reason, whatever else is wrong.
  refused(Start & Header & Fragments & bad & Stream)
  refused(Start & Header & box("jplh", ChromaKey & bad) & Stream)

block everyPrefix:
  # A cut file is cut data before the codestream. From there on it is read, by what it says
  # up to the cut.
  let
    before = Start & Header & box("jpch", Label)
    layer = box("jplh", Label & registration(0))
    lastLayer = lastBox("jplh", lastBox("creg", "\0\1\0\1\0\0\1\1\0\0"))
    content = before.len + 8
    header = before.len + Stream.len
  # A part of a header is told, and the first jplh from its type on. One without a length
  # seems whole until something is in it. A creg is needed once its type shows.
  for (data, layerCut, lost) in [
    (
      before & Stream & layer & box("jplh", ChromaKey) & OtherStream,
      header + 1 ..< header + layer.len,
      header + 8 + Label.len + 8 ..< header + layer.len,
    ),
    (
      before & Stream & lastLayer,
      header + 1 ..< header + 16,
      header + 16 ..< header + lastLayer.len,
    ),
  ]:
    for len in Start.len .. data.len:
      var wrapper: Wrapper
      let got = data[0 ..< len].unwrapped(wrapper)
      let cutData = len < content or len in lost
      doAssert got == (if cutData: j2CutData else: j2Ok), $len & " " & $got
      doAssert wrapper.form == j2wJpx
      if got == j2Ok:
        doAssert wrapper.codestream ==
          Span(offset: content, len: min(len - content, Example.len))
        let wholeSoFar = len == header + 8 and data.len == header + lastLayer.len
        doAssert wrapper.cut ==
          (len < content + Example.len or (len in layerCut and not wholeSoFar)), $len

  # One that is refused is so from the byte that shows why. A box that may show it and is cut
  # before that is cut data.
  for (header, shown, needed) in [
    (box("jplh", Label & Grey), 8 + Label.len + 8, 8 + Label.len + 8),
    (box("jplh", registration(0, 1)), 8 + 8 + 16, 8 + 8),
    (box("jpch", formats(0, FloatFormat)), 8 + 8 + 10, 8 + 8),
  ]:
    let data = Start & Header & Stream & header & OtherStream
    let start = Start.len + Header.len + Stream.len
    for len in Start.len + Header.len + 8 .. data.len:
      var wrapper: Wrapper
      let got = data[0 ..< len].unwrapped(wrapper)
      let want =
        if len >= start + shown:
          j2UnsupportedFeature
        elif len >= start + needed:
          j2CutData
        else:
          j2Ok
      doAssert got == want, $len & " " & $got
      if got == j2Ok:
        doAssert wrapper.cut == (len != start), $len
    let early = Start & Header & header & Stream
    for len in Start.len .. early.len:
      var wrapper: Wrapper
      let got = early[0 ..< len].unwrapped(wrapper)
      let at = Start.len + Header.len + shown
      doAssert got == (if len < at: j2CutData else: j2UnsupportedFeature), $len

type Walked = object ## What a walk over the colours gave, and how it ended.
  numbers: seq[uint32]
  status: J2kStatus

proc walkColours(data: string, wrapper: Wrapper): Walked =
  ## The numbers of the colours, 0 for one that has none.
  result = Walked(numbers: @[], status: j2Ok)
  var
    budget: Budget
    cursor: ColourCursor
    done = false
  doAssert initBudget(0, AmpleWork, 0, budget) == j2Ok
  doAssert initColourCursor(data.toOpenArrayByte(0, data.high), wrapper, cursor) == j2Ok
  while result.status == j2Ok and not done:
    var spec: ColourSpec
    result.status = cursor.next(data.toOpenArrayByte(0, data.high), budget, spec, done)
    if result.status == j2Ok and not done:
      result.numbers.add spec.colour.number

func arrangements(header, stream, layer: string): seq[string] =
  ## The file in every order that a reader meets: each own header before the codestream or
  ## behind it, and before jp2h too.
  @[
    Start & header & stream & layer & Stream,
    Start & header & layer & stream & Stream,
    Start & header & stream & Stream & layer,
    Start & header & layer & Stream & stream,
    Start & header & Stream & stream & layer & OtherStream,
    Start & layer & stream & header & Stream,
  ]

proc read(data: string): Wrapper =
  ## Unwraps a JPX file that must be sound, whatever colour it has.
  result = default(Wrapper)
  let got = data.unwrapped(result)
  doAssert got == j2Ok, $got & " " & data.escape
  doAssert data.text(result.codestream) == Example and not result.cut

block ownColours:
  let rgb = box("jplh", box("cgrp", enumerated(16)))
  # In the layer alone, and in both places.
  for header in [box("jp2h", imageHeader()), Header]:
    for data in arrangements(header, box("jpch", ""), rgb):
      let got = read(data)
      doAssert got.colour == Colour(kind: ckEnumerated, number: 16)
      doAssert data.walkColours(got) == Walked(numbers: @[16'u32], status: j2Ok)
  # Those of the second layer are none of the picture's.
  for data in arrangements(Header, box("jpch", ""), box("jplh", Label) & rgb):
    doAssert data.walkColours(sound(data)) == Walked(numbers: @[17'u32], status: j2Ok)

  # Several in the group: the first that we understand, and a walk over all of them.
  let
    several =
      enumerated(12) & Label & box("colr", "\x04\x05\x01vendor") &
      box("colr", "\x03\x00\x02any profile") & enumerated(16)
    group = box("jplh", box("cgrp", several) & box("cgrp", enumerated(18)))
  for data in arrangements(Header, box("jpch", ""), group):
    let got = read(data)
    doAssert data.text(got.colour.profile) == "any profile"
    doAssert data.walkColours(got) == Walked(numbers: @[12'u32, 0, 0, 16], status: j2Ok)
  # A group that names no colour we know still stands in place of jp2h's.
  for own in ["", box("colr", "\x04\x05\x01vendor")]:
    let data = Start & Header & box("jplh", box("cgrp", own)) & Stream
    doAssert read(data).colour == Colour()

block ownBoxes:
  # Box type by box type: what a header does not say itself stays as jp2h has it.
  func filled(which: string): string =
    result = ""
    for kind in ["bpcc", "pclr", "cmap", "cdef", "res "]:
      result.add box(kind, which & kind)
  func spans(wrapper: Wrapper): array[5, Span] =
    [
      wrapper.bitDepths, wrapper.palette, wrapper.componentMap,
      wrapper.channelDefinitions, wrapper.resolution,
    ]
  for (i, kind, header) in [
    (0, "bpcc", "jpch"),
    (1, "pclr", "jpch"),
    (2, "cmap", "jpch"),
    (3, "cdef", "jplh"),
    (4, "res ", "jplh"),
  ]:
    let own = box(header, Label & box(kind, "own") & box(kind, "second"))
    let other = box(if header == "jpch": "jplh" else: "jpch", "")
    for common in ["", filled("jp2h ")]:
      let jp2h = box("jp2h", imageHeader() & Grey & common)
      for data in arrangements(jp2h, own, other) & arrangements(jp2h, other, own):
        for j, span in sound(data).spans:
          let want =
            if i == j:
              "own"
            elif common.len > 0:
              "jp2h " & ["bpcc", "pclr", "cmap", "cdef", "res "][j]
            else:
              ""
          doAssert (if span.recorded: data.text(span) else: "") == want, kind

  # An ihdr of the codestream counts, also over one with another compression.
  let deeper = box("ihdr", be(9, 4) & be(1, 4) & be(3, 2) & "\x0B\7\1\0")
  for jp2h in [Header, box("jp2h", imageHeader(11) & Grey), box("jp2h", Grey)]:
    for data in arrangements(jp2h, box("jpch", deeper & imageHeader(11)), ""):
      let got = sound(data).header
      doAssert got.components == 3 and got.bpc == 11 and got.colourUnknown

proc channelsOf(data: string, components: int, feature: J2kFeature): seq[J2kChannel] =
  ## The channels of a picture that unwraps and is then refused for `feature`.
  let wrapper = read(data)
  var
    canvas = Canvas(components: @[])
    budget: Budget
    channels: Channels
    got: J2kFeature
  for _ in 0 ..< components:
    canvas.components.add Component(dx: 1, dy: 1, precision: 8)
  doAssert initBudget(1 shl 20, AmpleWork, 0, budget) == j2Ok
  let status = readChannels(
    data.toOpenArrayByte(0, data.high), wrapper, canvas, budget, channels, got
  )
  doAssert status == j2UnsupportedFeature and got == feature, $status & " " & $got
  result = channels.definitions

block opacity:
  func colour(index: int): J2kChannel =
    J2kChannel(index: index, kind: j2chColour, association: uint16(index + 1))
  for (kind, feature, meaning) in [
    ("\0", j2fOpacity, j2chOpacity),
    ("\1", j2fPremultipliedOpacity, j2chPremultipliedOpacity),
  ]:
    let own = box("jplh", box("cgrp", enumerated(16)) & box("opct", kind) & ChromaKey)
    # A cdef in jp2h says nothing about this layer, not even that it has no opacity.
    for header in [Header, box("jp2h", imageHeader() & Grey & Definitions)]:
      for data in arrangements(header, "", own):
        doAssert channelsOf(data, 4, feature) ==
          @[colour(0), colour(1), colour(2), J2kChannel(index: 3, kind: meaning)]
        doAssert not read(data).channelDefinitions.recorded
  # Between the colours of the space and the opacity a channel holds neither.
  let wide = Start & Header & box("jplh", box("opct", "\0")) & Stream
  doAssert channelsOf(wide, 3, j2fOpacity)[1].kind == j2chUnspecified
  # A chroma key is a feature of JPX itself.
  for data in arrangements(Header, "", box("jplh", ChromaKey)):
    refused(data)

block sharedColours:
  # T.801 M.11.7.5: a colour may have several channels, and both sorts of opacity.
  func rows(list: openArray[(int, int, int)]): string =
    result = be(uint64(list.len), 2)
    for (channel, kind, association) in list:
      result.add be(uint64(channel), 2) & be(uint64(kind), 2) &
        be(uint64(association), 2)
    result = box("cdef", result)

  proc channelStatus(data: string, components: int): J2kStatus =
    var
      wrapper: Wrapper
      canvas = Canvas(components: @[])
      budget: Budget
      channels: Channels
      feature: J2kFeature
    doAssert data.unwrapped(wrapper) == j2Ok
    for _ in 0 ..< components:
      canvas.components.add Component(dx: 1, dy: 1, precision: 8)
    doAssert initBudget(1 shl 20, AmpleWork, 0, budget) == j2Ok
    result = readChannels(
      data.toOpenArrayByte(0, data.high), wrapper, canvas, budget, channels, feature
    )

  let
    bayer = rows([(0, 0, 1), (1, 0, 2), (2, 0, 2), (3, 0, 3)])
    opacities = rows([(0, 0, 1), (1, 1, 1), (2, 2, 1)])
    rgb = box("cgrp", enumerated(16))
    jp2List = Signature & box("ftyp", "jpx " & be(0, 4) & "jpx jp2 ")
    jp2File = Signature & box("ftyp", "jp2 " & be(0, 4) & "jp2 ")
  for (cdef, components, feature) in [
    (bayer, 4, j2fChannelDefinition), (opacities, 3, j2fOpacity)
  ]:
    let inHeader = box("jp2h", imageHeader() & enumerated(16) & cdef)
    for data in arrangements(Header, "", box("jplh", rgb & cdef)) &
        @[Start & inHeader & Stream]:
      doAssert channelsOf(data, components, feature).len == components
    for start in [jp2List, jp2File]:
      doAssert channelStatus(start & inHeader & Stream, components) == j2BadBox

block palettes:
  # Both boxes of a palette in the codestream's header, the colours in the layer's.
  let own = box(
    "jpch", box("pclr", "\0\1\3\7\7\7abc") & box("cmap", "\0\0\1\0\0\0\1\1\0\0\1\2")
  )
  for data in arrangements(Header, own, box("jplh", box("cgrp", enumerated(16)))):
    doAssert channelsOf(data, 1, j2fPalette).len == 3

block writers:
  # As Kakadu writes it: the colour stands in the group of the layer alone.
  let
    requirements = box("rreq", "\x01\xC0\x80\0\2\0\5\x80\0\x2D\x40\0\0")
    kakadu =
      Start & requirements & box("jp2h", imageHeader()) & box("jpch", "") &
      box("jplh", box("cgrp", enumerated(16))) & Stream
    # As Adobe does: a profile, a registration, and metadata around them.
    adobe =
      Start & requirements & box("jp2h", imageHeader() & box("res ", "")) &
      box("uuid", "0123456789abcdef<x/>") & box("jpch", Label) &
      box("jplh", Label & registration(0) & box("cgrp", box("colr", "\2\0\1ICC"))) &
      lastBox("jp2c", Example)
  doAssert read(kakadu).colour.number == 16
  doAssert adobe.text(read(adobe).colour.profile) == "ICC"

block ownBoxesCut:
  # Behind the codestream. A box that says which channels there are is needed whole: jp2h's
  # would show another picture. Of the others what was read stays, and the cut is told.
  let before = Start & Header & Stream
  for (header, own) in [
    ("jpch", Palette),
    ("jpch", Mapping),
    ("jplh", Definitions),
    ("jplh", box("opct", "\0")),
    ("jplh", ChromaKey),
    ("jpch", box("bpcc", "\7")),
    ("jplh", box("res ", "\0\0\0")),
    ("jpch", imageHeader()),
  ]:
    let needed = own[4 .. 7] in ["pclr", "cmap", "cdef", "opct", "ihdr"]
    let data = before & box(header, Label & own)
    let typeAt = data.len - own.len + 8
    for len in before.len + 8 ..< data.len:
      if needed and len >= typeAt:
        let got = stopped(data[0 ..< len], j2CutData, own.escape & $len)
        doAssert got.colour.number == 17
      else:
        var wrapper: Wrapper
        doAssert data[0 ..< len].unwrapped(wrapper) == j2Ok, own.escape & $len
        doAssert wrapper.cut and wrapper.header.height == 9
        doAssert not wrapper.bitDepths.recorded and not wrapper.resolution.recorded
  # One that lacks its length is cut when it is too short.
  discard stopped(before & lastBox("jplh", lastBox("opct", "")), j2CutData)
  # So is a file whose only ihdr is lost, by all that can be seen.
  let noImageHeader = Start & box("jp2h", Grey)
  for (rest, status) in [
    (Stream & box("jpch", Label & imageHeader())[0 .. ^2], j2CutData),
    (Stream & box("jpch", Label & imageHeader())[0 .. 8], j2CutData),
    (Stream[0 .. ^2], j2CutData),
    (Stream & box("jplh", Label)[0 .. ^2], j2CutData),
    (box("jpch", "") & Stream[0 .. ^2], j2UnsupportedFeature),
    (Stream, j2UnsupportedFeature),
  ]:
    discard stopped(noImageHeader & rest, status, rest.escape)

  # The colours of a cut group are those before the cut, never jp2h's.
  let
    group = box("jplh", box("cgrp", enumerated(12) & enumerated(16)))
    data = before & group
    typeAt = before.len + 16
  for len in before.len + 8 ..< data.len:
    var wrapper: Wrapper
    let file = data[0 ..< len]
    doAssert file.unwrapped(wrapper) == j2Ok and wrapper.cut, $len
    let count = (len - typeAt) div Grey.len
    if len < typeAt:
      doAssert file.walkColours(wrapper) == Walked(numbers: @[17'u32], status: j2Ok)
    else:
      doAssert file.walkColours(wrapper) ==
        Walked(numbers: @[12'u32, 16][0 ..< count], status: j2CutData), $len
      doAssert wrapper.colour.number == [0'u32, 12][count], $len

proc readBoth(data: string): J2kStatus =
  ## `unwrap`, and after it `readChannels` for a picture of one component.
  var wrapper: Wrapper
  result = data.unwrapped(wrapper)
  if result == j2Ok:
    var
      canvas = Canvas(components: @[Component(dx: 1, dy: 1, precision: 8)])
      budget: Budget
      channels: Channels
      feature: J2kFeature
    doAssert initBudget(1 shl 20, AmpleWork, 0, budget) == j2Ok
    result = readChannels(
      data.toOpenArrayByte(0, data.high), wrapper, canvas, budget, channels, feature
    )

proc everyCut(before, behind: string) =
  ## The file cut at every byte behind the codestream is never called damaged where the whole
  ## file is sound, and never passes for whole where the whole file gives something else.
  let
    data = before & behind
    whole = readBoth(data)
  doAssert whole in {j2Ok, j2UnsupportedFeature}, $whole & " " & behind.escape
  # A cut between two boxes shows nothing.
  var boundaries = @[before.len]
  var at = 0
  while at < behind.len:
    var length = 0
    for i in 0 ..< 4:
      length = length * 256 + ord(behind[at + i])
    at += (if length == 0: behind.len - at else: length)
    boundaries.add before.len + at
  for len in before.len ..< data.len:
    var wrapper: Wrapper
    let file = data[0 ..< len]
    let got = readBoth(file)
    doAssert got != j2BadBox, $len & " " & behind.escape
    if len notin boundaries and got == j2Ok and whole != j2Ok:
      doAssert file.unwrapped(wrapper) == j2Ok and wrapper.cut,
        $len & " " & behind.escape

block cutHeaders:
  # Behind the codestream, each of these could make the picture one that is not plain.
  let before = Start & Header & Stream
  for (header, own) in [
    ("jplh", registration(1)),
    ("jplh", formats(FloatFormat)),
    ("jpch", formats(FloatFormat)),
    ("jplh", crossReference("cdef")),
    ("jpch", imageHeader(11)),
  ]:
    let data = before & box(header, own)
    # From the end of the type on; a cross-reference tells what it stands for.
    let shown = before.len + 16
    let told =
      if own[4 .. 7] == "cref":
        shown + 4
      else:
        data.len
    for len in shown ..< data.len:
      let status = if len < told: j2CutData else: j2UnsupportedFeature
      let got = stopped(data[0 ..< len], status, own.escape & $len)
      doAssert got.header.height == 9
    discard stopped(data, j2UnsupportedFeature, own.escape)
    everyCut(before, box(header, own))
  # One without a length is cut when it is too short.
  discard stopped(before & lastBox("jplh", lastBox("creg", "\0\1")), j2CutData)
  # One that stands for a box that changes nothing is passed over.
  let label = before & box("jplh", crossReference("lbl "))
  for len in before.len + 20 ..< label.len:
    var wrapper: Wrapper
    doAssert label[0 ..< len].unwrapped(wrapper) == j2Ok and wrapper.cut, $len

  # A part of a box header while a first jpch or jplh is unmet, and a cut box of another kind.
  for rest in [
    box("jplh", box("cgrp", Grey) & box("opct", "\0")),
    box("jpch", "") & box("jplh", box("cgrp", enumerated(16))),
    box("uuid", "0123456789") & box("jplh", registration(0, 1)),
  ]:
    everyCut(before, rest)
  for len in 1 .. 7:
    var wrapper: Wrapper
    let data = before & box("jplh", "")[0 ..< len]
    doAssert data.unwrapped(wrapper) == j2Ok and wrapper.cut, $len
  # A part of a header says nothing when both have been met.
  discard sound(before & box("jpch", "") & box("jplh", "") & "\0")

block cutPalette:
  # A palette and its mapping go together, and a cut or a missing jpch may have held either.
  let
    palette = box("pclr", "\0\1\1\7\0")
    mapping = box("cmap", "\0\0\1\0")
    start = Start & Header & Stream
  for (header, stream) in [
    (Header, palette & mapping),
    (Header, mapping & palette),
    (box("jp2h", imageHeader() & Grey & palette), mapping),
    (box("jp2h", imageHeader() & Grey & mapping), palette),
    (box("jp2h", imageHeader() & Grey & palette & mapping), palette & mapping),
  ]:
    everyCut(Start & header & Stream, box("jpch", Label & stream))
    everyCut(Start & header & Stream, box("jplh", "") & box("jpch", stream))
  # jp2h's mapping is not taken for the palette of a cut jpch.
  let both = box("jp2h", imageHeader() & Grey & palette & mapping)
  let cut = Start & both & Stream & box("jpch", palette & mapping)
  discard stopped(cut[0 ..< cut.len - mapping.len], j2CutData)
  # A whole jpch that lacks the mapping is a fault of the file.
  doAssert readBoth(start & box("jpch", palette)) == j2BadBox

block resolutions:
  # A cross-reference that stands for 'res ' leaves the picture's resolution untold.
  let jp2h = box("jp2h", imageHeader() & Grey & box("res ", "jp2h's"))
  let own = box("jplh", crossReference("res "))
  for data in arrangements(jp2h, box("jpch", ""), own):
    doAssert not sound(data).resolution.recorded
  # The layer's own box still counts.
  let ownToo = box("jplh", box("res ", "own") & crossReference("res "))
  let got = sound(Start & jp2h & ownToo & Stream)
  doAssert (Start & jp2h & ownToo & Stream).text(got.resolution) == "own"
  # In a jpch it says nothing of the layer.
  doAssert sound(Start & jp2h & box("jpch", crossReference("res ")) & Stream).resolution.recorded

block workLimit:
  # Six boxes at the top, five in them, one in the colour group, and the four words of the
  # file type box.
  let data =
    Start & Header & box("jpch", Label) & Stream &
    box("jplh", registration(0) & ColourGroup) & OtherStream.repeat(50)
  const Needed = 6 + 5 + 1 + 4
  discard sound(data)
  var wrapper: Wrapper
  doAssert data.unwrapped(wrapper, Needed) == j2Ok, "no box behind the last one needed"
  for work in 0 ..< Needed:
    doAssert data.unwrapped(wrapper, work) == j2LimitReached, $work
    doAssert wrapper.codestream == Span() and not wrapper.cut
  # A limit is told before a refusal, and the pixel formats are work.
  let refusedOne = Start & Header & Fragments & Stream
  doAssert refusedOne.unwrapped(wrapper, 4 + 2 + 3 + 1) == j2LimitReached
  let long = box("jplh", box("pxfm", be(1000, 2) & "\0".repeat(4000)))
  doAssert (Start & Header & long & Stream).unwrapped(wrapper, 1000) == j2LimitReached
  doAssert (Start & Header & long & Stream & box("jpch", "")).unwrapped(wrapper, 1100) ==
    j2Ok

block everyColour:
  # Three colours with their precedence, one of them by any ICC profile (T.801 M.11.7.2), and
  # methods that only have a number for us.
  let
    colours =
      box("colr", "\x03\x00\x02any profile") & box("colr", "\x04\x05\x01vendor") &
      box("colr", "\x01\x02\x03" & be(12, 4)) & box("colr", "\x07") &
      box("colr", "\x02\xFF\x01restricted")
    data = Start & box("jp2h", imageHeader() & colours) & Stream
  var
    wrapper: Wrapper
    cursor: ColourCursor
    budget: Budget
    specs: seq[ColourSpec] = @[]
    done = false
  doAssert data.unwrapped(wrapper) == j2Ok
  doAssert wrapper.colour.kind == ckProfile
  doAssert data.text(wrapper.colour.profile) == "any profile", "the first understood"
  doAssert initBudget(0, AmpleWork, 0, budget) == j2Ok
  doAssert initColourCursor(data.toOpenArrayByte(0, data.high), wrapper, cursor) == j2Ok
  while not done:
    var spec: ColourSpec
    doAssert cursor.next(data.toOpenArrayByte(0, data.high), budget, spec, done) == j2Ok
    if not done:
      specs.add spec
  doAssert specs.len == 5
  doAssert specs[0].meth == 3 and specs[0].colour == wrapper.colour
  doAssert specs[0].precedence == 0 and specs[0].approximation == 2
  doAssert specs[1] == ColourSpec(meth: 4) and specs[3] == ColourSpec(meth: 7)
  doAssert specs[2] ==
    ColourSpec(
      meth: 1,
      precedence: 2,
      approximation: 3,
      colour: Colour(kind: ckEnumerated, number: 12),
    )
  doAssert specs[4].meth == 2 and specs[4].precedence == -1
  doAssert data.text(specs[4].colour.profile) == "restricted"

  # A file that is refused gives them too, also without ihdr.
  for header in [imageHeader(11) & colours, colours]:
    let other = Start & box("jp2h", header) & Stream
    doAssert other.unwrapped(wrapper) == j2UnsupportedFeature
    doAssert initColourCursor(other.toOpenArrayByte(0, other.high), wrapper, cursor) ==
      j2Ok
    var spec: ColourSpec
    doAssert cursor.next(other.toOpenArrayByte(0, other.high), budget, spec, done) ==
      j2Ok
    doAssert not done and other.text(spec.colour.profile) == "any profile"

  let short = box("jp2h", imageHeader() & box("colr", "\x03\x00\x00"))
  discard stopped(Start & short & Stream, j2BadBox, "a profile of no bytes")
