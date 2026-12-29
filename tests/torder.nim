## Checks the packet walks of T.800 B.12.1.1 and B.12.1.2 against nested loops. Without
## order.nim it cannot compile. It was seen to fail with each of these taken out alone: the refusal of
## orders, each check of the table's shape and level count, both work charges, both ends of the
## clipping of bounds, the case of bounds without an entry, the end after a layer without packets
## and its reset, the start and end of the component bounds, the links over empty entries, and
## the refusal of a negative count. With `startCounted` writing its links into the caller's
## own table, the block on that table fails, and with the progression reset in a refusal the
## block on refused starts. It also fails when `next` sets `done` only at the
## end, or writes `key` there.
## The RLCP tests failed with RLCP refused or walked as LRCP, and with the row end, layer
## wrap, empty-row skip or reset, link clipping, and either bound removed. They also failed
## with an empty entry treated as populated, a precinct run stopped at its first packet,
## an iteration continued after finding a packet, and an unpaid step allowed to advance,
## change the outputs, or keep trying.

import std/[assertions, random]
import nimJPEG2000io/[budget, coding, order, types]

const Ample = 1_000_000'i64

proc workBudget(work: int64): Budget =
  doAssert initBudget(0, work, 0, result) == j2Ok

proc openCounts(
    order: ProgressionOrder,
    precincts: sink seq[int64],
    levels: int,
    layers: uint16,
    budget: var Budget,
    progression: var Progression,
    feature: var J2kFeature,
): J2kStatus =
  result = prepareCounts(order, precincts.len, levels, budget, feature)
  if result == j2Ok:
    result = startCounted(order, precincts, levels + 1, layers, progression)

func key(layer, resolution, component, precinct: int64): PacketKey =
  PacketKey(
    layer: layer, resolution: resolution, component: component, precinct: precinct
  )

proc start(
    precincts: openArray[int64], levels: int, layers: uint16, order = progLrcp
): Progression =
  var
    budget = workBudget(Ample)
    feature: J2kFeature
  doAssert openCounts(order, @precincts, levels, layers, budget, result, feature) == j2Ok,
    $order & ": progression must start"

proc rest(progression: var Progression, work = Ample): seq[PacketKey] =
  ## Every packet still to come, found with at most `work` units.
  var
    budget = workBudget(work)
    packet: PacketKey
    done: bool
  while true:
    doAssert next(progression, budget, packet, done) == j2Ok
    if done:
      break
    result.add packet

func inside(value: int64, extent: Extent): bool =
  value >= extent.first and value < extent.past

func nested(
    precincts: openArray[int64], components, levels, layers: int, bounds: PacketBounds
): seq[PacketKey] =
  ## The loops of T.800 B.12.1.1 as they stand there, limited as in B.12.2.
  for l in 0 ..< layers:
    for r in 0 .. levels:
      for i in 0 ..< components:
        if l.inside(bounds.layers) and r.inside(bounds.resolutions) and
            i.inside(bounds.components):
          for k in 0 ..< precincts[r * components + i]:
            result.add key(l, r, i, k)

const Everything = PacketBounds(
  layers: Extent(past: high(int64)),
  resolutions: Extent(past: high(int64)),
  components: Extent(past: high(int64)),
)

func nestedRlcp(
    precincts: openArray[int64], components, levels, layers: int, bounds: PacketBounds
): seq[PacketKey] =
  ## T.800 B.12.1.2, keeping only keys within the given bounds.
  for r in 0 .. levels:
    for l in 0 ..< layers:
      for c in 0 ..< components:
        for k in 0 ..< precincts[r * components + c]:
          if r.inside(bounds.resolutions) and l.inside(bounds.layers) and
              c.inside(bounds.components):
            result.add key(l, r, c, k)

