## Decodes reference pictures of one unsigned grey component of the 5/3 wavelet, in one tile and
## one tile-part, down to their samples. The packets are read by a small reader of its own, which
## takes every style of code-block, also those of several codeword segments and layers that
## `readPackets` refuses, or by `readPackets` itself. The reader of its own wants one precinct a
## resolution, packets in the order of layers and resolutions, and no markers among them.

import std/[assertions, bitops]
import
  nimJPEG2000io/[
    budget, coding, grid, jp2, layout, markers, packetbits, packets, parts, passes,
    quant, segments, synthesis, tables, types,
  ]
import refpics

type
  PictureBlock = object
    spec: BlockSpec
    bounds: Rect
    lengthBits: int ## Lblock (T.800 B.10.7.1).

  BandBlocks = object ## The blocks of one band, which are those of its one precinct.
    inclusion, zeroPlanes: Tree
    blocks: seq[PictureBlock]

  Piece = object ## What a packet header says of one codeword segment.
    passes: int
    len: int64

  Stream = object
    data: seq[byte]
    budget: Budget
    bits: Bits
    next: int64 ## Where the next packet begins.
    spans: BlockSpans

  Picture = object
    tc: TileComponent
    canvas: Canvas

  Tally* = object ## What the pictures hold, so that a test can tell what it has seen.
    blocks*: int
    rawPasses*, segmentsOfTwoPackets*: int
    heights*: set[uint8]

proc bit(s: var Stream): bool =
  doAssert s.bits.bit(s.data, s.budget, result) == j2Ok

proc number(s: var Stream, count: int): int =
  var value: uint64
  doAssert s.bits.readBits(s.data, count, s.budget, value) == j2Ok
  result = int(value)

proc passCount(s: var Stream): int =
  ## T.800 Table B.4.
  result = 1
  for (width, first) in [(1, 1), (1, 2), (2, 3), (5, 6), (7, 37)]:
    let value = s.number(width)
    result = first + value
    if value < (1 shl width) - 1:
      break

func precision(p: Picture): int64 =
  p.canvas.components[0].precision

proc bandBlocks(p: Picture, r: int, band: SubBand, s: var Stream): BandBlocks =
  let coding = p.tc.style.coding
  var
    precincts: PrecinctGrid
    grid: CodeBlockGrid
    quant: BandQuant
    feature: J2kFeature
  doAssert p.tc.precinctGrid(r, precincts) == j2Ok
  doAssert precincts.size.count == 1
  doAssert codeBlockGrid(
    precincts, band, 0, int(coding.blockWidth), int(coding.blockHeight), grid
  ) == j2Ok
  doAssert initBandQuant(p.tc.style, r, band, p.precision, quant, feature) == j2Ok
  if grid.size.count > 0:
    let size = grid.size
    doAssert initTree(size.columns, size.rows, s.budget, result.inclusion) == j2Ok
    doAssert initTree(size.columns, size.rows, s.budget, result.zeroPlanes) == j2Ok
    for i in 0 ..< size.count:
      var b = PictureBlock(lengthBits: 3)
      doAssert codeBlockRect(grid, i, b.bounds) == j2Ok
      let (width, height) = (b.bounds.x1 - b.bounds.x0, b.bounds.y1 - b.bounds.y0)
      doAssert initBlock(width, height, band, quant.planes, b.spec, feature) == j2Ok
      result.blocks.add b

proc readBlock(
    s: var Stream, band: var BandBlocks, leaf, layer: int, style: Style
): seq[Piece] =
  ## One block's part of a packet header (T.800 B.10): a length for each piece `split` cuts.
  var
    included = false
    zeroPlanes = 0
    runs: Runs
    feature: J2kFeature
  let isNew = band.blocks[leaf].spec.passes == 0
  if isNew:
    doAssert s.bits.below(band.inclusion, s.data, leaf, layer + 1, s.budget, included) ==
      j2Ok
  else:
    included = s.bit()
  if included:
    if isNew:
      doAssert s.bits.readValue(band.zeroPlanes, s.data, leaf, 38, s.budget, zeroPlanes) ==
        j2Ok
      doAssert band.blocks[leaf].spec.setZeroPlanes(zeroPlanes) == j2Ok
    let passes = s.passCount()
    while s.bit():
      inc band.blocks[leaf].lengthBits
    doAssert split(style, band.blocks[leaf].spec.passes, passes, runs, feature) == j2Ok
    for run in runs.list[0 ..< runs.count]:
      # T.800 B-19.
      let width = band.blocks[leaf].lengthBits + fastLog2(run.passes)
      result.add Piece(passes: run.passes, len: s.number(width))

proc readPacket(
    s: var Stream,
    bands: var seq[BandBlocks],
    layer: int,
    style: Style,
    tally: var Tally,
) =
  doAssert initBits(s.data, Span(offset: s.next, len: s.data.len - s.next), s.bits) ==
    j2Ok
  var pieces: seq[tuple[band, leaf: int, found: seq[Piece]]]
  if s.bit():
    for i in 0 ..< bands.len:
      for leaf in 0 ..< bands[i].blocks.len:
        pieces.add (i, leaf, s.readBlock(bands[i], leaf, layer, style))
  doAssert s.bits.finish(s.data, s.budget, s.next) == j2Ok
  for (i, leaf, found) in pieces:
    for piece in found:
      let before = int(bands[i].blocks[leaf].spec.passes)
      # The second of two raw passes, brought by a later packet than the first.
      if flagTerminateAll notin style.coding.blockFlags and before >= 11 and
          before mod 3 == 2:
        inc tally.segmentsOfTwoPackets
      doAssert s.spans.add(
        bands[i].blocks[leaf].spec,
        piece.passes,
        Span(offset: s.next, len: piece.len),
        s.budget,
      ) == j2Ok
      s.next += piece.len

