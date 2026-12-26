## Decodes what `readPackets` gives into the samples of a picture, stage by stage, for
## tpacketlayerpictures.nim: the packets, the blocks, the wavelet, the component transform and the
## level shift. The stages come from the library; that they run one after the other, and the last
## two for any depths and spacings, is written here.

import std/[assertions, math]
import
  nimJPEG2000io/[
    budget, coding, colour, grid, packets, passes, quant, segments, synthesis, tables,
    types,
  ]
import packetstreams, refpics

type Component = object ## The window of one component of a tile.
  window: Rect
  samples: seq[float64] ## Exact for the samples of up to 16 bits that are read here.

proc decoded[T: int64 | float64](
    tile: Tile, blocks: TileBlocks, c, depth: int, sample: typedesc[T]
): Component =
  let tc = tile.components[c]
  var
    budget = budgetOf()
    waves: WaveScratch[T]
    joined: BlockBytes
    scratch: BlockScratch
    coeff: Coeff
    quant: BandQuant
    feature: J2kFeature
  doAssert waves.layOut(
    tc.bounds, int(tc.style.coding.levels), tc.resolution, tc.window, budget
  ) == j2Ok
  for kept in blocks.list:
    if kept.component == c:
      let
        band = kept.spec.band
        place = waves.place(
          kept.resolution,
          if band == LL:
            0
          else:
            ord(band) - 1,
        )
        target =
          BandPlace(window: place.window, offset: place.offset, stride: place.stride)
      doAssert initBandQuant(tc.style, kept.resolution, band, depth, quant, feature) ==
        j2Ok
      doAssert blocks.spans.join(kept.spec, tc.style, tile.data, joined, budget) == j2Ok
      doAssert decodeBlock(
        kept.spec, tc.style, tile.data, joined, scratch, coeff, budget, feature
      ) == j2Ok
      doAssert coeff.restore(kept.bounds, quant, target, waves.samples) == j2Ok
  doAssert waves.reconstruct() == j2Ok
  let place = waves.rebuilt
  result.window = place.window
  for y in 0 ..< place.window.y1 - place.window.y0:
    for x in 0 ..< place.window.x1 - place.window.x0:
      result.samples.add float64(waves.samples[place.offset + y * place.stride + x])

proc transformed(components: var seq[Component], transform: ComponentTransform) =
  ## Undoes the component transform of the first three components (T.800 Annex G).
  if transform != ctNone:
    let count = components[0].samples.len
    var rows: array[3, seq[float64]]
    for row in rows.mitems:
      row.setLen(count)
    if transform == ctReversible:
      for i in 0 ..< count:
        let
          (luma, blue, red) = (
            components[0].samples[i], components[1].samples[i], components[2].samples[i]
          )
          green = luma - floor((blue + red) / 4)
        rows[0][i] = red + green
        rows[1][i] = green
        rows[2][i] = blue + green
    else:
      undoIct(
        components[0].samples,
        components[1].samples,
        components[2].samples,
        rows[0],
        rows[1],
        rows[2],
      )
    for c in 0 .. 2:
      components[c].samples = rows[c]

func stored(value: float64, info: ChannelInfo): int =
  ## The sample level shifted, rounded and clipped (T.800 G.1.2).
  let half = 1 shl (info.depth - 1)
  if info.signed:
    clamp(int(round(value)), -half, half - 1)
  else:
    clamp(int(round(value + float64(half))), 0, 2 * half - 1)

func place(r: Reference, c, x, y: int): int =
  ## The number of a sample among those of the picture, as refpics.nim tells their order.
  var
    first = 0
    interleaved = true
  for i in 0 ..< r.channels:
    let size = r.channelSize(i)
    if i < c:
      first += size.width * size.height
    if (r.layout[i].dx, r.layout[i].dy) != (1, 1):
      interleaved = false
  if interleaved:
    (y * r.width + x) * r.channels + c
  else:
    first + y * r.channelSize(c).width + x

proc pictureOf*(r: Reference, tiles: openArray[Tile], cut = high(int64)): seq[byte] =
  ## The samples of the whole picture, for `sameSamples`. Each tile is read up to `cut` bytes, which
  ## takes tiles in one part.
  result = newSeq[byte](r.byteLen)
  var origin = newSeq[(int64, int64)](r.channels) # The picture's first sample.
  for c in 0 ..< r.channels:
    origin[c] = (high(int64), high(int64))
    for tile in tiles:
      let window = tile.components[c].window
      origin[c] = (min(origin[c][0], window.x0), min(origin[c][1], window.y0))
  for whole in tiles:
    var
      tile = whole
      components: seq[Component]
    if cut < high(int64):
      tile.span.len = min(tile.span.len, cut)
    let got = tile.read()
    doAssert got.status == (if tile.spans == whole.spans: j2Ok else: j2CutData)
    for c in 0 ..< r.channels:
      let depth = r.layout[c].depth
      if tile.components[c].style.coding.wavelet == wave53:
        components.add decoded(tile, got.blocks, c, depth, int64)
      else:
        components.add decoded(tile, got.blocks, c, depth, float64)
    components.transformed(tile.components[0].style.transform)
    for c, component in components:
      let w = component.window
      for i, value in component.samples:
        let
          width = int(w.x1 - w.x0)
          x = int(w.x0 - origin[c][0]) + i mod width
          y = int(w.y0 - origin[c][1]) + i div width
          at = r.place(c, x, y)
          sample = value.stored(r.layout[c])
        if r.bits == 16:
          result[2 * at] = byte(sample and 0xFF)
          result[2 * at + 1] = byte((sample shr 8) and 0xFF)
        else:
          result[at] = byte(sample and 0xFF)
