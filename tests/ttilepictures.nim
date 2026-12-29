## Checks what `decodeTiles` of decode.nim makes of a tile: its pixels against the reference
## pictures, the channels of the request, a damaged block, and what a workspace keeps.
## `tileToPixels` was seen to fail with each of these
## taken out: the transform, the fault that a cut tile returns, the checks for a usable part and for
## styles, and any one of the releases but that of the joined bytes, which one layer never needs.
## `channelsOfTheRequest` was seen to fail with the components given to `emit` as they stand, and
## with the first bytes of the file in place of all.
## `wrongSymbol` was seen to fail with a wrong symbol that ended the tile, with the planes above it
## not restored, and with the status not told.
## `onlyWhatFitsIsKept` was seen to fail with any one of what drops a plane, and
## `onlyPlanesAreHeld` with the rows of the output kept. `badTileStopsTheHelper` was seen to fail
## with the assertion of `check` (plannedtiles.nim) taken out, and with the call of `check` here.

import std/[assertions, importutils, math]
import nimJPEG2000io/[budget, channels, coding, packets, parts, segments, types]
import nimJPEG2000io/decode {.all.} # `start` and `goOn`, which show in no result.
import refpics
import plannedtiles

proc decoded(
    picture: Picture,
    work: var Workspace,
    budget: var Budget,
    dst: var seq[byte],
    emitted: var bool,
): J2kStatus =
  var feature: J2kFeature
  doAssert picture.check.isAccepted # And no tile is bad, which the `{}` below says.
  dst = newSeq[byte](picture.format.totalBytes)
  result = work.decodeTiles(
    picture.data,
    picture.canvas,
    picture.styles,
    picture.index,
    picture.plan,
    picture.format,
    picture.channels,
    {},
    nil,
    budget,
    dst,
    emitted,
    feature,
  )

proc tileToPixels() =
  ## One workspace for all, and nothing stays charged after any of them.
  var
    work: Workspace
    dst: seq[byte]
    emitted: bool
  for file in ["rgb53mct.jp2", "rgb97mct.jp2", "grey53.jp2", "rgb97.jp2", "rgb53.jp2"]:
    for reduction in 0 .. 1:
      var budget = budgetOf()
      let picture = opened(file, J2kOptions(reduce: reduction))
      doAssert picture.decoded(work, budget, dst, emitted) == j2Ok and emitted, file
      let verdict = sameSamples(dst, reference(file, reduction))
      doAssert verdict.same, verdict.why
      doAssert budget.freeMemory == Ample, "memory stays charged"
  # Half of the packets are gone.
  var picture = opened("rgb53.jp2")
  picture.index.parts[0].data.len = picture.index.parts[0].data.len div 2
  var budget = budgetOf()
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and emitted
  doAssert not sameSamples(dst, reference("rgb53.jp2", 0)).same
  # No part of the tile is there, or none that can be read.
  picture.index.tiles[0].stylesLost = true
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and not emitted
  picture.index.tiles[0].stylesLost = false
  picture.index.tiles[0].usable = 0
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and not emitted
  picture.index = PartIndex()
  doAssert picture.decoded(work, budget, dst, emitted) == j2CutData and not emitted
  for value in dst:
    doAssert value == 0, "written without a tile"

proc channelsOfTheRequest() =
  ## The channels are those that are asked for, and a palette is read from the file's bytes.
  var
    work: Workspace
    budget = budgetOf()
    plain, dst: seq[byte]
    emitted: bool
  let colours = opened("rgb53.jp2")
  template source(c: int): ChannelSource =
    direct(colours.canvas.components, c)

  doAssert colours.decoded(work, budget, plain, emitted) == j2Ok
  doAssert colours.through([source(2), source(0)]).decoded(work, budget, dst, emitted) ==
    j2Ok
  for i in 0 ..< dst.len div 2:
    doAssert dst[2 * i] == plain[3 * i + 2] and dst[2 * i + 1] == plain[3 * i]
  # Behind the file, an entry for each value: that value inverted.
  var grey = opened("grey53.jp2")
  doAssert grey.decoded(work, budget, plain, emitted) == j2Ok
  grey.channels.palette =
    Palette(entries: 256, entryBytes: 1, values: Span(offset: grey.data.len, len: 256))
  for value in countdown(255, 0):
    grey.data.add byte(value)
  let inverted = grey.through([column(0, 0, 8)])
  doAssert inverted.decoded(work, budget, dst, emitted) == j2Ok
  for i, value in dst:
    doAssert value == 255 - plain[i]
  doAssert budget.freeMemory == Ample, "memory stays charged"

proc fromPackets(picture: Picture, passes: int): seq[byte] =
  ## The pixels when the block at 10 in the list has only so many of its passes.
  privateAccess(Workspace)
  var
    work: Workspace
    budget = budgetOf()
    past: PacketPlace
    emitted = false
    fault = j2Ok
    feature: J2kFeature
  result = newSeq[byte](picture.format.totalBytes)
  doAssert work.start(picture.canvas, picture.styles, picture.plan, 0, budget, feature) ==
    j2Ok
  let span = picture.index.parts[0].data
  doAssert readPackets(
    picture.data,
    [span],
    work.components,
    nil,
    budget,
    work.packets,
    work.blocks,
    past,
    feature,
  ) == j2Ok
  work.blocks.list[10].spec.passes = typeof(BlockSpec().passes)(passes)
  doAssert work.write(
    int64, picture.data, picture.canvas, picture.plan, picture.format, picture.channels,
    nil, budget, result, emitted, fault, feature,
  ) == j2Ok
  doAssert fault == j2Ok