proc open(r: Reference, s: var Stream): Picture =
  ## Reads the headers of the file and leaves `s` at the first packet.
  let file = r.fileBytes
  var
    wrapper: Wrapper
    styles: CodingSet
    header: MainHeader
    index: PartIndex
    plan: Plan
    feature: J2kFeature
  doAssert initBudget(high(int64), high(int64), 0, s.budget) == j2Ok
  doAssert unwrap(file, s.budget, wrapper) == j2Ok
  doAssert readMainHeader(
    file, wrapper.codestream, s.budget, result.canvas, styles, header
  ) == j2Ok
  doAssert readParts(
    file, wrapper.codestream, result.canvas, header, s.budget, styles, index
  ) == j2Ok
  doAssert index.parts.len == 1
  doAssert plan(result.canvas, styles, J2kOptions(), s.budget, plan, feature) == j2Ok
  doAssert plan.tileComponent(result.canvas, styles, 0, 0, s.budget, result.tc, feature) ==
    j2Ok
  let packets = index.parts[0].data
  s.data = file[int(packets.offset) ..< int(packets.offset + packets.len)]

proc readOwn(p: Picture, s: var Stream, tally: var Tally): TileBlocks =
  ## Reads the packets with the reader of this file. The spans lie in `s.data`.
  let style = p.tc.style
  var resolutions: seq[seq[BandBlocks]]
  for r in 0 .. int(style.coding.levels):
    var bands: seq[BandBlocks]
    for band in (if r == 0: @[LL] else: @[HL, LH, HH]):
      bands.add p.bandBlocks(r, band, s)
    resolutions.add bands
  for layer in 0 ..< int(style.packets.layers):
    for bands in resolutions.mitems:
      s.readPacket(bands, layer, style, tally)
  for r, bands in resolutions:
    for band in bands:
      for b in band.blocks:
        result.list.add TileBlock(spec: b.spec, resolution: r, bounds: b.bounds)
  result.spans = s.spans

proc readByLibrary(p: Picture, s: var Stream): TileBlocks =
  ## Reads the packets as a decode does. The spans lie in `s.data`.
  var
    scratch: PacketScratch
    feature: J2kFeature
  doAssert readPackets(
    s.data, Span(len: s.data.len), [p.tc], s.budget, scratch, result, s.next, feature
  ) == j2Ok, $feature

proc samplesOf(
    p: Picture, blocks: TileBlocks, s: var Stream, tally: var Tally
): seq[int64] =
  ## Decodes every block, undoes the wavelet, and shifts the level (T.800 G.1.2).
  var
    waves: WaveScratch[int64]
    joined: BlockBytes
    scratch: BlockScratch
    coeff: Coeff
    quant: BandQuant
    feature: J2kFeature
  let style = p.tc.style
  doAssert waves.layOut(
    p.tc.bounds, int(style.coding.levels), p.tc.resolution, p.tc.window, s.budget
  ) == j2Ok
  for b in blocks.list:
    let
      band = b.spec.band
      place = waves.place(b.resolution, max(ord(band) - 1, 0))
        # HL is the first beside LL.
      target =
        BandPlace(window: place.window, offset: place.offset, stride: place.stride)
    doAssert initBandQuant(style, b.resolution, band, p.precision, quant, feature) ==
      j2Ok
    doAssert blocks.spans.join(b.spec, style, s.data, joined, s.budget) == j2Ok
    doAssert decodeBlock(
      b.spec, style, s.data, joined, scratch, coeff, s.budget, feature
    ) == j2Ok, $feature
    doAssert coeff.restore(b.bounds, quant, target, waves.samples) == j2Ok
    if b.spec.passes > 0:
      inc tally.blocks
      tally.heights.incl uint8(b.spec.height)
    for pass in 10 ..< b.spec.passes:
      tally.rawPasses += int(pass mod 3 != 0)
  doAssert waves.reconstruct() == j2Ok
  let
    place = waves.rebuilt
    shift = 1'i64 shl (p.precision - 1)
  for y in 0 ..< int(place.window.y1 - place.window.y0):
    for x in 0 ..< int(place.window.x1 - place.window.x0):
      result.add waves.samples[place.offset + y * place.stride + x] + shift

proc checkPicture*(name: string, tally: var Tally, byLibrary = false) =
  ## The picture `name` of the fixtures decodes to its reference samples. Adds what it holds to
  ## `tally`. `byLibrary` has `readPackets` read its packets.
  let r = reference(name, 0)
  var
    s: Stream
    p = r.open(s)
  let blocks =
    if byLibrary:
      p.readByLibrary(s)
    else:
      p.readOwn(s, tally)
  doAssert s.next == s.data.len, name & ": the packets end where the tile does"
  var got: seq[byte]
  for value in p.samplesOf(blocks, s, tally):
    got.add byte(value and 0xFF)
    if r.bits == 16:
      got.add byte((value shr 8) and 0xFF)
  let verdict = sameSamples(got, r)
  doAssert verdict.same, verdict.why
