## The regions of interest of the main header and of single tiles, and what is left of the records
## of the headers once they are released.
## `ownRegions` and `regionPictures` were seen to fail with RGN refused in either header, with the
## main header's put over the tile's, with a tile that has only an RGN left without styles, and
## with a shift that layout.nim does not refuse.
## `oneOwner` was seen to fail with the charge of a tile's lists left in the tile's header too,
## `reusedRecords` without the refusal of a charged index.
## `releasedRecords` was seen to fail with `release` of a header emptying the lists alone, with
## `resolve` passing over a tile's released header or over released tiles, and with `readParts`
## leaving the tiles released.
## `anotherBudget` was seen to fail with an index that is emptied when the budget refuses.

import std/assertions
import nimJPEG2000io/[budget, grid, layout, markers, parts, types]
import nimJPEG2000io/coding except Cod # The bytes of one are meant here.
import partstreams, refpics
from packetstreams import limitsOf

block ownRegions:
  # T.800 A.6.3: the RGN of a tile beats the main header's for its component, also with no shift.
  # Every mix of the two for component 1, each beside those of other components.
  const None = -1
  for inMain in [None, 0, 1, 37, 255]:
    for inTile in [None, 0, 1, 14, 255]:
      for beside in [false, true]:
        func regions(shift, other: int): seq[byte] =
          if beside:
            result.add rgn(2, other)
          if shift != None:
            result.add rgn(1, shift)

        let
          own = regions(inTile, 99)
          data =
            u16(0xFF4F) & TwoTiles & regions(inMain, 88) & Qcd & Cod &
            part(1, 0, 1, header = own) & part(0, 0, 1) & Eoc
          span = Span(len: data.len)
          message = "main " & $inMain & ", tile " & $inTile
        var budget: Budget
        doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
        var
          canvas: Canvas
          styles: CodingSet
          header: MainHeader
          index: PartIndex
        doAssert readMainHeader(data, span, budget, canvas, styles, header) == j2Ok,
          message
        doAssert readParts(data, span, canvas, header, budget, styles, index) == j2Ok,
          message
        doAssert styles.tiles.len == ord(own.len > 0), message & ": the tile's RGN lost"
        for tile in [0, 1]:
          for component in 0 .. 2:
            let shift =
              case component
              of 0:
                0
              of 1:
                if tile == 1 and inTile != None:
                  inTile
                else:
                  max(inMain, 0)
              else:
                if not beside:
                  0
                elif tile == 1:
                  99
                else:
                  88
            var style: Style
            doAssert resolve(styles, uint16(tile), uint16(component), budget, style) ==
              j2Ok
            doAssert style.region == Region(shift: uint8(shift)),
              message & ": " & $style.region & " in component " & $component
        doAssert release(index, styles, budget) == j2Ok
        doAssert release(styles.main, budget) == j2Ok
        doAssert budget.left(costMemory, Ample) == Ample - 3 * sizeof(Component)

block regionPictures:
  # The shifts of the four pictures with a region of interest, by tile and component, and their
  # refusal on the way to a decode.
  for (name, shifts) in {
    "grey53roi": @[@[11]],
    "grey53roiwholecomponent": @[@[12]],
    "grey53roitile": @[@[11], @[14], @[11], @[11]],
    "rgb53roi": @[@[0, 11, 0]],
  }:
    let data = reference(name & ".j2k", 0).fileBytes
    let span = Span(len: data.len)
    var budget: Budget
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    var
      canvas: Canvas
      styles: CodingSet
      header: MainHeader
      index: PartIndex
    doAssert readMainHeader(data, span, budget, canvas, styles, header) == j2Ok, name
    doAssert readParts(data, span, canvas, header, budget, styles, index) == j2Ok, name
    doAssert index.tiles.len == shifts.len and canvas.components.len == shifts[0].len
    var wanted: Plan
    var feature: J2kFeature
    let planned =
      plan(canvas, styles, J2kOptions(), limitsOf(), budget, wanted, feature)
    doAssert planned == j2UnsupportedFeature, name
    doAssert feature == (if shifts.len == 1: j2fRgn else: j2fMultipleTiles), name
    for tile, own in shifts:
      for component, shift in own:
        let message = name & ", tile " & $tile & ", component " & $component
        var style: Style
        doAssert resolve(styles, uint16(tile), uint16(component), budget, style) == j2Ok
        doAssert int(style.region.shift) == shift, message & ": " & $style.region
        var tc: TileComponent
        feature = default(J2kFeature)
        let status =
          wanted.tileComponent(canvas, styles, tile, component, budget, tc, feature)
        if shift == 0:
          doAssert status == j2Ok, message
        else:
          doAssert status == j2UnsupportedFeature and feature == j2fRgn, message

