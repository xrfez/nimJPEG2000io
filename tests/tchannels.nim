## Without channels.nim the import fails. Broken on purpose, one at a time, each seen to fail
## here: the least and most entries of a palette, its columns, their depths and its length, a
## palette without cmap, the length of cmap, the component, the column and the way of an entry,
## the rows of cdef, their number against the box and their channel, one channel a colour, one
## opacity of either sort, a row said twice, what those rules leave out, each of the two
## opacity refusals and their place after the others, channels and colours past the last
## number, the number of colours of each colour space and the least length of a profile, a
## bare codestream, the opacity of an opct box, its two types, its place before cdef and its
## length, each charge, the release of the memory that only the check of cdef needs,
## each refused feature, the rule of one channel a colour in a JPX file, and the reset of the list.

import std/[assertions, os, sequtils, strutils]
import nimJPEG2000io/[budget, channels, grid, jp2, types]

const
  Fixtures = currentSourcePath().parentDir / "fixtures"
  Ample = 1 shl 20
  None = 65535 ## The association with no colour.
  Unspecified = 65535 ## The type of a channel that is not told.
  SourceBytes = sizeof(ChannelSource)
  RowBytes = sizeof(J2kChannel)
  ClaimBytes = 12 ## What a row of cdef takes while the rows are compared.

type
  Boxes = object ## The contents of the boxes. A missing one is "-".
    bpcc = "-"
    pclr = "-"
    cmap = "-"
    cdef = "-"
    opct = "-"
    colour: Colour ## Of the colr box, not a content.

  Outcome = object
    status: J2kStatus
    channels: Channels
    feature: J2kFeature

func be(value, width: int): string =
  result = ""
  for i in countdown(width - 1, 0):
    result.add char((value shr (i * 8)) and 0xFF)

func cmap(entries: openArray[(int, int, int)]): string =
  ## Component, MTYP and palette column of each channel.
  result = ""
  for (component, kind, column) in entries:
    result.add be(component, 2) & be(kind, 1) & be(column, 1)

func cdef(rows: openArray[(int, int, int)]): string =
  ## Channel, type and association of each row.
  result = be(rows.len, 2)
  for (channel, kind, association) in rows:
    result.add be(channel, 2) & be(kind, 2) & be(association, 2)

func canvas(depths: varargs[int]): Canvas =
  ## One component for each depth, a negative one for signed samples.
  result =
    Canvas(image: Rect(x1: 1, y1: 1), tileWidth: 1, tileHeight: 1, components: @[])
  for depth in depths:
    result.components.add Component(
      dx: 1, dy: 1, precision: abs(depth), signed: depth < 0
    )

func profile(space: string, len = 128): string =
  ## An ICC profile of `len` bytes, with its colour space at bytes 16 to 19.
  result = ("\0".repeat(16) & space & "\0".repeat(128))[0 ..< len]

func enumerated(number: uint32): Colour =
  Colour(kind: ckEnumerated, number: number)

func placed(boxes: Boxes, form: J2kWrapper, wrapper: var Wrapper): string =
  ## The bytes of a file that holds the boxes, and what unwrap records of them.
  result = "before"
  wrapper = Wrapper(form: form, colour: boxes.colour)
  for (content, span) in [
    (boxes.bpcc, addr wrapper.bitDepths),
    (boxes.pclr, addr wrapper.palette),
    (boxes.cmap, addr wrapper.componentMap),
    (boxes.cdef, addr wrapper.channelDefinitions),
    (boxes.opct, addr wrapper.opacity),
  ]:
    if content != "-":
      span[] = Span(offset: result.len, len: content.len)
      result.add content
  # Fields read past a box's end would find these.
  result.add "\x00\x01".repeat(16)

proc read(
    boxes: Boxes, canvas: Canvas, form = j2wJp2, memory = Ample, work = Ample
): Outcome =
  var
    wrapper: Wrapper
    budget: Budget
  let data = placed(boxes, form, wrapper)
  doAssert initBudget(memory, work, 0, budget) == j2Ok
  result = Outcome()
  result.status = readChannels(
    data.toOpenArrayByte(0, data.high),
    wrapper,
    canvas,
    budget,
    result.channels,
    result.feature,
  )

proc sound(boxes: Boxes, canvas: Canvas, form = j2wJp2): Channels =
  let got = read(boxes, canvas, form)
  doAssert got.status == j2Ok, $got
  doAssert got.feature == j2fUnspecified
  result = got.channels

