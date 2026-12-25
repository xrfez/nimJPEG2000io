# nimJPEG2000io: architecture

How the code is laid out and why. Keep it true: change it in the same commit as the code.

## Modules
- `src/nimJPEG2000io.nim`: the entry module.
- `tables.nim` holds the probability states and coefficient contexts of the entropy decoder
  (T.800 Annexes C and D).
- `mq.nim` decodes decisions from one bounded arithmetic segment with resettable contexts (T.800 Annex C).
- `rawbits.nim` reads the stuffed bits of one bounded raw segment, which bypasses the arithmetic coder (T.800 D.6).
- `types.nim` defines the public options, image information, outcomes, and
  messages, plus byte spans.
- `budget.nim` checks count arithmetic and enforces limits on live bytes, work, and output samples.
- `source.nim` reads big-endian integers and takes sub-spans within caller-owned bytes.
- `packetbits.nim` reads stuffed packet headers and retains precinct tag trees across packets.
- `boxes.nim` walks the boxes of a JP2 file or of a parent box, and tells a cut box from a bad one.
- `jp2.nim` finds the codestream in a bare stream, a JP2 file or a JPX file with a plain first picture, records what the header boxes say, and walks their colours without a list.
- `jpx.nim` judges whether the header boxes that only JPX has give the first picture another look than the JP2 header box does.
- `channels.nim` lists the channels: the component or palette column of each, and its colour or opacity.
- `metadata.nim` reads the resolutions of a JP2 file and walks its XML, UUID and association boxes, and what an association box holds, without a list.
- `lift53.nim` reconstructs one line in place with the reversible 5/3 wavelet.
- `lift97.nim` reconstructs one line in place with the irreversible 9/7 wavelet.
- `metadata.nim` reads the resolutions of a JP2 file and walks its XML and UUID boxes without a list.
- `grid.nim` maps SIZ geometry to tiles, components, resolutions, sub-bands, synthesis windows, precincts and code-blocks.
- `coding.nim` reads COD, COC, QCD and QCC, keeps the settings of single components in two lists sorted once a header, and resolves coding and quantisation for each tile-component.
- `pixels.nim` works out how the output's channels, pixels and rows lie in the caller's buffer.
- `segments.nim` holds what a code-block consists of: its byte spans, which passes make a codeword segment and where each segment lies, and its decoded coefficients.
- `lift53.nim` undoes the lifting steps of the reversible 5/3 wavelet in place, one at a time on samples side by side.
- `lift97.nim` undoes the lifting steps of the irreversible 9/7 wavelet in place, one at a time on samples side by side.
- `synthesis.nim` rebuilds a window of a tile-component from its bands, one pass a level, in planes it keeps for the next one. It owns the count of their samples.
- `order.nim` walks the packets of a tile lazily in layer, resolution, component, position order.
- `packets.nim` reads the packet headers of a tile and keeps where the bytes of each needed code-block lie.
- `markers.nim` reads a codestream's main header up to the first tile-part, and names what no module decodes yet.
- `quant.nim` turns the decoded coefficients of a code-block into samples of its band, inside the window.
- `layout.nim` plans a request: the tiles, band windows, precincts and blocks it needs.
- `passes.nim` decodes the coding passes of one code-block, from one segment or from one a pass, into signs, magnitudes and known planes (T.800 Annex D).
- `layout.nim` plans a request: the tiles, and for each component on its own sample grid the band windows,
  precincts and blocks it needs.
- `passes.nim` decodes the coding passes of one code-block into signs, magnitudes and known planes (T.800 Annex D).
- `parts.nim` walks the tile-parts from the first SOT to EOC and records where the header and the data of each lie, in the file's order and chained for each tile. A damaged header costs its tile the parts from there on, and no other tile; the walk goes on where the part's length leads, if a part or EOC stands there.
- `passes.nim` decodes the coding passes of one code-block, arithmetic-coded or raw, from one or several segments, into signs, magnitudes and known planes (T.800 Annex D).
- `parts.nim` walks the tile-parts from the first SOT to EOC and records where the header and the data of each lie, in the file's order and chained for each tile.
- `colour.nim` undoes the reversible and the irreversible component transform on a row of three components.
- `output.nim` turns a tile's samples of 1 to 16 bits into bytes, transformed, level shifted, rounded and clipped to the depth and sign of their channel, at their place in the caller's buffer.
- `tile.nim` asks each stage of a tile for what it refuses, and adds up the memory they hold together.

## Layers and import rules
(Which modules may import which; what stays free of GUI-toolkit and platform code. When this is
decided, a test should enforce it.)

## Threads and data ownership
(What runs where; what crosses threads.)
