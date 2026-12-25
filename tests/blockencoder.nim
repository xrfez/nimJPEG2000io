## Codes the passes of a code-block (T.800 Annex D run forwards), coefficient by coefficient and
## without packed flags, for the tests that decode them again.

import std/sequtils
import nimJPEG2000io/[coding, tables]
import ./[mqencoder, rawencoder]

const SoundSymbol* = 0b1010 ## The segmentation symbol of T.800 D.5.

type
  PlaneSet* = set[range[0 .. 291]]
    ## The bit-planes in which a magnitude has a one, 0 the lowest. With a region of interest
    ## there are up to 37 + 255.

  Source* = object ## A block to encode: signed coefficients, row by row.
    width*, height*: int
    band*: SubBand
    values*: seq[int64]
    planeSets*: seq[PlaneSet]
      ## When not empty, the magnitudes, which an int64 cannot hold. `values` then gives the
      ## signs alone.

  Encoded* = object
    segments*: seq[seq[byte]]
      ## Each codeword segment the style makes (T.800 Tables D.8, D.9).
    known*: seq[seq[uint16]]
      ## For each pass count from zero, how many of the coded planes each coefficient has.

  WrongSymbol* = object
    ## A bit-plane, counted from 1 at the top, that gets `symbol` for its segmentation symbol.
    ## No plane does by default.
    plane*, symbol*: int

  Pass = enum
    significancePass
    refinementPass
    cleanupPass

  BlockEncoder = object
    ## One flag a coefficient. A decoder's packed flags must agree with it.
    source: Source
    style: Style
    wrong: WrongSymbol
    mq: Encoder
    raw: RawEncoder
    isRaw: bool ## The pass at hand writes plain bits.
    isOpen: bool ## A segment has been started and not ended.
    significant, visited, refined: seq[bool]
    known: seq[uint16]

func side(enc: BlockEncoder, x, y: int): int =
  ## 1 or -1 for a significant coefficient by its sign, 0 for another or outside the block.
  if x in 0 ..< enc.source.width and y in 0 ..< enc.source.height:
    let i = y * enc.source.width + x
    if enc.significant[i]:
      result = if enc.source.values[i] < 0: -1 else: 1

func sideBelow(enc: BlockEncoder, x, y: int): int =
  ## `side` of the row below `y`, as a coefficient of row `y` takes it: a vertically causal
  ## context counts nothing from the next stripe (T.800 D.7).
  if flagCausal in enc.style.coding.blockFlags and y mod 4 == 3:
    0
  else:
    enc.side(x, y + 1)

func neighbours(enc: BlockEncoder, x, y: int): Neighbours =
  Neighbours(
    horizontal: abs(enc.side(x - 1, y)) + abs(enc.side(x + 1, y)),
    vertical: abs(enc.side(x, y - 1)) + abs(enc.sideBelow(x, y)),
    diagonal:
      abs(enc.side(x - 1, y - 1)) + abs(enc.side(x + 1, y - 1)) +
      abs(enc.sideBelow(x - 1, y)) + abs(enc.sideBelow(x + 1, y)),
  )

func label(enc: BlockEncoder, x, y: int): int =
  enc.neighbours(x, y).context(enc.source.band)

func bitAt(enc: BlockEncoder, i, plane: int): bool =
  if enc.source.planeSets.len > 0:
    plane in enc.source.planeSets[i]
  else:
    ((abs(enc.source.values[i]) shr plane) and 1) == 1

proc code(enc: var BlockEncoder, context: int, bit: bool) =
  if enc.isRaw:
    enc.raw.put(bit)
  else:
    enc.mq.encode(context, bit)

proc codeSign(enc: var BlockEncoder, x, y: int) =
  let
    i = y * enc.source.width + x
    c = signContext(
      signContribution(enc.side(x - 1, y), enc.side(x + 1, y)),
      signContribution(enc.side(x, y - 1), enc.sideBelow(x, y)),
    )
  # A raw sign is the bit itself (T.800 D-2).
  enc.code(c.label, (enc.source.values[i] < 0) xor (c.flip and not enc.isRaw))
  enc.significant[i] = true

proc codeSignificance(enc: var BlockEncoder, x, y, plane: int) =
  let
    i = y * enc.source.width + x
    bit = enc.bitAt(i, plane)
  enc.code(enc.label(x, y), bit)
  if bit:
    enc.codeSign(x, y)
  inc enc.known[i]

iterator scan(source: Source): tuple[x, y: int] =
  for top in countup(0, source.height - 1, 4):
    for x in 0 ..< source.width:
      for y in top ..< min(top + 4, source.height):
        yield (x, y)

