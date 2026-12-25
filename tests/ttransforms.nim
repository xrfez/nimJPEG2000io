## A component transform takes three components, which have to have one wavelet, wherever the headers
## of a codestream say otherwise.
## Seen to fail with the comparison of their transforms taken out of `tileComponents` of tile.nim,
## and with the fourth component compared too.

import std/assertions
import nimJPEG2000io/[coding, grid, layout, markers, parts, tables, tile, types]
from packetstreams import budgetOf, limitsOf
from partstreams import segment, u16, u32

func sizSegment(components: int): seq[byte] =
  # T.800 A.5.1: 16 by 16 samples in one tile, every component of 8 bits.
  var body = u16(0) & u32(16) & u32(16) & u32(0) & u32(0)
  body.add u32(16) & u32(16) & u32(0) & u32(0) & u16(components)
  for c in 0 ..< components:
    body.add [7'u8, 1, 1]
  segment(0xFF51, body)

func spBytes(wavelet: Wavelet, levels: int, blockSize: byte): seq[byte] =
  # T.800 Table A.15, with Table A.20's numbers for the wavelet.
  @[byte(levels), blockSize - 2, blockSize - 2, 0, byte(ord(wavelet == wave53))]

func stepBytes(wavelet: Wavelet, levels: int): seq[byte] =
  # Two guard bits: without quantisation beside 5/3, expounded beside 9/7 (Table A.28).
  result = @[if wavelet == wave53: 0x40'u8 else: 0x42'u8]
  for band in 0 .. 3 * levels:
    if wavelet == wave53:
      result.add 0x48'u8
    else:
      result.add [0x48'u8, 0'u8]

func codSegments(
    wavelet: Wavelet, transform: bool, levels = 1, blockSize = 6'u8
): seq[byte] =
  ## A COD and the QCD that fits it.
  let body = @[0'u8, 0, 0, 1, byte(ord(transform))]
  segment(0xFF52, body & spBytes(wavelet, levels, blockSize)) &
    segment(0xFF5C, stepBytes(wavelet, levels))

func cocSegments(
    component: int, wavelet: Wavelet, levels = 1, blockSize = 6'u8
): seq[byte] =
  ## A COC and the QCC that fits it.
  let id = byte(component)
  segment(0xFF53, @[id, 0'u8] & spBytes(wavelet, levels, blockSize)) &
    segment(0xFF5D, @[id] & stepBytes(wavelet, levels))

proc tileStatus(main: seq[byte], tileHeader: seq[byte] = @[]): J2kStatus =
  ## Reads the headers of a four-component codestream with one tile-part, and asks for its tile.
  var data = u16(0xFF4F) & sizSegment(4) & main
  # Psot counts from SOT: its segment, the tile's header and SOD.
  data.add segment(0xFF90, u16(0) & u32(tileHeader.len + 14) & @[0'u8, 1])
  data.add tileHeader & u16(0xFF93) & u16(0xFFD9)
  var
    budget = budgetOf()
    canvas: Canvas
    styles: CodingSet
    header: MainHeader
    index: PartIndex
    made: Plan
    components = newSeq[TileComponent](4)
    feature: J2kFeature
  let whole = Span(len: data.len)
  doAssert readMainHeader(data, whole, budget, canvas, styles, header) == j2Ok
  doAssert readParts(data, whole, canvas, header, budget, styles, index) == j2Ok
  doAssert plan(canvas, J2kOptions(), limitsOf(), made) == j2Ok
  made.tileComponents(canvas, styles, 0, budget, components, feature)

block transformWavelets:
  # T.800 G.2 and G.3: with a component transform the first three components have one wavelet.
  for (usual, odd) in [(wave53, wave97), (wave97, wave53)]:
    for component in 0 .. 3:
      for transform in [false, true]:
        let expected = if transform and component < 3: j2BadHeader else: j2Ok
        let name = $usual & ", component " & $component & ", transform " & $transform
        let defaults = codSegments(usual, transform)
        let override = cocSegments(component, odd)
        doAssert tileStatus(defaults & override) == expected, "main header: " & name
        doAssert tileStatus(defaults, override) == expected, "tile COC: " & name
        doAssert tileStatus(codSegments(odd, false), defaults & override) == expected,
          "tile COD and COC: " & name

    # A tile's COD decides about the transform, and beats a COC of the main header.
    let mixed = codSegments(usual, false) & cocSegments(1, odd)
    doAssert tileStatus(mixed, codSegments(usual, true)) == j2Ok,
      "a tile's COD gives all one wavelet"
    doAssert tileStatus(
      codSegments(usual, true) & cocSegments(1, odd), codSegments(usual, false)
    ) == j2Ok, "a tile without the transform"

    # Levels, block sizes and quantiser steps may differ.
    let unlike =
      codSegments(usual, true) & cocSegments(1, usual, levels = 2) &
      cocSegments(2, usual, blockSize = 5)
    doAssert tileStatus(unlike) == j2Ok, "one wavelet, other settings: " & $usual
