## Without jp2.nim the import fails. Broken on purpose, one at a time, each seen to fail here: the
## comparison of both beginnings, the four bytes a bare one needs, a walk past jp2c, the reset of
## the wrapper, the place and length of ftyp, its charge, its version kept out of the brands, a cut
## list, a file that names JPX alone and the form it gets, the place and length of ihdr, the
## lengths of a colour box, which colour box counts, one record a box type, a cut child left out,
## the ends of a whole and of a cut jp2h, a missing ihdr, jp2h before jp2c, the first of each, and
## the cut flag.
## A jp2h that runs to the end of the file and lacks ihdr, and an ihdr and a colr that do so.
## Of the walk over the colours: the methods given, the sign of the precedence, a short box passed
## over or cut, the header it starts from, the end after a fault and none after a limit.
## Also the brand word, the walk of a file of another brand, its limit and its dropped codestream.
## With the check for the end of the file removed the walk never ends, so this file runs out of
## time.

import std/[assertions, os, strutils]
import nimJPEG2000io/[budget, jp2, types]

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
  Fixtures = currentSourcePath().parentDir / "fixtures"
  AmpleWork = 1000
  # Brands as numbers.
  Jp2 = 0x6A703220'u32
  Jpx2 = 0x6A707820'u32
  Mjp2 = 0x6D6A7032'u32
  Jph = 0x6A706820'u32

func be(value: uint64, width: int): string =
  result = ""
  for i in countdown(width - 1, 0):
    result.add char((value shr (i * 8)) and 0xFF)

func box(kind, content: string): string =
  be(uint64(8 + content.len), 4) & kind & content

func extendedBox(kind, content: string): string =
  be(1, 4) & kind & be(uint64(16 + content.len), 8) & content

func lastBox(kind, content: string): string =
  ## A box that runs to the end of the file.
  be(0, 4) & kind & content

func enumerated(number: uint32): string =
  box("colr", "\x01\x00\x00" & be(number, 4))

func profile(icc: string): string =
  box("colr", "\x02\x00\x00" & icc)

const
  FileType = box("ftyp", "jp2 " & be(0, 4) & "jp2 ")
  ImageHeader = box("ihdr", "\x00\x00\x00\x09\x00\x00\x00\x01\x00\x01\x07\x07\x00\x00")
  Grey = enumerated(17)
  Header = box("jp2h", ImageHeader & Grey)
  Stream = box("jp2c", Example)

func file(header: string): string =
  ## A JP2 file whose jp2h box holds `header`.
  Signature & FileType & box("jp2h", header) & Stream

func typed(fileType: string): string =
  Signature & box("ftyp", fileType) & Header & Stream

proc unwrapped(data: string, wrapper: var Wrapper, work = int64(AmpleWork)): J2kStatus =
  var budget: Budget
  doAssert initBudget(0, work, 0, budget) == j2Ok
  result = unwrap(data.toOpenArrayByte(0, data.high), budget, wrapper)

func text(data: string, span: Span): string =
  data[int(span.offset) ..< int(span.offset + span.len)]

proc sound(data: string): Wrapper =
  ## Unwraps a file that must hold the whole worked example.
  result = default(Wrapper)
  doAssert data.unwrapped(result) == j2Ok
  doAssert data.text(result.codestream) == Example
  doAssert not result.cut

proc refused(data: string, status: J2kStatus): Wrapper =
  result = default(Wrapper)
  let got = data.unwrapped(result)
  doAssert got == status, $got & " instead of " & $status
  doAssert result.codestream == Span(), "no codestream beside a refusal"
  doAssert not result.cut, "nothing is cut without a codestream"

block forms:
  doAssert sound(Example) ==
    Wrapper(form: j2wCodestream, codestream: Span(offset: 0, len: Example.len))
  for stream in [Stream, extendedBox("jp2c", Example), lastBox("jp2c", Example)]:
    let wrapper = sound(Signature & FileType & Header & stream)
    doAssert wrapper.form == j2wJp2 and wrapper.brand == Jp2
    doAssert wrapper.header ==
      ImageHeader(height: 9, width: 1, components: 1, bpc: 7, compression: 7)
    doAssert wrapper.colour == Colour(kind: ckEnumerated, number: 17)

