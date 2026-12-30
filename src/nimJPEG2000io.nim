## Decodes JPEG 2000 pictures, whole or a region of them, at full or at a reduced size, and tells
## what a picture is from its headers. Reads a bare codestream, JP2, or a JPX file whose first
## picture is one whole codestream, from a file or from bytes in memory.
##
## No call raises, on any input. A `J2kResult` says how a call ended.

import std/[options, os, sequtils, syncio]
when defined(posix):
  import std/posix
import
  nimJPEG2000io/[
    budget, channels, coding, decode, displayoutput, gaps, grid, jp2, layout, markers,
    metadata, parts, pixels, tile, types,
  ]

export
  types.J2kStatus, types.J2kFeature, types.J2kRect, types.J2kOptions, types.J2kPixels,
  types.J2kWrapper, types.J2kColourKind, types.J2kSpan, types.J2kLab,
  types.J2kColourSpace, types.J2kComponent, types.J2kChannelKind, types.J2kChannel,
  types.J2kOutputChannel, types.J2kDensity, types.J2kInfo, types.J2kResult,
  types.DefaultMaxWidth, types.DefaultMaxHeight, types.DefaultMaxSamples,
  types.DefaultMaxBytes, types.DefaultMaxWork, types.ok, types.describe, types.`$`

const
  # Brands of files that hold more than JP2 does, as `Wrapper.brand` gives them.
  MotionBrand = 0x6D6A_7032'u32 # 'mjp2'
  SimpleMotionBrand = 0x6D6A_3273'u32 # 'mj2s'
  HighThroughputBrand = 0x6A70_6820'u32 # 'jph '
  JpmBrand = 0x6A70_6D20'u32 # 'jpm '

type
  J2kImage* = object
    ## Owns tightly packed rows of pixels, from top to bottom.
    ##
    ## Used again, it keeps the storage of the largest picture it has held, also after a failure,
    ## and no limit counts what is kept. Assign `J2kImage()` to give it back.
    width*, height*: int ## Dimensions in pixels.
    channels*: int
      ## Channels per pixel. RGB and RGBA use one byte per channel. For other layouts, use
      ## `J2kResult.info.pixelStride` for the bytes per pixel and `outputChannels` for their layout.
    pixels*: seq[byte] ## The output bytes, with no padding between rows.

  J2kDecoder* = object
    ## Keeps the memory of the samples from one decode to the next. That pays only for a program
    ## built with `-d:useMalloc` that decodes many pictures or regions of one size: it saves about
    ## a tenth of the time at best, often less. With Nim's own allocator it saves little or
    ## nothing, and the call without a decoder does as well.
    ##
    ## Between two calls it holds 8 to 19 bytes for each sample of the last picture, more for a
    ## small region, and no limit counts them. Assign `J2kDecoder()` to give them back. It can be
    ## moved, not copied, and serves one call at a time.
    work: Workspace

  Prepared = object
    ## What the headers of a file say, and the request planned from them.
    limits: J2kLimits ## Those of the options.
    budget: Budget
    wrapper: Wrapper
    canvas: Canvas ## Without components until SIZ was read.
    styles: CodingSet
    header: MainHeader
    index: PartIndex
    channels: Channels
    plan: Plan
    format: PixelFormat
    display: DisplayOutput
    badTiles: set[uint16] ## The tiles of the request whose settings cannot be right.
    decodable: bool
      ## Nothing is in the way of a decode, though some tiles may be skipped.

func note(
    r: var J2kResult, status: J2kStatus, feature = j2fUnspecified, marker = 0'u16
) =
  ## Records how a step ended. The first failure stays.
  if r.status == j2Ok and status != j2Ok:
    r.status = status
    r.marker = marker
    if status == j2UnsupportedFeature:
      r.feature = feature

func endWith(r: var J2kResult, status: J2kStatus, feature = j2fUnspecified) =
  ## Records what ended a decode, also in place of a fault that the picture was decoded despite.
  r.status = status
  r.feature = feature
  r.marker = 0

func rect(r: Rect): J2kRect =
  J2kRect(x: r.x0, y: r.y0, width: r.x1 - r.x0, height: r.y1 - r.y0)

