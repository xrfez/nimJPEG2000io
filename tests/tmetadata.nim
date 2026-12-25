## Without metadata.nim the import fails. Broken on purpose, one at a time, each seen to fail
## here: the least length of a resolution box, each denominator, the order of the axes, the
## sign of the exponent and the side of the fraction its power goes to, the type of each
## resolution box, which of two counts, the stop when both are read, the reset of the record,
## the quiet end at a bad box, the limit, the empty walk of a bare codestream, the type of an
## XML and of a UUID box, the least length of a UUID box, the place of its data, and the end of
## the walk after a fault but not after a limit. For the association boxes: the type of 'asoc'
## and of 'lbl ', that a label counts only inside, the start on the content, and the cursor
## that is over after a refused start. A numerator of 0 let through, a short uuid box that ends
## the walk, a last one cut inside its id that is passed over, and an XML box that keeps the id
## it was given: each seen to fail. And an association box that runs to the end of the file,
## whose mark the walk inside it does not get.

import std/[assertions, math, options, strutils]
import nimJPEG2000io/[budget, jp2, metadata, types]

const
  Ample = 100_000
  Signature = "\x00\x00\x00\x0CjP  \x0D\x0A\x87\x0A"
  Stream = "\xFF\x4F\xFF\x51 and the rest of a codestream"
  Id = "0123456789abcdef"
  OtherId = "\x00\xFF\x01\xFE............"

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

const
  FileType = box("ftyp", "jp2 " & be(0, 4) & "jp2 ")
  ImageHeader = box("ihdr", "\x00\x00\x00\x09\x00\x00\x00\x01\x00\x01\x07\x07\x00\x00")
  Header = box("jp2h", ImageHeader)
  Start = Signature & FileType

proc workBudget(work: int64): Budget =
  ## Any charge of memory is refused.
  result = Budget()
  doAssert initBudget(0, work, 0, result) == j2Ok

type Fraction = (int, int, int) ## Numerator, denominator and exponent.

func fields(down, across: Fraction): string =
  ## The content of a resc or resd box: the vertical values first, the exponents last.
  be(uint64(down[0]), 2) & be(uint64(down[1]), 2) & be(uint64(across[0]), 2) &
    be(uint64(across[1]), 2) & char(down[2] and 0xFF) & char(across[2] and 0xFF)

proc readBox(
    content: string, resolutions: var Resolutions, work = int64(Ample)
): J2kStatus =
  ## Reads a 'res ' box as unwrap finds it, among the other boxes of a file.
  let data =
    Start & box("jp2h", ImageHeader & box("res ", content) & box("colr", "\x09")) &
    box("jp2c", Stream)
  var
    wrapper: Wrapper
    budget = workBudget(Ample)
  doAssert unwrap(data.toOpenArrayByte(0, data.high), budget, wrapper) == j2Ok
  doAssert wrapper.resolution.len == content.len
  budget = workBudget(work)
  result = readResolution(
    data.toOpenArrayByte(0, data.high), wrapper.resolution, budget, resolutions
  )

proc read(content: string): Resolutions =
  result = Resolutions()
  doAssert readBox(content, result) == j2Ok, "never a refusal of the picture"

proc only(content: string): Resolution =
  ## The capture resolution of a box with these fields.
  let got = read(box("resc", content))
  doAssert got.capture.isSome and got.display.isNone
  result = got.capture.get

func same(density: Density, want: Fraction): bool =
  int(density.numerator) == want[0] and int(density.denominator) == want[1] and
    int(density.exponent) == want[2]

const
  Down = (300, 7, 1)
  Across = (11, 4, -2)
  Plain = fields(Down, Across)
  Other = fields((1, 1, 0), (2, 1, 0))

