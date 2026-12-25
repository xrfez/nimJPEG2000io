# nimJPEG2000io: the API

Everything `import nimJPEG2000io` gives you. Written by `nim apidoc` from the doc comments in `src/`: change those, not this page.
For tasks and examples start at [index.md](index.md).

## nimJPEG2000io

### `J2kDecoder`

```nim fragment
J2kDecoder = object
```

Keeps the memory of the samples from one decode to the next. That pays only for a program built with `-d:useMalloc` that decodes many pictures or regions of one size: up to 14 % of the time of a picture of 2048 by 2048. With Nim's own allocator no gain was measured, and the call without a decoder does as well.

Between two calls it holds 8 to 19 bytes for each sample of the last picture, more for a small region, and no limit counts them. Assign `J2kDecoder()` to give them back. It can be moved, not copied, and serves one call at a time.

### `peekJ2k`

```nim fragment
proc peekJ2k(data: openArray[byte]; options = J2kOptions()): J2kResult
```

Reads the headers in `data` and tells what the picture is and what `options` ask of it. No sample is decoded, nothing is allocated for samples, and `data` is not kept.

The status is what `decodeJ2k` would end with as far as the headers show it: `j2Ok`, or the first thing that is in the way, as a feature that is not decoded yet, named in `feature`, or a limit of `options`. `info` is filled in either case, as far as the headers could be read. `j2CutData` and `j2BadHeader` can also mean that only a later part of the file is missing or damaged. They are told when nothing else is in the way.

The lists in `info` are copies, and count towards `maxBytes`.

Raises nothing.

### `decodeJ2k`

```nim fragment
proc decodeJ2k(decoder: var J2kDecoder; data: openArray[byte];
               dst: var openArray[byte]; options = J2kOptions()): J2kResult
```

Decodes the picture in `data`, or what `options` ask of it, into `dst`: `outputSize` bytes, rows from top to bottom without padding, and in each pixel the channels as `J2kInfo.outputChannels` lists them. Samples keep the depth and sign of the file, and colours are not converted. A longer `dst` is left as it is behind the picture, and a shorter one returns `j2BufferTooSmall`, with `info` to tell the size that is needed.

`written` is the size of the output, or 0 when `dst` was not touched. It is not 0 after `j2Ok`, unless the output is empty, and after `j2CutData`, `j2BadHeader`, `j2BadPacket` and `j2DamagedData` when a part of the picture could be read: a code-block that tells its damage keeps the bit-planes above it, and what is missing has zero coefficients, which gives blurred places, or the middle of the range where nothing is known. Of a file cut behind the header of its tile that is the whole picture: one flat tone, with `j2CutData`.

`info` and `status` are those of `peekJ2k` with the same options, except for what only a decode finds out: faults in the packets and the code-blocks, a limit reached or a stop on the way, and a short `dst`. A limit or a stop is told also for a file that a peek calls cut or damaged.

`decoder` changes nothing but the time a call takes.

Raises nothing.

### `decodeJ2k`

```nim fragment
proc decodeJ2k(data: openArray[byte]; dst: var openArray[byte];
               options = J2kOptions()): J2kResult
```

Decodes one picture, as the call with a `J2kDecoder` does, and keeps no memory.

Raises nothing.

### `outputSize`

```nim fragment
func outputSize(info: J2kInfo; options = J2kOptions()): int
```

Returns the bytes that a decode with `options` writes: rows from top to bottom without padding, `info.pixelStride` bytes a pixel. `info` is from a peek, which may have had other options.

Returns 0 when no pixels would come of it: the region or reduction is not valid for the picture or holds no sample, a limit is negative, the picture passes `maxWidth`, `maxHeight` or `maxSamples`, the size does not fit an `int` (where a peek gives `j2LimitReached`), or the peek did not get as far as the channels. Whether the picture is decoded at all is not judged here: one that a peek refuses for a feature has a size too. Nor are tiles or components with fewer levels than `info.mainLevels`: a peek with the same options tells.

Raises nothing.

## nimJPEG2000io/types

### `J2kStatus`

