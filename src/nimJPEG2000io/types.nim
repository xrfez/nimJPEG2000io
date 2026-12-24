## Options, image information, and outcomes for JPEG 2000 operations.

type
  J2kStatus* = enum
    ## Outcome of a JPEG 2000 operation.
    j2Ok
    j2NotJpeg2000
    j2BadBox
    j2BadHeader
    j2BadPacket
    j2CutData
    j2DamagedData
    j2UnsupportedFeature
    j2InvalidRequest
    j2LimitReached
    j2BufferTooSmall
    j2IoFailed
    j2Stopped

  J2kFeature* = enum
    ## Feature named when a decoder cannot handle it.
    j2fUnspecified = "an unspecified JPEG 2000 feature"
    # Image and tile geometry (T.800 A.4.2 and A.5.1).
    j2fMultipleTiles = "images with multiple tiles"
    j2fMultipleTileParts = "tiles split into multiple parts"
    j2fComponentCount = "component counts other than one or three"
    j2fSampleDepth = "sample depths other than eight bits"
    j2fSignedSamples = "signed samples"
    j2fMixedDepths = "mixed component bit depths"
    j2fSubsampling = "subsampled components"
    # Coding style and progression (T.800 A.6.1 and A.6.6).
    j2fTileCod = "tile-specific coding defaults (COD)"
    j2fMultipleLayers = "multiple quality layers"
    j2fRlcp = "RLCP packet order"
    j2fRpcl = "RPCL packet order"
    j2fPcrl = "PCRL packet order"
    j2fCprl = "CPRL packet order"
    j2fPoc = "packet order changes (POC)"
    j2fPrecinctSizes = "explicit precinct sizes"
    j2fBypass = "selective arithmetic coding bypass (BYPASS)"
    j2fReset = "resetting coding contexts after each pass (RESET)"
    j2fTermAll = "termination after every coding pass (TERMALL)"
    j2fVerticallyCausal = "vertically causal coding contexts (VSC)"
    j2fPredictableTermination = "predictable coding termination (PTERM)"
    j2fSegmentationSymbols = "segmentation symbols (SEGSYM)"
    # Functional, pointer, and packet marker segments (T.800 A.6–A.8).
    j2fCoc = "component-specific coding styles (COC)"
    j2fRgn = "regions of interest encoded with Maxshift (RGN)"
    j2fTileQcd = "tile-specific quantization defaults (QCD)"
    j2fDerivedQuantization = "scalar derived quantization"
    j2fQcc = "component-specific quantization (QCC)"
    j2fTlm = "tile-part lengths in the main header (TLM)"
    j2fPlm = "packet lengths in the main header (PLM)"
    j2fPlt = "packet lengths in a tile-part header (PLT)"
    j2fPpm = "packed packet headers in the main header (PPM)"
    j2fPpt = "packed packet headers in a tile-part (PPT)"
    j2fSop = "start-of-packet markers (SOP)"
    j2fEph = "end-of-packet-header markers (EPH)"
    # Colour, channel mapping, and wrappers (T.800 I.5.3 and Annex M).
    j2fPalette = "palette colours (pclr)"
    j2fComponentMapping = "component-to-channel mapping (cmap)"
    j2fChannelDefinition = "explicit channel definitions (cdef)"
    j2fOpacity = "opacity channels"
    j2fPremultipliedOpacity = "premultiplied opacity channels"
    j2fSycc = "the sYCC colour space"
    j2fIccProfile = "embedded ICC colour profiles"
    j2fOtherColourSpace = "the specified colour space"
    j2fBroadcast = "the JPEG 2000 broadcast media format"
    # Extensions and other parts of JPEG 2000.
    j2fHighThroughput = "High-throughput JPEG 2000 (Part 15)"
    j2fJpx = "the JPX file format"
    j2fPart2AnnexA = "JPEG 2000 Part 2 Annex A"
    j2fPart2AnnexB = "JPEG 2000 Part 2 Annex B"
    j2fPart2AnnexC = "JPEG 2000 Part 2 Annex C"
    j2fPart2AnnexD = "JPEG 2000 Part 2 Annex D"
    j2fPart2AnnexE = "JPEG 2000 Part 2 Annex E"
    j2fPart2AnnexF = "JPEG 2000 Part 2 Annex F"
    j2fPart2AnnexG = "JPEG 2000 Part 2 Annex G"
    j2fPart2AnnexH = "JPEG 2000 Part 2 Annex H"
    j2fPart2AnnexI = "JPEG 2000 Part 2 Annex I"
    j2fPart2AnnexJ = "JPEG 2000 Part 2 Annex J"
    j2fPart2AnnexK = "JPEG 2000 Part 2 Annex K"
    j2fPart2AnnexL = "JPEG 2000 Part 2 Annex L"
    j2fPart2AnnexP = "JPEG 2000 Part 2 Annex P"
    j2fMotionJpeg2000 = "Motion JPEG 2000 (Part 3)"
    j2fJpip = "the JPEG 2000 Interactive Protocol (JPIP, Part 9)"
    j2fPart10 = "volumetric JPEG 2000 (Part 10)"

  J2kRect* = object ## Half-open rectangle expressed as a top-left position and size.
    x*, y*, width*, height*: int64

  J2kOptions* = object
    ## Selects the region, resolution, and resource limits for an operation.
    reduce*: int
      ## Number of highest resolution levels to skip. Zero keeps full resolution.
    region*: J2kRect
      ## Full-resolution rectangle relative to the image origin. All zero selects
      ## the whole picture.
    stop*: proc(): bool {.gcsafe, raises: [].} ## Optional callback. Return true to stop.
    maxWidth*: int64 = 4_294_967_295'i64 ## Maximum source width on the reference grid.
    maxHeight*: int64 = 4_294_967_295'i64 ## Maximum source height on the reference grid.
    maxSamples*: int64 = 67_108_864'i64 ## Maximum output samples across all channels.
    maxBytes*: int64 = 536_870_912'i64 ## Maximum live workspace bytes (512 MiB).
    maxWork*: int64 = 4_294_967_296'i64 ## Maximum decoding work units.

  J2kWrapper* = enum
    ## Container identified in the input.
    j2wUnknown
    j2wCodestream
    j2wJp2
    j2wJpx

  J2kColourKind* = enum
    ## Colour space identified from the file's declaration.
    j2cUnknown
    j2cSrgb
    j2cGrey
    j2cSycc
    j2cIcc
    j2cCmyk
    j2cCieJab

  J2kColourSpace* = object ## One declared colour specification (T.800 I.5.3.3).
    kind*: J2kColourKind
    enumCs*: uint32
      ## Original EnumCS for an enumerated specification, including unknown codes.
      ## Zero for an ICC specification.
    iccProfile*: seq[byte] ## The embedded profile bytes when specified.

  J2kComponent* = object
    ## Sample format and spacing of one codestream component (T.800 A.5.1).
    depth*: int64 ## Bits per sample, including its sign bit if signed.
    signed*: bool
    xSpacing*, ySpacing*: int64 ## Sample separation in reference-grid units.

  J2kChannelKind* = enum
    ## Interpretation of the samples in a channel (T.800 I.5.3.6).
    j2chUnspecified
    j2chColour
    j2chOpacity
    j2chPremultipliedOpacity

  J2kChannel* = object
    ## One definition of a channel after any component mapping (T.800 I.5.3.6).
    index*: int64
      ## Zero-based channel index. Several definitions may refer to one channel.
    kind*: J2kChannelKind
    association*: uint16
      ## Colour index, with 0 for the whole image and 65535 for no association.

  J2kInfo* = object ## Describes the source and the requested interleaved output.
    image*: J2kRect
      ## Source origin and dimensions on the full-resolution reference grid.
    firstTile*: J2kRect ## Tile-grid origin and nominal tile size on the reference grid.
    tilesAcross*, tilesDown*: int64 ## Tile counts along the two axes.
    components*: seq[J2kComponent] ## In codestream order.
    mainLevels*: int64 ## Decomposition levels from the main COD default (T.800 A.6.1).
    mainLayers*: int64 ## Quality layers from the main COD default (T.800 A.6.1).
    wrapper*: J2kWrapper
    colourSpaces*: seq[J2kColourSpace]
      ## In declaration order. Empty for a bare codestream.
    channels*: seq[J2kChannel] ## Channel definitions, including opacity associations.
    output*: J2kRect ## Output rectangle on the reduced reference grid.
    channelOffsets*: seq[int64] ## Byte offsets within a pixel, in output channel order.
    pixelStride*: int64 ## Bytes per interleaved pixel. Rows are tightly packed.
    incomplete*: bool ## The codestream legally omits some encoded image contributions.

  J2kResult* = object ## Reports the outcome and the image information obtained.
    status*: J2kStatus
      ## A peek reports the same header-derived status as a decode, including feature refusals.
      ## A successful peek leaves packet data and decode-time limits to be checked during decode.
    info*: J2kInfo ## Filled as far as the headers were read, including on refusal.
    written*: int
      ## Bytes of output produced. A cut or damaged decode keeps the pixels it produced.
      ## Zero for a peek, a refusal, a limit, a stop, or a decode that produced no pixels.
    feature*: J2kFeature ## The reason for a j2UnsupportedFeature status.
    marker*: uint16 ## Codestream marker code at the failure, or zero when unavailable.
    box*: uint32 ## JP2 box type code at the failure, or zero when unavailable.

  Span* = object ## A byte range in the caller's buffer, expressed as offset and length.
    offset*, len*: int64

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
  ## Returns a sentence about the outcome, naming the feature on an unsupported result.
  if r.status == j2UnsupportedFeature:
    result = "This decoder does not support " & $r.feature & "."
  else:
    result = describe(r.status)
