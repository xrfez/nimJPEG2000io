# nimJPEG2000io: architecture

How the code is laid out and why. Keep it true: change it in the same commit as the code.

## Modules
- `src/nimJPEG2000io.nim` owns the public calls and runs the stages below in order.
- `files.nim` opens a regular file and reads it whole, within the byte limit: a path and options in, the bytes and a status out.
- `tables.nim` holds the probability states and coefficient contexts of the entropy decoder
  (T.800 Annexes C and D).
- `mq.nim` decodes decisions from one bounded arithmetic segment with resettable contexts (T.800 Annex C). It restores the interval with a counted shift and refills the code register at byte boundaries.
- `rawbits.nim` reads the stuffed bits of one bounded raw segment, which bypasses the arithmetic coder (T.800 D.6).
- `types.nim` defines the public options, image information, outcomes, and
  messages, plus byte spans.
- `budget.nim` checks count arithmetic, enforces limits on live bytes, work, and output samples, and asks the
  caller's `stop` in step with the work.
- `source.nim` reads big-endian integers and takes sub-spans within caller-owned bytes, and copies what a `J2kSpan` names, as bytes or text.
- `packetbits.nim` reads stuffed packet headers and retains precinct tag trees across packets.
- `boxes.nim` walks the boxes of a JP2 file or of a parent box, and tells a cut box from a bad one.
- `jp2.nim` finds the codestream in a bare stream, a JP2 file or a JPX file with a plain first picture, records what the header boxes say, those of the first layer and codestream in place of the JP2 header box's, tells when the file ends too early, and walks their colours, with the numbers of a CIELab one, without a list. It reads the ICC data colour space signature for channel definitions and display planning.
- `jpx.nim` judges whether the header boxes that only JPX has leave the first picture one that a JP2 file could hold, and says which of their boxes replace those of the JP2 header box.
- `channels.nim` lists the channels: the component or palette column of each, and its colour or opacity, also from the opacity box of JPX.
- `metadata.nim` reads the resolutions of a JP2 file and walks its XML, UUID and association boxes, and what an association box holds, without a list.
- `grid.nim` maps SIZ geometry to tiles, components, output pixels, resolutions, sub-bands, synthesis windows, precincts and code-blocks. It also maps precinct cells to reference-grid coordinates.
- `sampling.nim` tells which samples of a component the output pixels show: each sample is repeated over its spacing, by absolute position, so a region that starts between two samples needs the one before it. The other way round, it tells which pixels show the samples of a tile, so that the tiles part the pixels of each channel. It also repeats the stored values of a row over its pixels. It imports only `grid.nim`.
- `pixels.nim` works out how the output's channels, pixels and rows lie in the caller's buffer and how many pixels one sample of each channel covers, charges the samples and the memory of the list of channels, and tells whether a layout is the one for given channels.
- `coding.nim` holds the records of a header's settings, keeps those of single components in three lists sorted once a header, with the charge of their memory, and resolves coding, quantisation and the shift of a region of interest for each tile-component. Its records also hold the changes of the packet order and where the packet headers of a tile stand. It reads no bytes and imports only `budget.nim` and `types.nim`; every module that needs a setting imports it.
- `codingbytes.nim` reads the segments COD, COC, QCD, QCC and RGN into those records. It imports `coding.nim`, which knows nothing of it. Only the readers of headers import it: `markers.nim` and `parts.nim` for these segments, and `changes.nim` for the opening of a segment and the width of a component's number.
- `changes.nim` reads the changes of the packet order that a POC signals, each a volume of packets with an order of its own, and tells which of them a tile follows: its own, from all its parts, or those of the main header.
- `packed.nim` reads the packet headers that stand apart from their packets, in PPM or PPT segments: it puts the segments in the order of their numbers, gives each tile-part its share of the PPM, and tells the headers of a tile as a list of spans of the file. It joins them for the tile at hand when there are several, as one header can lie in two, and counts the memory of that for `tile.nim`.
- `segments.nim` holds what a code-block consists of: its size and bit-planes, with those a region of interest adds, its byte spans, which passes make a codeword segment and where each segment lies, and its decoded coefficients.
- `lift53.nim` undoes the lifting steps of the reversible 5/3 wavelet in place, one at a time on samples side by side.
- `lift97.nim` undoes the lifting steps of the irreversible 9/7 wavelet in place, one at a time on samples side by side.
- `synthesis.nim` rebuilds a window of a tile-component from its bands, one pass a level, in planes it keeps for the next one. It owns the count of their samples.
- `order.nim` walks the precinct count table lazily in LRCP or RLCP order. Both use the same linked
  runs of empty entries. In RLCP each resolution row repeats for every layer and an empty row is
  passed once. A walk can start again within bounds, and in the other order.