```nim fragment
J2kStatus = enum
  j2Ok,                     ## The operation succeeded.
  j2NotJpeg2000,            ## The bytes are not a JPEG 2000 image.
  j2BadBox,                 ## A box in the file's wrapper is present but not legal.
  j2BadHeader,              ## A header field is present but not legal.
  j2BadPacket,              ## A packet is present, but its header or body is not legal.
  j2CutData, ## The file ends before bytes a length or marker requires, or a tile ends
              ## before its packets are complete.
  j2DamagedData, ## Image data is long enough to read, but inconsistent, and not one bad packet: a
                  ## code-block that ends its bit-planes with a check symbol has a wrong one.
  j2UnsupportedFeature,     ## The headers name a feature this version does not decode.
  j2InvalidRequest,         ## The caller's options are not a request that can be attempted.
  j2LimitReached,           ## The image would pass a width, height, sample, byte or work limit.
  j2BufferTooSmall,         ## The caller's output buffer cannot hold the pixels.
  j2IoFailed,               ## The image data could not be read.
  j2Stopped                  ## The caller asked the operation to stop.
```

Outcome of a JPEG 2000 operation.

### `J2kFeature`

```nim fragment
J2kFeature = enum
  j2fUnspecified = "an unspecified JPEG 2000 feature",
  j2fMultipleTiles = "images with multiple tiles",
  j2fMultipleTileParts = "tiles split into multiple parts",
  j2fComponentCount = "component counts other than one or three",
  j2fSampleDepth = "sample depths of more than 16 bits",
  j2fSignedSamples = "signed samples",
  j2fMixedDepths = "mixed component bit depths",
  j2fSubsampling = "subsampled components",
  j2fTileCod = "tile-specific coding defaults (COD)",
  j2fMultipleLayers = "multiple quality layers", j2fRlcp = "RLCP packet order",
  j2fRpcl = "RPCL packet order", j2fPcrl = "PCRL packet order",
  j2fCprl = "CPRL packet order", j2fPoc = "packet order changes (POC)",
  j2fPrecinctSizes = "explicit precinct sizes",
  j2fBypass = "selective arithmetic coding bypass (BYPASS)",
  j2fReset = "resetting coding contexts after each pass (RESET)",
  j2fTermAll = "termination after every coding pass (TERMALL)",
  j2fVerticallyCausal = "vertically causal coding contexts (VSC)",
  j2fPredictableTermination = "predictable coding termination (PTERM)",
  j2fSegmentationSymbols = "segmentation symbols (SEGSYM)",
  j2fCoc = "component-specific coding styles (COC)",
  j2fRgn = "regions of interest encoded with Maxshift (RGN)",
  j2fTileQcd = "tile-specific quantisation defaults (QCD)",
  j2fDerivedQuantization = "scalar derived quantisation",
  j2fQcc = "component-specific quantisation (QCC)",
  j2fTlm = "tile-part lengths in the main header (TLM)",
  j2fPlm = "packet lengths in the main header (PLM)",
  j2fPlt = "packet lengths in a tile-part header (PLT)",
  j2fPpm = "packed packet headers in the main header (PPM)",
  j2fPpt = "packed packet headers in a tile-part (PPT)",
  j2fSop = "start-of-packet markers (SOP)",
  j2fEph = "end-of-packet-header markers (EPH)",
  j2fPalette = "palette colours (pclr)",
  j2fComponentMapping = "component-to-channel mapping (cmap)",
  j2fChannelDefinition = "explicit channel definitions (cdef)",
  j2fOpacity = "opacity channels",
  j2fPremultipliedOpacity = "premultiplied opacity channels",
  j2fSycc = "the sYCC colour space",
  j2fIccProfile = "embedded ICC colour profiles",
  j2fOtherColourSpace = "the specified colour space",
  j2fBroadcast = "the JPEG 2000 broadcast media format",
  j2fHighThroughput = "High-throughput JPEG 2000 (Part 15)",
  j2fJpx = "the JPX file format",
  j2fPart2AnnexA = "extended marker segments (JPEG 2000 Part 2, Annex A)",
  j2fPart2AnnexB = "variable DC offsets (JPEG 2000 Part 2, Annex B)",
  j2fPart2AnnexC = "variable scalar quantisation (JPEG 2000 Part 2, Annex C)",
  j2fPart2AnnexD = "trellis-coded quantisation (JPEG 2000 Part 2, Annex D)",
  j2fPart2AnnexE = "visual masking (JPEG 2000 Part 2, Annex E)",
  j2fPart2AnnexF = "custom wavelet decompositions (JPEG 2000 Part 2, Annex F)", j2fPart2AnnexG = "custom wavelet filters, whole-sample symmetric (JPEG 2000 Part 2, Annex G)", j2fPart2AnnexH = "custom wavelet filters, arbitrary (JPEG 2000 Part 2, Annex H)",
  j2fPart2AnnexI = "single-sample overlap (JPEG 2000 Part 2, Annex I)",
  j2fPart2AnnexJ = "multiple component transforms (JPEG 2000 Part 2, Annex J)",
  j2fPart2AnnexK = "non-linear point transforms (JPEG 2000 Part 2, Annex K)", j2fPart2AnnexL = "regions of interest by scaling (JPEG 2000 Part 2, Annex L)",
  j2fPart2AnnexP = "block coder extensions (JPEG 2000 Part 2, Annex P)",
  j2fMotionJpeg2000 = "Motion JPEG 2000 (Part 3)",
  j2fJpip = "the JPEG 2000 Interactive Protocol (JPIP, Part 9)",
  j2fPart10 = "volumetric JPEG 2000 (Part 10)"
```