func squaredError(a, b: openArray[byte]): int =
  result = 0
  for i in 0 ..< a.len:
    result += (int(a[i]) - int(b[i])) * (int(a[i]) - int(b[i]))

proc wrongSymbol() =
  ## A block with a wrong segmentation symbol keeps the planes above it: 22 of its 34 passes,
  ## with this byte of its bytes changed. All other blocks are as they were.
  let sound = opened("grey53segsym.j2k")
  var damaged = sound
  damaged.data[868] = damaged.data[868] xor 0x55
  var
    work: Workspace
    budget = budgetOf()
    whole, dst: seq[byte]
    emitted: bool
  doAssert sound.decoded(work, budget, whole, emitted) == j2Ok
  doAssert sound.fromPackets(34) == whole
  doAssert damaged.decoded(work, budget, dst, emitted) == j2DamagedData and emitted
  doAssert dst == sound.fromPackets(22)
  doAssert squaredError(dst, whole) * 2 < squaredError(sound.fromPackets(0), whole)
  doAssert budget.freeMemory == Ample, "memory stays charged"
  # Packets that end early are told first.
  damaged.index.parts[0].data.len -= 30
  doAssert damaged.decoded(work, budget, dst, emitted) == j2CutData and emitted

proc faultsAndEnds() =
  ## No picture has two faults that the driver can tell apart, so the rule is asked itself.
  var fault = j2Ok
  doAssert fault.goOn(j2Ok) == j2Ok and fault == j2Ok
  doAssert fault.goOn(j2BadPacket) == j2Ok and fault == j2BadPacket
  doAssert fault.goOn(j2DamagedData) == j2Ok and fault == j2BadPacket, "the first stays"
  for status in [j2LimitReached, j2Stopped, j2InvalidRequest]:
    doAssert fault.goOn(status) == status and fault == j2BadPacket

proc onlyWhatFitsIsKept() =
  ## The planes of the picture before are gone before the next one charges anything.
  privateAccess(Workspace)
  let whole = opened("rgb53.jp2")
  var
    work: Workspace
    budget = budgetOf()
    dst: seq[byte]
    emitted: bool
    feature: J2kFeature

  proc start(work: var Workspace, picture: Picture) =
    doAssert work.start(
      picture.canvas, picture.styles, picture.plan, 0, budget, feature
    ) == j2Ok

  proc samples(work: Workspace): seq[int] =
    for plane in work.whole:
      result.add plane.samples.len
    for plane in work.real:
      result.add plane.samples.len

  doAssert whole.decoded(work, budget, dst, emitted) == j2Ok
  let kept = work.samples
  doAssert kept.len == 3 and min(kept) > 61 * 43
  work.start(whole)
  doAssert work.samples == kept
  work.start(opened("rgb53.jp2", J2kOptions(reduce: 1)))
  doAssert work.samples == @[0, 0, 0]
  doAssert whole.decoded(work, budget, dst, emitted) == j2Ok
  work.start(opened("grey53.jp2"))
  doAssert work.samples == @[0], "a plane of a component that is gone"
  doAssert whole.decoded(work, budget, dst, emitted) == j2Ok
  work.start(opened("rgb97.jp2"))
  doAssert work.samples == @[0, 0, 0], "planes of the other wavelet"
  doAssert opened("rgb97.jp2").decoded(work, budget, dst, emitted) == j2Ok
  work.start(whole)
  doAssert work.samples == @[0, 0, 0], "planes of the other wavelet"

proc onlyPlanesAreHeld() =
  ## What a workspace holds beside its planes after a tile is no memory at all, also where the
  ## rows of the output are as wide as the picture and the tile was cut.
  privateAccess(Workspace)
  let whole = opened("rgb53mct.jp2")
  doAssert whole.check.isAccepted # As in `decoded`; `cut` has the same settings.
  var cut = whole
  cut.index.parts[0].data.len = cut.index.parts[0].data.len div 2
  var
    dst = newSeq[byte](whole.format.totalBytes)
    emitted: bool
    budget = budgetOf()
    feature: J2kFeature

  proc run(work: var Workspace, picture: Picture) =
    discard work.decodeTiles(
      picture.data,
      picture.canvas,
      picture.styles,
      picture.index,
      picture.plan,
      picture.format,
      picture.channels,
      {},
      nil,
      budget,
      dst,
      emitted,
      feature,
    )
    doAssert emitted

  for picture in [whole, cut]:
    let before = getOccupiedMem()
    var work: Workspace
    work.run(picture)
    when not defined(useMalloc): # That counts nothing.
      doAssert getOccupiedMem() > before + 3 * 61 * 43 * sizeof(int64)
    work.whole = @[]
    doAssert getOccupiedMem() == before,
      $(getOccupiedMem() - before) & " bytes beside the planes"

proc badTileStopsTheHelper() =
  ## A picture with a tile that `decodeTiles` must be told to pass over is not decoded as if it
  ## had none.
  var picture = handMade(320, 128)
  var own = picture.styles.main
  own.cod.packets.transform = ctPart1 # One component cannot be transformed.
  picture.styles.tiles = @[TileCoding(id: 1, header: own)]
  var
    work: Workspace
    budget = budgetOf()
    dst: seq[byte]
    emitted: bool
  doAssertRaises(AssertionDefect):
    discard picture.decoded(work, budget, dst, emitted)

proc main() =
  badTileStopsTheHelper()
  tileToPixels()
  channelsOfTheRequest()
  wrongSymbol()
  faultsAndEnds()
  onlyWhatFitsIsKept()
  onlyPlanesAreHeld()

when isMainModule:
  main()
