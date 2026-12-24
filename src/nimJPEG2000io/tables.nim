## Probability states and coefficient contexts for the JPEG 2000 entropy decoder.

type
  MqState* = object
    ## Probability and transitions for one arithmetic coder state from T.800 Table C.2.
    qe*: uint16 ## Qe interval value for the less probable symbol.
    nextMps*, nextLps*: uint8
      ## Next state when a more probable symbol causes renormalization (NMPS),
      ## or after a less probable symbol (NLPS).
    switchMps*: bool ## Invert the more probable symbol after the less probable symbol.

  SubBand* {.pure.} = enum
    ## Sub-band orientation for significance coding:
    ## first letter horizontal, second vertical; HL is horizontally high-pass.
    LL
    HL
    LH
    HH

  Neighbours* = object
    ## Counts of significant neighbours on each axis and the diagonals.
    horizontal*, vertical*: range[0 .. 2]
    diagonal*: range[0 .. 4]

  SignContribution* = range[-1 .. 1] ## Negative, zero, or positive sign contribution.

  SignContext* = object ## Sign prediction from T.800 Table D.3.
    label*: int ## Arithmetic coder context label.
    flip*: bool ## XOR with the decoded bit to recover the sign bit.

func mqState(qe: uint16, nextMps, nextLps: uint8, switchMps = false): MqState =
  MqState(qe: qe, nextMps: nextMps, nextLps: nextLps, switchMps: switchMps)