Feature named when a decoder cannot handle it.

### `J2kRect`

```nim fragment
J2kRect = object
  x*, y*, width*, height*: int64
```

Half-open rectangle expressed as a top-left position and size.

### `DefaultMaxWidth`

```nim fragment
DefaultMaxWidth = 4294967295'i64
```

Limit used when maxWidth is zero: 2^32 - 1 points on the reference grid.

### `DefaultMaxHeight`

```nim fragment
DefaultMaxHeight = 4294967295'i64
```

Limit used when maxHeight is zero: 2^32 - 1 points on the reference grid.

### `DefaultMaxSamples`

```nim fragment
DefaultMaxSamples = 67108864'i64
```

Limit used when maxSamples is zero: 2^26 output samples.

### `DefaultMaxBytes`

```nim fragment
DefaultMaxBytes = 536870912'i64
```

Limit used when maxBytes is zero: 512 MiB of live workspace.

### `DefaultMaxWork`

```nim fragment
DefaultMaxWork = 4294967296'i64
```

Limit used when maxWork is zero: 2^32 decoding work units.

### `J2kOptions`

```nim fragment
J2kOptions = object
  reduce*: int ## Highest resolution levels to skip. Each step halves width and height.
               ## The bound is mainLevels unless a tile or component has fewer.
               ## Zero keeps the full resolution. A negative value, or one above the bound, is an
               ## invalid request.
  region*: J2kRect ## Full-resolution rectangle relative to the image origin. All zero selects
                   ## the whole picture. One that reaches past the right or lower edge is clipped to the
                   ## image. A negative position, one outside the image, and a width or height that is
                   ## negative or alone zero are an invalid request. With a reduction, a region narrower or
                   ## lower than 2^reduce can hold no sample: the status is j2Ok and the output empty.
  stop*: proc (): bool {.gcsafe, raises: [].} ## Optional callback; nil asks nothing. A decode calls it on the calling thread, at least
                                              ## before each code-block and before the pixels are written. Once it returns true the
                                              ## decode ends with `j2Stopped`, decodes no more and does not call it again. It is not
                                              ## called after the pixels are written, so a whole picture is never `j2Stopped`. A peek
                                              ## never calls it.
                                              ## 
                                              ## It is not called while the headers and the packets are read, before the first
                                              ## code-block. That took about 10 ms for pictures of 2048 by 2048 in code-blocks of 64 by
                                              ## 64. It takes about half a second for each million code-blocks, and 0.2 seconds for the
                                              ## most components a file can have. `maxWork` bounds it.
  maxWidth*: int64 ## Maximum source width on the reference grid. Zero means DefaultMaxWidth.
                   ## A negative value is an invalid request. Judged from the headers: a picture past it is
                   ## refused before `dst` is touched.
  maxHeight*: int64 ## Maximum source height on the reference grid. Zero means DefaultMaxHeight.
                    ## A negative value is an invalid request. Judged as maxWidth is.
  maxSamples*: int64 ## Maximum output samples across all channels. Zero means DefaultMaxSamples.
                     ## A negative value is an invalid request. Judged as maxWidth is.
  maxBytes*: int64 ## Maximum live workspace bytes. Zero means DefaultMaxBytes.
                   ## A negative value is an invalid request. A large picture takes 16 to 19 bytes for each
                   ## output sample today (8 without a wavelet level), and up to 28 with the smallest
                   ## code-blocks. At 19 the default ends at 28 million samples, before DefaultMaxSamples.
                   ## A decode can reach the limit after a peek did not: the lists that grow with the packets
                   ## are in no header. `written` is then 0.
  maxWork*: int64 ## Maximum decoding work units. Zero means DefaultMaxWork.
                  ## A negative value is an invalid request. A decode can reach it half way: `written` is
                  ## then 0.
```

