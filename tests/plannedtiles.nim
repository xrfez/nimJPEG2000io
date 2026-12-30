## The pictures that the tests of a tile work on, opened from a reference file or made by hand,
## with a request planned, and what `checkTiles` of tile.nim says of one. `counted` serves ttile.nim
## alone, and stands here because that file is full.

import std/[assertions, math]
import
  nimJPEG2000io/
    [budget, channels, coding, grid, jp2, layout, markers, parts, pixels, tile, types]
from nimJPEG2000io/parts {.all.} import addTile
import refpics
from packetstreams import limitsOf

const Ample* = 1'i64 shl 40 ## A limit that the pictures here do not reach.

type Picture* = object ## A file read as far as its tile-parts, and a request planned.
  data*: seq[byte]
  canvas*: Canvas
  styles*: CodingSet
  index*: PartIndex
  plan*: Plan
  channels*: Channels
  format*: PixelFormat

proc budgetOf*(memory = Ample, work = Ample): Budget =
  ## A new budget, with nothing charged and at most `Ample` output samples.
  doAssert initBudget(memory, work, Ample, result) == j2Ok

proc freeMemory*(budget: Budget): int64 =
  ## The most memory that `budget` still takes, found on copies: `budget` is not charged. Bits 40
  ## through 0 are probed, so the ceiling is `2 * Ample - 1`.
  for shift in countdown(40, 0):
    var probe = budget
    if probe.charge(costMemory, result + (1'i64 shl shift)) == j2Ok:
      result += 1'i64 shl shift

func direct*(components: openArray[Component], c: int): ChannelSource =
  ## Component `c` as it stands.
  ChannelSource(
    component: c,
    column: NoColumn,
    depth: components[c].precision,
    signed: components[c].signed,
  )

proc layOutChannels(picture: var Picture) =
  var budget = budgetOf()
  doAssert pixelFormat(
    picture.plan.output, picture.canvas.components, picture.channels.sources,
    picture.plan.pixelSpacing, budget, picture.format,
  ) == j2Ok

proc planned*(picture: var Picture, options: J2kOptions) =
  ## Plans `options` anew: each component is a channel again, whatever `through` had set.
  doAssert plan(picture.canvas, options, limitsOf(options), picture.plan) == j2Ok
  picture.channels = Channels()
  for c in 0 ..< picture.canvas.components.len:
    picture.channels.sources.add direct(picture.canvas.components, c)
  picture.layOutChannels

proc opened*(data: seq[byte], options = J2kOptions()): Picture =
  ## Opens a picture and plans `options`. Fails by assertion when its headers are refused.
  var
    budget = budgetOf()
    wrapper: Wrapper
    header: MainHeader
  result = Picture(data: data)
  doAssert unwrap(result.data, budget, wrapper) == j2Ok
  doAssert readMainHeader(
    result.data, wrapper.codestream, budget, result.canvas, result.styles, header
  ) == j2Ok
  doAssert readParts(
    result.data, wrapper.codestream, result.canvas, header, budget, result.styles,
    result.index,
  ) == j2Ok
  result.planned(options)

proc opened*(file: string, options = J2kOptions()): Picture =
  ## The same for the reference picture `file`.
  opened(reference(file, 0).fileBytes, options)

proc check*(
    picture: Picture, budget: var Budget, standing = j2Ok
): tuple[status: J2kStatus, feature: J2kFeature] =
  ## What `checkTiles` says; `standing` is the fault found before it. Charges `budget` with
  ## the work, and gives the memory back. Fails by assertion where `checkTiles` passes over a
  ## tile for its settings.
  var badTiles: set[uint16]
  result.status = checkTiles(
    picture.canvas, picture.styles, picture.index, picture.plan, picture.format,
    picture.channels, standing, nil, budget, result.feature, badTiles,
  )
  doAssert badTiles == {}, "tiles with invalid settings"

proc check*(picture: Picture): tuple[status: J2kStatus, feature: J2kFeature] =
  ## The same, against a new budget of `Ample`.
  var budget = budgetOf()
  picture.check(budget)

func isAccepted*(got: tuple[status: J2kStatus, feature: J2kFeature]): bool =
  ## Whether the status is `j2Ok`; the feature is not looked at.
  got.status == j2Ok

proc counted*(picture: Picture): int64 =
  ## The least memory that is enough, of a picture whose tiles are accepted.
  var short = 0'i64 # Not enough.
  result = Ample
  while result - short > 1:
    let middle = short + (result - short) div 2
    var budget = budgetOf(memory = middle)
    let got = picture.check(budget)
    if got.isAccepted:
      result = middle
    else:
      doAssert got.status == j2LimitReached, "only the memory is short here"
      short = middle
    doAssert budget.freeMemory == middle, "memory stays charged"

proc components*(picture: Picture, tile = 0'i64): seq[TileComponent] =
  ## What the plan needs of each component of `tile`, all charged to one new budget.
  var
    budget = budgetOf()
    feature: J2kFeature
  for c in 0 ..< picture.canvas.components.len:
    var tc: TileComponent
    doAssert picture.plan.tileComponent(
      picture.canvas, picture.styles, tile, c, budget, tc, feature
    ) == j2Ok
    result.add tc

proc handMade*(width: int64, tileWidth: int64, levels = 1): Picture =
  ## A picture of tiles in a row, without a file, 64 samples high. Each tile has a usable part.
  result.canvas = Canvas(
    image: Rect(x1: width, y1: 64),
    tileWidth: tileWidth,
    tileHeight: 64,
    components: @[Component(dx: 1, dy: 1, precision: 8)],
  )
  var params =
    CodingParams(levels: levels, blockWidth: 6, blockHeight: 6, wavelet: wave53)
  for r in 0 .. levels:
    params.precincts[r] = Precinct(x: 15, y: 15)
  var quant = Quantisation(kind: quantNone, guardBits: 2, count: 1 + 3 * levels)
  for i in 0 ..< int(quant.count):
    quant.steps[i].exponent = 8
  result.styles.main = CodingHeader(
    hasCod: true,
    cod: Cod(packets: PacketStyle(layers: 1), coding: params),
    hasQuant: true,
    quant: quant,
  )
  for tile in 0 ..< ceilDiv(int(width), int(tileWidth)):
    result.index.addTile TileParts(tile: uint16(tile), count: 1, usable: 1)
  result.planned(J2kOptions())

proc through*(picture: Picture, sources: openArray[ChannelSource]): Picture =
  ## A copy with `sources` as its channels and the format laid out for them.
  result = picture
  result.channels.sources = @sources
  result.layOutChannels

func column*(component: int, offset, depth: int64): ChannelSource =
  ## A channel that looks `component` up in the palette, `offset` bytes into an entry.
  ChannelSource(component: component, column: int(offset), offset: offset, depth: depth)
