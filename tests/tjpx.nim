## Without the walk over a JPX file every file here is refused. Broken on purpose, one at a time,
## each seen to fail here: a fragment table, each box that gives the first layer or codestream
## colours or channels of its own, a cross-reference to one, the number and the count of the
## codestreams of a layer, the pixel formats, the compression type in both places, a missing ihdr
## or jp2h, the first of each header box, the walk past the codestream and its end, the faults
## there, those of a layer's header, a cut one and that it is told, the limit, and
## the dropped codestream.

import std/[assertions, strutils]
import nimJPEG2000io/[budget, jp2, jpx, types]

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
  Opacity = box("opct", "\0")
  FloatFormat = 0x400A # T.801 Table M.35ter.
  # Boxes that give a layer or a codestream another look than jp2h does.
  OwnLooks = [
    ColourGroup,
    Grey,
    Definitions,
    Palette,
    Mapping,
    Opacity,
    formats(0, FloatFormat),
    formats(FloatFormat, 0),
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
  for own in OwnLooks:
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

block ownLooks:
  for own in OwnLooks:
    for kind in ["jplh", "jpch"]:
      for header in [box(kind, own), box(kind, Label & own & Label)]:
        refused(Start & Header & header & Stream, kind & own.escape)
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
  for own in OwnLooks:
    let later = box("jpch", imageHeader(11) & own) & box("jplh", registration(1) & own)
    discard sound(both & later & Stream & OtherStream, own.escape)
    discard sound(both & Stream & later & OtherStream, own.escape)
    discard sound(both & Stream & OtherStream & later & Fragments, own.escape)
  # In whatever order the two come.
  let apart =
    Start & Header & Stream & box("jplh", "") & box("jplh", ColourGroup) & OtherStream
  discard sound(apart & box("jpch", ""))
  refused(apart & box("jpch", Palette), "the first codestream header is the picture's")
  refused(
    Start & Header & Stream & box("jpch", "") & box("jpch", Palette) &
      box("jplh", Opacity),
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
  # Legal in a JPX file, but no reader of the basic sort has to follow it.
  let noImageHeader = box("jp2h", Grey & Definitions)
  let got = stopped(
    Start & noImageHeader & box("jpch", imageHeader()) & Stream, j2UnsupportedFeature
  )
  doAssert got.colour.number == 17 and got.channelDefinitions.len > 0
  doAssert got.header == ImageHeader()
  refused(Start & Stream & Header, "jp2h behind the codestream")
  let none = stopped(Start & box("jpch", imageHeader()) & Stream, j2UnsupportedFeature)
  doAssert none == Wrapper(form: j2wJpx, brand: JpxBrand)
  # The first jp2h counts.
  discard sound(Start & Header & box("jp2h", imageHeader(11)) & Stream)

block faults:
  # Before the codestream they are the file's, as in a JP2 file.
  let bad = be(7, 4) & "free"
  discard stopped(Start & Header & bad & Stream, j2BadBox)
  discard stopped(Start & Header & Label, j2CutData, "no codestream")
  discard stopped(Start & box("jp2h", ""), j2BadBox)
  # Behind it they are not.
  for rest in [bad, "\0", "\0\0\0\x09jpl", be(200, 4) & "free", "\0".repeat(7)]:
    discard sound(Start & Header & Stream & rest, rest.escape)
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
  # A refusal by name stays the reason, whatever else is wrong.
  refused(Start & Header & Fragments & bad & Stream)
  refused(Start & Header & box("jplh", Opacity & bad) & Stream)

block everyPrefix:
  # A cut file is cut data before the codestream. From there on it is read, by what it says
  # up to the cut.
  let
    before = Start & Header & box("jpch", Label)
    layer = box("jplh", Label & registration(0))
    lastLayer = lastBox("jplh", lastBox("creg", "\0\1\0\1\0\0\1\1\0\0"))
    content = before.len + 8
    header = before.len + Stream.len
  # The first header is told to be cut from its type on. One without a length seems whole
  # until something is in it.
  for (data, layerCut) in [
    (
      before & Stream & layer & box("jplh", ColourGroup) & OtherStream,
      header + 8 ..< header + layer.len,
    ),
    (before & Stream & lastLayer, header + 9 ..< header + lastLayer.len),
  ]:
    for len in Start.len .. data.len:
      var wrapper: Wrapper
      let got = data[0 ..< len].unwrapped(wrapper)
      doAssert got == (if len < content: j2CutData else: j2Ok), $len & " " & $got
      doAssert wrapper.form == j2wJpx
      if got == j2Ok:
        doAssert wrapper.codestream ==
          Span(offset: content, len: min(len - content, Example.len))
        doAssert wrapper.cut == (len < content + Example.len or len in layerCut), $len

  # One that is refused is so from the byte that shows why.
  for (header, shown) in [
    (box("jplh", Label & ColourGroup), 8 + Label.len + 8),
    (box("jplh", registration(0, 1)), 8 + 8 + 16),
    (box("jpch", formats(0, FloatFormat)), 8 + 8 + 10),
  ]:
    let data = Start & Header & Stream & header & OtherStream
    let at = Start.len + Header.len + Stream.len + shown
    for len in Start.len + Header.len + 8 .. data.len:
      var wrapper: Wrapper
      let got = data[0 ..< len].unwrapped(wrapper)
      doAssert got == (if len < at: j2Ok else: j2UnsupportedFeature), $len
      if got == j2Ok:
        let headerAt = Start.len + Header.len + Stream.len + 8
        doAssert wrapper.cut == (len < headerAt - 8 or len >= headerAt), $len
    let early = Start & Header & header & Stream
    for len in Start.len .. early.len:
      var wrapper: Wrapper
      let got = early[0 ..< len].unwrapped(wrapper)
      doAssert got == (if len < at - Stream.len: j2CutData else: j2UnsupportedFeature),
        $len

block workLimit:
  # Six boxes at the top, four in them, and the four words of the file type box.
  let data =
    Start & Header & box("jpch", Label) & Stream & box("jplh", registration(0)) &
    OtherStream.repeat(50)
  const Needed = 6 + 4 + 4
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
