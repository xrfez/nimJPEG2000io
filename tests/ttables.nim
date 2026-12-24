## Checks the entropy tables against T.800 C.2 and D.1–D.4, D.7.
## With tables.nim absent, the test fails to build at its import.

import std/assertions
import nimJPEG2000io/tables

# Independent transcription of the binary column of T.800 Table C.2.
const BinaryQe = [
  0b0101_0110_0000_0001, 0b0011_0100_0000_0001, 0b0001_1000_0000_0001,
  0b0000_1010_1100_0001, 0b0000_0101_0010_0001, 0b0000_0010_0010_0001,
  0b0101_0110_0000_0001, 0b0101_0100_0000_0001, 0b0100_1000_0000_0001,
  0b0011_1000_0000_0001, 0b0011_0000_0000_0001, 0b0010_0100_0000_0001,
  0b0001_1100_0000_0001, 0b0001_0110_0000_0001, 0b0101_0110_0000_0001,
  0b0101_0100_0000_0001, 0b0101_0001_0000_0001, 0b0100_1000_0000_0001,
  0b0011_1000_0000_0001, 0b0011_0100_0000_0001, 0b0011_0000_0000_0001,
  0b0010_1000_0000_0001, 0b0010_0100_0000_0001, 0b0010_0010_0000_0001,
  0b0001_1100_0000_0001, 0b0001_1000_0000_0001, 0b0001_0110_0000_0001,
  0b0001_0100_0000_0001, 0b0001_0010_0000_0001, 0b0001_0001_0000_0001,
  0b0000_1010_1100_0001, 0b0000_1001_1100_0001, 0b0000_1000_1010_0001,
  0b0000_0101_0010_0001, 0b0000_0100_0100_0001, 0b0000_0010_1010_0001,
  0b0000_0010_0010_0001, 0b0000_0001_0100_0001, 0b0000_0001_0001_0001,
  0b0000_0000_1000_0101, 0b0000_0000_0100_1001, 0b0000_0000_0010_0101,
  0b0000_0000_0001_0101, 0b0000_0000_0000_1001, 0b0000_0000_0000_0101,
  0b0000_0000_0000_0001, 0b0101_0110_0000_0001,
]

func lhRule(h, v, d: int): int =
  if h == 2:
    8
  elif h == 1 and v >= 1:
    7
  elif h == 1 and d >= 1:
    6
  elif h == 1:
    5
  elif v == 2:
    4
  elif v == 1:
    3
  elif d >= 2:
    2
  else:
    d

func hhRule(axial, d: int): int =
  if d >= 3:
    8
  elif d == 2 and axial >= 1:
    7
  elif d == 2:
    6
  elif d == 1 and axial >= 2:
    5
  elif d == 1 and axial == 1:
    4
  elif d == 1:
    3
  elif axial >= 2:
    2
  else:
    axial

proc main*() =
  block arithmeticStates:
    doAssert MqStates.len == BinaryQe.len
    for i, state in MqStates:
      doAssert int(state.qe) == BinaryQe[i], "Qe at state " & $i
      doAssert int(state.nextMps) in 0 .. 46, "NMPS at state " & $i
      doAssert int(state.nextLps) in 0 .. 46, "NLPS at state " & $i
      doAssert state.switchMps == (i in {0, 6, 14}), "SWITCH at state " & $i
    doAssert MqStates[46].nextMps == 46 and MqStates[46].nextLps == 46

  block initialContexts:
    doAssert InitialMqStates.len == 19
    doAssert ZeroCodingContext == 0
    doAssert RunLengthContext == 17
    doAssert UniformContext == 18
    for label, state in InitialMqStates:
      let expected =
        if label == ZeroCodingContext:
          4
        elif label == RunLengthContext:
          3
        elif label == UniformContext:
          46
        else:
          0
      doAssert int(state) == expected, "initial state at context " & $label

  block significance:
    for h in 0 .. 2:
      for v in 0 .. 2:
        for d in 0 .. 4:
          let n = Neighbours(horizontal: h, vertical: v, diagonal: d)
          let where = " at (h, v, d) = " & $(h, v, d)
          doAssert context(n, LL) == lhRule(h, v, d), "LL" & where
          doAssert context(n, LH) == lhRule(h, v, d), "LH" & where
          doAssert context(n, HL) == lhRule(v, h, d), "HL" & where
          doAssert context(n, HH) == hhRule(h + v, d), "HH" & where

  block sign:
    for a in -1 .. 1:
      for b in -1 .. 1:
        doAssert signContribution(a, b) == clamp(a + b, -1, 1),
          "sign contribution at " & $(a, b)
    for h in -1 .. 1:
      for v in -1 .. 1:
        let expectedFlip = h < 0 or (h == 0 and v < 0)
        let expectedLabel =
          if h == 0:
            9 + abs(v)
          else:
            12 + h * v
        let prediction = signContext(h, v)
        let mirror = signContext(-h, -v)
        let where = " at (h, v) = " & $(h, v)
        doAssert prediction.label == expectedLabel, "sign context" & where
        doAssert prediction.flip == expectedFlip, "sign flip" & where
        doAssert mirror.label == prediction.label, "mirrored sign context" & where
        doAssert (mirror.flip != prediction.flip) == (h != 0 or v != 0),
          "mirrored sign flip" & where

  block refinement:
    doAssert refinementContext(first = true, hasSignificantNeighbour = false) == 14
    doAssert refinementContext(first = true, hasSignificantNeighbour = true) == 15
    doAssert refinementContext(first = false, hasSignificantNeighbour = false) == 16
    doAssert refinementContext(first = false, hasSignificantNeighbour = true) == 16

when isMainModule:
  main()