proc chargeList(budget: var Budget, count, recordSize: int64): J2kStatus =
  ## Pays for a list. No product overflows: each entry is backed by bytes of the file.
  budget.charge(costMemory, count * recordSize)

func brandFeature(wrapper: Wrapper): J2kFeature =
  ## Names what a file is that does not claim to be a JP2 file.
  if wrapper.form == j2wJpx:
    result = j2fJpx
  else:
    case wrapper.brand
    of MotionBrand, SimpleMotionBrand:
      result = j2fMotionJpeg2000
    of JpmBrand:
      result = j2fJpm
    of HighThroughputBrand:
      result = j2fHighThroughput
    else:
      result = j2fUnspecified

proc tellColour(colour: Colour, budget: var Budget, info: var J2kInfo): J2kStatus =
  ## Copies the one colour that the wrapper keeps, but of a profile only its place.
  result = j2Ok
  if colour.kind != ckNone:
    result = budget.chargeList(1, sizeof(J2kColourSpace))
    if result == j2Ok:
      let kind =
        if colour.kind == ckProfile:
          j2cIcc
        else:
          case colour.number
          of 12: j2cCmyk
          of 14: j2cLab
          of 16: j2cSrgb
          of 17: j2cGrey
          of 18: j2cSycc
          else: j2cUnknown
      # The profile is an empty span for a number, and the number zero for a profile.
      info.colourSpaces =
        @[J2kColourSpace(kind: kind, enumCs: colour.number, iccProfile: colour.profile)]

func boundedDensity(resolution: Option[Resolution]): J2kDensity =
  let
    raw = resolution.get(Resolution())
    x = raw.across.perMetre
    y = raw.down.perMetre
  # A resolution that is not there has 0 on both axes, which the lower bound turns away. The upper
  # one keeps conversion to int64 safe for callers that need it.
  if x in 1e-12 .. 1e12 and y in 1e-12 .. 1e12:
    result = J2kDensity(x: x, y: y)

proc readWrapper(made: var Prepared, data: openArray[byte], r: var J2kResult) =
  let status = unwrap(data, made.budget, made.wrapper)
  r.note(status, made.wrapper.brandFeature)
  r.info.wrapper = made.wrapper.form
  r.info.image =
    J2kRect(width: made.wrapper.header.width, height: made.wrapper.header.height)
  r.note tellColour(made.wrapper.colour, made.budget, r.info)
  var resolutions: Resolutions
  r.note readResolution(data, made.wrapper.resolution, made.budget, resolutions)
  r.info.captureDensity = resolutions.capture.boundedDensity
  r.info.displayDensity = resolutions.display.boundedDensity

proc tellCanvas(canvas: Canvas, budget: var Budget, info: var J2kInfo): J2kStatus =
  ## Copies what SIZ says. `canvas` is valid.
  info.image = canvas.image.rect
  info.pixelSpacing = canvas.pixelSpacing
  info.firstTile = J2kRect(
    x: canvas.tileX, y: canvas.tileY, width: canvas.tileWidth, height: canvas.tileHeight
  )
  var tiles: TileRange
  result = tilesTouched(canvas, canvas.image, tiles)
  if result == j2Ok:
    # The first tile holds the image's first point, so the image touches all of them.
    info.tilesAcross = tiles.indices.x1
    info.tilesDown = tiles.indices.y1
    result = budget.chargeList(canvas.components.len, sizeof(J2kComponent))
  if result == j2Ok:
    info.components = newSeqOfCap[J2kComponent](canvas.components.len)
    for component in canvas.components:
      info.components.add J2kComponent(
        depth: component.precision,
        signed: component.signed,
        xSpacing: component.dx,
        ySpacing: component.dy,
      )

proc readMain(made: var Prepared, data: openArray[byte], r: var J2kResult) =
  ## Reads the main header, and tells what it says as far as it goes.
  let status = readMainHeader(
    data, made.wrapper.codestream, made.budget, made.canvas, made.styles, made.header
  )
  r.note(status, made.header.feature, made.header.marker)
  if made.canvas.components.len > 0:
    r.note tellCanvas(made.canvas, made.budget, r.info)
  if made.styles.main.hasCod:
    r.info.mainLevels = made.styles.main.cod.coding.levels
    r.info.mainLayers = int64(made.styles.main.cod.packets.layers)

