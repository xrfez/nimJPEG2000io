## Checks the RPCL, PCRL and CPRL merges against the point-by-point walks of T.800 B.12.1.3–5.
## The walk failed to start before RPCL was supported. The comparison failed with the first
## clipped row skipped, the axes exchanged, coincident heads merged, missing or empty grids
## seeded, and the precinct-end or row-end checks removed.
## The setup and retry checks failed with the grid, seed, packet or advance charges reduced,
## the shape or sum check removed, or offsets kept for a single layer. The stop checks failed
## with either setup question skipped or the reader's callback omitted.
## PCRL failed with its walk or next step disabled, either pair of comparison keys exchanged
## (x with y, component with resolution), or a count order accepted by `startPositions`.
## CPRL failed with its order refused, with positions compared before components, or with
## the next step using the count walk. The bounds failed with the first layer taken for zero, and
## without the look whether there is a layer to give. Its stop check failed when it was given no callback.

import std/[assertions, random]
import
  nimJPEG2000io/
    [budget, coding, grid, layout, order, packets, packetwalk, positionorder, types]

type
  Sampling = object
    dx, dy: int64
    levels: int
    precincts: array[33, Precinct]

  Raster = object
    stepX, stepY, count, k: int64
    firstX, firstY: bool

func ceilDiv(n, d: int64): int64 =
  (n + d - 1) div d

proc component(
    tile: Rect, sampling: Sampling, layers: uint16, reduce: int, order = progRpcl
): TileComponent =
  let
    canvas = Canvas(
      image: tile,
      tileX: tile.x0,
      tileY: tile.y0,
      tileWidth: tile.x1 - tile.x0,
      tileHeight: tile.y1 - tile.y0,
      components: @[Component(dx: sampling.dx, dy: sampling.dy, precision: 8)],
    )
    coding = CodingParams(
      levels: sampling.levels,
      wavelet: wave53,
      blockWidth: 2,
      blockHeight: 2,
      precincts: sampling.precincts,
    )
    styles = CodingSet(
      main: CodingHeader(
        hasCod: true,
        cod:
          Cod(coding: coding, packets: PacketStyle(progression: order, layers: layers)),
        hasQuant: true,
        quant: Quantisation(kind: quantNone, count: 1 + 3 * sampling.levels),
      )
    )
  var
    budget: Budget
    feature: J2kFeature
    questions: Questions
  doAssert initBudget(0, high(int64), 0, budget) == j2Ok
  doAssert Plan(pixelSpacing: 1, reduce: reduce).tileComponent(
    canvas, styles, 0, 0, budget, result, feature
  ) == j2Ok