block notJpeg2000:
  for data in [
    "\xFF\x4F\xFF\x52", "\xFF\xD8\xFF\xE0", "GIF89a", "\xFF\x4F\x00\x00\x00\x0C",
    "\x00\x00\x00\x0CjP  \x0A\x87\x0A\x00",
    "\x00\x00\x00\x0CjP\x1A\x1A\x0D\x0A\x87\x0A",
    "\x00\x00\x00\x0DjP  \x0D\x0A\x87\x0A\x00",
  ]:
    doAssert refused(data, j2NotJpeg2000) == Wrapper()
  doAssert refused(FileType & Header & Stream, j2NotJpeg2000) == Wrapper()

block shortInput:
  for len in 0 .. 11:
    doAssert refused(Signature[0 ..< len], j2CutData) == Wrapper()
    let bare = Example[0 ..< len]
    if len < 4:
      doAssert refused(bare, j2CutData) == Wrapper()
    else:
      # The codestream's reader tells a short one, in a jp2c box as bare.
      let want = Wrapper(form: j2wCodestream, codestream: Span(offset: 0, len: len))
      var wrapper: Wrapper
      doAssert bare.unwrapped(wrapper) == j2Ok and wrapper == want, $len
      let boxed = Signature & FileType & Header & box("jp2c", bare)
      doAssert boxed.unwrapped(wrapper) == j2Ok, $len
      doAssert boxed.text(wrapper.codestream) == bare and not wrapper.cut, $len
  doAssert refused(Signature, j2CutData) == Wrapper(), "a signature and nothing else"

block everyPrefix:
  # A prefix is cut data, never a bad box, and keeps what stands before the cut.
  let before = Signature & FileType
  let children = ImageHeader & profile("ICC") & box("cdef", "\x00\x00")
  let header = before & box("jp2h", children)
  let ends = [
    header.len - children.len + ImageHeader.len,
    header.len - box("cdef", "..").len,
    header.len,
  ]
  for (stream, toEnd) in [
    (Stream, false),
    (extendedBox("jp2c", Example), false),
    (lastBox("jp2c", Example), true),
  ]:
    let data = header & stream
    let content = data.len - Example.len
    for len in 0 .. data.len:
      let prefix = data[0 ..< len]
      var wrapper: Wrapper
      let status = prefix.unwrapped(wrapper)
      doAssert status == (if len < content: j2CutData else: j2Ok), $len
      doAssert wrapper.form == (if len < Signature.len + 12: j2wUnknown else: j2wJp2),
        $len
      doAssert (wrapper.header.height == 9) == (len >= ends[0]), $len
      doAssert (wrapper.colour.kind == ckProfile) == (len >= ends[1]), $len
      doAssert (wrapper.channelDefinitions.len == 2) == (len >= ends[2]), $len
      if status == j2Ok:
        doAssert wrapper.codestream == Span(offset: content, len: len - content)
        doAssert wrapper.cut == (len < data.len and not toEnd), $len

block headerToTheEnd:
  # A jp2h box without a length holds the rest of the file, so there is no codestream. At
  # whatever byte it ends, that is cut data and no bad box (T.800 I.4).
  let before = Signature & FileType
  for last in [Grey, lastBox("colr", Grey[8 .. ^1]), lastBox("cdef", "\x00\x00")]:
    let data = before & lastBox("jp2h", ImageHeader & last)
    for len in 0 .. data.len:
      discard refused(data[0 ..< len], j2CutData)
    doAssert (refused(data, j2CutData).colour.number == 17) == (last[4 .. 7] == "colr")
  let endless = before & lastBox("jp2h", lastBox("ihdr", ImageHeader[8 .. ^1]))
  for len in 0 .. endless.len:
    doAssert (refused(endless[0 ..< len], j2CutData).header.height == 9) ==
      (len == endless.len), $len
  discard refused(endless & "\x00", j2BadBox) # An ihdr that is too long stays bad.
  discard refused(before & lastBox("jp2h", Grey), j2BadBox)