func labDefaults(channels: Channels): J2kLab =
  # T.801 M.11.7.4.1. If JPX gives a colour to several channels, its first definition wins.
  result = J2kLab(rangeL: 100, rangeA: 170, rangeB: 200, illuminant: 0x00443530)
  for i in countdown(channels.definitions.high, 0):
    let definition = channels.definitions[i]
    if definition.kind == j2chColour:
      let
        source = channels.sources[definition.index]
        midpoint =
          if source.signed:
            0'u64
          else:
            1'u64 shl (source.depth - 1)
      case definition.association
      of 2:
        result.offsetA = uint32(min(midpoint, uint64(high(uint32))))
      of 3:
        result.offsetB = uint32(min((3 * midpoint) shr 2, uint64(high(uint32))))
      else:
        discard

proc tellChannels(
    made: var Prepared, data: openArray[byte], pixels: J2kPixels, r: var J2kResult
) =
  ## Lists the channels and gives a Lab colour its numbers. The charge of the lists goes over to
  ## `r.info` with them.
  let before = made.budget.memoryUsed
  r.note readChannels(data, made.wrapper, made.canvas, made.budget, made.channels)
  # Before component output drops the definitions that the defaults need.
  for space in r.info.colourSpaces.mitems:
    if space.kind == j2cLab and made.channels.definitions.len > 0:
      let lab = made.wrapper.colour.lab
      space.lab = if lab.isSome: lab.get else: made.channels.labDefaults
  for source in made.channels.sources:
    if source.column != NoColumn:
      r.info.paletteEntries = made.channels.palette.entries
      break
  if pixels == j2pComponents:
    # The boxes still have to be valid, but their lists are only needed during validation.
    made.channels = Channels()
    discard made.budget.releaseMemory(made.budget.memoryUsed - before)
    r.info.pixels = pixels
    r.note listComponentChannels(made.canvas, made.budget, made.channels)
  r.info.channels = move(made.channels.definitions)

proc layOutPixels(made: var Prepared, info: var J2kInfo): J2kStatus =
  ## Works out where the channels lie in the caller's buffer, also for a picture that was
  ## refused or a request that was not valid: that has an output of no pixels.
  # `pixelFormat` charges the list the layout keeps. This is the one the caller gets.
  result = made.budget.chargeList(made.channels.sources.len, sizeof(J2kOutputChannel))
  if result == j2Ok:
    result = pixelFormat(
      made.plan.output, made.canvas.components, made.channels.sources,
      made.plan.pixelSpacing, made.budget, made.format,
    )
    if result == j2Ok and made.format.totalBytes > int64(high(int)):
      result = j2LimitReached # On a 32-bit computer no buffer is that long.
  if made.format.channels.len > 0:
    info.outputChannels = made.format.channels
    info.pixelStride = made.format.pixelStride

func outputBytes(made: Prepared, pixels: J2kPixels): int64 =
  if pixels.displayChannels > 0: made.display.bytes else: made.format.totalBytes

proc previewLevels(
    made: var Prepared,
    plan: Plan,
    onlyTile: bool,
    levels: var int,
    questions: var Questions,
): J2kStatus =
  # Use the same tile set and coding overrides as the explicit-reduction checks.
  result = j2Ok
  for tile in plan.touched:
    result = questions.askWhenDue(made.budget)
    if result == j2Ok:
      result = made.budget.charge(costWork, 1)
    if result != j2Ok:
      return
    if onlyTile or made.index.usableParts(tile) > 0:
      for component in 0 ..< made.canvas.components.len:
        var style: Style
        let status =
          resolve(made.styles, uint16(tile), uint16(component), made.budget, style)
        case status
        of j2Ok:
          levels = min(levels, int(style.coding.levels))
        of j2BadHeader:
          break # The ordinary tile check reports the damage.
        else:
          result = status
          return

