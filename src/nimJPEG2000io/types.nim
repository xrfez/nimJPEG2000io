## Options, image information, and outcomes for JPEG 2000 operations.

from std/sequtils import allIt

type
  J2kStatus* = enum
    ## Outcome of a JPEG 2000 operation.
    j2Ok ## The operation succeeded.
    j2NotJpeg2000 ## The bytes are not a JPEG 2000 image.
    j2BadBox ## A box in the file's wrapper is present but not legal.
    j2BadHeader
      ## A header field is present but not legal. In a picture of several tiles, a tile with
      ## invalid settings is skipped, and its samples are zero if the decoder wrote another
      ## tile. Such a tile is told before anything that is cut, missing or damaged.
    j2BadPacket ## A packet is present, but its header or body is not legal.
    j2CutData
      ## The file ends before bytes a length or marker requires, a tile or an announced part is
      ## missing, or packet data end early outside the case described by `J2kInfo.incomplete`.
    j2DamagedData
      ## Image data is long enough to read, but inconsistent, and not one bad packet: a
      ## code-block that ends its bit-planes with a check symbol has a wrong one.
    j2UnsupportedFeature ## The headers name a feature this version does not decode.
    j2InvalidRequest ## The caller's options are not a request that can be attempted.
    j2LimitReached ## The image would pass a width, height, sample, byte or work limit.
    j2BufferTooSmall ## The caller's output buffer cannot hold the pixels.
    j2IoFailed
      ## The file was unreadable, was not a regular file, or changed size while being read.
    j2Stopped ## The caller asked the operation to stop.

  J2kFeature* = enum
    ## Feature named when a decoder cannot handle it. More names may be added.
    ## Use an `else` branch in a case over this enum.
    j2fUnspecified = "an unspecified JPEG 2000 feature"
    # Extensions and other parts of JPEG 2000.
    j2fHighThroughput = "High-throughput JPEG 2000 (Part 15)"
    j2fJpx = "the JPX file format"
    j2fPart2AnnexA = "extended marker segments (JPEG 2000 Part 2, Annex A)"
    j2fPart2AnnexB = "variable DC offsets (JPEG 2000 Part 2, Annex B)"
    j2fPart2AnnexE = "visual masking (JPEG 2000 Part 2, Annex E)"
    j2fPart2AnnexF = "custom wavelet decompositions (JPEG 2000 Part 2, Annex F)"
    j2fPart2AnnexH = "custom wavelet filters (JPEG 2000 Part 2, Annexes G and H)"
    j2fPart2AnnexJ = "multiple component transforms (JPEG 2000 Part 2, Annex J)"
    j2fPart2AnnexK = "non-linear point transforms (JPEG 2000 Part 2, Annex K)"
    j2fPart2AnnexL = "regions of interest by scaling (JPEG 2000 Part 2, Annex L)"
    j2fMotionJpeg2000 = "Motion JPEG 2000 (Part 3)"
    j2fDisplayChannels = "this colour or opacity layout for RGB or RGBA output"
    j2fJpm = "the JPM document format (Part 6)"
    j2fJp3d = "JPEG 2000 in three dimensions (JP3D, Part 10)"

  J2kRect* = object ## Half-open rectangle expressed as a top-left position and size.
    x*, y*, width*, height*: int64

const
  DefaultMaxWidth* = 4_294_967_295'i64
    ## Limit used when maxWidth is zero: 2^32 - 1 points on the reference grid.
  DefaultMaxHeight* = 4_294_967_295'i64
    ## Limit used when maxHeight is zero: 2^32 - 1 points on the reference grid.
  DefaultMaxSamples* = 67_108_864'i64
    ## Limit used when maxSamples is zero: 2^26 output samples.
  DefaultMaxBytes* = 1_073_741_824'i64
    ## Limit used when maxBytes is zero: 1 GiB of live workspace.
  DefaultMaxWork* = 4_294_967_296'i64
    ## Limit used when maxWork is zero: 2^32 decoding work units, 64 for each sample of
    ## DefaultMaxSamples.