block resolutionBeforeLayer:
  var rlcp = start([1'i64, 1], 1, 2, progRlcp)
  var lrcp = start([1'i64, 1], 1, 2)
  doAssert rlcp.rest() ==
    @[key(0, 0, 0, 0), key(1, 0, 0, 0), key(0, 1, 0, 0), key(1, 1, 0, 0)]
  doAssert lrcp.rest() ==
    @[key(0, 0, 0, 0), key(0, 1, 0, 0), key(1, 0, 0, 0), key(1, 1, 0, 0)]

block rlcpEmptyRow:
  const Layers = 65_535
  var progression = start([1'i64, 0, 1], 2, Layers, progRlcp)
  var budget = workBudget(2 * Layers + 1)
  var packet: PacketKey
  var done: bool
  for r in [0, 2]:
    for l in 0 ..< Layers:
      doAssert progression.next(budget, packet, done) == j2Ok,
        "one pass over an empty RLCP row"
      doAssert not done and packet == key(l, r, 0, 0),
        "RLCP row starts at the first layer"
  doAssert progression.next(budget, packet, done) == j2Ok and done

block rlcpInnerBounds:
  let precincts = [1'i64, 1, 1, 1, 0, 0, 0, 2, 0, 1, 0, 0, 0, 2, 3, 0]
  let bounds = PacketBounds(
    layers: Extent(first: 1, past: 3),
    resolutions: Extent(first: 1, past: 4),
    components: Extent(first: 1, past: 3),
  )
  var progression = start(precincts, 3, 4, progRlcp)
  progression.startWithin(bounds)
  doAssert progression.rest() == nestedRlcp(precincts, 4, 3, 4, bounds),
    "RLCP inner bounds"
  progression.startWithin(Everything)
  doAssert progression.rest() == nestedRlcp(precincts, 4, 3, 4, Everything)

block rlcpEmptyBounds:
  var progression = start([1'i64, 2], 1, 3, progRlcp)
  var bounds = Everything
  bounds.layers = Extent(first: 1, past: 1)
  progression.startWithin(bounds)
  doAssert progression.rest(work = 0).len == 0, "empty RLCP layer bounds"

block rlcpRetry:
  var progression = start([0'i64, 2], 1, 1, progRlcp)
  var
    none = workBudget(0)
    one = workBudget(1)
    packet = key(9, 9, 9, 9)
    done = false
  let untouched = packet
  doAssert progression.next(none, packet, done) == j2LimitReached,
    "RLCP charges before a run"
  doAssert progression.next(one, packet, done) == j2LimitReached and packet == untouched and
    not done, "an unpaid RLCP packet changes neither output"
  doAssert progression.rest(work = 2) == @[key(0, 1, 0, 0), key(0, 1, 0, 1)],
    "retrying an unpaid RLCP packet"

block randomRlcpBounds:
  var rng = initRand(2000123)
  proc extent(size: int): Extent =
    Extent(first: rng.rand(-1 .. size + 1), past: rng.rand(-1 .. size + 1))

  for trial in 0 ..< 20_000:
    let
      components = rng.rand(1 .. 5)
      levels = rng.rand(0 .. 4)
      layers = rng.rand(1 .. 4)
      bounds = PacketBounds(
        layers: extent(layers),
        resolutions: extent(levels + 1),
        components: extent(components),
      )
    var precincts = newSeq[int64](components * (levels + 1))
    for count in precincts.mitems:
      count = rng.rand(0 .. 3)
    var progression = start(precincts, levels, uint16(layers), progRlcp)
    progression.startWithin(bounds)
    doAssert progression.rest() ==
      nestedRlcp(precincts, components, levels, layers, bounds),
      "RLCP trial " & $trial & " at " & $bounds

block callersTableKept:
  # What the walk does to its table never shows in the caller's: every count stays a count.
  var
    precincts = @[2'i64, 3, 0, 1, 0, 1]
    budget = workBudget(Ample)
    progression: Progression
    feature: J2kFeature
  doAssert openCounts(progLrcp, precincts, 2, 1, budget, progression, feature) == j2Ok
  doAssert precincts == @[2'i64, 3, 0, 1, 0, 1], $precincts

block workedExample:
  # T.800 J.10: one component, one level, one layer, a precinct at each resolution.
  let precincts = [1'i64, 1]
  var progression = start(precincts, 1, 1)
  doAssert progression.rest() == @[key(0, 0, 0, 0), key(0, 1, 0, 0)]

block unequalLevels:
  # Components with 0, 1 and 5 levels: resolution 0 is the LL band of each (B.12).
  let precincts = [1'i64, 1, 1, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1]
  var progression = start(precincts, 5, 1)
  doAssert progression.rest() ==
    @[
      key(0, 0, 0, 0),
      key(0, 0, 1, 0),
      key(0, 0, 2, 0),
      key(0, 1, 1, 0),
      key(0, 1, 2, 0),
      key(0, 2, 2, 0),
      key(0, 3, 2, 0),
      key(0, 4, 2, 0),
      key(0, 5, 2, 0),
    ]

block emptyResolutionBetween:
  let precincts = [2'i64, 0, 1]
  var progression = start(precincts, 2, 2)
  doAssert progression.rest() ==
    @[
      key(0, 0, 0, 0),
      key(0, 0, 0, 1),
      key(0, 2, 0, 0),
      key(1, 0, 0, 0),
      key(1, 0, 0, 1),
      key(1, 2, 0, 0),
    ]

const Uneven = [1'i64, 2, 0, 0, 0, 3, 4, 0, 1, 0, 0, 0, 0, 5, 0]
  ## Precincts of 3 components at 5 resolutions, with gaps inside and across resolutions.

block nestedLoops:
  let precincts = Uneven
  var progression = start(precincts, 4, 2)
  doAssert progression.rest() == nested(Uneven, 3, 4, 2, Everything)

block everyBound:
  # One progression serves every part of the tile, one after another.
  let precincts = Uneven
  var progression = start(precincts, 4, 3)
  for l in 0'i64 .. 3:
    for lEnd in 0'i64 .. 4:
      for r in 0'i64 .. 5:
        for rEnd in 0'i64 .. 6:
          for c in 0'i64 .. 3:
            for cEnd in 0'i64 .. 4:
              let bounds = PacketBounds(
                layers: Extent(first: l, past: lEnd),
                resolutions: Extent(first: r, past: rEnd),
                components: Extent(first: c, past: cEnd),
              )
              progression.startWithin(bounds)
              doAssert progression.rest() == nested(Uneven, 3, 4, 3, bounds), $bounds

block boundsOutsideTheTile:
  let precincts = Uneven
  var progression = start(precincts, 4, 2)
  let all = Extent(first: low(int64), past: high(int64))
  progression.startWithin(PacketBounds(layers: all, resolutions: all, components: all))
  doAssert progression.rest() == nested(Uneven, 3, 4, 2, Everything)

block wideIndex:
  # The largest count there is costs nothing until its packets are asked for.
  let precincts = [high(int64)]
  var progression = start(precincts, 0, 1)
  var
    budget = workBudget(2)
    packet: PacketKey
    done: bool
  for k in 0'i64 .. 1:
    doAssert next(progression, budget, packet, done) == j2Ok
    doAssert not done and packet == key(0, 0, 0, k)

block nothingAnywhere:
  # 65535 layers of 16384 components at 33 resolutions: one look at the table, one step.
  var precincts = newSeq[int64](16384 * 33)
  var
    budget = workBudget(precincts.len)
    progression: Progression
    feature: J2kFeature
  doAssert openCounts(progLrcp, precincts, 32, 65535, budget, progression, feature) ==
    j2Ok
  doAssert progression.rest(work = 1).len == 0

block emptyRunsCostOncePerLayer:
  # A packet at each end of the table and nothing between: the gap is one step a layer.
  var precincts = newSeq[int64](16384 * 33)
  precincts[0] = 1
  precincts[^1] = 1
  var progression = start(precincts, 32, 1000)
  doAssert progression.rest(work = 3000).len == 2000

block emptyPart:
  # Bounds that hold no packet end after one layer, whatever is outside them or was met before.
  let precincts = [0'i64, 1, 0, 1]
  var progression = start(precincts, 1, 65535)
  var
    budget = workBudget(2)
    packet: PacketKey
    done: bool
  doAssert next(progression, budget, packet, done) == j2Ok
  doAssert packet == key(0, 0, 1, 0)
  progression.startWithin(
    PacketBounds(
      layers: Everything.layers,
      resolutions: Everything.resolutions,
      components: Extent(first: 0, past: 1),
    )
  )
  doAssert progression.rest(work = 2).len == 0

block refusedWork:
  # The walk goes on after a refused step with the packet it had not given yet.
  let precincts = [1'i64, 0, 2]
  var progression = start(precincts, 2, 1)
  var
    none = workBudget(0)
    found: seq[PacketKey]
    done = false
  while not done:
    let untouched = key(9, 9, 9, 9)
    var packet = untouched
    doAssert next(progression, none, packet, done) == j2LimitReached
    doAssert packet == untouched and not done
    # One unit at a time, so that the step over the gap is refused on its own too.
    var one = workBudget(1)
    let status = next(progression, one, packet, done)
    if status == j2Ok and not done:
      found.add packet
    else:
      doAssert status == j2LimitReached and packet == untouched
    if found.len == 3:
      doAssert next(progression, none, packet, done) == j2Ok
  doAssert found == @[key(0, 0, 0, 0), key(0, 2, 0, 0), key(0, 2, 0, 1)]

block outputs:
  # Each packet clears `done`, and the call that finds none leaves `key` as it was.
  let precincts = [1'i64, 1]
  var
    progression = start(precincts, 1, 1)
    budget = workBudget(Ample)
    packet: PacketKey
    done: bool
  for r in 0'i64 .. 1:
    done = true
    doAssert next(progression, budget, packet, done) == j2Ok
    doAssert not done and packet == key(0, r, 0, 0)
  let untouched = key(9, 9, 9, 9)
  packet = untouched
  doAssert next(progression, budget, packet, done) == j2Ok
  doAssert done and packet == untouched

block refusedStart:
  # A refusal leaves a walk that is under way where it was.
  let precincts = @[1'i64, 0, 0, 1]
  var
    progression = start([2'i64, 3], 1, 2)
    budget = workBudget(Ample)
    packet: PacketKey
    done: bool
    feature = j2fSampleDepth
  doAssert next(progression, budget, packet, done) == j2Ok
  let before = progression

  proc refusal(table: seq[int64], levels = 1, order = progLrcp): J2kStatus =
    result = openCounts(order, table, levels, 1, budget, progression, feature)
    doAssert progression == before, "a refused start changes nothing"

  budget = workBudget(3)
  doAssert refusal(precincts) == j2LimitReached
  doAssert refusal(@[1'i64, -3, 1, 1]) == j2LimitReached,
    "a table is not looked at before its work is paid for"
  budget = workBudget(Ample)
  for levels in [-1, 2, 33, high(int)]:
    doAssert refusal(precincts, levels) == j2InvalidRequest, $levels
  doAssert refusal(newSeq[int64](34), 33) == j2InvalidRequest,
    "more levels than a tile-component can have"
  doAssert refusal(@[]) == j2InvalidRequest
  doAssert refusal(@[1'i64, -3, 1, 1]) == j2InvalidRequest, "a negative count"
  doAssert feature == j2fSampleDepth, "only a refused order names a feature"
  doAssert refusal(precincts, order = progRpcl) == j2InvalidRequest,
    "RPCL needs positions, not a precinct count table"
  doAssert refusal(precincts, order = progPcrl) == j2UnsupportedFeature

block unsupportedOrders:
  const Names = [progPcrl: j2fPcrl, progCprl: j2fCprl]
  var refused: set[J2kFeature]
  for order, name in Names:
    var
      precincts = @[1'i64]
      budget = workBudget(Ample)
      progression: Progression
      feature: J2kFeature
    doAssert openCounts(order, precincts, 0, 1, budget, progression, feature) ==
      j2UnsupportedFeature
    doAssert feature == name
    refused.incl name
  doAssert refused == OrderUnsupportedFeatures

block refusals:
  # The answer about an order, without a table or a budget. Seen to fail
  # with `refusal` returning j2Ok for every order.
  const Names = [progPcrl: j2fPcrl, progCprl: j2fCprl]
  for order, name in Names:
    var feature: J2kFeature
    doAssert refusal(order, feature) == j2UnsupportedFeature, $order
    doAssert feature == name, $order
  var feature = j2fSampleDepth
  doAssert refusal(progLrcp, feature) == j2Ok
  doAssert refusal(progRpcl, feature) == j2Ok
  doAssert feature == j2fSampleDepth, "only a refused order names a feature"

block unstarted:
  var progression: Progression
  doAssert progression.rest().len == 0