proc planPreview(made: var Prepared, options: J2kOptions, info: J2kInfo): J2kStatus =
  var
    exact = options
    checked: TileRange
    levels: int
    questions = initQuestions(options.stop, made.budget)
  exact.atLeast = 0
  let onlyTile = info.tilesAcross == 1 and info.tilesDown == 1
  result = j2Ok
  for reduce in 1 .. int(info.mainLevels):
    exact.reduce = reduce
    var candidate: Plan
    result = made.budget.charge(costWork, made.canvas.components.len)
    if result == j2Ok:
      result = plan(made.canvas, exact, made.limits, candidate)
    if result != j2Ok:
      return
    let
      size = candidate.output
      width = size.x1 - size.x0
      height = size.y1 - size.y0
    # The longer side of a thin region can still be long enough when no pixel is left.
    if max(width, height) < options.atLeast or min(width, height) == 0:
      break
    # Subsampled components may use a different set of tiles at each reduction.
    if candidate.tiles != checked:
      levels = MaxDecompositionLevels
      result = made.previewLevels(candidate, onlyTile, levels, questions)
      if result != j2Ok:
        return
      checked = candidate.tiles
    # A coarser reduction can miss the tile that refuses this one, so the search goes on.
    if reduce <= levels:
      made.plan = candidate

proc planRequest(
    made: var Prepared,
    data: openArray[byte],
    options: J2kOptions,
    r: var J2kResult,
    displayFeature: var J2kFeature,
    ownsOutput: bool,
): J2kStatus =
  ## Goes on from a canvas: channels, plan, pixel layout, and what stands in the way of the tiles.
  ## Returns `j2UnsupportedFeature`, named in `displayFeature`, for a picture that cannot be shown
  ## as `options.pixels` asks, which is told last. Anything else is noted in `r`.
  let displayRequested = options.pixels.displayChannels > 0
  var feature: J2kFeature
  made.tellChannels(data, options.pixels, r)
  r.note plan(made.canvas, options, made.limits, made.plan)
  if r.ok and options.atLeast > 0 and r.info.paletteEntries == 0:
    r.note made.planPreview(options, r.info)
  let request = made.plan
    # The tiles are asked for this one, also when no pixels come of it.
  var standing = j2Ok
    # What is told after what the settings of the tiles have in the way.
  if options.reduce > r.info.mainLevels:
    # The plan knows no levels, and a tile can have more than the bound that
    # `J2kOptions.reduce` promises.
    made.plan = Plan()
    standing = j2InvalidRequest
  elif not (made.styles.main.hasCod and made.styles.main.hasQuant):
    # The main header ended early, which has been noted: nothing says how the tiles are coded.
    made.plan = Plan()
  r.info.output = made.plan.output.rect
  let pixels = made.layOutPixels(r.info)
  if standing == j2Ok:
    standing = pixels
  if r.ok and standing == j2Ok and displayRequested:
    let display = planOutput(
      r.info, data, options.pixels, made.format, made.budget, made.display,
      displayFeature,
    )
    if display == j2UnsupportedFeature:
      result = display
    else:
      standing = display
  if r.ok and standing == j2Ok and result == j2Ok and ownsOutput:
    if max(r.info.output.width, r.info.output.height) > int64(high(int)):
      standing = j2LimitReached
    else:
      standing = made.budget.charge(costMemory, made.outputBytes(options.pixels))
  if r.ok:
    if standing == j2Ok:
      standing = request.reserveGaps(made.channels, made.budget)
    let tiles = checkTiles(
      made.canvas, made.styles, made.index, request, made.format, made.channels,
      standing, options.stop, made.budget, feature, made.badTiles,
    )
    r.note(tiles, feature)
    if tiles == j2InvalidRequest:
      # Also for a tile with fewer levels than the main header, and than the request skips.
      r.info.output = J2kRect()
  made.decodable = r.ok and result == j2Ok
  if made.decodable and displayRequested:
    r.info.tellDisplay(options.pixels)