Selects the region, resolution, and resource limits for an operation.

### `J2kWrapper`

```nim fragment
J2kWrapper = enum
  j2wUnknown,               ## Not read yet, or a brand other than those below.
  j2wCodestream,            ## No wrapper.
  j2wJp2,                   ## 'jp2 ' is the brand or in the compatibility list.
  j2wJpx                     ## 'jpx ' is, and 'jp2 ' is not.
```

Container identified in the input.

### `J2kColourKind`

```nim fragment
J2kColourKind = enum
  j2cUnknown,               ## A number that T.800 does not define: see enumCs.
  j2cSrgb,                  ## sRGB, EnumCS 16.
  j2cGrey,                  ## Greyscale with the tone curve of sRGB, EnumCS 17.
  j2cSycc,                  ## sYCC, EnumCS 18: luminance and two colour differences from sRGB.
  j2cIcc                     ## What iccProfile points to.
```

Colour space identified from the file's declaration.

### `J2kSpan`

```nim fragment
J2kSpan = object
  offset*, len*: int64
```

A run of bytes in the caller's input, told by its place.

### `J2kColourSpace`

```nim fragment
J2kColourSpace = object
  kind*: J2kColourKind       ## Which colour space, or that a profile tells it.
  enumCs*: uint32 ## Original EnumCS for an enumerated specification, including unknown codes.
                  ## Zero for an ICC specification.
  precedence*: int8 ## Zero: T.800 I.5.3.3 has a reader of JP2 ignore what the file says, and what a JPX
                    ## file says is not told.
  approximation*: uint8      ## Zero, as precedence is.
  iccProfile*: J2kSpan ## Where the embedded profile stands in the bytes given to the call: `offset` from their
                       ## first byte and `len` bytes, always wholly inside them. Nothing is copied or checked as
                       ## a profile: cut it out of the same bytes. Zero length for another kind.
```

One declared colour specification (T.800 I.5.3.3).

### `J2kComponent`

```nim fragment
J2kComponent = object
  depth*: int64              ## Bits per sample, including its sign bit if signed.
  signed*: bool              ## Whether samples can be negative.
  xSpacing*, ySpacing*: int64 ## Sample separation in reference-grid units.
```

Sample format and spacing of one codestream component (T.800 A.5.1).

### `J2kChannelKind`

```nim fragment
J2kChannelKind = enum
  j2chUnspecified,          ## The file does not say, or gives a type that T.800 reserves.
  j2chColour,               ## The colour that the association names.
  j2chOpacity,              ## Opacity, for colours stored as they are.
  j2chPremultipliedOpacity   ## Opacity that the colours are already multiplied by.
```

Interpretation of the samples in a channel (T.800 I.5.3.6).

### `J2kChannel`

```nim fragment
J2kChannel = object
  index*: int64              ## Zero-based channel index. Several definitions may refer to one channel.
  kind*: J2kChannelKind      ## What the samples mean.
  association*: uint16       ## Colour index, with 0 for the whole image and 65535 for no association.
```

One definition of a channel after any component mapping (T.800 I.5.3.6).

### `J2kOutputChannel`

```nim fragment
J2kOutputChannel = object
  offset*: int64             ## Byte offset of this channel within one pixel.
  depth*: int64              ## Bits in the sample, including the sign bit when signed.
  signed*: bool              ## True when the sample is two's complement; otherwise it is zero-extended.
  bytes*: int64 ## Stored width of one sample: 1, 2, 4 or 8. Samples of 2, 4 or 8 bytes
                ## are little-endian.
```