type
  J2kPixels* = enum
    ## How the bytes in each output pixel are arranged.
    j2pStored ## Keep the file's channel order and sample sizes, looking up any palette.
    j2pRgb8 ## One byte each for red, green and blue, in that order.
    j2pRgba8 ## Red, green, blue and opacity, one byte each. Opacity 255 means solid.
    j2pComponents
      ## One channel per codestream component, in codestream order, without palette lookup,
      ## component mapping or channel definitions. Palette indices keep their depth, sign and
      ## value, even outside the palette's range.

  J2kOptions* = object
    ## Selects the region, resolution, pixel format and resource limits for an operation.
    ## What a large picture and a hostile file can cost: [limits](limits.md).
    pixels*: J2kPixels
      ## Choose stored channels (the default), packed colour for display, or codestream components.
    reduce*: int
      ## Highest resolution levels to skip. Each step halves width and height.
      ## The bound is mainLevels unless a component of a tile that the request touches has fewer.
      ## Zero keeps the full resolution. A negative value, or one above the bound, is an
      ## invalid request.
      ## In PCRL and CPRL order the decoder reads all packets of each requested tile at any reduction.
    atLeast*: int
      ## Minimum length of the output's longer side, in pixels. Selects the smallest available
      ## resolution that meets it. A smaller picture or region stays at full resolution, as does
      ## any picture with a palette. A resolution at which a thin picture or region has
      ## no pixel left is not taken, so one that has pixels at full resolution never comes out
      ## empty. Zero leaves the resolution to `reduce`. A negative value or a positive value
      ## combined with nonzero `reduce` is an invalid request.
    region*: J2kRect
      ## Full-resolution rectangle relative to the image origin. All zero selects
      ## the whole picture. One that reaches past the right or lower edge is clipped to the
      ## image. A negative position, one outside the image, and a width or height that is
      ## negative or alone zero are an invalid request.
      ##
      ## It is given in points of the reference grid, whatever J2kInfo.pixelSpacing is. A region
      ## narrower or lower than pixelSpacing times 2^reduce can lie between two output pixels and
      ## hold none: the status is j2Ok and the output empty.
    stop*: proc(): bool {.gcsafe, raises: [].}
      ## Optional callback on the calling thread. Nil asks nothing. During preview selection and
      ## tile checks, a peek or a decode calls it between tiles after each 2^20 units of the work
      ## that `maxWork` bounds. A decode goes on to call it during
      ## setup of any position order and while reading packets, at least once for each 2^20
      ## units or 65,536 packets. Then it calls before each code-block, each component's wavelet
      ## transform and writing the tile's pixels. Once it returns true the call ends with
      ## `j2Stopped` without decoding more tiles or asking again. Any display conversion of
      ## pixels already decoded still finishes. `info` holds what the headers told, and
      ## `J2kResult.written` says whether a tile was written before. It is not called after the last
      ## tile is written, so a decode that did all its work is never `j2Stopped`.
      ##
      ## A step that has begun is finished, so a call can end later than a deadline by the time of
      ## one step. `stop` is not called
      ## - until the headers are read;
      ## - while one tile is checked and its packets counted, which takes longest with very many
      ##   components and levels;
      ## - while allocating the states of fewer than 2^20 precincts in a tile with several layers;
      ## - while the memory for the samples is made, before the first code-block;
      ## - during the wavelet of a component;
      ## - while the pixels are written or converted for display, after the last call;
      ## - while `J2kResult.gaps` is made, which comes last. The worst file took half a second
      ##   (measured on 2026-12-30 with -d:release, on one desktop processor).
      ## Those for the memory, a wavelet and the pixels take longer the more samples are asked
      ## for, which `maxSamples` bounds.
    maxWidth*: int64
      ## Maximum source width on the reference grid. Zero means DefaultMaxWidth.
      ## A negative value is an invalid request. Judged from the headers: a picture past it is
      ## refused before `dst` is touched.
    maxHeight*: int64
      ## Maximum source height on the reference grid. Zero means DefaultMaxHeight.
      ## A negative value is an invalid request. Judged as maxWidth is.
    maxSamples*: int64
      ## Maximum samples across all channels. For RGB and RGBA the larger count of the stored and
      ## display layouts applies; `j2pComponents` counts the components alone. Zero means
      ## DefaultMaxSamples.
      ## A negative value is an invalid request. Judged as maxWidth is.
    maxBytes*: int64
      ## Maximum live workspace bytes, plus the file size and the requested output bytes for the
      ## file calls; for `readJ2kBytes`, the file size alone. Zero means DefaultMaxBytes.
      ## A decode of bytes in memory into a `J2kImage` counts the output too, `outputSize` bytes more than `peekJ2k` with the same options.
      ## A negative value is an invalid request. A large picture of one wavelet takes 16 to 19
      ## bytes for each output sample today (8 without a wavelet level), and up to 28 with the
      ## smallest code-blocks. A tile with both wavelets takes more: up to 8 more bytes for each
      ## sample of its largest component, as [limits](limits.md) says. At 19 the default ends at
      ## 56 million samples, before DefaultMaxSamples.
      ## Of a picture in several tiles only the samples of the largest tile count.
      ## A request of several tiles counts 32 bytes per tile for `J2kResult.gaps`, in a peek too.
      ## Display conversion also counts a buffer for the stored pixels of the whole request.
      ## A decode can reach the limit after a peek did not: the lists that grow with the packets
      ## are in no header. `J2kResult.written` tells whether a tile was written before.
    maxWork*: int64
      ## Maximum decoding work units. Zero means DefaultMaxWork.
      ## A negative value is an invalid request. A unit takes 5 to 11 nanoseconds (measured on
      ## 2026-12-25 with -d:release, on one desktop processor). A whole picture took up to 28
      ## units a sample at 8 bits and 52 at 16 bits. A small region or a reduced size can take
      ## hundreds or more, so do not work the limit out from the size of the output: use `stop`
      ## to bound the time. A peek takes work too: some 250 to 13000 units for each component of
      ## each tile that the request touches, and one per child box it visits in the resolution box.
      ## A decode can reach the limit half way:
      ## `J2kResult.written` tells whether a tile was written before.

  J2kLimits* = object ## The limits of J2kOptions as they apply, from `limitsInForce`.
    maxWidth*, maxHeight*: int64 ## Points on the reference grid.
    maxSamples*: int64 ## Output samples across all channels.
    maxBytes*: int64 ## Live workspace bytes.
    maxWork*: int64 ## Decoding work units.

  J2kWrapper* = enum
    ## Container identified in the input.
    j2wUnknown ## Not read yet, or a brand other than those below.
    j2wCodestream ## No wrapper.
    j2wJp2 ## 'jp2 ' is the brand or in the compatibility list.
    j2wJpx ## 'jpx ' is, and 'jp2 ' is not.

  J2kColourKind* = enum
    ## Colour space identified from the file's declaration. More kinds may be added.
    ## Use an `else` branch in a case over this enum.
    j2cUnknown ## An unrecognised enumerated colour space. See `enumCs`.
    j2cSrgb ## sRGB, EnumCS 16.
    j2cGrey ## Greyscale with the tone curve of sRGB, EnumCS 17.
    j2cSycc ## sYCC, EnumCS 18: luminance and two colour differences from sRGB.
    j2cIcc ## What iccProfile points to.
    j2cCmyk
      ## CMYK, EnumCS 12. Colours 1 to 4 are cyan, magenta, yellow and black;
      ## for stored output `J2kInfo.channels` tells which channel holds which.
      ## A sample of zero means no ink (T.801 Table M.25).
    j2cLab ## CIELab, EnumCS 14. See `J2kColourSpace.lab`.

  J2kSpan* = object ## A run of bytes in the caller's input, told by its place.
    offset*, len*: int64

  Span* = J2kSpan ## The name that the modules inside use for it.

  J2kLab* = object
    ## L*, a* and b* are `(sample - offset) * range / (2^depth - 1)` for an unsigned channel and
    ## `(sample - offset / 2) * range / (2^(depth - 1) - 1)` for a signed one of at least 3 bits
    ## (T.801 Equation M-18 and Table M.24bis).
    rangeL*, offsetL*, rangeA*, offsetA*, rangeB*, offsetB*: uint32
    illuminant*: uint32 ## The illuminant code, such as 0x00443530 for D50.

  J2kColourSpace* = object ## One declared colour specification (T.800 I.5.3.3).
    kind*: J2kColourKind ## Which colour space, or that a profile tells it.
    enumCs*: uint32
      ## Original EnumCS for an enumerated specification, including unknown codes.
      ## Zero for an ICC specification.
    precedence*: int8
      ## Zero: T.800 I.5.3.3 has a reader of JP2 ignore what the file says, and what a JPX
      ## file says is not told.
    approximation*: uint8 ## Zero, as precedence is.
    iccProfile*: J2kSpan
      ## Where the embedded profile stands in the input bytes, including for a file call.
      ## `offset` is from their first byte and `len` is the number of bytes, wholly within the
      ## input. `bytes` copies the profile from the same input; for a path, `readJ2kBytes` reads
      ## that input. Zero length for another kind.
    lab*: J2kLab
      ## CIELab parameters for the stored channels, also in component output. Zero for
      ## other colours or when channel definitions could not be read.
      ## With fewer than 28 parameter bytes, T.801 M.11.7.4.1 supplies ranges of 100, 170
      ## and 200 and illuminant D50. The L* offset is zero. Each of a* and b* uses its
      ## first colour definition (association 2 or 3). For unsigned depth `n`, their
      ## offsets are `2^(n-1)` and `3 * 2^(n-3)` respectively. Missing and signed
      ## channels have zero offsets. Larger defaults use the closest representable
      ## value, `high(uint32)`. Fractional b* offsets round down to 0 at 1 bit and 1 at 2 bits.

  J2kComponent* = object
    ## Sample format and spacing of one codestream component (T.800 A.5.1).
    depth*: int64 ## Bits per sample, including its sign bit if signed.
    signed*: bool ## Whether samples can be negative.
    xSpacing*, ySpacing*: int64
      ## Reference-grid points from one sample to the next, 1 to 255. A sample stands on each point
      ## of the image whose position is a multiple of them (T.800 B.2).

  J2kChannelKind* = enum
    ## Interpretation of the samples in a channel (T.800 I.5.3.6).
    j2chUnspecified ## The file does not say, or gives a type that T.800 reserves.
    j2chColour ## The colour that the association names.
    j2chOpacity ## Opacity, for colours stored as they are.
    j2chPremultipliedOpacity ## Opacity that the colours are already multiplied by.

  J2kChannel* = object
    ## One definition of an output channel, after any component mapping (T.800 I.5.3.6)
    ## or display conversion.
    index*: int64
      ## Zero-based channel index, as in `J2kInfo.outputChannels`. Several definitions may refer
      ## to one channel.
    kind*: J2kChannelKind ## What the samples mean.
    association*: uint16
      ## Colour index, with 0 for the whole image and 65535 for no association.

  J2kOutputChannel* = object ## One channel of the interleaved output.
    offset*: int64 ## Byte offset of this channel within one pixel.
    depth*: int64 ## Bits in the sample, including the sign bit when signed.
    signed*: bool
      ## True when the sample is two's complement; otherwise it is zero-extended.
    bytes*: int64
      ## Stored width in bytes: 1 for up to 8 bits, 2 for up to 16, 4 for up to 32,
      ## and 8 for up to 38. Multi-byte samples are little-endian.
    xRepeat*, yRepeat*: int64
      ## Pixels that one sample of this channel covers, across and down. Always 1 by 1 in RGB and
      ## RGBA output, also where the file has fewer samples of a colour than pixels.
      ##
      ## For stored channels and codestream components this is the spacing of the channel's
      ## component divided by `J2kInfo.pixelSpacing`. 1 by 1 when every pixel has a sample of
      ## its own; else each sample is written unchanged to all its pixels. A sample stands
      ## itself where the pixel's position on the output grid (`output.x` plus the column,
      ## `output.y` plus the row) is a multiple of both; the pixels to the right and below
      ## repeat it, and those before the picture's first sample repeat that one. Taking these
      ## pixels alone gives the channel as it is stored.

  J2kDensity* = object
    ## Points of the reference grid per metre. Both are above 0, or both are 0.
    x*, y*: float64 ## Across and down.

  J2kInfo* = object ## Describes the source and the requested interleaved output.
    image*: J2kRect
      ## Source origin and size. The reference grid is the full-resolution plane
      ## the image and its tiles are placed on; positions increase to the right
      ## and down (T.800 B.2). When only the wrapper could be read, the size it gives, at
      ## origin 0 and unchecked; else the codestream's, whatever the wrapper says.
      ## This is the size in pixels only when pixelSpacing is 1. `output` of a request for the
      ## whole picture always is.
    captureDensity*: J2kDensity
      ## How densely the original was scanned or photographed. Zero when the file does not say,
      ## when either axis is 0 in the file, or when one lies outside 1e-12 to 1e12 points per metre.
      ## The picture is `image.width / x` metres wide at any `reduce`. At full size it has
      ## `x * 0.0254 / pixelSpacing` pixels per inch, unless `pixelSpacing` is 0, as when the
      ## picture's own header could not be read.
    displayDensity*: J2kDensity
      ## The density the file suggests for showing the picture, on the same terms.
    pixelSpacing*: int64
      ## Reference-grid points from one output pixel to the next at full size, along both axes:
      ## the greatest common divisor of all spacings of all components (T.800 I.5.3.1.1). It is
      ## above 1 only when no component has a sample on every point: a picture of 16 by 16 points
      ## with every component spaced 2 by 2 has 8 by 8 pixels. Zero when the codestream's header
      ## was not read.
    firstTile*: J2kRect ## Tile-grid origin and nominal tile size on the reference grid.
    tilesAcross*, tilesDown*: int64 ## Tile counts along the two axes.
    components*: seq[J2kComponent]
      ## In codestream order. Empty when the codestream's own header was not read.
    mainLevels*: int64
      ## Decomposition levels from the main COD default (T.800 A.6.1).
      ## The bound on reduce, unless a tile or component has fewer.
    mainLayers*: int64 ## Quality layers from the main COD default (T.800 A.6.1).
    wrapper*: J2kWrapper ## What stands around the codestream.
    colourSpaces*: seq[J2kColourSpace]
      ## The one colour that a JP2 reader goes by: the first that T.800 defines, or else the
      ## first number. In a JPX file any ICC profile counts as defined. Empty for a bare
      ## codestream and for a file that names none. With a palette, this is the colour space of
      ## its entries.
    channels*: seq[J2kChannel]
      ## RGB and RGBA output list red, green and blue as colours 1, 2 and 3, followed by
      ## straight opacity for the whole pixel in RGBA. Stored output lists the file's definitions.
      ## Never empty once the main header and the channel boxes were read. With no
      ## channel definition box in a JP2, one entry per channel: colour 1, 2, 3 in order
      ## (T.800 I.5.3.6), as many as the colour space has where that is known, and
      ## j2chUnspecified with association 65535 past them.
      ## Component output and a bare codestream give one unspecified entry per channel,
      ## with association 65535.
      ## The entries are in no fixed order: `index` tells which channel each one is about.
    paletteEntries*: int64
      ## Number of entries in the palette used by the stored channels, known once the main
      ## header and channel mappings have been read. Zero before the headers are read that far,
      ## for a bare codestream, or when no stored channel uses a palette. `reduce` averages entry
      ## numbers, which can give wrong colours.
    output*: J2kRect
      ## Output rectangle of the request, in pixels. Its position is absolute on the output grid,
      ## not relative to the image origin: that is the reference grid divided by pixelSpacing and
      ## by 2 to the power of the reduction selected by `reduce` or `atLeast`, each bound rounded
      ## up. An invalid request gives all zero, including when a tile has fewer levels than an
      ## explicit `reduce`. If an earlier error prevents tile checks, `mainLevels` bounds `reduce`.
    pixels*: J2kPixels
      ## The layout that `outputChannels` describe. This is the requested layout, or
      ## `j2pStored` when RGB or RGBA was refused. It says nothing while `outputChannels` is empty.
    outputChannels*: seq[J2kOutputChannel]
      ## One record per output channel, in output order. RGB and RGBA have unsigned, 8-bit
      ## channels without repeats. The `pixels` field identifies the layout.
    pixelStride*: int64
      ## Bytes per interleaved pixel. Rows are tightly packed. Zero when `outputChannels` is empty.
    storedChannels*: int64
      ## Number of channels the file's own pixels have, when `outputChannels` and `pixelStride`
      ## describe RGB or RGBA in their place. Zero for stored or component output.
    incomplete*: bool
      ## A tile being decoded ran out of packet bytes in its last part despite complete part
      ## lengths, all its announced parts and an EOC. A tile whose packet headers stand apart is
      ## not this case: data that end before its last wanted packet stay `j2CutData`. A damaged
      ## packet header that makes packets overrun the last part can look the same as a shortened
      ## tile. A peek reads no packets, so its false value says nothing about them. Each decode
      ## reports this anew, even with a reused decoder, and leaves it false when it wrote no picture.

  J2kResult* = object ## Reports the outcome and the image information obtained.
    status*: J2kStatus
      ## A peek reports the same header-derived status as a decode, including feature refusals
      ## and the memory that the headers let one count. What only the packets tell is in no
      ## peek: damage inside them, the work they take, and the memory for the lists of their
      ## pieces and for a block whose bytes come in several. Nor does `peekJ2k` count the pixels
      ## of a `J2kImage`, as `peekJ2kFile` does. So a decode can still end in
      ## j2LimitReached, j2BadPacket, j2CutData or j2DamagedData after a peek with j2Ok.
    info*: J2kInfo ## Filled as far as the headers were read, including on refusal.
    written*: int
      ## Bytes of `dst` that the call set: 0, and `dst` is as it was, or the whole output
      ## (`outputSize`), and none of those bytes is older than the call. No status changes that.
      ## A picture that is cut or damaged is written with what its bytes gave. A tile of which
      ## only the header was there is one flat tone, with j2CutData.
      ##
      ## The tiles are written one after the other, from the top left. Once the first one is, this
      ## is the whole output, also when a stop or a limit then ends the decode. A tile that is
      ## missing, has invalid settings, or was not reached leaves zeros in each stored channel
      ## or component wherever it would show its samples. Zero can mean another colour in sYCC or
      ## signed samples, and is the first entry of a palette. In RGB and RGBA, every channel is zero throughout each rectangle in
      ## `gaps`, so these rectangles are black or transparent.
      ##
      ## 0 for a peek, for a refusal, and when no tile was written: a stop or a limit came before,
      ## or none of the tiles could be read. Bytes of `dst` past the output never change.
      ## With a `J2kImage`, the image holds these bytes and is cleared on a failure with 0 written.
    gaps*: seq[J2kRect]
      ## Where tiles were not written because they were missing, had invalid settings, or were
      ## not reached before a stop or a limit. One rectangle per tile in raster order, in pixels
      ## from the output's top left corner, clipped to the output. Each rectangle holds every
      ## pixel that shows a sample of that tile in any channel. A component repeats its samples
      ## `xSpacing` / `pixelSpacing` times across and `ySpacing` / `pixelSpacing` times down. A
      ## rectangle can run past the tile's edge by up to the largest of these repeats less one.
      ## This holds in RGB and RGBA too, where the `xRepeat` and `yRepeat` of `outputChannels` are 1.
      ## Rectangles of neighbouring tiles can overlap, and one at the picture's edge can begin
      ## before its tile.
      ## Tiles without pixels in the output are left out. The list is empty when all tiles were
      ## written, when `written` is 0, and after a peek. A cut or damaged tile that was written
      ## is left out, including one with a header and no packet. See `status` for damage.
      ## Counts 32 bytes per tile of a request of several tiles towards `maxBytes`, in a peek too.
      ## Towards `maxWork` it counts two units per tile for each channel, up to 510, and one unit
      ## per channel.
    feature*: J2kFeature
      ## The reason for a j2UnsupportedFeature status. j2fUnspecified adds no name of its own.
    marker*: uint16 ## Codestream marker code at the failure, or zero when unavailable.
    box*: uint32
      ## Meant for the JP2 box type code at the failure. No call fills it yet: always zero.