proc prepare(
    made: var Prepared,
    data: openArray[byte],
    options: J2kOptions,
    r: var J2kResult,
    fileBytes = 0'i64,
    ownsOutput = false,
) =
  ## Reads the headers and plans the request, for a peek to tell and a decode to start from.
  ## `r` gets the status, and the information as far as the headers could be read.
  ##
  ## The first failure counts, in this order: the limits, the wrapper, the main header, the
  ## tile-parts, the channels' boxes, the request, the settings of the tiles in their order, the levels
  ## of the main header, the pixels, then what else is not built of the tiles, and their memory.
  ## The pixel limits apply to stored channels or codestream components as requested.
  ## RGB and RGBA must fit both the stored and display layouts.
  ## Only what a decode goes on behind waits until the end: first settings of a tile that cannot
  ## be right, wherever it stands, then a cut or a fault among the tile-parts. Behind these comes
  ## `j2fDisplayChannels`, for a picture that decodes, but not to RGB or RGBA.
  r.note limitsInForce(options, made.limits)
  if r.ok:
    # Only a negative limit fails.
    discard initBudget(
      made.limits.maxBytes, made.limits.maxWork, made.limits.maxSamples, made.budget
    )
    # File calls have already checked that their input fits by itself.
    discard made.budget.charge(costMemory, fileBytes)
    made.readWrapper(data, r)
  if r.ok:
    made.readMain(data, r)
  # Without a first SOT this ends at once, and what stood in its way has been noted.
  let parts = readParts(
    data, made.wrapper.codestream, made.canvas, made.header, made.budget, made.styles,
    made.index,
  )
  if parts notin {j2CutData, j2BadHeader}:
    r.note(parts, made.index.feature, made.index.marker)
  var
    displayStatus = j2Ok
    displayFeature: J2kFeature
  if made.canvas.components.len > 0:
    displayStatus = made.planRequest(data, options, r, displayFeature, ownsOutput)
  if made.badTiles != {}:
    r.note j2BadHeader
  r.note(parts, marker = made.index.marker)
  if made.wrapper.cut:
    r.note j2CutData
  r.note(displayStatus, displayFeature)

proc peekJ2k*(data: openArray[byte], options = J2kOptions()): J2kResult {.raises: [].} =
  ## Reads the headers in `data` and tells what the picture is and what `options` ask of it. No
  ## sample is decoded, nothing is allocated for samples, and `data` is not kept.
  ##
  ## The status is what `decodeJ2k` would end with as far as the headers show it: `j2Ok`, or the
  ## first thing that is in the way, as a feature that is not decoded yet, named in `feature`, or
  ## a limit of `options`. `info` is filled in either case, as far as the headers could be read.
  ## `j2Stopped` says that `options.stop` returned true, before all tiles were checked.
  ## `j2CutData` and `j2BadHeader` can also mean that only some tiles or a later part of the file
  ## are missing or damaged. They are told when nothing else is in the way, and a tile with settings
  ## that cannot be right before anything missing or damaged, wherever it stands.
  ##
  ## The lists in `info` are copies, and count towards `maxBytes`. So does the stored pixel
  ## buffer when the requested display format needs conversion. A refused display layout
  ## gives `j2fDisplayChannels` after any limit or header problem and describes the stored pixels.
  ## A decode into a `J2kImage` counts `outputSize` bytes more than this call, so it can end in
  ## `j2LimitReached` after `j2Ok` here.
  var made: Prepared
  result = J2kResult()
  made.prepare(data, options, result)

proc decodePrepared(
    made: var Prepared,
    work: var Workspace,
    data: openArray[byte],
    dst: var openArray[byte],
    options: J2kOptions,
    r: var J2kResult,
) =
  let bytes = made.outputBytes(options.pixels)
  let displayRequested = options.pixels.displayChannels > 0
  if bytes > int64(dst.len):
    r.endWith(j2BufferTooSmall)
  else:
    var
      emitted = false
      incomplete = false
      last: int64
      feature = j2fUnspecified
    let status =
      if displayRequested:
        work.decodeDisplay(
          data, made.canvas, made.styles, made.index, made.plan, made.format,
          made.channels, made.badTiles, options.stop, made.budget, made.display, dst,
          emitted, incomplete, last, feature,
        )
      else:
        work.decodeTiles(
          data, made.canvas, made.styles, made.index, made.plan, made.format,
          made.channels, made.badTiles, options.stop, made.budget, dst, emitted,
          incomplete, last, feature,
        )
    if status in TileFaults:
      # What the headers told comes first.
      r.note(status)
    elif status != j2Ok:
      r.endWith(status, feature)
    if emitted:
      r.written = int(bytes)
      # It describes a picture, so it stays false without one.
      r.info.incomplete = incomplete
      if not r.ok:
        r.gaps = missingRects(
          made.canvas, made.plan, made.channels, made.index, made.badTiles, last
        )
        if displayRequested:
          dst.clearMissing(r.gaps, r.info.output.width, r.info.pixelStride)