- `positionorder.nim` merges the raster of precinct positions for each component and resolution in
  RPCL, PCRL or CPRL order. A binary heap holds the next precinct of each nonempty raster and
  compares heads by (resolution, y, x, component) for RPCL, (y, x, component, resolution) for PCRL,
  and (component, y, x, resolution) for CPRL.
  It advances after the precinct's last layer. The walk charges for setup, each packet and each advance.
  It can start again within bounds and in another of these orders, with the rasters it has.
- `packetcounts.nim` tells what the codestream's headers say of a tile's packets before one is read: the blocks of a precinct and their bit-planes, with the shift of a region of interest beside them, the memory that reading takes, and what is refused. It also declares the records of what is known of a block, a band and a precinct, because it counts their sizes; `packets.nim` fills them. All of it follows from the headers alone, so it sees no byte of a packet, allocates nothing and never imports `packets.nim`.
- `packetwalk.nim` selects the tile's walk and maps each resolution and component to its first
  precinct state for a tile with several layers. An LRCP walk can stop early in its last layer.
  RLCP and RPCL walks end after all layers of the highest wanted resolution. PCRL and CPRL walk
  every resolution in the tile at every output size.
  It also walks a tile whose packets change their order: the volumes that `changes.nim` gives, one after the
  other, each by `order.nim` or `positionorder.nim` within its bounds. The next layer of each precinct tells
  which packets an earlier volume gave; those are passed over.
- `packetmarkers.nim` steps over the markers among the packets, SOP before one and EPH behind its header, and
  checks that they are those of the packet at hand.
- `packetsource.nim` tells where the next packet of a tile is read from, over all its tile-parts: header and body
  one behind the other, or the header elsewhere when the headers stand apart.
- `packets.nim` reads packets in the walk's order and keeps a span for each layer that brings bytes for a
  needed code-block, or for each piece of a codeword segment where the style ends segments inside a block
  (TERMALL, BYPASS). The lengths of those pieces wait in one list from a packet's header to its body. It takes
  one span of packet data per tile-part. With several layers it keeps the tag trees and block states of the
  precincts the walk visits. With one layer it keeps those of the precinct at hand. It takes precinct shapes
  and memory charges from `packetcounts.nim` and re-exports its `packetMemory`, `TileBlock` and
  `PacketsUnsupportedFeatures`.
- `markers.nim` reads a codestream's main header up to the first tile-part, and names what no module decodes yet.
- `quant.nim` turns the decoded coefficients of a code-block into samples of its band, inside the window.
- `layout.nim` plans a request: the tiles that hold its region and the samples its pixels show, and for each component on its own sample grid the band windows,
  precincts and blocks it needs. It gives the precinct positions of any resolution of a tile-component on the reference grid.
  It refuses a component whose region of interest has a Part 2 style, by the resolved style, which every reading of packets starts from.