proc refused(boxes: Boxes, canvas: Canvas, feature: J2kFeature): Channels =
  ## The channels of a picture that is told in full and refused.
  let got = read(boxes, canvas)
  doAssert got.status == j2UnsupportedFeature, $got
  doAssert got.feature == feature and feature in ChannelsUnsupportedFeatures
  result = got.channels

proc bad(boxes: Boxes, canvas: Canvas, message: string) =
  let got = read(boxes, canvas)
  doAssert got.status == j2BadBox, message & ": " & $got
  doAssert got.feature == j2fUnspecified, message

func direct(component, depth: int, signed = false): ChannelSource =
  ChannelSource(component: component, column: NoColumn, depth: depth, signed: signed)

func row(channel: int, kind: J2kChannelKind, association: int): J2kChannel =
  J2kChannel(index: channel, kind: kind, association: uint16(association))

func colour(channel, number: int): J2kChannel =
  row(channel, j2chColour, number)

func unspecified(channel: int): J2kChannel =
  row(channel, j2chUnspecified, None)

const
  # Three entries of three columns: 8 bits, 10 bits in two bytes, and 1 bit, signed.
  Mixed = "\x00\x03" & "\x03" & "\x07\x09\x80" & "abbcdeefghhi"
  Mapped = cmap([(0, 1, 0), (0, 1, 1), (0, 1, 2)])

block withoutBoxes:
  let grey = sound(Boxes(), canvas(8))
  doAssert grey.sources == @[direct(0, 8)]
  doAssert grey.definitions == @[colour(0, 1)]
  doAssert grey.palette == Palette()

  let rgb = sound(Boxes(), canvas(8, -12, 38))
  doAssert rgb.sources == @[direct(0, 8), direct(1, 12, signed = true), direct(2, 38)]
  doAssert rgb.definitions == @[colour(0, 1), colour(1, 2), colour(2, 3)]

proc coloured(colour: Colour, profile: string, components: int): seq[J2kChannel] =
  ## The rows of a picture without cdef, of one colour box.
  var
    budget: Budget
    channels: Channels
    feature: J2kFeature
    wrapper = Wrapper(form: j2wJp2, colour: colour)
  if colour.kind == ckProfile:
    wrapper.colour.profile = Span(offset: 1, len: profile.len)
  # A field read past the profile's end would find a colour space here.
  let data = "." & profile & "\0".repeat(16 - min(16, profile.len)) & "GRAY"
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  doAssert readChannels(
    data.toOpenArrayByte(0, data.high),
    wrapper,
    canvas(newSeqWith(components, 8)),
    budget,
    channels,
    feature,
  ) == j2Ok
  result = channels.definitions

func colours(count, channels: int): seq[J2kChannel] =
  ## `count` colours in their order, then channels that hold none.
  result = @[]
  for i in 0 ..< channels:
    result.add(
      if i < count:
        colour(i, i + 1)
      else:
        unspecified(i)
    )