func raster(tile: Rect, s: Sampling, r: int): Raster =
  if r <= s.levels:
    let
      ux = s.dx * (1'i64 shl (s.levels - r))
      uy = s.dy * (1'i64 shl (s.levels - r))
      qx = 1'i64 shl s.precincts[r].x
      qy = 1'i64 shl s.precincts[r].y
      x0 = ceilDiv(tile.x0, ux)
      y0 = ceilDiv(tile.y0, uy)
      x1 = ceilDiv(tile.x1, ux)
      y1 = ceilDiv(tile.y1, uy)
    if x0 < x1 and y0 < y1:
      result = Raster(
        stepX: ux * qx,
        stepY: uy * qy,
        count: (ceilDiv(x1, qx) - x0 div qx) * (ceilDiv(y1, qy) - y0 div qy),
        firstX: x0 mod qx != 0,
        firstY: y0 mod qy != 0,
      )

proc checkPoints(
    tile: Rect,
    layers: uint16,
    trial: int,
    order: ProgressionOrder,
    components, highest: int,
    rasters: var array[33, array[4, Raster]],
    walk: var Walk,
    budget: var Budget,
    questions: var Questions,
) =
  var
    got: PacketKey
    done: bool
  template atPoint(r, y, x, c: int64) =
    template p(): untyped =
      rasters[r][c]

    if p.k < p.count and (y mod p.stepY == 0 or (y == tile.y0 and p.firstY)) and
        (x mod p.stepX == 0 or (x == tile.x0 and p.firstX)):
      for l in 0'i64 ..< int64(layers):
        let expected = PacketKey(layer: l, resolution: r, component: c, precinct: p.k)
        doAssert walk.next(budget, questions, got, done) == j2Ok
        doAssert not done and got == expected,
          $order & " trial " & $trial & " at " & $(x, y) & ": " & $got & " expected " &
            $expected
      inc p.k

  if order == progRpcl:
    for r in 0 .. highest:
      for y in tile.y0 ..< tile.y1:
        for x in tile.x0 ..< tile.x1:
          for c in 0 ..< components:
            atPoint(r, y, x, c)
  elif order == progCprl:
    for c in 0 ..< components:
      for y in tile.y0 ..< tile.y1:
        for x in tile.x0 ..< tile.x1:
          for r in 0 .. highest:
            atPoint(r, y, x, c)
  else:
    for y in tile.y0 ..< tile.y1:
      for x in tile.x0 ..< tile.x1:
        for c in 0 ..< components:
          for r in 0 .. highest:
            atPoint(r, y, x, c)
  for row in rasters:
    for p in row:
      doAssert p.k == p.count
  doAssert walk.next(budget, questions, got, done) == j2Ok and done,
    "extra packet in trial " & $trial

proc check(
    tile: Rect,
    samplings: openArray[Sampling],
    layers: uint16,
    reduce, trial: int,
    order: ProgressionOrder,
) =
  var
    components: seq[TileComponent]
    highest = 0
    precincts = 0'i64
    walk: Walk
    budget: Budget
    questions: Questions
    rasters: array[33, array[4, Raster]]
  for sampling in samplings:
    components.add component(tile, sampling, layers, reduce, order)
    highest = max(highest, sampling.levels - (if order == progRpcl: reduce else: 0))
  doAssert initBudget(0, high(int64), 0, budget) == j2Ok
  doAssert startWalk(components, [], budget, questions, walk) == j2Ok,
    "start " & $order & " walk"
  if layers == 1:
    doAssert walk.starts.len == 0, "one layer uses one state at a time"
  else:
    doAssert walk.starts.len == (highest + 1) * samplings.len, $order & " table rows"
  for r in 0 .. highest:
    for c, s in samplings:
      rasters[r][c] = raster(tile, s, r)
      if layers > 1:
        doAssert walk.starts[r * samplings.len + c] == precincts,
          $order & " precinct state offset"
        precincts += rasters[r][c].count
  checkPoints(
    tile, layers, trial, order, samplings.len, highest, rasters, walk, budget, questions
  )

block coincidentResolutions:
  var s = Sampling(dx: 1, dy: 1, levels: 1)
  s.precincts[1] = Precinct(x: 1, y: 1)
  check(Rect(x1: 1, y1: 1), [s, s], 1, 0, -3, progPcrl)

block clippedAndCoincident:
  var clipped = Sampling(dx: 3, dy: 3)
  clipped.precincts[0] = Precinct(x: 1, y: 1)
  var other = Sampling(dx: 2, dy: 1)
  other.precincts[0] = Precinct(x: 1, y: 2)
  for order in [progRpcl, progPcrl, progCprl]:
    check(
      Rect(x0: 5, y0: 7, x1: 18, y1: 18), [clipped, other, clipped], 2, 0, -1, order
    )

block withoutCoefficients:
  var s = Sampling(dx: 1, dy: 1, levels: 1)
  s.precincts[1] = Precinct(x: 1, y: 1)
  check(Rect(x1: 1, y1: 1), [s], 1, 0, -2, progRpcl)

block randomTiles:
  var rng = initRand(2_000_123)
  for trial in 0 ..< 20_000:
    let
      x = int64(rng.rand(40))
      y = int64(rng.rand(40))
      tile = Rect(x0: x, y0: y, x1: x + rng.rand(1 .. 9), y1: y + rng.rand(1 .. 9))
      reduce = rng.rand(2)
      layers = uint16(rng.rand(1 .. 3))
    var samplings: array[4, Sampling]
    let count = rng.rand(1 .. 4)
    for c in 0 ..< count:
      var s = Sampling(
        dx: rng.rand(1 .. 4), dy: rng.rand(1 .. 4), levels: rng.rand(reduce .. 4)
      )
      for r in 0 .. s.levels:
        s.precincts[r] = Precinct(
          x: uint8(rng.rand(int(r > 0) .. 3)), y: uint8(rng.rand(int(r > 0) .. 3))
        )
      samplings[c] = s
    for order in [progRpcl, progPcrl, progCprl]:
      check(tile, samplings.toOpenArray(0, count - 1), layers, reduce, trial, order)

proc workBudget(limit: int64): Budget =
  doAssert initBudget(0, limit, 0, result) == j2Ok

block workCharges:
  let
    one = component(Rect(x1: 1, y1: 1), Sampling(dx: 1, dy: 1), 2, 0)
    sentinel = PacketKey(layer: 9, resolution: 8, component: 7, precinct: 6)
  var
    walk: PositionWalk
    starts = @[99'i64]
    key = sentinel
    done = false
    budget = workBudget(40)
    questions = initQuestions(nil, budget)
  doAssert startPositions(progRpcl, [one], 0, 2, budget, questions, walk, starts) == j2Ok
  doAssert starts == @[0'i64]
  for limit in [31'i64, 39]:
    budget = workBudget(limit)
    doAssert startPositions(progRpcl, [one], 0, 2, budget, questions, walk, starts) ==
      j2LimitReached, "RPCL setup charges for grid collection and seeding"
  budget = workBudget(0)
  doAssert walk.next(budget, key, done) == j2LimitReached and key == sentinel and
    not done, "RPCL does not consume an unpaid packet"
  budget = workBudget(1)
  doAssert walk.next(budget, key, done) == j2Ok and key == PacketKey() and not done
  budget = workBudget(8)
  doAssert walk.next(budget, key, done) == j2LimitReached and key == PacketKey() and
    not done, "RPCL charges for the last layer and the advance together"
  budget = workBudget(9)
  doAssert walk.next(budget, key, done) == j2Ok and key == PacketKey(layer: 1) and
    not done
  doAssert walk.next(budget, key, done) == j2Ok and done

block bounds:
  # Two components of two resolutions, 2 by 1 precincts each at the higher one, three layers.
  var sampling = Sampling(dx: 1, dy: 1, levels: 1)
  sampling.precincts[0] = Precinct(x: 1, y: 1)
  sampling.precincts[1] = Precinct(x: 1, y: 1)
  let one = component(Rect(x1: 4, y1: 2), sampling, 3, 0)
  var
    walk: PositionWalk
    budget = workBudget(high(int64))
    questions = initQuestions(nil, budget)
  doAssert preparePositions([one, one], 1, 3, budget, questions, walk) == j2Ok

  proc keys(
      walk: var PositionWalk,
      order: ProgressionOrder,
      layers, resolutions, components: Extent,
  ): seq[(int, int, int, int)] =
    var
      budget = workBudget(high(int64))
      questions = initQuestions(nil, budget)
      key: PacketKey
      done = false
    let bounds =
      PacketBounds(layers: layers, resolutions: resolutions, components: components)
    doAssert walk.startWithin(order, bounds, budget, questions) == j2Ok
    while not done:
      doAssert walk.next(budget, key, done) == j2Ok
      doAssert result.len < 24 or done, "more packets than the tile has"
      if not done:
        result.add (
          int(key.layer), int(key.resolution), int(key.component), int(key.precinct)
        )

  let all = Extent(past: 99)
  doAssert walk.keys(progCprl, all, all, all).len == 18
  doAssert walk.keys(
    progRpcl, Extent(first: 1, past: 2), all, Extent(first: 1, past: 2)
  ) == @[(1, 0, 1, 0), (1, 1, 1, 0), (1, 1, 1, 1)]
  doAssert walk.keys(
    progPcrl, Extent(first: 1, past: 9), Extent(first: 1, past: 9), all
  ) ==
    @[
      (1, 1, 0, 0),
      (2, 1, 0, 0),
      (1, 1, 1, 0),
      (2, 1, 1, 0),
      (1, 1, 0, 1),
      (2, 1, 0, 1),
      (1, 1, 1, 1),
      (2, 1, 1, 1),
    ]
  doAssert walk.keys(progPcrl, Extent(first: 1, past: 1), all, all).len == 0, "no layer"
  doAssert walk.keys(progPcrl, all, Extent(first: 2, past: 9), all).len == 0
  doAssert walk.keys(progPcrl, all, all, Extent(first: 2, past: 9)).len == 0

block invalidSetup:
  let
    edge = 1'i64 shl 31
    large = component(Rect(x1: edge, y1: edge), Sampling(dx: 1, dy: 1), 2, 0)
  var
    budget = workBudget(high(int64))
    questions = initQuestions(nil, budget)
    walk: PositionWalk
    starts = @[99'i64]
  doAssert startPositions(progLrcp, [large], 0, 2, budget, questions, walk, starts) ==
    j2InvalidRequest, "a count order has no position walk"
  doAssert startPositions(progRpcl, [], 0, 2, budget, questions, walk, starts) ==
    j2InvalidRequest, "RPCL requires at least one component"
  doAssert startPositions(progRpcl, [large], 33, 2, budget, questions, walk, starts) ==
    j2InvalidRequest, "RPCL levels fit the resolution table"
  doAssert startPositions(progRpcl, [large], 0, 0, budget, questions, walk, starts) ==
    j2InvalidRequest, "RPCL requires a layer"
  doAssert startPositions(
    progRpcl, [large, large], 0, 2, budget, questions, walk, starts
  ) == j2LimitReached, "RPCL checks the sum of precinct states"
  doAssert starts == @[99'i64], "failed RPCL setup leaves the offsets alone"

block largestTile:
  const
    Components = 16_384
    Edge = (1'i64 shl 32) - 1
    GridWork = 32'i64 * Components * 33
  var sampling = Sampling(dx: 255, dy: 255, levels: 32)
  for r in 1 .. 32:
    sampling.precincts[r] = Precinct(x: 1, y: 1)
  let large = component(Rect(x1: Edge, y1: Edge), sampling, 1, 0)
  var
    components = newSeqOfCap[TileComponent](Components + 1)
    walk: PositionWalk
    starts: seq[int64]
    budget = workBudget(GridWork + WorkPerQuestion)
    questions = initQuestions(nil, budget)
  for _ in 1 .. Components:
    components.add large
  doAssert positionBytes(Components * 33) == 47_579_136
  doAssert startPositions(progRpcl, components, 32, 1, budget, questions, walk, starts) ==
    j2LimitReached, "RPCL seeding is bounded by work even at 540,672 slots"
  for stopAt in [1, int(GridWork div WorkPerQuestion) + 1]:
    var
      asked = 0
      beforeSeed = false
    let stop: StopAsked = proc(): bool =
      inc asked
      if asked == stopAt:
        var remaining = budget
        beforeSeed = remaining.charge(costWork, 2 * WorkPerQuestion) == j2Ok
        result = true
    budget = workBudget(GridWork + 2 * WorkPerQuestion)
    questions = initQuestions(stop, budget)
    doAssert startPositions(
      progRpcl, components, 32, 1, budget, questions, walk, starts
    ) == j2Stopped, "RPCL asks while collecting grids and seeding"
    doAssert asked == stopAt, "RPCL setup stops at the first true answer"
    doAssert beforeSeed == (stopAt == 1),
      "RPCL asks before seeding and again during seeding"
  components.add large
  doAssert startPositions(progRpcl, components, 32, 1, budget, questions, walk, starts) ==
    j2InvalidRequest, "RPCL component count fits the heap"

proc testStopBeforePackets(order: ProgressionOrder) =
  var sampling = Sampling(dx: 1, dy: 1, levels: 32)
  for r in 1 .. 32:
    sampling.precincts[r] = Precinct(x: 1, y: 1)
  let one = component(Rect(x1: 1, y1: 1), sampling, 1, 0, order)
  var
    components = newSeq[TileComponent](1024)
    budget: Budget
    scratch: PacketScratch
    blocks: TileBlocks
    past: PacketPlace
    feature: J2kFeature
    asked = 0
  for tc in components.mitems:
    tc = one
  doAssert initBudget(high(int64), high(int64), 0, budget) == j2Ok
  let stop: StopAsked = proc(): bool =
    inc asked
    true
  doAssert readPackets([], [], components, stop, budget, scratch, blocks, past, feature) ==
    j2Stopped, "readPackets passes its stop callback to " & $order & " setup"
  doAssert asked == 1 and past.offset == 0 and blocks.list.len == 0

testStopBeforePackets(progRpcl)
testStopBeforePackets(progCprl)