- `parts.nim` walks the tile-parts from the first SOT to EOC and records where the header and the data of each lie, in the file's order and chained for each tile. It hands each part its packet headers that stand apart, a damaged one too, so that those behind it find theirs. A damaged header costs its tile the parts from there on, and no other tile; the walk goes on where the part's length leads, if a part or EOC stands there.
- `passes.nim` decodes the coding passes of one code-block in every style of Part 1, arithmetic-coded or raw, from one or several segments, into signs, magnitudes and known planes (T.800 Annex D). A block with a region of interest comes out in the planes of its band, as if there had been none (T.800 H.1). A wrong segmentation symbol ends the block above the plane it belongs to and is told. One 64-bit word holds the significance and the signs of a column of four rows and of the samples around it. Each pass asks it for the set of rows that have work and visits only these. The three passes, and in `mq.nim` the two routines that bring in bytes and shift the registers, run without the compiler's checks in every build: `decodeBlock` first refuses each block and each `Coeff` that could lead an index or a shift out of range, and the comments beside the passes say what holds each one.
- `colour.nim` undoes the reversible and the irreversible component transform on a row of three components.
- `palette.nim` turns a row of palette indices into a channel's samples, read where the palette lies in the caller's data, and tells whether a palette lies inside that data and a column inside its entries. Its rows are for `channelrows.nim`, and `output.nim` checks for both writers what the looking up does not.
- `channelrows.nim` makes one row of one channel out of a tile's planes: transformed, level shifted, rounded and clipped to the depth and sign of its component, then as it stands or through the palette.
- `spacedoutput.nim` writes a tile when a component has fewer samples than there are pixels: its rows go through `channelrows.nim` at their own width, and the stored bytes are repeated after that. At a seam between two samples the channels of a tile cover different pixels: then each is put in place by itself, and else their rows are packed.
- `mixedplanes.nim` is for a tile whose components have both wavelets: it says in which sample type its pixels are written, carries the rebuilt samples of the others over into that type, and counts what this takes.
- `output.nim` turns a tile's samples of 1 to 38 bits into bytes at their place in the caller's buffer. It says what it refuses and accepts, and writes the tiles whose components have a sample for every pixel.
- `display.nim` turns stored pixels, as `output.nim` leaves them, into RGB or RGBA of 8 bits: a plan for the picture first, which says what cannot be shown so without colour management, then any number of pixels at a time.
- `displayoutput.nim` plans and accounts for display output, converts the assembled rows, and clears the reported gaps.
- `gaps.nim` counts the space and the work for the rectangles of missing tiles and locates them, by the rule of `sampling.footprint`. It goes over the distinct spacings of the channels, at most 255 along each axis, never over the channels of each tile.
- `rows.nim` counts, charges and holds the rows that `output.nim` and `spacedoutput.nim` work in, and tells which pixels a tile writes in a channel, for them and for the count of `tile.nim`.
- `tile.nim` goes over the tiles that a request touches and that have packets to decode, asks each stage for what it refuses, and adds up the memory they hold together. The largest tile counts. It owns the rule which tile-parts of a tile are decoded.
- `decode.nim` decodes the tiles of a request one after the other. It runs the stages of each, from its packets to the pixels in the caller's buffer, and says which faults a tile is written despite. It keeps the planes for the next tile or picture.

## The order of the stages
`peekJ2k` runs these, each on the records the ones before it filled:
1. `types.nim`: the limits in force. A negative one ends the call.
2. `jp2.nim`: the wrapper, where the codestream lies, and the colour. A colour profile is told by its place in
   the caller's bytes and never copied.
3. `markers.nim` with `codingbytes.nim`, `changes.nim` and `packed.nim`: the main header.
4. `parts.nim`: the tile-parts, the coding styles and packet orders of single tiles, and where the packet
   headers stand that are not in the packets.
5. `channels.nim`: what each channel is and where it comes from. Component output still validates
   the channel boxes, then uses one channel per codestream component.
6. `layout.nim`: the region and reduction, checked against the size, and the tiles they touch.
7. `pixels.nim`: the stored or component layout. For a display request, `displayoutput.nim` plans its byte layout
   and reserves the stored buffer if conversion will need it. A limit that this layout passes is told
   where one of the stored layout is. `gaps.nim` charges the memory and the work for the rectangles of
   missing tiles.
8. `tile.nim`, for each of these tiles, with `stop` asked between two of them: its settings, also that it has
   fewer levels than the request skips, what the output, the packets, their order and the coding passes refuse,
   and the memory it takes. Each stage counts its own memory; only the sum is made here. The largest tile has
   to be within the limit. What the settings of a component refuse is told before a reduction above the levels
   of the main header and before what `pixels.nim` refuses, and then nothing else is asked.