block coloursOfTheSpace:
  let byProfile = Colour(kind: ckProfile)
  for (number, space, count) in [(17'u32, "GRAY", 1), (16'u32, "RGB ", 3)]:
    for channels in [count, count + 1, count + 3]:
      doAssert coloured(enumerated(number), "", channels) == colours(count, channels),
        $number & " with " & $channels
      doAssert coloured(byProfile, profile(space), channels) == colours(count, channels),
        space & " with " & $channels
  doAssert coloured(enumerated(18), "", 4) == colours(3, 4), "sYCC"
  for space in ["XYZ ", "Lab ", "Luv ", "YCbr", "Yxy ", "HSV ", "HLS ", "CMY "]:
    doAssert coloured(byProfile, profile(space), 4) == colours(3, 4), space
  doAssert coloured(byProfile, profile("CMYK"), 5) == colours(4, 5)
  doAssert coloured(byProfile, profile("GRAY", 20), 2) == colours(1, 2)
  # Without a number of colours every channel is told as one.
  for len in [0, 16, 19]:
    doAssert coloured(byProfile, profile("GRAY", len), 4) == colours(4, 4),
      "cut to " & $len
  doAssert coloured(byProfile, profile("Luv"), 4) == colours(4, 4), "no such space"
  for number in [2'u32, 5, 6, 7, 8, 10, 27, high(uint32)]:
    doAssert coloured(enumerated(number), "", 5) == colours(5, 5),
      $number & " is reserved"
  doAssert coloured(Colour(), "", 4) == colours(4, 4)

block enumeratedSpaces:
  # Every number of T.800 Table I.10 and T.801 Table M.25. Fewer channels than colours are all
  # told as colours.
  const Counts = [
    (0'u32, 1),
    (1'u32, 3),
    (3'u32, 3),
    (4'u32, 3),
    (9'u32, 3),
    (11'u32, 3),
    (12'u32, 4),
    (13'u32, 4),
    (14'u32, 3),
    (15'u32, 1),
    (16'u32, 3),
    (17'u32, 1),
    (18'u32, 3),
    (19'u32, 3),
    (20'u32, 3),
    (21'u32, 3),
    (22'u32, 3),
    (23'u32, 3),
    (24'u32, 3),
    (25'u32, 3),
    (26'u32, 1),
  ]
  for (number, count) in Counts:
    for channels in 1 .. 5:
      doAssert coloured(enumerated(number), "", channels) ==
        colours(min(count, channels), channels), $number & " with " & $channels

block bareCodestream:
  let got = sound(Boxes(), canvas(8, 8, -16), j2wCodestream)
  doAssert got.sources == @[direct(0, 8), direct(1, 8), direct(2, 16, signed = true)]
  doAssert got.definitions == @[unspecified(0), unspecified(1), unspecified(2)]
  for form in [j2wJpx, j2wUnknown]:
    doAssert sound(Boxes(), canvas(8), form).definitions == @[colour(0, 1)],
      "a file of another brand has a wrapper"

block codestreamsDepths:
  # bpcc never counts: the codestream has the depths, and as many as there are components.
  let want = sound(Boxes(), canvas(8, -12))
  for bpcc in ["\x07\x8B", "\x0F\x0F", "", "\x07", "\x07\x8B\x07", "\x7F\xFF"]:
    doAssert sound(Boxes(bpcc: bpcc), canvas(8, -12)) == want

block definitions:
  let grey = canvas(8)
  let rgb = canvas(8, 8, 8)
  let rgba = canvas(8, 8, 8, 1)
  const Colours = [(0, 0, 1), (1, 0, 2), (2, 0, 3)]
  doAssert sound(Boxes(cdef: cdef([(0, 0, 1)])), grey) == sound(Boxes(), grey)
  doAssert sound(Boxes(cdef: cdef(Colours)), rgb) == sound(Boxes(), rgb)

  for (kind, want, feature) in [
    (1, j2chOpacity, j2fOpacity), (2, j2chPremultipliedOpacity, j2fPremultipliedOpacity)
  ]:
    for association in [0, 1, 3, None]: # The picture, one colour, no colour.
      let got =
        refused(Boxes(cdef: cdef(@Colours & (3, kind, association))), rgba, feature)
      doAssert got.sources[3] == direct(3, 1)
      doAssert got.definitions ==
        @[colour(0, 1), colour(1, 2), colour(2, 3), row(3, want, association)]
    let greyAlpha =
      refused(Boxes(cdef: cdef([(0, 0, 1), (1, kind, 0)])), canvas(8, 8), feature)
    doAssert greyAlpha.definitions == @[colour(0, 1), row(1, want, 0)]

  # The rows keep the file's order, which says nothing about the channels' order.
  let shuffled = refused(
    Boxes(cdef: cdef([(3, 1, 0), (2, 0, 3), (0, 0, 1), (1, 0, 2)])), rgba, j2fOpacity
  )
  doAssert shuffled.definitions ==
    @[row(3, j2chOpacity, 0), colour(2, 3), colour(0, 1), colour(1, 2)]

  # T.800 I.5.3.6 has this example: one opacity for red and green, another for blue.
  let two = refused(
    Boxes(cdef: cdef(@Colours & @[(3, 1, 1), (3, 1, 2), (4, 1, 3)])),
    canvas(8, 8, 8, 8, 8),
    j2fOpacity,
  )
  doAssert two.definitions[3 .. ^1] ==
    @[row(3, j2chOpacity, 1), row(3, j2chOpacity, 2), row(4, j2chOpacity, 3)]

  # A colour channel of the whole picture, or of none, stands in no order.
  for association in [0, None]:
    doAssert sound(Boxes(cdef: cdef([(0, 0, association)])), grey).definitions ==
      @[row(0, j2chColour, association)]

block unspecifiedChannels:
  let two = canvas(8, 8)
  for kind in [3, 65534, Unspecified]:
    let got = sound(Boxes(cdef: cdef([(0, 0, 1), (1, kind, 7)])), two)
    doAssert got.definitions == @[colour(0, 1), row(1, j2chUnspecified, 7)]
  let leftOut = refused(Boxes(cdef: cdef([(1, 1, 0)])), canvas(8, 8, 8), j2fOpacity)
  doAssert leftOut.definitions ==
    @[row(1, j2chOpacity, 0), unspecified(0), unspecified(2)],
    "a channel without a row gets one"

block opacityNamedLast:
  # What the module refuses otherwise wins over opacity, and opacity over premultiplied.
  let
    opaque = cdef([(0, 0, 1), (1, 1, 0)])
    swapped = cdef([(0, 1, 0), (1, 0, 1)])
    both = cdef([(0, 0, 1), (1, 2, 1), (2, 1, None)])
  discard refused(Boxes(pclr: Mixed, cmap: Mapped, cdef: opaque), canvas(8), j2fPalette)
  discard refused(
    Boxes(cmap: cmap([(0, 0, 0), (0, 0, 0)]), cdef: opaque),
    canvas(8),
    j2fComponentMapping,
  )
  discard refused(Boxes(cdef: swapped), canvas(8, 8), j2fChannelDefinition)
  let got = refused(Boxes(cdef: both), canvas(8, 8, 8), j2fOpacity)
  doAssert got.definitions.len == 3, "the list stays whole"

block opacityBox:
  # The last channel of a layer is its opacity, and the others are colours (T.801 M.11.7.6).
  func last(channel: int, kind: J2kChannelKind): J2kChannel =
    row(channel, kind, 0)
  let depths = canvas(8, 8, 8)
  for (content, feature, kind) in [
    ("\0", j2fOpacity, j2chOpacity),
    ("\1", j2fPremultipliedOpacity, j2chPremultipliedOpacity),
    ("\0more", j2fOpacity, j2chOpacity),
  ]:
    doAssert refused(Boxes(opct: content), depths, feature).definitions ==
      @[colour(0, 1), colour(1, 2), last(2, kind)]
    doAssert refused(Boxes(opct: content), canvas(8), feature).definitions ==
      @[last(0, kind)]
    # A cdef box does not count beside it.
    let both = Boxes(opct: content, cdef: cdef([(0, 0, 3), (1, 0, 2), (2, 0, 1)]))
    doAssert refused(both, depths, feature).definitions.len == 3
  # The channels are those of the mapping.
  let mapped = Boxes(opct: "\0", cmap: cmap([(0, 0, 0), (1, 0, 0)]))
  doAssert refused(mapped, depths, j2fComponentMapping).definitions ==
    @[colour(0, 1), last(1, j2chOpacity)]
  # Past the colours of the space a channel before the opacity is unspecified.
  doAssert refused(Boxes(opct: "\0", colour: enumerated(17)), depths, j2fOpacity).definitions ==
    @[colour(0, 1), unspecified(1), last(2, j2chOpacity)]
  # A chroma key makes no channel.
  doAssert sound(Boxes(opct: "\2\1\0"), depths).definitions ==
    @[colour(0, 1), colour(1, 2), colour(2, 3)]
  bad(Boxes(opct: ""), depths, "no type")
  for work in 0 ..< 6:
    doAssert read(Boxes(opct: "\0"), depths, work = work).status == j2LimitReached
  doAssert read(Boxes(opct: "\0"), depths, work = 6).status == j2UnsupportedFeature

block changedOrder:
  let rgb = canvas(8, 9, 10)
  let bgr = refused(
    Boxes(cdef: cdef([(0, 0, 3), (1, 0, 2), (2, 0, 1)])), rgb, j2fChannelDefinition
  )
  doAssert bgr.definitions == @[colour(0, 3), colour(1, 2), colour(2, 1)]
  doAssert bgr.sources == @[direct(0, 8), direct(1, 9), direct(2, 10)],
    "the channels stay in the file's order"
  # Opacity first moves every colour, and so does one channel for two colours.
  discard refused(
    Boxes(cdef: cdef([(0, 1, 0), (1, 0, 1)])), canvas(8, 8), j2fChannelDefinition
  )
  discard
    refused(Boxes(cdef: cdef([(0, 0, 1), (0, 0, 2)])), canvas(8), j2fChannelDefinition)

block palettes:
  let got = refused(Boxes(pclr: Mixed, cmap: Mapped), canvas(4), j2fPalette)
  doAssert got.sources ==
    @[
      ChannelSource(component: 0, column: 0, depth: 8, offset: 0),
      ChannelSource(component: 0, column: 1, depth: 10, offset: 1),
      ChannelSource(component: 0, column: 2, depth: 1, signed: true, offset: 3),
    ]
  doAssert got.definitions == @[colour(0, 1), colour(1, 2), colour(2, 3)]
  doAssert got.palette ==
    Palette(entries: 3, entryBytes: 4, values: Span(offset: "before".len + 6, len: 12))

  # A column after another, beside a component of its own, with opacity.
  let boxes = Boxes(
    pclr: Mixed & "trailing",
    cmap: cmap([(1, 1, 2), (0, 0, 0), (1, 1, 0)]),
    cdef: cdef([(0, 0, 1), (1, 1, 0), (2, 0, 2)]),
  )
  let mixed = refused(boxes, canvas(-5, 2), j2fPalette)
  doAssert mixed.sources ==
    @[
      ChannelSource(component: 1, column: 2, depth: 1, signed: true, offset: 3),
      direct(0, 5, signed = true),
      ChannelSource(component: 1, column: 0, depth: 8),
    ]
  doAssert mixed.definitions == @[colour(0, 1), row(1, j2chOpacity, 0), colour(2, 2)]
  doAssert mixed.palette.values.len == 12, "bytes after the table are left out"

  for (bits, bytes) in [(1, 1), (8, 1), (9, 2), (16, 2), (17, 3), (33, 5), (38, 5)]:
    let pclr = "\x00\x01\x01" & be(bits - 1, 1) & "v".repeat(bytes)
    let one = Boxes(pclr: pclr, cmap: cmap([(0, 1, 0)]))
    let palette = refused(one, canvas(8), j2fPalette).palette
    doAssert palette.entryBytes == bytes, $bits
    bad(Boxes(pclr: pclr[0 .. ^2], cmap: one.cmap), canvas(8), $bits & " bits cut")
  let large = Boxes(
    pclr: "\x04\x00\xFF" & "\x25".repeat(255) & "v".repeat(1024 * 255 * 5),
    cmap: cmap([(0, 1, 254)]),
  )
  let last = refused(large, canvas(10), j2fPalette)
  doAssert last.palette.values.len == 1024 * 255 * 5
  doAssert last.sources[0].offset == 254 * 5

block mappings:
  let three = canvas(8, 9, 10)
  const InPlace = [(0, 0, 0), (1, 0, 0), (2, 0, 0)]
  # A list that changes nothing needs nothing built, with a palette nobody uses or without.
  for pclr in ["-", Mixed]:
    let got = sound(Boxes(pclr: pclr, cmap: cmap(InPlace)), three)
    doAssert got.sources == @[direct(0, 8), direct(1, 9), direct(2, 10)]
    doAssert got.definitions == sound(Boxes(), three).definitions
  doAssert sound(Boxes(cmap: cmap([(0, 0, 9)])), canvas(8)).sources == @[direct(0, 8)],
    "the column of a direct channel does not count"
  for entries in [
    @[(2, 0, 0), (1, 0, 0), (0, 0, 0)],
    @[(0, 0, 0), (1, 0, 0)],
    @InPlace & (2, 0, 0),
    @[(1, 0, 0)],
  ]:
    let got = refused(Boxes(cmap: cmap(entries)), three, j2fComponentMapping)
    doAssert got.sources.len == entries.len and got.definitions.len == entries.len
    for i, source in got.sources:
      doAssert source == direct(entries[i][0], 8 + entries[i][0])
  # cdef counts channels, not components.
  let boxes =
    Boxes(cmap: cmap([(0, 0, 0), (0, 0, 0)]), cdef: cdef([(0, 0, 1), (1, 1, 0)]))
  doAssert refused(boxes, canvas(8), j2fComponentMapping).definitions ==
    @[colour(0, 1), row(1, j2chOpacity, 0)]

block badPalettes:
  func palette(entries, columns: int, rest: string): Boxes =
    Boxes(pclr: be(entries, 2) & be(columns, 1) & rest, cmap: cmap([(0, 1, 0)]))

  let one = canvas(8)
  bad(palette(1024, 255, "\x07".repeat(17)), one, "1024 by 255 in 20 bytes")
  bad(palette(1024, 255, "\x07".repeat(255 + 1024 * 255 - 1)), one, "one byte short")
  bad(palette(0, 1, "\x07" & "vvvv"), one, "no entries")
  bad(palette(1025, 1, "\x07" & "v".repeat(1025)), one, "too many entries")
  bad(palette(1, 0, "vvvv"), one, "no columns")
  bad(Boxes(pclr: "\x00\x01\x00", cmap: cmap([(0, 0, 0)])), one, "none, and none used")
  for bits in [0x26, 0x7F, 0xA6, 0xFF]:
    bad(palette(1, 1, be(bits, 1) & "v".repeat(16)), one, "a depth over 38")
  bad(Boxes(pclr: Mixed), one, "pclr without cmap")
  bad(Boxes(pclr: "\x00", cmap: cmap([(0, 0, 0)])), one, "a bad palette nobody uses")

block badMappings:
  let two = canvas(8, 8)
  bad(Boxes(pclr: Mixed, cmap: ""), two, "no channels")
  for (component, kind, column, message) in [
    (2, 0, 0, "a component that is not there"),
    (65535, 0, 0, "the last component number"),
    (2, 1, 0, "no such component for the palette"),
    (0, 1, 3, "a column that is not there"),
    (0, 1, 255, "the last column number"),
    (0, 2, 0, "a reserved way"),
    (0, 255, 0, "the last reserved way"),
  ]:
    let entries = cmap([(0, 0, 0), (component, kind, column)])
    bad(Boxes(pclr: Mixed, cmap: entries), two, message)
  bad(Boxes(cmap: cmap([(0, 1, 0)])), two, "a column without a palette")

block badDefinitions:
  let two = canvas(8, 8)
  bad(Boxes(cdef: be(0, 2)), two, "no rows")
  bad(
    Boxes(cdef: be(65535, 2) & "\x00".repeat(12)), two, "more rows than the box holds"
  )
  bad(Boxes(cdef: cdef([(2, 0, 1)])), two, "a channel that is not there")
  bad(
    Boxes(pclr: Mixed, cmap: Mapped, cdef: cdef([(3, 0, 1)])),
    two,
    "a channel past the mapped ones",
  )
  for (rows, message) in [
    (@[(0, 0, 1), (1, 0, 1)], "two channels for one colour"),
    (@[(0, 0, 0), (1, 0, 0)], "two colour channels for the picture"),
    (@[(0, 1, 0), (1, 1, 0)], "two opacities for the picture"),
    (@[(0, 1, 2), (1, 2, 2)], "both sorts of opacity for one colour"),
    (@[(0, 0, 1), (0, 0, 1), (1, 0, 1)], "a repeat, then another channel"),
    (@[(0, 1, 2), (0, 2, 2)], "one channel with both sorts of opacity"),
  ]:
    bad(Boxes(cdef: cdef(rows)), two, message)
  # A JPX file may give a colour to several channels (T.801 M.11.7.5).
  let shared = Boxes(cdef: cdef([(0, 0, 1), (1, 0, 1)]))
  let jpx = read(shared, two, j2wJpx)
  doAssert jpx.status == j2UnsupportedFeature and jpx.feature == j2fChannelDefinition
  doAssert jpx.channels.definitions == @[colour(0, 1), colour(1, 1)]
  # A row said twice names one channel for its pair, and both stay in the list.
  doAssert sound(Boxes(cdef: cdef([(0, 0, 1), (0, 0, 1)])), canvas(8)).definitions ==
    @[colour(0, 1), colour(0, 1)]
  let opaque =
    refused(Boxes(cdef: cdef([(0, 0, 1), (1, 1, 0), (1, 1, 0)])), two, j2fOpacity)
  doAssert opaque.definitions ==
    @[colour(0, 1), row(1, j2chOpacity, 0), row(1, j2chOpacity, 0)]
  for rows in [
    @[(0, 0, None), (1, 0, None)], # No colour: any number of channels.
    @[(0, 1, None), (1, 2, None)],
    @[(0, Unspecified, 1), (1, Unspecified, 1)],
    @[(0, 0, 1), (1, 1, 1)], # A colour and its opacity.
  ]:
    let got = read(Boxes(cdef: cdef(rows)), two)
    doAssert got.status in {j2Ok, j2UnsupportedFeature}, $rows
    doAssert got.channels.definitions.len == 2
  doAssert sound(Boxes(cdef: cdef([(0, 0, 1)]) & "more"), canvas(8)).definitions ==
    @[colour(0, 1)], "bytes after the rows are left out"

  let got = read(Boxes(cdef: ""), two)
  doAssert got.status == j2BadBox
  doAssert got.channels.sources.len == 2 and got.channels.definitions.len == 0,
    "what was read stays"

block everyPrefix:
  # The boxes are whole and too short for what they hold.
  let
    one = canvas(8)
    definitions = cdef([(0, 0, 1), (1, 0, 2), (2, 0, 3)])
  for len in 0 ..< Mixed.len:
    bad(Boxes(pclr: Mixed[0 ..< len], cmap: Mapped), one, "pclr " & $len)
  for len in 0 .. Mapped.len:
    let boxes = Boxes(pclr: Mixed, cmap: Mapped[0 ..< len])
    if len > 0 and len mod 4 == 0:
      doAssert refused(boxes, one, j2fPalette).sources.len == len div 4
    else:
      bad(boxes, one, "cmap " & $len)
  for len in 0 ..< definitions.len:
    bad(Boxes(cdef: definitions[0 ..< len]), canvas(8, 8, 8), "cdef " & $len)

block limits:
  # Three columns, three channels and two rows, then rows that may be needed for channels.
  let boxes = Boxes(pclr: Mixed, cmap: Mapped, cdef: cdef([(0, 0, 1), (1, 0, 2)]))
  const
    Work = 3 + 3 + (2 + 3) + 2
    Memory = 3 * SourceBytes + (2 + 3) * RowBytes + 2 * ClaimBytes
  let whole = read(boxes, canvas(8), memory = Memory, work = Work)
  doAssert whole.status == j2UnsupportedFeature
  doAssert whole.channels.definitions == @[colour(0, 1), colour(1, 2), unspecified(2)]
  for work in 0 ..< Work:
    doAssert read(boxes, canvas(8), work = work).status == j2LimitReached, $work
  for memory in [0, 3 * SourceBytes - 1, 3 * SourceBytes, Memory - 1]:
    doAssert read(boxes, canvas(8), memory = memory).status == j2LimitReached, $memory

  const DefaultMemory = 2 * (SourceBytes + RowBytes)
  let two = canvas(8, 8)
  doAssert read(Boxes(), two, memory = DefaultMemory, work = 4).status == j2Ok
  for work in 0 ..< 4:
    doAssert read(Boxes(), two, work = work).status == j2LimitReached, $work
  for memory in [0, 2 * SourceBytes - 1, DefaultMemory - 1]:
    doAssert read(Boxes(), two, memory = memory).status == j2LimitReached, $memory

block claimsGivenBack:
  # What is left of the limit afterwards is all but the two lists that stay.
  for (rows, status) in [
    (@[(0, 0, 1), (1, 0, 2)], j2Ok), (@[(0, 0, 1), (1, 0, 1)], j2BadBox)
  ]:
    const Lists = 2 * SourceBytes + (2 + 2) * RowBytes
    var
      budget: Budget
      wrapper: Wrapper
      channels: Channels
      feature: J2kFeature
    let data = placed(Boxes(cdef: cdef(rows)), j2wJp2, wrapper)
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    doAssert readChannels(
      data.toOpenArrayByte(0, data.high),
      wrapper,
      canvas(8, 8),
      budget,
      channels,
      feature,
    ) == status
    doAssert budget.charge(costMemory, Ample - Lists + 1) == j2LimitReached, $status
    doAssert budget.charge(costMemory, Ample - Lists) == j2Ok, $status

block manyRows:
  # As many rows as cdef can hold, the last ones first, and one clash far from its partner.
  var rows: seq[(int, int, int)] = @[]
  for i in countdown(65_534, 0):
    rows.add (i mod 2, 1 - i mod 2, i div 2 + 1)
  let whole = read(Boxes(cdef: cdef(rows)), canvas(8, 8), memory = 1 shl 24)
  doAssert whole.status == j2UnsupportedFeature, $whole.status
  doAssert whole.channels.definitions.len == rows.len
  # The first row is an opacity of channel 0. The last may be that colour, not its opacity.
  rows[^1] = (1, 0, rows[0][2])
  let another = read(Boxes(cdef: cdef(rows)), canvas(8, 8), memory = 1 shl 24)
  doAssert another.status == j2UnsupportedFeature, $another.status
  rows[^1] = (1, 1, rows[0][2])
  let clash = read(Boxes(cdef: cdef(rows)), canvas(8, 8), memory = 1 shl 24)
  doAssert clash.status == j2BadBox, $clash.status

block manyChannels:
  # More channels than cdef can number, and than there are colours.
  let boxes = Boxes(cmap: cmap([(0, 0, 0)]).repeat(65_538))
  let got = read(boxes, canvas(8), memory = 1 shl 24)
  doAssert got.status == j2UnsupportedFeature and got.feature == j2fComponentMapping
  doAssert got.channels.definitions.len == 65_538
  doAssert got.channels.definitions[65_533] == colour(65_533, 65_534)
  doAssert got.channels.definitions[65_534] == unspecified(65_534)
  doAssert got.channels.definitions[65_537] == unspecified(65_537)
  let defined = Boxes(cmap: boxes.cmap, cdef: cdef([(1, 0, 1), (65_535, 1, 0)]))
  let rows = read(defined, canvas(8), memory = 1 shl 24).channels.definitions
  doAssert rows.len == 65_538 and rows[2] == unspecified(0) and rows[3] == unspecified(
    2
  )
  doAssert rows[^3 .. ^1] ==
    @[unspecified(65_534), unspecified(65_536), unspecified(65_537)]

block lengthBeforeCharge:
  # Without room for a list, a box that cannot hold it is still a bad one.
  let one = canvas(8)
  for (boxes, memory) in [
    (Boxes(pclr: "\x04\x00\xFF" & "\x07".repeat(17), cmap: Mapped), 0),
    (Boxes(pclr: Mixed, cmap: Mapped[0 .. ^2]), 0),
    (Boxes(cdef: be(65535, 2) & "\x00".repeat(12)), SourceBytes),
  ]:
    doAssert read(boxes, one, memory = memory).status == j2BadBox

block foreignSpans:
  # A wrapper of other data than the bytes at hand.
  for span in [Span(offset: 40, len: 12), Span(offset: 2, len: high(int64) - 3)]:
    for wrapper in [
      Wrapper(form: j2wJp2, componentMap: span),
      Wrapper(form: j2wJp2, channelDefinitions: span),
      Wrapper(form: j2wJpx, opacity: span),
      Wrapper(form: j2wJp2, palette: span, componentMap: span),
    ]:
      var
        budget: Budget
        channels: Channels
        feature: J2kFeature
      doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
      let status =
        readChannels([1'u8, 2, 3], wrapper, canvas(8), budget, channels, feature)
      doAssert status == j2BadBox, $status

block foreignProfile:
  # A profile that the bytes at hand do not hold tells no number of colours.
  var
    budget: Budget
    channels: Channels
    feature: J2kFeature
  let wrapper = Wrapper(
    form: j2wJp2, colour: Colour(kind: ckProfile, profile: Span(offset: 40, len: 128))
  )
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  doAssert readChannels([1'u8, 2, 3], wrapper, canvas(8, 8), budget, channels, feature) ==
    j2Ok
  doAssert channels.definitions == colours(2, 2)

block reused:
  var
    budget: Budget
    channels = refused(Boxes(pclr: Mixed, cmap: Mapped), canvas(8), j2fPalette)
    feature: J2kFeature
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  let wrapper = Wrapper(form: j2wCodestream)
  doAssert readChannels([], wrapper, canvas(8), budget, channels, feature) == j2Ok
  doAssert channels == sound(Boxes(), canvas(8), j2wCodestream)

block referencePictures:
  # The boxes as unwrap finds them in whole files.
  for (name, depths, kinds) in [
    ("grey53.jp2", @[8], @[j2chColour]),
    ("rgb53.jp2", @[8, 8, 8], @[j2chColour, j2chColour, j2chColour]),
    ("greyalpha53.jp2", @[8, 8], @[j2chColour, j2chOpacity]),
  ]:
    let data = readFile(Fixtures / name)
    var
      budget: Budget
      wrapper: Wrapper
      channels: Channels
      feature: J2kFeature
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    doAssert unwrap(data.toOpenArrayByte(0, data.high), budget, wrapper) == j2Ok
    let status = readChannels(
      data.toOpenArrayByte(0, data.high),
      wrapper,
      canvas(depths),
      budget,
      channels,
      feature,
    )
    if j2chOpacity in kinds:
      doAssert status == j2UnsupportedFeature and feature == j2fOpacity, name
    else:
      doAssert status == j2Ok, name
    doAssert channels.sources.len == depths.len, name
    for i, definition in channels.definitions:
      doAssert definition.kind == kinds[i], name