proc decodeJ2k*(
    decoder: var J2kDecoder,
    data: openArray[byte],
    dst: var openArray[byte],
    options = J2kOptions(),
): J2kResult {.raises: [].} =
  ## Decodes the picture in `data`, or what `options` ask of it, into `dst`: `outputSize` bytes,
  ## rows from top to bottom without padding, and in each pixel the channels as
  ## `J2kInfo.outputChannels` lists them. `options.pixels` selects stored channels, codestream
  ## components, RGB, or straight RGBA. Display formats use one byte per channel.
  ## A longer `dst` is left as it is behind the picture, and a shorter one
  ## returns `j2BufferTooSmall`, with `info` to tell the size that is needed.
  ##
  ## `written` is the size of the output, or 0 when `dst` was not touched. It is not 0 after
  ## `j2Ok`, unless the output is empty, and after `j2CutData`, `j2BadHeader`, `j2BadPacket` and
  ## `j2DamagedData` when a part of the picture could be read: a code-block that tells its damage
  ## keeps the bit-planes above it, and what is missing has zero coefficients, which gives blurred
  ## places, or the middle of the range where nothing is known.
  ## A tile cut right behind its header, with none of its data, gives one flat tone and
  ## `j2CutData`.
  ## A tile with its packet headers in its packets that were shortened within its own lengths
  ## gives what could be decoded, with `info.incomplete` set. One whose headers stand apart
  ## gives `j2CutData` when data end before the last wanted packet. The status still tells the
  ## first fault, if any.
  ##
  ## Tiles are decoded one after the other, only those that hold pixels of the region, in the memory
  ## of the largest. Once one is written, `written` is the size of the output also after
  ## `j2Stopped` and `j2LimitReached`. Every tile that is missing, has invalid settings, or was not
  ## reached gives zero wherever its samples would appear in stored or component output.
  ## `gaps` locates these tiles, and RGB and RGBA clear every channel there. If no tile of the request
  ## can be read, `written` is 0 and `dst` is untouched.
  ##
  ## `info` and `status` are those of `peekJ2k` with the same options, except for what only a decode
  ## finds out: shortened tiles, faults in the packets and the code-blocks, a limit reached or
  ## a stop on the way, and a short `dst`. A limit or a stop is told also for a file that a peek
  ## calls cut or damaged.
  ##
  ## `decoder` changes nothing but the time a call takes.
  var made: Prepared
  result = J2kResult()
  made.prepare(data, options, result)
  if made.decodable:
    made.decodePrepared(decoder.work, data, dst, options, result)

proc decodeJ2k*(
    data: openArray[byte], dst: var openArray[byte], options = J2kOptions()
): J2kResult {.raises: [].} =
  ## Decodes one picture, as the call with a `J2kDecoder` does, and keeps no memory.
  var decoder: J2kDecoder
  result = decoder.decodeJ2k(data, dst, options)

proc clear(image: var J2kImage) =
  image.width = 0
  image.height = 0
  image.channels = 0
  image.pixels.setLen(0)

func startsIn(data: openArray[byte], pixels: seq[byte]): bool =
  if data.len > 0 and pixels.len > 0:
    let
      first = cast[uint](addr data[0])
      start = cast[uint](addr pixels[0])
    result = first >= start and first - start < uint(pixels.len)