block oneOwner:
  # The index alone gives back what the lists of a tile take, also after their own `release`.
  const Others = 100_000'i64 # What the rest of a decode holds.
  let data =
    Lead & part(1, 0, 1, header = coc(2, 4) & qcc(1, 6)) &
    part(0, 0, 1, header = coc(1, 3)) & Eoc
  var budget: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  doAssert budget.charge(costMemory, Others) == j2Ok
  var styles: CodingSet
  var index: PartIndex
  doAssert readParts(
    data,
    Span(len: data.len),
    tiles(2, 3),
    MainHeader(sot: Lead.len),
    budget,
    styles,
    index,
  ) == j2Ok
  let held = Ample - budget.left(costMemory, Ample)
  doAssert held ==
    Others + 2 * (sizeof(Part) + sizeof(TileParts) + sizeof(TileCoding)) +
    2 * sizeof(ComponentCoding) + sizeof(ComponentQuant)
  for own in styles.tiles.mitems:
    doAssert own.header.release(budget) == j2Ok and own.header.codings.len == 0
  doAssert budget.left(costMemory, Ample) == Ample - held, "two owners"
  doAssert release(index, styles, budget) == j2Ok
  doAssert budget.left(costMemory, Ample) == Ample - Others, "given back twice"

block releasedRecords:
  # A released header is empty, not a header without a region: the picture whose shift it held is
  # not planned from what is left, whichever of the records was released.
  type Release = enum
    mainHeader
    tileHeader
    wholeIndex

  let oneTile = segment(
    0xFF51,
    u16(0) & u32(2) & u32(1) & u32(0) & u32(0) & u32(2) & u32(1) & u32(0) & u32(0) &
      u16(3) & @[7'u8, 1, 1, 7, 1, 1, 7, 1, 1],
  )
  for released in Release:
    var inMain, own: seq[byte]
    if released == mainHeader:
      inMain = rgn(1, 7)
    else:
      own = rgn(1, 7)
    let
      data =
        u16(0xFF4F) & oneTile & inMain & Qcd & Cod & part(0, 0, 1, header = own) & Eoc
      span = Span(len: data.len)
    var budget: Budget
    doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
    var
      canvas: Canvas
      styles: CodingSet
      header: MainHeader
      index: PartIndex
      wanted: Plan
      feature: J2kFeature
    doAssert readMainHeader(data, span, budget, canvas, styles, header) == j2Ok
    doAssert readParts(data, span, canvas, header, budget, styles, index) == j2Ok
    doAssert plan(canvas, styles, J2kOptions(), limitsOf(), budget, wanted, feature) ==
      j2UnsupportedFeature and feature == j2fRgn, $released
    let status =
      case released
      of mainHeader:
        release(styles.main, budget)
      of tileHeader:
        release(styles.tiles[0].header, budget)
      of wholeIndex:
        release(index, styles, budget)
    doAssert status == j2Ok, $released
    let planned =
      plan(canvas, styles, J2kOptions(), limitsOf(), budget, wanted, feature)
    doAssert planned == j2BadHeader, $released & ": " & $planned
    if released == wholeIndex:
      # Read again, the tiles are there again.
      doAssert readParts(data, span, canvas, header, budget, styles, index) == j2Ok
      doAssert plan(canvas, styles, J2kOptions(), limitsOf(), budget, wanted, feature) ==
        j2UnsupportedFeature and feature == j2fRgn, "tiles stay released"

block anotherBudget:
  # A budget that the index is not charged to gives nothing back, and the index keeps its charge.
  let data = Lead & part(0, 0, 1, header = rgn(0, 7)) & Eoc
  var budget, other: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  doAssert initBudget(Ample, Ample, 0, other) == j2Ok
  var
    styles: CodingSet
    index: PartIndex
  doAssert readParts(
    data,
    Span(len: data.len),
    tiles(1),
    MainHeader(sot: Lead.len),
    budget,
    styles,
    index,
  ) == j2Ok
  let before = index
  let own = styles
  doAssert release(index, styles, other) == j2InvalidRequest
  doAssert index == before and styles == own, "emptied without its charge given back"
  doAssert release(index, styles, budget) == j2Ok
  doAssert budget.left(costMemory, Ample) == Ample, "memory stays charged"

block reusedRecords:
  var budget: Budget
  doAssert initBudget(Ample, Ample, 0, budget) == j2Ok
  let data = Lead & part(0, 0, 1, header = Cod & Dco) & Eoc
  let header = MainHeader(sot: Lead.len)
  var styles: CodingSet
  var index: PartIndex
  proc walk(span: Span): J2kStatus =
    readParts(data, span, tiles(1), header, budget, styles, index)

  let whole = Span(len: data.len)
  doAssert walk(whole) == j2UnsupportedFeature
  doAssert index.feature == j2fPart2AnnexB and styles.tiles.len == 1
  styles.main.hasQuant = true
  let
    before = index
    own = styles
    free = budget.left(costMemory, Ample)
  # A second call would lose the charge of the first.
  doAssert walk(whole) == j2InvalidRequest, "read into a charged index"
  doAssert index == before and styles.tiles == own.tiles, "records changed"
  doAssert budget.left(costMemory, Ample) == free, "budget changed"
  doAssert release(index, styles, budget) == j2Ok
  doAssert walk(whole) == j2UnsupportedFeature, "refused after release"
  doAssert release(index, styles, budget) == j2Ok
  doAssert budget.left(costMemory, Ample) == Ample, "memory stays charged"
  # What an index or styles hold without a charge goes.
  index.feature = j2fPart2AnnexB
  styles.tiles = own.tiles
  styles.packed = @[PackedSpan(span: Span(len: 1))]
  doAssert walk(Span(len: 2)) == j2InvalidRequest
  doAssert index == PartIndex(), "an old index stayed"
  doAssert styles.tiles.len == 0 and styles.packed.len == 0 and styles.main.hasQuant