func `$`*(info: J2kInfo): string {.raises: [].} =
  ## Summarizes the wrapper, dimensions, output channels and declared colour space on one line.
  ## When a request for RGB or RGBA succeeds, its pixels are named so, and "from" stands before a
  ## colour space that they were converted from. A refused one still describes the file's pixels.
  ## Uses the source dimensions when the output rectangle is unavailable.
  let wrapper =
    case info.wrapper
    of j2wUnknown: "Unknown format"
    of j2wCodestream: "Codestream"
    of j2wJp2: "JP2"
    of j2wJpx: "JPX"
  let size =
    if info.output != J2kRect():
      $info.output.width & " x " & $info.output.height & " pixels"
    elif info.image.width > 0 and info.image.height > 0:
      let units = if info.pixelSpacing > 1: " reference-grid points" else: " pixels"
      $info.image.width & " x " & $info.image.height & units
    else:
      "unknown size"
  let count = info.outputChannels.len
  let channels =
    if count == 0:
      "unknown channels"
    else:
      case info.pixels
      of j2pRgb8:
        "RGB of 8 bits"
      of j2pRgba8:
        "RGBA of 8 bits"
      of j2pStored, j2pComponents:
        let depth = info.outputChannels[0].depth
        let unit = if info.pixels == j2pComponents: " component" else: " channel"
        let plural = if count == 1: "" else: "s"
        let bits =
          if info.outputChannels.allIt(it.depth == depth):
            $depth & (if depth == 1: " bit" else: " bits")
          else:
            "mixed depths"
        $count & unit & plural & " of " & bits
  let colour =
    if info.colourSpaces.len == 0:
      j2cUnknown
    else:
      info.colourSpaces[0].kind
  let name =
    case colour
    of j2cUnknown: "unknown colour space"
    of j2cSrgb: "sRGB"
    of j2cGrey: "greyscale"
    of j2cSycc: "sYCC"
    of j2cIcc: "ICC profile"
    of j2cCmyk: "CMYK"
    of j2cLab: "CIELab"
  # sRGB, a profile's colours and unknown ones are passed on, so they still describe the pixels.
  let origin =
    if info.pixels in {j2pRgb8, j2pRgba8} and colour in {j2cGrey, j2cSycc}:
      "from "
    else:
      ""
  result = wrapper & ", " & size & ", " & channels & ", " & origin & name