One channel of the interleaved output.

### `J2kInfo`

```nim fragment
J2kInfo = object
  image*: J2kRect ## Source origin and size. The reference grid is the full-resolution plane
                  ## the image and its tiles are placed on; positions increase to the right
                  ## and down (T.800 B.2). When only the wrapper could be read, the size it gives, at
                  ## origin 0 and unchecked; else the codestream's, whatever the wrapper says.
  firstTile*: J2kRect        ## Tile-grid origin and nominal tile size on the reference grid.
  tilesAcross*, tilesDown*: int64 ## Tile counts along the two axes.
  components*: seq[J2kComponent] ## In codestream order. Empty when the codestream's own header was not read.
  mainLevels*: int64 ## Decomposition levels from the main COD default (T.800 A.6.1).
                     ## The bound on reduce, unless a tile or component has fewer.
  mainLayers*: int64         ## Quality layers from the main COD default (T.800 A.6.1).
  wrapper*: J2kWrapper       ## What stands around the codestream.
  colourSpaces*: seq[J2kColourSpace] ## The one colour that a JP2 reader goes by: the first that T.800 defines, or else the
                                     ## first number. In a JPX file any ICC profile counts as defined. Empty for a bare
                                     ## codestream and for a file that names none.
  channels*: seq[J2kChannel] ## Never empty once the main header and the channel boxes were read. With no
                             ## channel definition box in a JP2, one entry per channel: colour 1, 2, 3 in order
                             ## (T.800 I.5.3.6), as many as the colour space has where that is known, and
                             ## j2chUnspecified with association 65535 past them.
                             ## For a bare codestream, one entry per channel, of kind j2chUnspecified.
  output*: J2kRect ## Output rectangle of the request. Its position is absolute on the reduced reference grid,
                   ## not relative to the image origin. All zero for a request that is not valid. When the
                   ## picture is refused, a reduction is judged by mainLevels alone.
  outputChannels*: seq[J2kOutputChannel] ## One record per output channel, in output order, with the depth and sign of the component
                                         ## or palette column it comes from. Told also for a picture that is refused.
  pixelStride*: int64        ## Bytes per interleaved pixel. Rows are tightly packed.
  incomplete*: bool          ## The codestream legally omits some encoded image contributions.
```

Describes the source and the requested interleaved output.

### `J2kResult`

```nim fragment
J2kResult = object
  status*: J2kStatus ## A peek reports the same header-derived status as a decode, including feature refusals
                     ## and the memory that the headers let one count. What only the packets tell is in no
                     ## peek: damage inside them, the work they take, and the memory for the lists of their
                     ## pieces and for a block whose bytes come in several. So a decode can still end in
                     ## j2LimitReached, j2BadPacket, j2CutData or j2DamagedData after a peek with j2Ok.
  info*: J2kInfo             ## Filled as far as the headers were read, including on refusal.
  written*: int ## Bytes of `dst` that the call set: 0, and `dst` is as it was, or the whole output
                ## (`outputSize`), and none of those bytes is older than the call. No status changes that.
                ## A picture that is cut or damaged is written with what its bytes gave. When only the
                ## header of its tile was there, that is one flat tone, with j2CutData.
                ## Always 0 for a peek, for a refusal, for a stop and for a limit, and when the header of
                ## the tile could not be read. Bytes of `dst` past the output never change.
  feature*: J2kFeature       ## The reason for a j2UnsupportedFeature status. j2fUnspecified adds no name of its own.
  marker*: uint16            ## Codestream marker code at the failure, or zero when unavailable.
  box*: uint32               ## Meant for the JP2 box type code at the failure. No call fills it yet: always zero.
```

Reports the outcome and the image information obtained.

### `ok`

```nim fragment
func ok(r: J2kResult): bool
```

Returns true when the operation succeeded.

Raises nothing.

### `describe`

```nim fragment
func describe(status: J2kStatus): string
```

Returns a sentence suitable for showing to the caller.

Raises nothing.

### `describe`

```nim fragment
func describe(r: J2kResult): string
```

Returns a sentence about the outcome. An unsupported result names its feature, except j2fUnspecified, which reads like describe(status).

Raises nothing.
