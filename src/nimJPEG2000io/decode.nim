## Decodes the tiles of a request one after the other, from their packets to the caller's pixels:
## runs the stages of each and says which of their failures the picture is rebuilt despite. What a
## tile needs and whether it can be decoded at all is `checkTiles` of tile.nim.

import
  ./[
    budget, changes, channels, coding, grid, layout, output, packed, packets, parts,
    passes, pixels, quant, segments, synthesis, tables, tile, types,
  ]

export StopAsked

const TileFaults* = {j2CutData, j2BadPacket, j2DamagedData}
  ## The faults of a tile that is written all the same, from what its bytes gave.

type
  PartSpans = array[int(high(uint8)), Span]
    ## Room for the parts of any tile, as `TileParts` counts them in a uint8. On the stack, so
    ## that no budget has to count it.

  Workspace* = object
    ## The storage of the stages. Keep one and use it for every tile and every picture. It can
    ## be moved, not copied. Between two calls it holds only the planes, counted by no budget.
    components: seq[TileComponent]
    packets: PacketScratch
    blocks: TileBlocks
    joined: BlockBytes
    flags: BlockScratch
    coeff: Coeff
    whole: seq[WaveScratch[int64]] ## The planes of the components, for the 5/3 wavelet.
    real: seq[WaveScratch[float64]] ## The same for the 9/7 wavelet.
    rows: RowScratch

template planes[T: Sample](work: Workspace, sample: typedesc[T]): untyped =
  when T is int64: work.whole else: work.real

proc goOn(fault: var J2kStatus, step: J2kStatus): J2kStatus =
  ## Returns `j2Ok` for a step that failed with one of `TileFaults`, after noting it. The first
  ## fault stays. Any other status is returned as it is.
  if step in TileFaults:
    if fault == j2Ok:
      fault = step
    result = j2Ok
  else:
    result = step

func findData(index: PartIndex, tile: int64, data: var PartSpans): int =
  ## Lists the packets of a tile, those of each usable tile-part in the order of the parts.
  ## Returns the number of these parts, zero when there is nothing to decode.
  let usable = index.usableParts(tile)
  result = 0
  if usable > 0:
    for part in index.partsOf(uint16(tile)):
      if result < usable:
        data[result] = part.data
        inc result

func endsInLastSpan(spans: openArray[Span], past: PacketPlace): bool =
  ## Finds the span in which the next packet failed. At a boundary, `readPackets` advances
  ## past empty spans until it reaches bytes or the last span.
  var span = past.span
  if past.offset == spans[span].offset + spans[span].len:
    for next in span + 1 .. spans.high:
      span = next
      if spans[span].len > 0:
        break
  result = span == spans.high

proc keepFitting[T: Sample](
    planes: var seq[WaveScratch[T]], components: openArray[TileComponent]
) =
  ## Drops the storage that `layOut` would not use again for these components, all of it before
  ## the tile charges anything, so that none is held beside the new.
  if planes.len != components.len:
    planes = newSeq[WaveScratch[T]](components.len)
  for c, tc in components:
    var count = 0'i64
    let status = sampleCount(
      T, tc.bounds, int(tc.style.coding.levels), tc.resolution, tc.window, count
    )
    if status != j2Ok or planes[c].samples.len != count:
      planes[c] = WaveScratch[T]()