block whichResolutions:
  let
    capture = box("resc", Plain)
    display = box("resd", Other)
    first = only(Plain)
  doAssert first.down.same(Down) and first.across.same(Across)
  doAssert first.down.perMetre == 3000 / 7 and first.across.perMetre == 0.0275

  let shown = read(display)
  doAssert shown.capture.isNone
  doAssert shown.display.get.down.perMetre == 1 and
    shown.display.get.across.perMetre == 2
  for both in [
    capture & display,
    display & capture,
    box("free", "") & display & box("resx", Plain) & capture & box("resc", Other),
  ]:
    let got = read(both)
    doAssert got.capture == some(first) and got.display == shown.display
  for neither in ["", box("free", Plain), box("RESC", Plain)]:
    doAssert read(neither) == Resolutions()

block noBox:
  # The span that unwrap leaves for a file without the box, and spans of other data.
  let data = [1'u8, 2, 3]
  for span in [
    Span(),
    Span(offset: 40, len: 12),
    Span(offset: 1, len: high(int64)),
    Span(offset: high(int64), len: 1),
    Span(offset: -1, len: 2),
    Span(offset: 1, len: -2),
  ]:
    var
      budget = workBudget(0)
      got = read(box("resc", Plain))
    doAssert readResolution(data, span, budget, got) == j2Ok
    doAssert got == Resolutions(), "filled anew"

block twiceTheSame:
  # The first that can be used counts.
  let first = only(Plain)
  for (kind, isCapture) in [("resc", true), ("resd", false)]:
    for before in ["", box(kind, ""), box(kind, fields((1, 0, 0), (1, 1, 0)))]:
      let got = read(before & box(kind, Plain) & box(kind, Other))
      let (mine, others) =
        if isCapture:
          (got.capture, got.display)
        else:
          (got.display, got.capture)
      doAssert mine == some(first) and others.isNone, kind

block exponents:
  for exponent in -128 .. 127:
    let got = only(fields((65535, 1, exponent), (1, 65535, exponent)))
    for (density, scale) in [(got.down, 65535.0), (got.across, 1 / 65535)]:
      doAssert int(density.exponent) == exponent
      doAssert density.perMetre.classify == fcNormal, $exponent
      # Compared by logarithms, so that no power of ten is worked out twice.
      let want = log10(scale) + float64(exponent)
      doAssert abs(log10(density.perMetre) - want) < 1e-10, $exponent
  let opposite = only(fields((1, 1, 127), (1, 1, -128)))
  doAssert opposite.down.perMetre > 0.99e127 and opposite.across.perMetre < 1.01e-128

block dotsAnInch:
  # An inch is 0.0254 metres.
  for fraction in [(30000, 254, 2), (3000, 254, 3), (30000, 2540, 3)]:
    let got = only(fields(fraction, fraction))
    doAssert got.down.perMetre == 3_000_000 / 254 and got.across == got.down, $fraction
    doAssert abs(got.down.perMetre * 0.0254 - 300) < 1e-9

block zeros:
  # A denominator of 0 on either axis, and on both.
  for (down, across) in [
    ((1, 0, 0), (1, 1, 0)),
    ((1, 1, 0), (1, 0, 0)),
    ((1, 0, 0), (1, 0, 0)),
    ((0, 0, 0), (0, 0, 0)),
    # And a numerator of 0, on either axis.
    ((0, 1, 127), (1, 1, 0)),
    ((1, 1, 0), (0, 9, -128)),
  ]:
    let got = read(box("resc", fields(down, across)) & box("resd", Plain))
    doAssert got.capture.isNone and got.display.isSome, $down & $across

block everyPrefixOfResolutions:
  for len in 0 ..< Plain.len:
    # The box itself is whole, with fewer fields than it should have.
    let got = read(box("resc", Plain[0 ..< len]) & box("resd", Plain))
    doAssert got.capture.isNone and got.display.isSome, $len
  doAssert only(Plain & "more") == only(Plain), "bytes after the fields are ignored"

  let whole = box("resc", Plain) & box("resd", Other)
  for len in 0 ..< whole.len:
    # The box that holds them ends inside one of them.
    let got = read(whole[0 ..< len])
    doAssert got.capture.isSome == (len >= 18) and got.display.isNone, $len
  for length in [0'u64, 7, 37, 0xFFFF_FFFF'u64]:
    let bad = be(length, 4) & "resd" & Plain
    let got = read(box("resc", Plain) & bad & box("resd", Plain))
    doAssert got.capture.isSome and got.display.isNone, "ends at length " & $length

block workOfResolutions:
  let content = box("free", "") & box("resc", Plain) & box("resd", Other)
  for work in 0 ..< 3:
    var got = Resolutions()
    doAssert readBox(content, got, work) == j2LimitReached
    doAssert got.capture.isSome == (work == 2) and got.display.isNone,
      "what was read stays"
  var got = Resolutions()
  doAssert readBox(content & box("free", "").repeat(100), got, 3) == j2Ok,
    "nothing is read once both are there"
  doAssert got.capture.isSome and got.display.isSome

type
  Item = object ## A box that the walk gave, with its bytes.
    kind: MetadataKind
    id, text: string

  Walked = object
    items: seq[Item]
    status: J2kStatus

func xml(text: string): Item =
  Item(kind: mkXml, id: "\0".repeat(16), text: text)

func uuid(id, text: string): Item =
  Item(kind: mkUuid, id: id, text: text)

proc drain(data: string, cursor: var MetadataCursor, work = int64(Ample)): Walked =
  ## Walks to the end, and once past it.
  result = Walked(items: @[], status: j2Ok)
  # No box has this id, so that one that keeps what it was given is seen.
  var other: array[16, byte]
  for value in other.mitems:
    value = 0xAA
  let Untouched = MetadataBox(kind: mkUuid, id: other, data: Span(offset: -1, len: -1))
  var
    budget = workBudget(work)
    done = false
  while result.status == j2Ok and not done:
    var item = Untouched
    result.status = cursor.next(data.toOpenArrayByte(0, data.high), budget, item, done)
    if result.status == j2Ok and not done:
      let start = int(item.data.offset)
      var id = ""
      for value in item.id:
        id.add char(value)
      result.items.add Item(
        kind: item.kind, id: id, text: data[start ..< start + int(item.data.len)]
      )
    else:
      doAssert item == Untouched, "no box beside an end or a fault"
  doAssert done == (result.status != j2LimitReached)
  if done:
    var item = Untouched
    doAssert cursor.next(data.toOpenArrayByte(0, data.high), budget, item, done) == j2Ok
    doAssert done and item == Untouched, "the end is the end, after a fault too"

proc walk(data: string, form = j2wJp2, work = int64(Ample)): Walked =
  ## Walks the top level.
  var cursor: MetadataCursor
  doAssert initMetadataCursor(data.toOpenArrayByte(0, data.high), form, cursor) == j2Ok
  result = drain(data, cursor, work)

proc sound(data: string): seq[Item] =
  let got = walk(data)
  doAssert got.status == j2Ok, $got.status
  result = got.items

block byTheirPlace:
  let
    link = box("uinf", box("ulst", "\x00\x01" & Id) & box("url ", "\0\0\0\0x\0"))
    file =
      Start & box("xml ", "<a/>") & Header & box("uuid", Id & "one") & link &
      extendedBox("xml ", "<b/>") & box("jp2c", Stream) & box("what", "xml ") &
      box("xml ", "") & box("jp2c", Stream) & box("uuid", OtherId)
    want = @[xml("<a/>"), uuid(Id, "one"), xml("<b/>"), xml(""), uuid(OtherId, "")]
  doAssert sound(file) == want
  doAssert sound(file & lastBox("xml ", "<c/>")) == want & xml("<c/>")
  doAssert sound(file & lastBox("uuid", Id & "end")) == want & uuid(Id, "end")
  doAssert sound(file & lastBox("xml ", "")) == want & xml("")

  # The form is unwrap's, also for a file of another brand.
  var
    wrapper: Wrapper
    budget = workBudget(Ample)
  doAssert unwrap(file.toOpenArrayByte(0, file.high), budget, wrapper) == j2Ok
  for form in [wrapper.form, j2wJpx, j2wUnknown]:
    doAssert walk(file, form) == Walked(items: want, status: j2Ok), $form

block insideOthers:
  # Only the top level counts.
  let header = box("jp2h", ImageHeader & box("xml ", "<a/>") & box("uuid", Id))
  doAssert sound(Start & header & box("jp2c", Stream)).len == 0

block codestreamToTheEnd:
  let before = Start & box("xml ", "<a/>") & Header
  doAssert sound(before & lastBox("jp2c", Stream & box("xml ", "<b/>"))) ==
    @[xml("<a/>")], "what follows belongs to the codestream"

block bareCodestream:
  for data in [Stream, "\xFF\x4F\xFF\x51", "\xFF\x4F\xFF\x51" & box("xml ", "<a/>")]:
    var
      wrapper: Wrapper
      budget = workBudget(0)
    doAssert unwrap(data.toOpenArrayByte(0, data.high), budget, wrapper) == j2Ok
    doAssert walk(data, wrapper.form, work = 0) == Walked(items: @[], status: j2Ok)
  doAssert walk("", j2wUnknown, work = 0) == Walked(items: @[], status: j2Ok)

block neverStarted:
  var
    cursor: MetadataCursor
    budget = workBudget(0)
    item: MetadataBox
    done = false
  doAssert cursor.next([1'u8, 2, 3], budget, item, done) == j2Ok and done

block badLengths:
  let before = Start & box("xml ", "<a/>") & box("uuid", Id)
  for length in 2'u64 .. 7'u64:
    for kind in ["xml ", "uuid", "what"]:
      let got = walk(before & be(length, 4) & kind & box("xml ", "<b/>"))
      doAssert got.status == j2BadBox and got.items.len == 2, $length & kind

block everyPrefixOfTheFile:
  let boxes = [
    Signature,
    FileType,
    box("xml ", "<a/>"),
    Header,
    extendedBox("uuid", Id & "data"),
    box("jp2c", Stream),
    box("xml ", "<b/>"),
    box("uuid", OtherId),
  ]
  let file = boxes.join
  let all = sound(file)
  doAssert all.len == 4
  var
    before, given = 0
    current = 0
  for len in 0 .. file.len:
    if len == before + boxes[current].len:
      before = len
      given += int(boxes[current][4 .. 7] in ["xml ", "uuid"])
      current = min(current + 1, boxes.high)
    # Between two boxes nothing tells that more should come.
    let got = walk(file[0 ..< len])
    doAssert got.status == (if len == before: j2Ok else: j2CutData), $len
    doAssert got.items == all[0 ..< given], "what was given stays: " & $len

block workFollowsTheBoxes:
  # A thousand boxes, each given once, and as many to pass over, without any memory.
  let data =
    Signature & box("xml ", "").repeat(1000) & box("free", "").repeat(1000) &
    box("uuid", Id)
  let got = walk(data, work = 2002)
  doAssert got.status == j2Ok and got.items.len == 1001
  let short = walk(data, work = 2001)
  doAssert short.status == j2LimitReached and short.items.len == 1000

block onwardAfterALimit:
  let data = box("xml ", "<a/>") & box("free", "") & box("xml ", "<b/>")
  var
    cursor: MetadataCursor
    item: MetadataBox
    done = false
    starts: seq[int64] = @[]
  doAssert initMetadataCursor(data.toOpenArrayByte(0, data.high), j2wJp2, cursor) == j2Ok
  while not done:
    var budget = workBudget(0)
    doAssert cursor.next(data.toOpenArrayByte(0, data.high), budget, item, done) in
      {j2LimitReached, j2Ok}
    if not done:
      budget = workBudget(1)
      let status = cursor.next(data.toOpenArrayByte(0, data.high), budget, item, done)
      if status == j2Ok:
        starts.add item.data.offset
      else:
        doAssert status == j2LimitReached and not done
  doAssert starts == @[8'i64, 28]

proc tree(data: string, cursor: var MetadataCursor, status = j2Ok): string =
  ## Every box from here down, each association with what it holds. Every walk must end
  ## with `status` or j2Ok; a fault is written where it ends a walk.
  result = ""
  var
    budget = workBudget(Ample)
    item: MetadataBox
    done = false
  while not done:
    let got = cursor.next(data.toOpenArrayByte(0, data.high), budget, item, done)
    doAssert got in {j2Ok, status}, $got
    if got != j2Ok:
      result.add "!"
    elif not done:
      let text = data[int(item.data.offset) ..< int(item.data.offset + item.data.len)]
      case item.kind
      of mkXml:
        result.add "xml:" & text & " "
      of mkLabel:
        result.add "lbl:" & text & " "
      of mkUuid:
        result.add "uuid:" & text & " "
      of mkAssociation:
        var inner: MetadataCursor
        doAssert initMetadataCursor(data.toOpenArrayByte(0, data.high), item, inner) ==
          j2Ok
        result.add "asoc[" & tree(data, inner, status) & "] "

proc fileTree(data: string, status = j2Ok): string =
  var cursor: MetadataCursor
  doAssert initMetadataCursor(data.toOpenArrayByte(0, data.high), j2wJp2, cursor) == j2Ok
  result = tree(data, cursor, status)

const
  # As GMLJP2 lays its XML out (T.801 M.11.11 and M.11.13).
  Instance = box("asoc", box("lbl ", "a.gml") & box("xml ", "<gml/>"))
  Association = box("asoc", box("lbl ", "gml.data") & Instance)
  Seen = "asoc[lbl:gml.data asoc[lbl:a.gml xml:<gml/> ] ] "

block shortIds:
  # Passed over, like a box of another type, with a unit of work all the same.
  let before = Start & box("xml ", "<a/>")
  for len in 0 .. 15:
    let short = Id[0 ..< len]
    for file in [
      before & box("uuid", short) & box("xml ", "<b/>"),
      before & extendedBox("uuid", short) & box("xml ", "<b/>"),
    ]:
      doAssert sound(file) == @[xml("<a/>"), xml("<b/>")], $len
      doAssert fileTree(box("asoc", box("uuid", short) & box("xml ", "c"))) ==
        "asoc[xml:c ] "
    # A written length that the file does not reach is cut, whatever the id.
    let cutShort = walk(before & be(24, 4) & "uuid" & short)
    doAssert cutShort == Walked(items: @[xml("<a/>")], status: j2CutData), $len
    # A box that runs to the end of the file has no length to say that it is whole.
    let last = walk(before & lastBox("uuid", short))
    doAssert last == Walked(items: @[xml("<a/>")], status: j2CutData), $len
  doAssert sound(before & box("uuid", Id) & box("xml ", "<b/>")) ==
    @[xml("<a/>"), uuid(Id, ""), xml("<b/>")]
  doAssert sound(before & lastBox("uuid", Id)) == @[xml("<a/>"), uuid(Id, "")]
  # Where the data itself starts as such a box does, the box inside still has a length.
  doAssert fileTree(lastBox("asoc", box("uuid", ""))) == "asoc[] "

block associations:
  let file = Start & Association & Header & box("jp2c", Stream) & Association
  doAssert fileTree(file) == Seen & Seen
  doAssert fileTree(Start & lastBox("asoc", Instance)) ==
    "asoc[asoc[lbl:a.gml xml:<gml/> ] ] "

  # Other boxes inside are passed over, and a label outside an association box.
  let others = box(
    "asoc",
    box("nlst", "\0\0\0\0") & box("uuid", Id & "u") & box("free", "x") &
      box("jp2c", Stream) & extendedBox("lbl ", "long"),
  )
  doAssert fileTree(Start & box("lbl ", "top") & others) == "asoc[uuid:u lbl:long ] "
  doAssert fileTree(Start & box("asoc", "")) == "asoc[] "

block cutAssociations:
  # The top level gives no box that is not whole.
  let before = Start & box("xml ", "<a/>")
  for len in 1 ..< Association.len:
    let got = walk(before & Association[0 ..< len])
    doAssert got == Walked(items: @[xml("<a/>")], status: j2CutData), $len

block childPastTheEnd:
  # Inside a whole box, a child that passes its end is a bad length, not missing bytes.
  # So is a box of length 0: only one that runs to the end of the file may hold such a box.
  let
    lying = be(200, 4) & "xml " & "<a/>"
    short = "\0\0\0"
    endless = lastBox("xml ", "<a/>")
  for child in [lying, short, endless]:
    let file = Start & box("asoc", box("lbl ", "x") & child) & box("xml ", "y")
    doAssert fileTree(file, j2BadBox) == "asoc[lbl:x !] xml:y ", child
    let last = Start & box("asoc", box("lbl ", "x") & child)
    doAssert fileTree(last, j2BadBox) == "asoc[lbl:x !] ", child

block associationToTheEnd:
  # It has no written length, so what is missing inside it was cut (T.800 I.4).
  let
    label = box("lbl ", "x")
    inner = box("asoc", box("lbl ", "y") & box("xml ", "<a/>"))
    before = Start & lastBox("asoc", label)
  doAssert fileTree(before & inner) == "asoc[lbl:x asoc[lbl:y xml:<a/> ] ] "
  for len in 1 ..< inner.len:
    doAssert fileTree(before & inner[0 ..< len], j2CutData) == "asoc[lbl:x !] ", $len
  # Its last child may have the length 0 too, and hold such a box in turn.
  let deep = lastBox("asoc", box("lbl ", "y") & lastBox("xml ", "<a/>"))
  doAssert fileTree(before & deep) == "asoc[lbl:x asoc[lbl:y xml:<a/> ] ] "
  doAssert fileTree(before & lastBox("uuid", Id[0 .. 14]), j2CutData) == "asoc[lbl:x !] "
  doAssert fileTree(before & be(7, 4) & "xml ", j2BadBox) == "asoc[lbl:x !] "

block spanOutside:
  let data = box("xml ", "<a/>")
  for (content, status) in [
    (Span(offset: 0, len: 13), j2CutData),
    (Span(offset: high(int64), len: 1), j2CutData),
    (Span(offset: -1, len: 2), j2InvalidRequest),
    (Span(offset: 2, len: -1), j2InvalidRequest),
  ]:
    var cursor: MetadataCursor
    doAssert initMetadataCursor(data.toOpenArrayByte(0, data.high), j2wJp2, cursor) ==
      j2Ok
    let outside = MetadataBox(kind: mkAssociation, data: content)
    doAssert initMetadataCursor(data.toOpenArrayByte(0, data.high), outside, cursor) ==
      status
    doAssert drain(data, cursor) == Walked(items: @[], status: j2Ok), "over"

block deepAssociations:
  # A million boxes, each inside the one before: one unit of work for each start.
  const Depth = 1_000_000
  var data = newStringOfCap(8 * Depth)
  for level in 0 ..< Depth:
    data.add be(uint64(8 * (Depth - level)), 4)
    data.add "asoc"
  var
    cursor: MetadataCursor
    item: MetadataBox
    done = false
    levels = 0
  doAssert initMetadataCursor(data.toOpenArrayByte(0, data.high), j2wJp2, cursor) == j2Ok
  while not done:
    var budget = workBudget(1)
    doAssert cursor.next(data.toOpenArrayByte(0, data.high), budget, item, done) == j2Ok
    if not done:
      inc levels
      doAssert initMetadataCursor(data.toOpenArrayByte(0, data.high), item, cursor) ==
        j2Ok
  doAssert levels == Depth