A failure does not end the walk where a later stage can still tell something: `J2kInfo` is filled as far as
the headers go. The status is the first failure, in the order of the list, with one exception. What a decode
goes on behind is told only when nothing else is in the way: first the settings of one tile of several that
cannot be right, wherever it stands, then cut data or a fault among the tile-parts. Each module exports the
set of the features it refuses. That a picture cannot be shown as RGB or RGBA is told last, behind these faults.

`decodeJ2k` starts with the same steps, so it refuses what a peek refuses. When nothing is in the way, or only
such tiles and tile-parts, it checks the size of the caller's buffer, and `decode.nim` runs these
for each tile that the request touches, in raster order:
1. `packets.nim` with `packetwalk.nim`, `packetsource.nim`, `packetbits.nim` and `packetmarkers.nim`: which code-blocks the request
   needs, and where their bytes lie. `stop` is asked on the way, once for each 2^20 units of work and each 65,536 packets.
2. `synthesis.nim`: the planes of every component, all coefficients zero.
3. For each block, in the order of the packets: `segments.nim` joins its bytes, `passes.nim` decodes them,
   `quant.nim` writes the samples to the block's place in the plane of its component.
4. `synthesis.nim` with `lift53.nim` or `lift97.nim`: the inverse wavelet of each component. `output.nim` takes
   one sample type. In a tile with both wavelets that is int64 under the reversible transform and float64
   otherwise, and `mixedplanes.nim` carries each component of the other one over right behind its wavelet.
5. `output.nim` and `spacedoutput.nim`, with `channelrows.nim` and `colour.nim`: the pixels, into the
   caller's buffer or the display conversion buffer.
6. For conversion, `displayoutput.nim` reads the assembled rows after the tile loop and writes packed display
   rows. The entry module collects the gaps after a partial decode and passes those same rectangles to
   `displayoutput.nim` to clear the display pixels.

The first tile sets the whole stored output to zero before it writes. The display conversion runs only
when one or more tiles wrote pixels. So a stop or a limit leaves the buffer untouched, or whole with zeros for the
tiles that were not reached; it ends the decode. A tile that is missing is passed over as cut. One whose
settings cannot be right is passed over too, and the headers told it. A fault in the packets ends step 1, and the others go on
with the blocks that were read. A block with a wrong segmentation symbol keeps the bit-planes above it, and the
tile goes on. The first fault of all tiles is the status, unless the headers told one. The driver has no formula
of its own: each belongs to a stage.

`outputSize` has no headers, only a `J2kInfo`. It plans the simplest picture of that size and that pixel spacing
with the same `layout.nim`, and compares the reduction with the levels itself. It counts bytes using
`pixels.nim` for stored and component output and `displayoutput.nim` for display output.

## Layers and import rules
The library uses the standard library only. `files.nim` alone opens files. The entry module
`src/nimJPEG2000io.nim` passes their bytes to the same stages used for in-memory input. The shared budget counts file
bytes before parsing, and the output bytes of a `J2kImage` or a file peek before checking tile memory.
The other modules under `src/nimJPEG2000io/` work on bytes in memory. Imports are acyclic, with `types.nim`
at the bottom.

## Threads and data ownership
The library starts no thread and has no global `var`. Give each concurrent decode its own `dst` or
`J2kImage`, and its own `J2kDecoder` if it uses one. A `J2kDecoder` is movable and serves one call
at a time. The call borrows its input bytes for reading and asks `stop` on the calling thread.

## Conformance tool

Run `nim c -d:release -r tools/conformance.nim <folder>` to check a local T.803 corpus.
If files are missing, the tool names them and prints five chained Git commands to fetch the pinned corpus.
Run the commands in a POSIX shell (Git Bash on Windows).
The commands use a new or empty path. If the given path is occupied, they use the first
available sibling ending in `-corpus`, `-corpus-2`, and so on. The tool reads the folder
and prints its results. The stream walks include symbolic links to existing files. Dangling
links are skipped. If several paths match a named stream, the tool checks the first path in
sorted order. A refusal or failure on any of the 23 named streams makes the tool exit with code 1.

The T.803 conformance workflow runs on Mondays at 03:17 UTC and can also be started with GitHub's
Run workflow button. It fetches the pinned corpus with the tool's printed commands and
keeps the corpus in the run's container. The results table appears in the job log, and the
job fails if any named stream fails or is refused.