proc propagate(enc: var BlockEncoder, plane: int) =
  for (x, y) in enc.source.scan:
    let i = y * enc.source.width + x
    if not enc.significant[i] and enc.label(x, y) != 0:
      enc.codeSignificance(x, y, plane)
      enc.visited[i] = true

proc refine(enc: var BlockEncoder, plane: int) =
  for (x, y) in enc.source.scan:
    let i = y * enc.source.width + x
    if enc.significant[i] and not enc.visited[i]:
      let context =
        refinementContext(not enc.refined[i], enc.neighbours(x, y) != Neighbours())
      enc.code(context, enc.bitAt(i, plane))
      enc.refined[i] = true
      inc enc.known[i]

func startsRun(enc: BlockEncoder, x, y: int): bool =
  result = y mod 4 == 0 and y + 4 <= enc.source.height
  if result:
    for row in y ..< y + 4:
      let i = row * enc.source.width + x
      if enc.significant[i] or enc.visited[i] or enc.label(x, row) != 0:
        return false

proc cleanUp(enc: var BlockEncoder, plane: int) =
  var done = 0 # Rows of the column that a run has settled.
  for (x, y) in enc.source.scan:
    let i = y * enc.source.width + x
    if y mod 4 == 0:
      done = 0
    if enc.startsRun(x, y):
      while done < 4 and not enc.bitAt(i + done * enc.source.width, plane):
        inc done
      enc.mq.encode(RunLengthContext, done < 4)
      for row in 0 ..< min(done + 1, 4):
        inc enc.known[i + row * enc.source.width]
      if done < 4:
        enc.mq.encode(UniformContext, (done and 2) != 0)
        enc.mq.encode(UniformContext, (done and 1) != 0)
        enc.codeSign(x, y + done)
        inc done
    if y mod 4 >= done:
      if not enc.significant[i] and not enc.visited[i]:
        enc.codeSignificance(x, y, plane)
    enc.visited[i] = false

proc putSymbol(enc: var BlockEncoder, symbol: int) =
  ## Ends a cleanup pass with four bits in the uniform context (T.800 D.5).
  for shift in countdown(3, 0):
    enc.mq.encode(UniformContext, ((symbol shr shift) and 1) == 1)

proc endSegment(enc: var BlockEncoder, encoded: var Encoded) =
  if enc.isRaw:
    encoded.segments.add enc.raw.finish(flagPredictable in enc.style.coding.blockFlags)
  else:
    encoded.segments.add enc.mq.finish()
  enc.isOpen = false

proc codePass(enc: var BlockEncoder, kind: Pass, number, plane: int, to: var Encoded) =
  ## Codes one pass in bit-plane `number`, counted from 1 at the top as in T.800 Table D.9, and
  ## ends its segment where the tables do.
  let flags = enc.style.coding.blockFlags
  enc.isRaw = flagBypass in flags and number >= 5 and kind != cleanupPass
  if not enc.isOpen:
    if not enc.isRaw:
      enc.mq.start() # The contexts stay as they are.
    enc.isOpen = true
  case kind
  of significancePass:
    enc.propagate(plane)
  of refinementPass:
    enc.refine(plane)
  of cleanupPass:
    enc.cleanUp(plane)
    if flagSegmentation in flags:
      enc.putSymbol(if number == enc.wrong.plane: enc.wrong.symbol else: SoundSymbol)
  to.known.add enc.known
  let ends =
    case kind
    of significancePass:
      false
    of refinementPass:
      number >= 5
    of cleanupPass:
      number >= 4
  if flagTerminateAll in flags or (flagBypass in flags and ends):
    enc.endSegment(to)
  if flagReset in flags:
    enc.mq.resetContexts() # T.800 C.3.6 and Table A.19.

func bytes*(encoded: Encoded): seq[byte] =
  encoded.segments.concat

proc encode*(
    source: Source, planes: int, style = Style(), wrong = WrongSymbol()
): Encoded =
  ## Codes the lowest `planes` planes, all passes of them.
  let area = source.width * source.height
  var enc = BlockEncoder(
    source: source,
    style: style,
    wrong: wrong,
    significant: newSeq[bool](area),
    visited: newSeq[bool](area),
    refined: newSeq[bool](area),
    known: newSeq[uint16](area),
  )
  enc.mq.resetContexts()
  result.known.add enc.known
  for number in 1 .. planes:
    for kind in Pass:
      if number > 1 or kind == cleanupPass:
        enc.codePass(kind, number, planes - number, result)
  if enc.isOpen:
    enc.endSegment(result)