proc start(
    work: var Workspace,
    canvas: Canvas,
    styles: CodingSet,
    plan: Plan,
    tile: int64,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Works out what the request needs of the tile's components. The caller has charged the
  ## records.
  work.components = newSeq[TileComponent](canvas.components.len)
  result = plan.tileComponents(canvas, styles, tile, budget, work.components, feature)
  if result == j2Ok:
    if work.components[0].style.coding.wavelet == wave53:
      work.real = @[]
      work.whole.keepFitting(work.components)
    else:
      work.whole = @[]
      work.real.keepFitting(work.components)

proc finish(work: var Workspace, budget: var Budget) =
  ## Gives back what the tile has charged, and drops all storage but the planes.
  # None of these can fail: each returns what it charged to this budget.
  work.components = @[]
  discard work.packets.release(budget)
  discard work.blocks.release(budget)
  discard work.joined.release(budget)
  discard work.flags.release(budget)
  discard work.coeff.release(budget)
  for plane in work.whole.mitems:
    discard plane.release(budget)
  for plane in work.real.mitems:
    discard plane.release(budget)
  discard work.rows.release(budget)
  # The rows would stay, and nobody can see how large they are.
  work.rows = RowScratch()

func placeOf[T: Sample](plane: WaveScratch[T], at: TileBlock): BandPlace =
  ## Where the band of a block lies in the plane of its component.
  # `place` counts HL, LH and HH from zero, and LL has a resolution of its own.
  let band =
    if at.spec.band == LL:
      0
    else:
      ord(at.spec.band) - ord(HL)
  let place = plane.place(at.resolution, band)
  BandPlace(window: place.window, offset: place.offset, stride: place.stride)

proc restoreBlock[T: Sample](
    work: var Workspace,
    sample: typedesc[T],
    data: openArray[byte],
    at: TileBlock,
    precision: int64,
    budget: var Budget,
    feature: var J2kFeature,
): J2kStatus =
  ## Decodes one block and writes its samples into the plane of its component. After
  ## `j2DamagedData` these are what the block has above a wrong segmentation symbol.
  template style(): untyped =
    work.components[at.component].style

  template plane(): untyped =
    work.planes(T)[at.component]

  var quant: BandQuant
  result = initBandQuant(style, at.resolution, at.spec.band, precision, quant, feature)
  if result == j2Ok:
    result = work.blocks.spans.join(at.spec, style, data, work.joined, budget)
  if result == j2Ok:
    let decoded = decodeBlock(
      at.spec, style, data, work.joined, work.flags, work.coeff, budget, feature
    )
    if decoded in {j2Ok, j2DamagedData}:
      result = work.coeff.restore(at.bounds, quant, plane.placeOf(at), plane.samples)
    if result == j2Ok:
      result = decoded

proc rebuild[T: Sample](
    work: var Workspace,
    sample: typedesc[T],
    data: openArray[byte],
    components: openArray[Component],
    stop: StopAsked,
    budget: var Budget,
    fault: var J2kStatus,
    feature: var J2kFeature,
): J2kStatus =
  ## Rebuilds the samples of every component from the blocks that the packets brought.
  result = j2Ok
  for c, tc in work.components:
    if result == j2Ok:
      result = work.planes(T)[c].layOut(
        tc.bounds, int(tc.style.coding.levels), tc.resolution, tc.window, budget
      )
  # The blocks of all components in the one order of the packets. To pick out those of each
  # component would walk the list as often as there are components.
  for at in work.blocks.list:
    if result == j2Ok:
      result = ask(stop)
    if result == j2Ok:
      let precision = components[at.component].precision
      result = fault.goOn(work.restoreBlock(T, data, at, precision, budget, feature))
  for plane in work.planes(T).mitems:
    if result == j2Ok:
      result = ask(stop)
    if result == j2Ok:
      # It fails for coefficients of far more bit-planes than `quant.nim` lets a band have.
      result = plane.reconstruct()

proc write[T: Sample](
    work: var Workspace,
    sample: typedesc[T],
    data: openArray[byte],
    canvas: Canvas,
    plan: Plan,
    format: PixelFormat,
    channels: Channels,
    stop: StopAsked,
    budget: var Budget,
    dst: var openArray[byte],
    emitted: var bool,
    fault: var J2kStatus,
    feature: var J2kFeature,
): J2kStatus =
  ## Goes on from the blocks of the packets to the pixels in `dst`.
  result = work.rebuild(T, data, canvas.components, stop, budget, fault, feature)
  if result == j2Ok:
    result = ask(stop)
  if result == j2Ok:
    result = work.rows.emit(
      work.planes(T),
      canvas.components,
      channels,
      work.components[0].style.transform,
      plan.image,
      plan.output,
      plan.pixelSpacing,
      format,
      data,
      budget,
      dst,
      emitted,
      feature,
    )

func isShortened(
    index: PartIndex,
    tile: int64,
    spans: openArray[Span],
    past: PacketPlace,
    headers: HeaderPlace,
): bool =
  ## Whether the packets of a tile that end early do so as T.800 B.11 allows, which lets the last
  ## part of a tile omit packet bytes. EOC rules out `partCut`. A tile whose packet headers stand
  ## apart is not this case: data that end before its last wanted packet are cut, whatever those
  ## headers still hold.
  let found = index.tiles[index.find(uint16(tile))]
  result =
    headers == headersInPackets and index.hasEoc and spans.len == int(found.count) and
    found.announced <= found.count and endsInLastSpan(spans, past)

proc readTile(
    work: var Workspace,
    data: openArray[byte],
    styles: CodingSet,
    tile: int64,
    spans: openArray[Span],
    stop: StopAsked,
    budget: var Budget,
    past: var PacketPlace,
    feature: var J2kFeature,
): J2kStatus =
  ## Reads the packets in `spans`, with the headers where they stand.
  template read(headers: openArray[byte]): J2kStatus =
    readPackets(
      data,
      spans,
      work.components,
      stop,
      budget,
      work.packets,
      work.blocks,
      past,
      feature,
      styles.changesOf(uint16(tile)),
      headers,
    )

  let apart = styles.headersOf(uint16(tile))
  if apart.len == 1:
    let span = styles.packed[apart.a].span
    result = read(data.toOpenArray(int(span.offset), int(span.offset + span.len) - 1))
  else:
    var joined: seq[byte] = @[]
    result = data.joinHeaders(styles, uint16(tile), budget, joined)
    if result == j2Ok:
      result = read(joined)
      discard budget.releaseMemory(joined.len) # Charged just above.

proc decodeTile(
    work: var Workspace,
    data: openArray[byte],
    canvas: Canvas,
    styles: CodingSet,
    index: PartIndex,
    plan: Plan,
    format: PixelFormat,
    channels: Channels,
    tile: int64,
    stop: StopAsked,
    budget: var Budget,
    dst: var openArray[byte],
    emitted: var bool,
    incomplete: var bool,
    feature: var J2kFeature,
): J2kStatus =
  ## Decodes one tile as `decodeTiles` tells. Its pixels are written as the last step, `emitted`
  ## going the way of `emit`: all of them, or else `dst` is as it was. The first fault is the
  ## status. A tile without `usableParts` returns `j2CutData`.
  var packets: PartSpans
  let parts = index.findData(tile, packets)
  if parts > 0:
    let records = recordBytes(canvas)
    result = budget.charge(costMemory, records)
    if result == j2Ok:
      var
        fault = j2Ok
        past: PacketPlace
      result = work.start(canvas, styles, plan, tile, budget, feature)
      if result == j2Ok:
        template spans(): openArray[Span] =
          packets.toOpenArray(0, parts - 1)

        var step = work.readTile(data, styles, tile, spans, stop, budget, past, feature)
        if step == j2CutData and
            index.isShortened(tile, spans, past, work.components[0].style.headers):
          incomplete = true
          step = j2Ok
        result = fault.goOn(step)
      if result == j2Ok:
        # `checkTiles` refuses components of different wavelets.
        result =
          if work.components[0].style.coding.wavelet == wave53:
            work.write(
              int64, data, canvas, plan, format, channels, stop, budget, dst, emitted,
              fault, feature,
            )
          else:
            work.write(
              float64, data, canvas, plan, format, channels, stop, budget, dst, emitted,
              fault, feature,
            )
      if result == j2Ok:
        result = fault
      work.finish(budget)
      discard budget.releaseMemory(records) # Charged above.
  else:
    result = j2CutData

proc decodeTiles*(
    work: var Workspace,
    data: openArray[byte],
    canvas: Canvas,
    styles: CodingSet,
    index: PartIndex,
    plan: Plan,
    format: PixelFormat,
    channels: Channels,
    badTiles: set[uint16],
    stop: StopAsked,
    budget: var Budget,
    dst: var openArray[byte],
    emitted: var bool,
    incomplete: var bool,
    last: var int64,
    feature: var J2kFeature,
): J2kStatus {.raises: [].} =
  ## Decodes the tiles that the request touches, one after the other in raster order, and writes
  ## the pixels of each into `dst`, which holds the whole picture. `checkTiles` has accepted the
  ## same arguments and found `badTiles`; `data` is what the headers were read from.
  ##
  ## `emitted` tells whether a tile was written: then all of the picture's bytes were set, and what
  ## no tile wrote is zero. Else `dst` is as it was. No tile is written in part.
  ##
  ## The status is `j2Ok`, or the first of `TileFaults` that a tile had. A tile without
  ## `usableParts` is passed over and gives `j2CutData`. One of `badTiles` is passed over too, and
  ## the caller tells it. Other tiles hold what their bytes gave: a missing block has zero
  ## coefficients, and one whose bytes end early or are damaged has what `decodeBlock` says. Any
  ## failure outside `TileFaults` ends the decode at once and is returned in place of a fault.
  ## `incomplete` is set if packets in a tile end early at a boundary allowed by T.800 B.11.
  ## A tile whose packet headers stand apart is not this case.
  ## `last` is the last tile that was finished, one without `usableParts` included, or -1 when
  ## none was. No tile behind it was written.
  ##
  ## `stop` is asked in each tile while its packets are read, as `readPackets` tells, before each
  ## code-block, before the wavelet of each component and before the pixels are written, and not
  ## again after it said true, which returns `j2Stopped`.
  ##
  ## Charges the memory that `checkTiles` counts and what grows with the packets, for one tile at
  ## a time, and gives all of it back. The work stays charged. Returns `j2LimitReached` when the
  ## budget lacks either, and `j2BufferTooSmall` for a `dst` shorter than the picture.
  var fault = j2Ok
  emitted = false
  incomplete = false
  last = -1
  result = j2Ok
  for tile in plan.touched:
    if uint16(tile) notin badTiles:
      result = fault.goOn work.decodeTile(
        data, canvas, styles, index, plan, format, channels, tile, stop, budget, dst,
        emitted, incomplete, feature,
      )
      if result != j2Ok:
        return
      last = tile
  result = fault