const
  MqStates* = ## T.800 Table C.2, indexed by the current probability state (0–46).
    [
      mqState(0x5601, 1, 1, true),
      mqState(0x3401, 2, 6),
      mqState(0x1801, 3, 9),
      mqState(0x0AC1, 4, 12),
      mqState(0x0521, 5, 29),
      mqState(0x0221, 38, 33),
      mqState(0x5601, 7, 6, true),
      mqState(0x5401, 8, 14),
      mqState(0x4801, 9, 14),
      mqState(0x3801, 10, 14),
      mqState(0x3001, 11, 17),
      mqState(0x2401, 12, 18),
      mqState(0x1C01, 13, 20),
      mqState(0x1601, 29, 21),
      mqState(0x5601, 15, 14, true),
      mqState(0x5401, 16, 14),
      mqState(0x5101, 17, 15),
      mqState(0x4801, 18, 16),
      mqState(0x3801, 19, 17),
      mqState(0x3401, 20, 18),
      mqState(0x3001, 21, 19),
      mqState(0x2801, 22, 19),
      mqState(0x2401, 23, 20),
      mqState(0x2201, 24, 21),
      mqState(0x1C01, 25, 22),
      mqState(0x1801, 26, 23),
      mqState(0x1601, 27, 24),
      mqState(0x1401, 28, 25),
      mqState(0x1201, 29, 26),
      mqState(0x1101, 30, 27),
      mqState(0x0AC1, 31, 28),
      mqState(0x09C1, 32, 29),
      mqState(0x08A1, 33, 30),
      mqState(0x0521, 34, 31),
      mqState(0x0441, 35, 32),
      mqState(0x02A1, 36, 33),
      mqState(0x0221, 37, 34),
      mqState(0x0141, 38, 35),
      mqState(0x0111, 39, 36),
      mqState(0x0085, 40, 37),
      mqState(0x0049, 41, 38),
      mqState(0x0025, 42, 39),
      mqState(0x0015, 43, 40),
      mqState(0x0009, 44, 41),
      mqState(0x0005, 45, 42),
      mqState(0x0001, 45, 43),
      mqState(0x5601, 46, 46),
    ]

  ZeroCodingContext* = 0
    ## Significance context for all zero neighbours (T.800 Table D.1).
  RunLengthContext* = 17 ## Cleanup run-length context (T.800 D.3.4).
  UniformContext* = 18 ## Uniform context for the cleanup run position (T.800 D.3.4).

  InitialMqStates* = ## T.800 Table D.7 probability states, indexed by context label (0–18).
    ## The initial more probable symbol is zero for every context.
    block:
      var states: array[19, uint8]
      states[ZeroCodingContext] = 4
      states[RunLengthContext] = 3
      states[UniformContext] = 46
      states

  # T.800 Table D.1 for LL/LH, indexed by horizontal, vertical, then diagonal count.
  LhContexts = [
    [[0'u8, 1, 2, 2, 2], [3'u8, 3, 3, 3, 3], [4'u8, 4, 4, 4, 4]],
    [[5'u8, 6, 6, 6, 6], [7'u8, 7, 7, 7, 7], [7'u8, 7, 7, 7, 7]],
    [[8'u8, 8, 8, 8, 8], [8'u8, 8, 8, 8, 8], [8'u8, 8, 8, 8, 8]],
  ]

  # T.800 Table D.1 for HH, indexed by diagonal count then total axial count.
  HhContexts = [
    [0'u8, 1, 2, 2, 2],
    [3'u8, 4, 5, 5, 5],
    [6'u8, 7, 7, 7, 7],
    [8'u8, 8, 8, 8, 8],
    [8'u8, 8, 8, 8, 8],
  ]

  SignificanceContexts = block:
    var contexts: array[SubBand, typeof(LhContexts)]
    contexts[LL] = LhContexts
    contexts[LH] = LhContexts
    for h in 0 .. 2:
      for v in 0 .. 2:
        contexts[HL][h][v] = LhContexts[v][h]
        for d in 0 .. 4:
          contexts[HH][h][v][d] = HhContexts[d][h + v]
    contexts

  # T.800 Table D.2, with both neighbour signs ordered negative, zero, positive.
  SignContributions: array[SignContribution, array[SignContribution, SignContribution]] = [
    [SignContribution(-1), -1, 0],
    [SignContribution(-1), 0, 1],
    [SignContribution(0), 1, 1],
  ]

  # T.800 Table D.3, with horizontal and vertical contributions ordered negative to positive.
  SignContexts: array[SignContribution, array[SignContribution, SignContext]] = [
    [
      SignContext(label: 13, flip: true),
      SignContext(label: 12, flip: true),
      SignContext(label: 11, flip: true),
    ],
    [SignContext(label: 10, flip: true), SignContext(label: 9), SignContext(label: 10)],
    [SignContext(label: 11), SignContext(label: 12), SignContext(label: 13)],
  ]

  RefinementContexts: array[bool, array[bool, int]] = [[16, 16], [14, 15]]

func context*(n: Neighbours, band: SubBand): int {.inline, raises: [].} =
  ## Returns the significance context from T.800 Table D.1. The index is the
  ## sub-band, horizontal count, vertical count, then diagonal count. The counts
  ## must be within their ranges, because -d:danger does not check them.
  int(SignificanceContexts[band][n.horizontal][n.vertical][n.diagonal])

func signContribution*(
    a, b: SignContribution
): SignContribution {.inline, raises: [].} =
  ## Combines two neighbours along one axis (T.800 Table D.2). Index by their
  ## signs, using −1 for negative, 0 for insignificant, and 1 for positive.
  ## The signs must be within their ranges, because -d:danger does not check them.
  SignContributions[a][b]

func signContext*(
    horizontal, vertical: SignContribution
): SignContext {.inline, raises: [].} =
  ## Returns the sign context and XOR bit from T.800 Table D.3, indexed by
  ## horizontal contribution then vertical contribution, each from −1 to 1.
  ## The contributions must be within their ranges, because -d:danger does not check them.
  SignContexts[horizontal][vertical]

func refinementContext*(
    first, hasSignificantNeighbour: bool
): int {.inline, raises: [].} =
  ## Returns the magnitude refinement context from T.800 Table D.4. The index
  ## is whether this is the first refinement bit, then whether any neighbour is significant.
  RefinementContexts[first][hasSignificantNeighbour]