func limitInForce*(value, defaultLimit: int64): int64 {.inline, raises: [].} =
  ## The limit in force for one options field. Zero means `defaultLimit`.
  ## A negative value is an invalid request and is returned unchanged.
  if value == 0: defaultLimit else: value

func limitsInForce*(
    options: J2kOptions, limits: var J2kLimits
): J2kStatus {.raises: [].} =
  ## Gives all five limits as they apply, with the default for each that is zero. Returns
  ## `j2InvalidRequest` when one is negative, and leaves `limits` unchanged then.
  let asked = J2kLimits(
    maxWidth: limitInForce(options.maxWidth, DefaultMaxWidth),
    maxHeight: limitInForce(options.maxHeight, DefaultMaxHeight),
    maxSamples: limitInForce(options.maxSamples, DefaultMaxSamples),
    maxBytes: limitInForce(options.maxBytes, DefaultMaxBytes),
    maxWork: limitInForce(options.maxWork, DefaultMaxWork),
  )
  let least = min(
    [asked.maxWidth, asked.maxHeight, asked.maxSamples, asked.maxBytes, asked.maxWork]
  )
  if least < 0:
    result = j2InvalidRequest
  else:
    limits = asked
    result = j2Ok

func ok*(r: J2kResult): bool {.inline, raises: [].} =
  ## Returns true when the operation succeeded.
  r.status == j2Ok

func describe*(status: J2kStatus): string {.raises: [].} =
  ## Returns a sentence suitable for showing to the caller.
  case status
  of j2Ok: "The operation succeeded."
  of j2NotJpeg2000: "This is not a JPEG 2000 image."
  of j2BadBox: "The file's wrapper is damaged."
  of j2BadHeader: "The image header is damaged."
  of j2BadPacket: "An encoded part of the image is damaged."
  of j2CutData: "The file is cut short."
  of j2DamagedData: "The image data is damaged."
  of j2UnsupportedFeature: "The image uses a feature this decoder does not support."
  of j2InvalidRequest: "The requested image settings are invalid."
  of j2LimitReached: "The image exceeds a decoding limit."
  of j2BufferTooSmall: "The output buffer is too small."
  of j2IoFailed: "The image data could not be read."
  of j2Stopped: "The operation was stopped."

func describe*(r: J2kResult): string {.raises: [].} =
  ## Returns a sentence about the outcome. An unsupported result names its
  ## feature, except j2fUnspecified, which reads like describe(status).
  if r.status == j2UnsupportedFeature and r.feature != j2fUnspecified:
    result = "This decoder does not support " & $r.feature & "."
  else:
    result = describe(r.status)