proc decodeImage(
    data: openArray[byte], image: var J2kImage, options: J2kOptions, fileBytes: int64
): J2kResult =
  var made: Prepared
  result = J2kResult()
  made.prepare(data, options, result, fileBytes, ownsOutput = true)
  if made.decodable:
    var work: Workspace
    let bytes = int(made.outputBytes(options.pixels))
    if data.startsIn(image.pixels):
      # Writing into the old buffer could overwrite the packets of a later tile.
      var pixels = newSeqUninit[byte](bytes)
      made.decodePrepared(work, data, pixels, options, result)
      if result.written > 0:
        image.pixels = move(pixels)
    else:
      if image.pixels.capacity >= bytes:
        image.pixels.setLenUninit(bytes)
      else:
        # The old pixels go first, so that old and new are never held together.
        image.pixels = @[]
        image.pixels = newSeqUninit[byte](bytes)
      made.decodePrepared(work, data, image.pixels, options, result)
  if result.written > 0 or result.ok:
    image.width = int(result.info.output.width)
    image.height = int(result.info.output.height)
    image.channels = result.info.outputChannels.len
    image.pixels.setLen(result.written)
  else:
    image.clear()

proc decodeJ2k*(
    data: openArray[byte], image: var J2kImage, options = J2kOptions()
): J2kResult {.raises: [].} =
  ## Decodes bytes in memory into `image`, keeping any partial picture the status describes.
  ## A successful empty region keeps its output layout. A failure with `written` zero clears
  ## the image. Pixel storage is reused when it fits and does not overlap `data`.
  ## `maxBytes` counts the decode workspace and the requested output, `outputSize` bytes more
  ## than `peekJ2k` counts.
  result = decodeImage(data, image, options, 0)

proc openRegular(path: string, file: var File, size: var int64): bool =
  if '\0' notin path:
    when defined(posix):
      # Open without waiting for a writer if the path leads to a FIFO.
      let fd = posix.open(path.cstring, O_RDONLY or O_NONBLOCK or O_CLOEXEC)
      if fd >= 0:
        var info: Stat
        if fstat(fd, info) == 0 and S_ISREG(info.st_mode):
          if open(file, fd):
            size = int64(info.st_size)
            result = true
        if not result:
          discard posix.close(fd)
    else:
      if fileExists(path) and open(file, path):
        try:
          let info = getFileInfo(file)
          if info.kind == pcFile:
            size = info.size
            result = true
        except IOError, OSError:
          discard
        if not result:
          close(file)

proc readSized(file: File, size: int, data: var string): J2kStatus =
  var bytes = newStringUninit(size)
  try:
    let got =
      if size == 0:
        0
      else:
        file.readBuffer(addr bytes[0], size)
    var extra: char
    if got == size and file.readBuffer(addr extra, 1) == 0 and
        getFileInfo(file).size == size:
      data = move(bytes)
      result = j2Ok
    else:
      result = j2IoFailed
  except IOError, OSError:
    result = j2IoFailed

proc loadFile(path: string, options: J2kOptions, data: var string): J2kStatus =
  var limits: J2kLimits
  result = limitsInForce(options, limits)
  if result == j2Ok:
    var
      file: File
      size: int64
    if not openRegular(path, file, size):
      result = j2IoFailed
    else:
      defer:
        close(file)
      # The string also needs its terminating byte.
      if size > min(limits.maxBytes, int64(high(int)) - 1):
        result = j2LimitReached
      else:
        result = readSized(file, int(size), data)

proc readJ2kFile*(
    path: string, image: var J2kImage, options = J2kOptions()
): J2kResult {.raises: [].} =
  ## Reads and decodes a regular file into `image`, as `decodeJ2k` does for bytes in memory.
  ## An open or read failure, a non-regular file, or a change in size while reading returns
  ## `j2IoFailed` and clears the image.
  ## `maxBytes` counts the file size checked before reading, the decode workspace and the output bytes.
  var data: string
  result.status = loadFile(path, options, data)
  if result.ok:
    result = decodeImage(data.toOpenArrayByte(0, data.high), image, options, data.len)
  else:
    image.clear()

proc peekJ2kFile*(path: string, options = J2kOptions()): J2kResult {.raises: [].} =
  ## Reads a regular file and reports its headers as `peekJ2k` does. Returns `j2IoFailed` if
  ## the file cannot be read or its size changes while reading.
  ## `maxBytes` counts what `readJ2kFile` counts: the file size checked before reading, the
  ## workspace that the headers show and the output bytes.
  var data: string
  result.status = loadFile(path, options, data)
  if result.ok:
    var made: Prepared
    made.prepare(
      data.toOpenArrayByte(0, data.high), options, result, data.len, ownsOutput = true
    )

