## Reads what a JP2 file says beside the picture: its resolutions, and its XML, UUID and
## association boxes one at a time. Nothing here decides whether the picture can be decoded.
## Spans are byte ranges within the caller's buffer.

import std/[math, options]
import ./[boxes, budget, source, types]

const
  # Box types (T.800 Table I.2).
  CaptureBox = 0x7265_7363'u32 # 'resc'
  DisplayBox = 0x7265_7364'u32 # 'resd'
  XmlBox = 0x786D_6C20'u32 # 'xml '
  UuidBox = 0x7575_6964'u32 # 'uuid'
  # Box types of JPX (T.801 M.11.11 and M.11.13), which GMLJP2 puts its XML into.
  AssociationBox = 0x6173_6F63'u32 # 'asoc'
  LabelBox = 0x6C62_6C20'u32 # 'lbl '

  ResolutionLen = 10 # T.800 Tables I.20 and I.21: four fields of 16 bits and two of 8.
  IdLen = 16 # T.800 Table I.23.

type
  Density* = object
    ## Points of the reference grid in a metre, along one axis. A component that is
    ## subsampled has fewer samples than that.
    numerator*: uint16 ## Never 0.
    denominator*: uint16 ## Never 0.
    exponent*: int8 ## Of a power of ten.
    perMetre*: float64
      ## numerator / denominator * 10^exponent, always finite and more than 0.

  Resolution* = object ## How densely the reference grid lies on what it shows.
    across*, down*: Density

  Resolutions* = object ## The resolutions of a picture, each only if the file gives it.
    capture*: Option[Resolution] ## Of the original that was scanned or photographed.
    display*: Option[Resolution] ## At which the picture should be shown by default.

  MetadataKind* = enum
    ## The boxes that a metadata walk gives.
    mkXml
    mkUuid
    mkAssociation ## Holds further boxes that belong together.
    mkLabel ## Names the association box that it stands in.

  MetadataBox* = object ## One box that a metadata walk gives.
    kind*: MetadataKind
    id*: array[IdLen, byte]
      ## 16 bytes that say what a UUID box holds. All zero for the others.
    data*: Span
      ## The content, for a UUID box what follows the id. Unchecked: a label should be UTF-8
      ## text, and is given as it is.
    toEnd*: bool
      ## The box has no length of its own: it runs to the end of the file, and nothing tells
      ## whether the file is whole.

  MetadataCursor* = object
    ## A walk over the metadata boxes of a file, or of one association box. One that was
    ## never started is over.
    boxes: BoxCursor
    inside: bool # On the content of an association box, where a label counts too.

func density(numerator, denominator: uint16, exponent: uint8): Density =
  ## Takes a numerator and a denominator other than 0, and the exponent's byte. The division
  ## comes last, so that a small exponent rounds only once. No step comes near the ends of
  ## float64.
  let
    signed = cast[int8](exponent) # Two's complement.
    power = pow(10.0, abs(float64(signed)))
  result = Density(numerator: numerator, denominator: denominator, exponent: signed)
  if signed < 0:
    result.perMetre = float64(numerator) / (float64(denominator) * power)
  else:
    result.perMetre = float64(numerator) * power / float64(denominator)

proc parseResolution(
    data: openArray[byte], content: Span
): Option[Resolution] {.raises: [].} =
  ## Reads the content of a whole resc or resd box (T.800 Tables I.20 and I.21).
  result = none(Resolution)
  if content.len >= ResolutionLen:
    var
      reader: Cursor
      downNumerator, downDenominator, acrossNumerator, acrossDenominator = 0'u16
      downExponent, acrossExponent = 0'u8
    # None of these can fail: the box holds all fields. The vertical ones come first.
    discard initCursor(data, content.offset, content.len, reader)
    discard reader.readU16(data, downNumerator)
    discard reader.readU16(data, downDenominator)
    discard reader.readU16(data, acrossNumerator)
    discard reader.readU16(data, acrossDenominator)
    discard reader.readU8(data, downExponent)
    discard reader.readU8(data, acrossExponent)
    # T.800 Tables I.20 and I.21 allow no 0 in any of them.
    if downNumerator != 0 and downDenominator != 0 and acrossNumerator != 0 and
        acrossDenominator != 0:
      result = some(
        Resolution(
          across: density(acrossNumerator, acrossDenominator, acrossExponent),
          down: density(downNumerator, downDenominator, downExponent),
        )
      )

proc readResolution*(
    data: openArray[byte],
    content: Span,
    budget: var Budget,
    resolutions: var Resolutions,
): J2kStatus {.raises: [].} =
  ## Fills `resolutions` anew from the content of the 'res ' box, as `unwrap` recorded it for
  ## the same `data` in `Wrapper.resolution`. An empty span is a file without that box.
  ##
  ## Costs one unit of work a box inside it, up to the one that completes both resolutions.
  ## The only failure is `j2LimitReached`, which keeps what was read before it. Whatever is
  ## wrong with the box is no fault of the picture: a resolution whose box is too short or
  ## has a numerator or a denominator of 0 is not there, and a bad length ends the reading.
  ## Of several boxes of one sort the first that can be used counts, and bytes after the
  ## fields are ignored.
  resolutions = Resolutions()
  var
    cursor: BoxCursor
    box: Box
    done = false
  result = initBoxCursor(data, Box(content: content), cursor)
  while result == j2Ok and not done:
    result = cursor.next(data, budget, box, done)
    if result == j2Ok and not done:
      if box.kind == CaptureBox and resolutions.capture.isNone:
        resolutions.capture = parseResolution(data, box.content)
      elif box.kind == DisplayBox and resolutions.display.isNone:
        resolutions.display = parseResolution(data, box.content)
      done = resolutions.capture.isSome and resolutions.display.isSome
  if result != j2LimitReached:
    result = j2Ok