block fileTypes:
  const Jpx = "jpx " & be(0, 4)
  doAssert sound(typed(Jpx & "jpx jp2 jpxb")).form == j2wJp2, "only in the list"
  doAssert sound(typed("jp2 " & be(7, 4))).form == j2wJp2, "no list, another version"
  doAssert sound(typed(Jpx & "jpx ")).form == j2wJpx, "tjpx has the rest"
  doAssert sound(typed("abcd" & be(0, 4) & "jpx ")).form == j2wJpx
  doAssert sound(typed("jpx jp2 jpx ")).form == j2wJpx, "the version is not a brand"
  for bad in ["", "jp2 ", "jp2 " & be(0, 4) & "jp2 j", "jp2 " & be(0, 4) & "jp"]:
    doAssert refused(typed(bad), j2BadBox) == Wrapper()
  for second in [Header, box("free", FileType[8 .. ^1])]:
    doAssert refused(Signature & second & FileType & Header & Stream, j2BadBox) ==
      Wrapper(), "ftyp follows the signature at once"
  # Whether a cut list goes on to name 'jp2 ' cannot be told.
  let cutList = typed(Jpx & "jpx jp2 ")[0 ..< Signature.len + 20]
  doAssert refused(cutList, j2CutData) == Wrapper(brand: Jpx2)