func standIn(info: J2kInfo, canvas: var Canvas): J2kStatus =
  ## Makes the simplest picture of the size and pixel spacing in `info`: one component in one tile.
  ## A spacing that no header can give is left to `plan` to refuse.
  let image = info.image
  var right, lower = 0'i64
  result = checkedAdd(image.x, image.width, right)
  if result == j2Ok:
    result = checkedAdd(image.y, image.height, lower)
  if result == j2Ok:
    canvas = Canvas(
      image: Rect(x0: image.x, y0: image.y, x1: right, y1: lower),
      tileX: image.x,
      tileY: image.y,
      tileWidth: image.width,
      tileHeight: image.height,
      components:
        @[Component(dx: info.pixelSpacing, dy: info.pixelSpacing, precision: 8)],
    )

func outputSize*(info: J2kInfo, options = J2kOptions()): int {.raises: [].} =
  ## Returns the bytes that a decode with `options` writes: rows from top to bottom without
  ## padding. Stored pixels need info with `pixels == j2pStored`. RGB and RGBA need info
  ## from a stored, RGB or RGBA layout. Components are sized from `info.components`.
  ## If the needed layout is unavailable, this call returns 0. Without `atLeast`, the peek
  ## may have used a different region, reduction, callback or resource limits. With
  ## `atLeast`, use the info from a peek with the same `atLeast` and `region`.
  ##
  ## Returns 0 when no pixels would come of it: the region or reduction is not valid for the
  ## picture or holds no pixel, a limit is negative, the picture passes `maxWidth`,
  ## `maxHeight` or `maxSamples`, the size does not fit an `int` (where a peek gives
  ## `j2LimitReached`), or the peek could not read the required metadata. Even a refused picture
  ## can have a size. With explicit `reduce`, peek with the same options to check tiles or
  ## components with fewer levels than `info.mainLevels`.
  var
    limits: J2kLimits
    budget: Budget
    canvas: Canvas
    request: Plan
    format: PixelFormat
  result = 0
  var status = limitsInForce(options, limits)
  if status == j2Ok:
    # No limit on memory: the lists here are as long as the caller's own.
    status = initBudget(high(int64), high(int64), limits.maxSamples, budget)
  if status == j2Ok:
    status = standIn(info, canvas)
  if status == j2Ok:
    status = plan(canvas, options, limits, request)
  if status == j2Ok:
    # The plan knows no levels. More than a header can give are no picture's.
    if info.mainLevels > MaxDecompositionLevels or options.reduce > info.mainLevels:
      status = j2InvalidRequest
    elif options.atLeast > 0:
      request.output = Rect(x1: info.output.width, y1: info.output.height)
  let count = options.pixels.displayChannels
  if status == j2Ok and count > 0:
    let stored =
      case info.pixels
      of j2pStored:
        int64(info.outputChannels.len)
      of j2pRgb8, j2pRgba8:
        info.storedChannels
      of j2pComponents:
        0'i64
    if stored > 0 and info.outputChannels.len > 0 and
        info.outputChannels.allIt(sampleBytes(it.depth) > 0):
      let
        width = request.output.x1 - request.output.x0
        height = request.output.y1 - request.output.y0
      var bytes: int64
      status = displayBytes(width, height, count, bytes)
      if status == j2Ok and bytes div count <= limits.maxSamples div max(count, stored):
        result = int(bytes)
  elif status == j2Ok:
    var sources: seq[ChannelSource] = @[]
    if options.pixels == j2pComponents:
      sources = newSeqOfCap[ChannelSource](info.components.len)
      for component in info.components:
        sources.add ChannelSource(column: NoColumn, depth: component.depth)
    elif info.pixels == j2pStored:
      sources = newSeqOfCap[ChannelSource](info.outputChannels.len)
      for channel in info.outputChannels:
        sources.add ChannelSource(column: NoColumn, depth: channel.depth)
    status = pixelFormat(
      request.output, canvas.components, sources, request.pixelSpacing, budget, format
    )
    if status == j2Ok and format.totalBytes <= int64(high(int)):
      result = int(format.totalBytes)