proc initMetadataCursor*(
    data: openArray[byte], form: J2kWrapper, cursor: var MetadataCursor
): J2kStatus {.raises: [].} =
  ## Starts a walk over the whole file, whose `form` is the one that `unwrap` found. A bare
  ## codestream has no boxes, so its walk is over at once.
  cursor = MetadataCursor()
  if form == j2wCodestream:
    result = j2Ok
  else:
    result = initBoxCursor(data, cursor.boxes)

proc initMetadataCursor*(
    data: openArray[byte], association: MetadataBox, cursor: var MetadataCursor
): J2kStatus {.raises: [].} =
  ## Starts a walk over the boxes inside an `mkAssociation` box that a walk over the same
  ## `data` gave. A walk does not go down by itself: start one for each association box that is
  ## of interest. The file decides how deep they go, eight bytes a level: bound the depth, or
  ## keep the cursors in a list instead of recursing.
  ##
  ## A box that passes the end of `data` is `j2CutData`, a negative offset or length
  ## `j2InvalidRequest`, and the walk is then over.
  cursor = MetadataCursor(inside: true)
  result = initBoxCursor(
    data, Box(content: association.data, toEnd: association.toEnd), cursor.boxes
  )

func uuidBox(data: openArray[byte], box: Box): MetadataBox =
  ## Reads a whole uuid box that holds its id (T.800 I.7.2).
  let content = box.content
  result = MetadataBox(
    kind: mkUuid,
    data: Span(offset: content.offset + IdLen, len: content.len - IdLen),
    toEnd: box.toEnd,
  )
  for i, value in result.id.mpairs:
    value = data[int(content.offset) + i]

proc next*(
    cursor: var MetadataCursor,
    data: openArray[byte],
    budget: var Budget,
    item: var MetadataBox,
    done: var bool,
): J2kStatus {.raises: [].} =
  ## Gives the next box of the walk, in the file's order. Pass the same `data` throughout.
  ##
  ## A walk over the file gives the XML, UUID and association boxes of its top level, before
  ## the codestream and after it. A walk over an association box gives the XML, UUID, label
  ## and association boxes directly inside it. Boxes of other types, and boxes inside other
  ## boxes, are passed over, and nothing tells that they were there.
  ##
  ## The first box of an association is the one that the others belong to (T.801 M.11.11).
  ## Among the boxes passed over are the number list 'nlst', which often stands first and says
  ## which codestream or layer is meant, and the grouping box 'grp ' with all that it holds.
  ##
  ## A UUID box too short for its id is passed over like a box of another type (T.800 I.7.2
  ## lets a reader ignore any).
  ##
  ## Costs one unit of work for each box on the way, the ones passed over too, and no memory.
  ##
  ## - `j2Ok`: `item` is a whole box, or `done` is true and the walk is over.
  ## - `j2CutData`: the data ends inside a box, of whatever type. So does a UUID box that runs
  ##   to the end of the file and is too short for its id. A cut association box is not given,
  ##   nor the whole boxes in it.
  ## - `j2BadBox`: a box length is not legal, or passes the end of the association box.
  ## - `j2LimitReached`: `budget` refuses a box. The walk stands before that box and can go on
  ##   with another budget.
  ##
  ## The faults end the walk: `done` is true, and a further call gives `j2Ok` and no box.
  ## `item` changes only when a box is given.
  ##
  ## No status of a walk is the picture's, wherever the box stands: `unwrap` tells that.
  var
    box: Box
    found = false
  result = j2Ok
  done = false
  while result == j2Ok and not found and not done:
    result = cursor.boxes.next(data, budget, box, done)
    if result == j2Ok and not done:
      case box.kind
      of XmlBox:
        item = MetadataBox(kind: mkXml, data: box.content, toEnd: box.toEnd)
        found = true
      of AssociationBox:
        item = MetadataBox(kind: mkAssociation, data: box.content, toEnd: box.toEnd)
        found = true
      of LabelBox:
        if cursor.inside:
          item = MetadataBox(kind: mkLabel, data: box.content, toEnd: box.toEnd)
          found = true
      of UuidBox:
        if box.content.len >= IdLen:
          item = uuidBox(data, box)
          found = true
        elif box.toEnd:
          result = j2CutData # Nothing says that the file holds all of it.
      else:
        discard # T.800 I.8, and I.7.3 for uinf, which only tells where to read more.
  if result notin {j2Ok, j2LimitReached}:
    cursor = MetadataCursor()
    done = true