block otherBrands:
  # The picture is told, and the brand is the reason whatever else is wrong.
  for (name, brand) in [("mjp2", Mjp2), ("jph ", Jph)]:
    let fileType = box("ftyp", name & be(0, 4) & name)
    let whole = refused(Signature & fileType & Header & Stream, j2UnsupportedFeature)
    doAssert whole.brand == brand and whole.form == j2wUnknown
    doAssert whole.header.height == 9 and whole.colour.number == 17
    let before = Signature & fileType
    for rest in [
      "",
      box("moov", "x"),
      Stream,
      Stream & Header,
      be(7, 4) & "jp2h",
      box("jp2h", Grey) & Stream,
      Header,
      Header[0 .. ^2],
    ]:
      doAssert refused(before & rest, j2UnsupportedFeature).brand == brand
    let recorded = box("jp2h", ImageHeader & box("cdef", "ab"))
    doAssert refused(before & recorded & Stream, j2UnsupportedFeature).channelDefinitions.len ==
      2

  # Cut at every byte after ftyp: also in jp2h, and in jp2c.
  const Other = "mjp2" & be(0, 4) & "mjp2mjp3"
  let data = typed(Other)
  for len in Signature.len + 8 + Other.len .. data.len:
    doAssert refused(data[0 ..< len], j2UnsupportedFeature).brand == Mjp2, $len

  # A limit of the caller stays one: the signature, ftyp and its four words, then jp2h.
  var wrapper: Wrapper
  doAssert data.unwrapped(wrapper, 2 + 4) == j2LimitReached
  doAssert wrapper.brand == Mjp2 and wrapper.codestream == Span()

  # ftyp's own faults are answered as for any brand.
  doAssert refused(typed("mjp2"), j2BadBox) == Wrapper()
  for (len, brand) in [(11, 0'u32), (12, Mjp2)]:
    let cutType = (Signature & box("ftyp", Other))[0 ..< Signature.len + len]
    doAssert refused(cutType, j2CutData) == Wrapper(brand: brand), "the brand if whole"

block imageHeader:
  const Fields = ImageHeader[8 .. ^1]
  let got = sound(
    file(
      box(
        "ihdr",
        be(high(uint32), 4) & be(high(uint32) - 1, 4) & "\xFF\xFE\xFF\x02\x01\x01",
      )
    )
  ).header
  doAssert got ==
    ImageHeader(
      height: 4294967295,
      width: 4294967294,
      components: 65534,
      bpc: 255,
      compression: 2,
      colourUnknown: true,
    ), "values are told, not judged"
  for (header, message) in [
    ("", "missing in an empty box"),
    (Grey, "missing"),
    (Grey & ImageHeader, "after the colour"),
    (box("abcd", "") & ImageHeader, "after an unknown box"),
    (box("abcd", Fields) & ImageHeader, "after an unknown box of its length"),
    (box("ihdr", Fields[0 .. ^2]) & Grey, "too short"),
    (box("ihdr", Fields & "\x00") & Grey, "too long"),
  ]:
    doAssert refused(file(header), j2BadBox) == Wrapper(form: j2wJp2, brand: Jp2),
      message
  let before = Signature & FileType
  let long = box("jp2h", box("ihdr", Fields & "\x00"))
  doAssert refused(before & long[0 .. 20], j2BadBox) == Wrapper(
    form: j2wJp2, brand: Jp2
  ), "a wrong length is seen before the data ends"
  let again = box("ihdr", be(0, 14))
  doAssert sound(file(ImageHeader & again)).header.height == 9, "only the first counts"

block colours:
  proc colour(boxes: string): Colour =
    sound(file(ImageHeader & boxes)).colour

  let unknown = box("colr", "\x03\x00\x00restricted")
  for number in [16'u32, 17, 18]:
    let want = Colour(kind: ckEnumerated, number: number)
    doAssert colour(enumerated(number)) == want
    doAssert colour(enumerated(number) & profile("ICC")) == want, "the first one"
    doAssert colour(unknown & enumerated(number) & enumerated(17)) == want
  doAssert colour("").kind == ckNone
  doAssert colour(unknown).kind == ckNone
  doAssert colour(box("colr", "\x00")).kind == ckNone, "only the method is read"
  for number in [0'u32, 12, 15, 19, high(uint32)]:
    let want = Colour(kind: ckEnumerated, number: number)
    doAssert colour(enumerated(number)) == want
    doAssert colour(enumerated(number) & enumerated(14) & unknown) == want
    doAssert colour(enumerated(number) & Grey).number == 17, "one we understand"
  doAssert colour(box("colr", "\x01\xFF\x01" & be(16, 4) & "more")).number == 16

  for boxes in [
    profile("ICC") & Grey,
    enumerated(12) & profile("ICC"),
    profile("ICC") & profile("x"),
  ]:
    let data = file(ImageHeader & boxes)
    let got = sound(data).colour
    doAssert got.kind == ckProfile and data.text(got.profile) == "ICC",
      "the profile runs to its box's end and no further"

  for bad in [box("colr", ""), box("colr", "\x01\x00\x00\x00\x00\x00"), profile("")]:
    let got = refused(file(ImageHeader & bad), j2BadBox)
    doAssert got.header.height == 9 and got.colour == Colour(), "what was read stays"
    doAssert colour(Grey & bad).number == 17,
      "colour boxes after the chosen one are ignored"

type Walked = object ## What a walk over the colours gave, and how it ended.
  specs: seq[ColourSpec]
  status: J2kStatus

proc walkColours(data: string, wrapper: Wrapper, work = int64(AmpleWork)): Walked =
  const Untouched = ColourSpec(meth: 99)
  result = Walked(specs: @[], status: j2Ok)
  var
    budget: Budget
    cursor: ColourCursor
    done = false
  doAssert initBudget(0, work, 0, budget) == j2Ok
  doAssert initColourCursor(data.toOpenArrayByte(0, data.high), wrapper, cursor) == j2Ok
  while result.status == j2Ok and not done:
    var spec = Untouched
    result.status = cursor.next(data.toOpenArrayByte(0, data.high), budget, spec, done)
    if result.status == j2Ok and not done:
      result.specs.add spec
    else:
      doAssert spec == Untouched, "no colour beside an end or a fault"
  doAssert done == (result.status != j2LimitReached)
  if done:
    var spec = Untouched
    doAssert cursor.next(data.toOpenArrayByte(0, data.high), budget, spec, done) == j2Ok
    doAssert done and spec == Untouched, "the end is the end, after a fault too"

func numbered(number: uint32, precedence = 0'i8, approximation = 0'u8): ColourSpec =
  ColourSpec(
    meth: 1,
    precedence: precedence,
    approximation: approximation,
    colour: Colour(kind: ckEnumerated, number: number),
  )

block everyColour:
  let
    boxes =
      enumerated(17) & box("abcd", Grey[8 .. ^1]) & box("colr", "\x02\xFF\x03ICC") &
      box("colr", "\x01\x02\x01" & be(12, 4) & "more") & box("cdef", "\0\0") &
      box("colr", "\x03\x80\x04any")
    data = file(ImageHeader & boxes)
    wrapper = sound(data)
    got = data.walkColours(wrapper)
  doAssert got.status == j2Ok and got.specs.len == 4
  doAssert wrapper.colour == Colour(kind: ckEnumerated, number: 17), "the one kept"
  doAssert got.specs[0] == numbered(17)
  doAssert got.specs[2] == numbered(12, 2, 1)
  for (i, meth, precedence, approximation, icc) in [
    (1, 2'u8, -1'i8, 3'u8, "ICC"), (3, 3'u8, -128'i8, 4'u8, "any")
  ]:
    let spec = got.specs[i]
    doAssert spec.meth == meth and spec.precedence == precedence
    doAssert spec.approximation == approximation and spec.colour.kind == ckProfile
    doAssert data.text(spec.colour.profile) == icc

  # A JP2 file has no other methods, and a box too short for its fields says nothing.
  let odd =
    box("colr", "\x04\x00\x00vendor") & box("colr", "\x00") & box("colr", "") &
    box("colr", "\x01\x00\x00\x00\x00\x00") & profile("") & box("colr", "\x03\x00\x00")
  let oddFile = file(ImageHeader & Grey & odd & enumerated(16))
  doAssert oddFile.walkColours(sound(oddFile)) ==
    Walked(specs: @[numbered(17), numbered(16)], status: j2Ok)
  doAssert sound(file(ImageHeader & box("colr", "\x03\x00\x00any"))).colour.kind ==
    ckNone, "method 3 is not for a reader of JP2"

  # Without a header there is nothing to walk, and no work.
  for none in [Example, ""]:
    var nothing: Wrapper
    discard none.unwrapped(nothing)
    doAssert none.walkColours(nothing, work = 0) == Walked(specs: @[], status: j2Ok)

block coloursOfADamagedHeader:
  let
    before = Signature & FileType
    first = ImageHeader & Grey
    whole = before & box("jp2h", first & enumerated(16) & enumerated(18))
    second = before.len + 8 + first.len
  # The colours before the cut stay.
  for len in second .. whole.len:
    let
      data = whole[0 ..< len]
      got = data.walkColours(refused(data, j2CutData))
      count = 1 + (len - second) div Grey.len
    doAssert got.specs == @[numbered(17), numbered(16), numbered(18)][0 ..< count], $len
    doAssert got.status == (if len == whole.len: j2Ok else: j2CutData), $len
  # So do those before a bad length.
  let bad = file(first & be(7, 4) & "colr")
  doAssert bad.walkColours(refused(bad, j2BadBox)) ==
    Walked(specs: @[numbered(17)], status: j2BadBox)
  # One that runs to the end of the file is cut when it is too short.
  let last = before & lastBox("jp2h", first & lastBox("colr", Grey[8 .. ^2]))
  doAssert last.walkColours(refused(last, j2CutData)) ==
    Walked(specs: @[numbered(17)], status: j2CutData)

block workOfTheColours:
  # One unit a box, and a walk that a limit stops can go on.
  let data = file(ImageHeader & Grey & box("cdef", "") & enumerated(16))
  let wrapper = sound(data)
  doAssert data.walkColours(wrapper, work = 4).specs.len == 2
  doAssert data.walkColours(wrapper, work = 3) ==
    Walked(specs: @[numbered(17)], status: j2LimitReached)
  var
    cursor: ColourCursor
    spec: ColourSpec
    done = false
    numbers: seq[uint32] = @[]
  doAssert initColourCursor(data.toOpenArrayByte(0, data.high), wrapper, cursor) == j2Ok
  while not done:
    var budget: Budget
    doAssert initBudget(0, 1, 0, budget) == j2Ok
    if cursor.next(data.toOpenArrayByte(0, data.high), budget, spec, done) == j2Ok and
        not done:
      numbers.add spec.colour.number
  doAssert numbers == @[17'u32, 16]
  # A walk that was never started is over.
  var
    unstarted: ColourCursor
    budget: Budget
  doAssert initBudget(0, 0, 0, budget) == j2Ok
  doAssert unstarted.next([1'u8, 2], budget, spec, done) == j2Ok and done

block recordedBoxes:
  const Kinds = ["bpcc", "pclr", "cmap", "cdef", "res "]
  var children = ImageHeader & box("abcd", "unknown")
  for kind in Kinds:
    children.add box(kind, "first " & kind) & box(kind, "second")
  let data = file(children & Grey)
  let got = sound(data)
  for i, span in [
    got.bitDepths, got.palette, got.componentMap, got.channelDefinitions, got.resolution
  ]:
    doAssert data.text(span) == "first " & Kinds[i]
  doAssert got.colour.number == 17

  let empty = sound(file(ImageHeader & box("bpcc", "") & box("bpcc", "\x07")))
  doAssert empty.bitDepths.offset > 0 and empty.bitDepths.len == 0,
    "an empty box is told from a missing one"
  doAssert empty.palette == Span()

block topLevel:
  const Before = Signature & FileType
  let other = box("uuid", Example) & extendedBox("xml ", "<a/>") & box("ihdr", "")
  let data = Before & other & Header & other & Stream & box("jp2c", "second")
  doAssert sound(data).codestream.offset == (Before & other & Header & other).len + 8,
    "the first jp2c"
  doAssert sound(Before & Header & box("jp2h", "") & Stream).header.height == 9,
    "the first jp2h"
  for stray in 1 .. 7:
    let tail = "\x00".repeat(stray)
    discard sound(Before & Header & Stream & tail)
    discard sound(Before & Header & Stream & box("free", "") & tail)
  doAssert refused(Before & Stream & Header, j2BadBox) ==
    Wrapper(form: j2wJp2, brand: Jp2)
  let missing = refused(Before & Header & other, j2CutData)
  doAssert missing.header.height == 9 and missing.colour.number == 17, "no jp2c"
  doAssert refused(Before, j2CutData) == Wrapper(form: j2wJp2, brand: Jp2)
  let badLength = refused(Before & Header & be(7, 4) & "jp2c", j2BadBox)
  doAssert badLength.colour.number == 17
  let badChild = refused(file(ImageHeader & Grey & be(9, 4) & "cdef"), j2BadBox)
  doAssert badChild.colour.number == 17, "a child past the end of a whole jp2h"

block workLimit:
  # Six boxes, and the file type box's three words.
  const Needed = 6 + 3
  let data = file(ImageHeader & Grey)
  var wrapper: Wrapper
  doAssert data.unwrapped(wrapper, Needed) == j2Ok
  for work in 0 ..< Needed:
    doAssert data.unwrapped(wrapper, work) == j2LimitReached
    doAssert wrapper.codestream == Span()
  doAssert wrapper.colour.number == 17, "only the jp2c box was not paid for"
  let brands = typed("jp2 " & be(0, 4) & "jp2 ".repeat(1000))
  doAssert brands.unwrapped(wrapper, 1000) == j2LimitReached, "a long list is work"
  doAssert brands.unwrapped(wrapper, 1002 + 6) == j2Ok

block reused:
  var wrapper: Wrapper
  doAssert file(ImageHeader & profile("ICC")).unwrapped(wrapper) == j2Ok
  doAssert "GIF89a".unwrapped(wrapper) == j2NotJpeg2000 and wrapper == Wrapper()

block referencePictures:
  var pictures = 0
  for path in walkFiles(Fixtures / "*.jp2"):
    let data = readFile(path)
    var wrapper: Wrapper
    doAssert data.unwrapped(wrapper) == j2Ok, path
    doAssert wrapper.form == j2wJp2 and not wrapper.cut, path
    doAssert data.text(wrapper.codestream).startsWith("\xFF\x4F\xFF\x51"), path
    doAssert wrapper.header.width > 0 and wrapper.colour.kind != ckNone, path
    inc pictures
  doAssert pictures > 0
