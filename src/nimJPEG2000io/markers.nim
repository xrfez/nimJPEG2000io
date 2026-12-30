## Reads a codestream's main header: SOC, SIZ, then every marker segment up to the first SOT.
## What the standard allows but no module here decodes yet is refused by name, never as damage,
## and the walk goes on, so that the records still tell the whole header.

import std/bitops
import ./[budget, changes, coding, codingbytes, grid, packed, source, types]

const
  # The markers of T.800 Table A.2.
  MarkerSoc* = 0xFF4F'u16 ## SOC, start of codestream.
  MarkerCap* = 0xFF50'u16 ## CAP, extended capabilities.
  MarkerSiz* = 0xFF51'u16 ## SIZ, image and tile size.
  MarkerCod* = 0xFF52'u16 ## COD, default coding style.
  MarkerCoc* = 0xFF53'u16 ## COC, coding style of one component.
  MarkerTlm* = 0xFF55'u16 ## TLM, tile-part lengths.
  MarkerPrf* = 0xFF56'u16 ## PRF, profile.
  MarkerPlm* = 0xFF57'u16 ## PLM, packet lengths, in a main header.
  MarkerPlt* = 0xFF58'u16 ## PLT, packet lengths, in a tile-part header.
  MarkerQcd* = 0xFF5C'u16 ## QCD, default quantisation.
  MarkerQcc* = 0xFF5D'u16 ## QCC, quantisation of one component.
  MarkerRgn* = 0xFF5E'u16 ## RGN, region of interest.
  MarkerPoc* = 0xFF5F'u16 ## POC, progression order change.
  MarkerPpm* = 0xFF60'u16 ## PPM, packed packet headers, in a main header.
  MarkerPpt* = 0xFF61'u16 ## PPT, packed packet headers, in a tile-part header.
  MarkerCrg* = 0xFF63'u16 ## CRG, component registration.
  MarkerCom* = 0xFF64'u16 ## COM, comment.
  MarkerSot* = 0xFF90'u16 ## SOT, start of tile-part.
  MarkerSop* = 0xFF91'u16 ## SOP, start of packet.
  MarkerEph* = 0xFF92'u16 ## EPH, end of packet header.
  MarkerSod* = 0xFF93'u16 ## SOD, start of data.
  MarkerEoc* = 0xFFD9'u16 ## EOC, end of codestream.

  MarkerNsi = 0xFF54'u16 # NSI, additional image and tile size for JP3D (T.809).

  # The marker segments of Part 2 and what each one is for (T.801 Table A.2).
  Part2Markers = [
    (code: 0xFF5A'u16, name: "QPD", feature: j2fPart2AnnexA),
    (code: 0xFF5B'u16, name: "QPC", feature: j2fPart2AnnexA),
    (code: 0xFF70'u16, name: "DCO", feature: j2fPart2AnnexB),
    (code: 0xFF71'u16, name: "VMS", feature: j2fPart2AnnexE),
    (code: 0xFF72'u16, name: "DFS", feature: j2fPart2AnnexF),
    (code: 0xFF73'u16, name: "ADS", feature: j2fPart2AnnexF),
    (code: 0xFF74'u16, name: "MCT", feature: j2fPart2AnnexJ),
    (code: 0xFF75'u16, name: "MCC", feature: j2fPart2AnnexJ),
    (code: 0xFF76'u16, name: "NLT", feature: j2fPart2AnnexK),
    (code: 0xFF77'u16, name: "MCO", feature: j2fPart2AnnexJ),
    (code: 0xFF78'u16, name: "CBD", feature: j2fPart2AnnexJ),
    (code: 0xFF79'u16, name: "ATK", feature: j2fPart2AnnexH),
  ]

  Part2MarkerFeatures = {
    j2fPart2AnnexB, j2fPart2AnnexE, j2fPart2AnnexF, j2fPart2AnnexH, j2fPart2AnnexJ,
    j2fPart2AnnexK,
  }

  MarkersUnsupportedFeatures* =
    {j2fHighThroughput, j2fPart2AnnexA, j2fUnspecified, j2fJp3d} + Part2MarkerFeatures
    ## What a main header can name and `readMainHeader` refuses. `j2fPart2AnnexA` stands for
    ## Part 2 as Rsiz signals it and for its quantisation markers, `j2fUnspecified` for a
    ## capability of a part unknown here. Part 2 markers and the JP3D NSI are refused whatever
    ## Rsiz says; the Part 10 bit of CAP only when Rsiz announces CAP.

  # T.800 Table A.10, note 1.
  RsizPart2 = 0x8000'u16
  RsizCap = 0x4000'u16
  # T.800 Table A.11ter counts from the top bit.
  PcapPart10 = 1'u32 shl (32 - 10)
  PcapPart15 = 1'u32 shl (32 - 15)
  SizFixedBytes = 38 # T.800 equation A-1.

type
  Segment* = object ## One marker and, if it has one, its segment.
    marker*: uint16 ## The marker's two bytes, zero when none was read.
    content*: Span
      ## From the length field to the end of the segment, as the readers of `codingbytes` take it.
      ## Empty for a marker without a segment.

  MainHeader* = object
    ## What a main header tells beside the canvas and the coding styles.
    rsiz*: uint16 ## Capabilities as SIZ signals them (T.800 Table A.10).
    pcap*: uint32
      ## The parts whose capabilities CAP signals, Part 1 in the top bit. Zero without a CAP.
    extensions*: set[CodingExtension] ## What COD, COC, QCD, QCC and RGN are read with.
    sot*: int64
      ## Offset of the first SOT marker in the data, zero when it was not reached.
    marker*: uint16
      ## The marker at which reading stopped, or the one that names the refused feature. Zero
      ## when there was none to read. SOT after a success.
    feature*: J2kFeature
      ## The refused feature when the status is `j2UnsupportedFeature`.
    refused: bool

func isMarker(code: uint16): bool =
  # T.800 A.1: FF, then a byte from 01 to FE.
  (code shr 8) == 0xFF and (code and 0xFF) notin [0'u16, 0xFF]

func hasSegment(marker: uint16): bool =
  # T.800 A.1.2, A.4 and A.8.2.
  marker notin 0xFF30'u16 .. 0xFF3F'u16 and
    marker notin [MarkerSoc, MarkerEph, MarkerSod, MarkerEoc]

func part2Feature*(marker: uint16, feature: var J2kFeature): bool {.raises: [].} =
  ## Whether `marker` starts a marker segment of Part 2, whose annex it then gives in `feature`.
  ## Else `feature` stays.
  result = false
  for known in Part2Markers:
    if known.code == marker:
      feature = known.feature
      result = true

proc takeContent(
    cursor: var Cursor, data: openArray[byte], content: var Span
): J2kStatus =
  var body = cursor
  var length: uint16
  result = body.readU16(data, length)
  if result == j2Ok:
    # T.800 A.1: the length counts its own two bytes, but not the marker.
    if length < 2:
      result = j2BadHeader
    else:
      result = cursor.take(int64(length), content)

proc readSegment*(
    cursor: var Cursor, data: openArray[byte], budget: var Budget, segment: var Segment
): J2kStatus {.raises: [].} =
  ## Reads the marker at the cursor, takes the segment that belongs to it and moves past both.
  ## Works in main and tile-part headers alike. Charges one work unit.
  ## Returns `j2CutData` when the marker or its segment passes the end of the cursor's span,
  ## `j2BadHeader` for bytes that are no marker or a length below 2, and `j2LimitReached` when
  ## the budget lacks the work.
  ## On failure the cursor stays, and `segment.marker` is the marker if one was read, else zero.
  segment = Segment()
  result = budget.charge(costWork, 1)
  if result == j2Ok:
    var next = cursor
    var code: uint16
    result = next.readU16(data, code)
    if result == j2Ok:
      if not isMarker(code):
        result = j2BadHeader
      else:
        segment = Segment(marker: code, content: Span(offset: next.position))
        if hasSegment(code):
          result = next.takeContent(data, segment.content)
        if result == j2Ok:
          cursor = next

proc advance(
    cursor: var Cursor,
    data: openArray[byte],
    budget: var Budget,
    header: var MainHeader,
    segment: var Segment,
): J2kStatus =
  result = cursor.readSegment(data, budget, segment)
  if not header.refused:
    header.marker = segment.marker

proc refuse(header: var MainHeader, feature: J2kFeature, marker: uint16) =
  # The first refusal names the stream, but a marker of Part 2 says more than the bit in Rsiz.
  var named: J2kFeature
  let sharper = header.marker == MarkerSiz and part2Feature(marker, named)
  # Building a feature takes its name out of the set, which ends its refusal here.
  if feature in MarkersUnsupportedFeatures and (not header.refused or sharper):
    header.refused = true
    header.feature = feature
    header.marker = marker

proc readComponents(
    cursor: var Cursor,
    data: openArray[byte],
    count: int,
    budget: var Budget,
    c: var Canvas,
): J2kStatus =
  # The caller has checked that the bytes of all components are there.
  let bytes = int64(count) * int64(sizeof(Component))
  result = budget.charge(costMemory, bytes)
  if result == j2Ok:
    c.components = newSeq[Component](count)
    for component in c.components.mitems:
      var depth, dx, dy: uint8
      discard cursor.readU8(data, depth)
      discard cursor.readU8(data, dx)
      discard cursor.readU8(data, dy)
      # T.800 Table A.11: the depth less one, below a sign bit.
      component = Component(
        dx: int64(dx),
        dy: int64(dy),
        precision: int64(depth and 0x7F) + 1,
        signed: (depth and 0x80) != 0,
      )
    result = validate(c)
    if result != j2Ok:
      discard budget.releaseMemory(bytes)

proc readSiz(
    data: openArray[byte],
    content: Span,
    budget: var Budget,
    canvas: var Canvas,
    rsiz: var uint16,
): J2kStatus =
  # T.800 A.5.1 and Table A.9.
  var cursor: Cursor
  result = initCursor(data, content.offset, content.len, cursor)
  if result == j2Ok:
    var capabilities, count: uint16
    var fields: array[8, uint32]
    discard cursor.skip(2)
    discard cursor.readU16(data, capabilities)
    for field in fields.mitems:
      discard cursor.readU32(data, field)
    discard cursor.readU16(data, count)
    # A segment too short for the fields leaves the count zero, and fails here as well.
    if content.len != SizFixedBytes + 3 * int64(count):
      result = j2BadHeader
    else:
      result = budget.charge(costWork, content.len)
      if result == j2Ok:
        var fresh = Canvas(
          image: Rect(
            x1: int64(fields[0]),
            y1: int64(fields[1]),
            x0: int64(fields[2]),
            y0: int64(fields[3]),
          ),
          tileWidth: int64(fields[4]),
          tileHeight: int64(fields[5]),
          tileX: int64(fields[6]),
          tileY: int64(fields[7]),
        )
        result = readComponents(cursor, data, int(count), budget, fresh)
        if result == j2Ok:
          canvas = fresh
          rsiz = capabilities

proc readStart(
    cursor: var Cursor,
    data: openArray[byte],
    budget: var Budget,
    canvas: var Canvas,
    header: var MainHeader,
): J2kStatus =
  ## Reads SOC and SIZ, whose places T.800 A.5 fixes.
  result = j2Ok
  var segment: Segment
  for expected in [MarkerSoc, MarkerSiz]:
    if result == j2Ok:
      result = cursor.advance(data, budget, header, segment)
      # Zero: no marker was read, and the status of the reading says why.
      if segment.marker notin [0'u16, expected]:
        result = j2BadHeader
  if result == j2Ok:
    result = readSiz(data, segment.content, budget, canvas, header.rsiz)
    if result == j2Ok and (header.rsiz and RsizPart2) != 0:
      header.extensions.incl extPart2
      header.refuse(j2fPart2AnnexA, MarkerSiz)

proc readCap(
    data: openArray[byte], content: Span, styles: CodingHeader, header: var MainHeader
): J2kStatus =
  # T.800 A.5.2: CAP stands before the segments whose reading depends on it.
  if header.pcap != 0 or styles.hasCodingOrQuant:
    result = j2BadHeader
  else:
    var cursor: Cursor
    result = initCursor(data, content.offset, content.len, cursor)
    if result == j2Ok:
      var pcap: uint32
      discard cursor.skip(2)
      discard cursor.readU32(data, pcap)
      # Lcap is 6 and two bytes for each bit set, of which there is at least one (Table A.11bis).
      if pcap == 0 or content.len != 6 + 2 * int64(countSetBits(pcap)):
        result = j2BadHeader
      else:
        header.pcap = pcap
        # Without the bit in Rsiz the file asks for a best effort (T.800 A.5.2).
        if (pcap and PcapPart10) != 0 and (header.rsiz and RsizCap) != 0:
          header.refuse(j2fJp3d, MarkerCap)
        elif (pcap and not PcapPart15) != 0 and (header.rsiz and RsizCap) != 0:
          header.refuse(j2fUnspecified, MarkerCap)
        if (pcap and PcapPart15) != 0:
          header.extensions.incl extHt
          header.refuse(j2fHighThroughput, MarkerCap)

proc collect(
    data: openArray[byte],
    segment: Segment,
    components: int,
    budget: var Budget,
    styles: var CodingHeader,
    ppm: var PackedSeries,
    header: var MainHeader,
): J2kStatus =
  ## Hands one segment after SIZ to its reader, refuses it by name, or passes over it.
  result = j2Ok
  case segment.marker
  of MarkerCod:
    # T.800 A.6.1 and A.6.4: exactly one COD and one QCD.
    if styles.hasCod:
      result = j2BadHeader
    else:
      result = readCod(data, segment.content, header.extensions, budget, styles)
  of MarkerQcd:
    if styles.hasQuant:
      result = j2BadHeader
    else:
      result = readQcd(data, segment.content, header.extensions, budget, styles)
  of MarkerCap:
    result = readCap(data, segment.content, styles, header)
  of MarkerNsi:
    header.refuse(j2fJp3d, segment.marker)
  of MarkerCoc:
    result =
      readCoc(data, segment.content, components, header.extensions, budget, styles)
  of MarkerQcc:
    result =
      readQcc(data, segment.content, components, header.extensions, budget, styles)
  of MarkerRgn:
    result =
      readRgn(data, segment.content, components, header.extensions, budget, styles)
  of MarkerPoc:
    result = readPoc(data, segment.content, components, 0, budget, styles)
  of MarkerPpm:
    result = readPacked(data, segment.content, budget, ppm)
  of MarkerSoc, MarkerSiz, MarkerPlt, MarkerPpt, MarkerSop, MarkerEph, MarkerSod,
      MarkerEoc:
    # T.800 Table A.2: not in a main header, or not a second time.
    result = j2BadHeader
  else:
    # Those of Part 2 are only reserved in T.800, but they change what the samples mean.
    var feature: J2kFeature
    if part2Feature(segment.marker, feature):
      header.refuse(feature, segment.marker)
    # COM, CRG, TLM, PLM, PRF and other reserved ones are passed over (T.800 A.1).

func checkComplete(styles: CodingHeader, header: MainHeader): J2kStatus =
  # T.800 Table A.2, and Table A.10 for a CAP that Rsiz announces.
  if not (styles.hasCod and styles.hasQuant):
    j2BadHeader
  elif (header.rsiz and RsizCap) != 0 and header.pcap == 0:
    j2BadHeader
  else:
    j2Ok

proc walkSegments(
    cursor: var Cursor,
    data: openArray[byte],
    components: int,
    budget: var Budget,
    styles: var CodingHeader,
    ppm: var PackedSeries,
    header: var MainHeader,
): J2kStatus =
  result = j2Ok
  var segment: Segment
  while result == j2Ok and header.sot == 0:
    let start = cursor.position
    result = cursor.advance(data, budget, header, segment)
    if segment.marker == MarkerSot:
      # Its segment belongs to the tile-part: cut or bad, the main header is whole.
      header.sot = start
      result = checkComplete(styles, header)
    elif result == j2Ok:
      result = collect(data, segment, components, budget, styles, ppm, header)

proc readMainHeader*(
    data: openArray[byte],
    span: Span,
    budget: var Budget,
    canvas: var Canvas,
    styles: var CodingSet,
    header: var MainHeader,
): J2kStatus {.raises: [].} =
  ## Reads the main header of the codestream in `span` into `canvas`, `styles.main`, `styles.ppm`
  ## and `header`, and gives the place of the first tile-part in `header.sot`.
  ## All of them are filled anew; `release` of `styles.main` and of `styles.ppm` comes first when
  ## one still holds a charge. They keep what was read when something stops the reading. The canvas
  ## is empty or valid. The memory of its components stays charged to the budget whenever the
  ## canvas is filled, on success and on failure alike. So does that of the lists of `styles.main`
  ## and of `styles.ppm`, until the `release` of each returns it.
  ## A region of interest (RGN) and packed packet headers (PPM) are read and not refused here:
  ## `resolve` tells them, and `tileComponent` refuses a region of Part 2.
  ## The places of CAP and PRF right after SIZ (T.800 A.5.2 and A.5.3) are not enforced, but for
  ## CAP before COD, COC, QCD and QCC: what CAP signals changes how those are read, while no
  ## other reading here depends on either place.
  ## Returns
  ## - `j2UnsupportedFeature` for a legal header that needs a feature of
  ##   `MarkersUnsupportedFeatures`, named in `header.feature`. The canvas is filled. This status
  ##   holds even if a later segment is cut, damaged or past a limit;
  ## - `j2CutData` when the span ends before the first SOT marker, also for an empty span;
  ## - `j2BadHeader` for an illegal value or length, a marker out of place, a missing or
  ##   second SIZ, COD or QCD, a second POC, and a COC, QCC or RGN for a component that is not
  ##   there or has one already. A second one of these three shows only at the header's end:
  ##   `header.marker` is then SOT, and all lists of `styles.main` are empty. Also for what
  ##   `readPacked` calls bad in a PPM. A file that uses Part 2 without announcing it in Rsiz can
  ##   get this status too: a COD, COC, QCD, QCC or RGN only Part 2 allows is called bad when it
  ##   stands before the first marker of Part 2;
  ## - `j2InvalidRequest` for a span with a negative offset or length, and for a `styles.main`
  ##   or `styles.ppm` that still holds the charge of a call before, which leaves the records and
  ##   the budget as they were;
  ## - `j2LimitReached` when the budget lacks the work, or the memory for the components, for
  ##   the settings of single ones, for the changes of the packet order, for the PPM segments or
  ##   to sort the settings or those segments. When it cannot sort, all lists of `styles.main`
  ##   are empty, or that of `styles.ppm`.
  if styles.main.overrideBytes != 0 or styles.ppm.charged != 0:
    # Emptied now, they could never give their charge back.
    result = j2InvalidRequest
  else:
    canvas = Canvas()
    styles = CodingSet()
    header = MainHeader()
    var cursor: Cursor
    result = initCursor(data, span.offset, span.len, cursor)
    if result == j2Ok:
      result = cursor.readStart(data, budget, canvas, header)
      if result == j2Ok:
        result = cursor.walkSegments(
          data, canvas.components.len, budget, styles.main, styles.ppm, header
        )
        # Also what stopped early is left in order.
        for finished in [styles.main.finish(budget), styles.ppm.finish(budget)]:
          if result == j2Ok:
            result = finished
      if header.refused:
        result = j2UnsupportedFeature
