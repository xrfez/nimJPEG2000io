## Checks the packet walk of T.800 B.12.1.1 against nested loops. Without order.nim it cannot
## compile. It was seen to fail with each of these taken out of order.nim alone: the refusal of
## orders, each check of the table's shape and level count, both work charges, both ends of the
## clipping of bounds, the case of bounds without an entry, the end after a layer without packets
## and its reset, the start and end of the component bounds, the links over empty entries, and
## the length check and both ends of the clamp that protect `next` from another table.

import std/assertions
import nimJPEG2000io/[budget, coding, order, types]

const Ample = 1_000_000'i64

proc workBudget(work: int64): Budget =
  doAssert initBudget(0, work, 0, result) == j2Ok

func key(layer, resolution, component, precinct: int64): PacketKey =
  PacketKey(
    layer: layer, resolution: resolution, component: component, precinct: precinct
  )

proc start(precincts: var openArray[int64], levels: int, layers: uint16): Progression =
  var
    budget = workBudget(Ample)
    feature: J2kFeature
  doAssert initProgression(progLrcp, precincts, levels, layers, budget, result, feature) ==
    j2Ok

proc rest(
    progression: var Progression, precincts: openArray[int64], work = Ample
): seq[PacketKey] =
  ## Every packet still to come, found with at most `work` units.
  var
    budget = workBudget(work)
    packet: PacketKey
    done: bool
  while true:
    doAssert next(progression, precincts, budget, packet, done) == j2Ok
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

block workedExample:
  # T.800 J.10: one component, one level, one layer, a precinct at each resolution.
  var precincts = [1'i64, 1]
  var progression = start(precincts, 1, 1)
  doAssert progression.rest(precincts) == @[key(0, 0, 0, 0), key(0, 1, 0, 0)]

block unequalLevels:
  # Components with 0, 1 and 5 levels: resolution 0 is the LL band of each (B.12).
  var precincts = [1'i64, 1, 1, 0, 1, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1]
  var progression = start(precincts, 5, 1)
  doAssert progression.rest(precincts) ==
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
  var precincts = [2'i64, 0, 1]
  var progression = start(precincts, 2, 2)
  doAssert progression.rest(precincts) ==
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
  var precincts = Uneven
  var progression = start(precincts, 4, 2)
  doAssert progression.rest(precincts) == nested(Uneven, 3, 4, 2, Everything)

block everyBound:
  # One table and one progression serve every part of the tile, one after another.
  var precincts = Uneven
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
              doAssert progression.rest(precincts) == nested(Uneven, 3, 4, 3, bounds),
                $bounds

block boundsOutsideTheTile:
  var precincts = Uneven
  var progression = start(precincts, 4, 2)
  let all = Extent(first: low(int64), past: high(int64))
  progression.startWithin(PacketBounds(layers: all, resolutions: all, components: all))
  doAssert progression.rest(precincts) == nested(Uneven, 3, 4, 2, Everything)

block wideIndex:
  # The largest count there is costs nothing until its packets are asked for.
  var precincts = [high(int64)]
  var progression = start(precincts, 0, 1)
  var
    budget = workBudget(2)
    packet: PacketKey
    done: bool
  for k in 0'i64 .. 1:
    doAssert next(progression, precincts, budget, packet, done) == j2Ok
    doAssert not done and packet == key(0, 0, 0, k)

block nothingAnywhere:
  # 65535 layers of 16384 components at 33 resolutions: one look at the table, one step.
  var precincts = newSeq[int64](16384 * 33)
  var
    budget = workBudget(precincts.len)
    progression: Progression
    feature: J2kFeature
  doAssert initProgression(progLrcp, precincts, 32, 65535, budget, progression, feature) ==
    j2Ok
  doAssert progression.rest(precincts, work = 1).len == 0

block emptyRunsCostOncePerLayer:
  # A packet at each end of the table and nothing between: the gap is one step a layer.
  var precincts = newSeq[int64](16384 * 33)
  precincts[0] = 1
  precincts[^1] = 1
  var progression = start(precincts, 32, 1000)
  doAssert progression.rest(precincts, work = 3000).len == 2000

block emptyPart:
  # Bounds that hold no packet end after one layer, whatever is outside them or was met before.
  var precincts = [0'i64, 1, 0, 1]
  var progression = start(precincts, 1, 65535)
  var
    budget = workBudget(2)
    packet: PacketKey
    done: bool
  doAssert next(progression, precincts, budget, packet, done) == j2Ok
  doAssert packet == key(0, 0, 1, 0)
  progression.startWithin(
    PacketBounds(
      layers: Everything.layers,
      resolutions: Everything.resolutions,
      components: Extent(first: 0, past: 1),
    )
  )
  doAssert progression.rest(precincts, work = 2).len == 0

block refusedWork:
  # The walk goes on after a refused step with the packet it had not given yet.
  var precincts = [1'i64, 0, 2]
  var progression = start(precincts, 2, 1)
  var
    none = workBudget(0)
    found: seq[PacketKey]
    done = false
  while not done:
    let untouched = key(9, 9, 9, 9)
    var packet = untouched
    doAssert next(progression, precincts, none, packet, done) == j2LimitReached
    doAssert packet == untouched and not done
    # One unit at a time, so that the step over the gap is refused on its own too.
    var one = workBudget(1)
    let status = next(progression, precincts, one, packet, done)
    if status == j2Ok and not done:
      found.add packet
    else:
      doAssert status == j2LimitReached and packet == untouched
    if found.len == 3:
      doAssert next(progression, precincts, none, packet, done) == j2Ok
  doAssert found == @[key(0, 0, 0, 0), key(0, 2, 0, 0), key(0, 2, 0, 1)]

block refusedStart:
  let table = [1'i64, 0, 0, 1]
  var
    precincts = table
    budget = workBudget(3)
    progression: Progression
    feature = j2fPalette
  doAssert initProgression(progLrcp, precincts, 1, 1, budget, progression, feature) ==
    j2LimitReached
  doAssert precincts == table and progression == Progression(), "nothing was changed"
  budget = workBudget(Ample)
  for levels in [-1, 2, 33, high(int)]:
    doAssert initProgression(
      progLrcp, precincts, levels, 1, budget, progression, feature
    ) == j2InvalidRequest, $levels
  var wide = newSeq[int64](34)
  doAssert initProgression(progLrcp, wide, 33, 1, budget, progression, feature) ==
    j2InvalidRequest, "more levels than a tile-component can have"
  var empty: seq[int64]
  doAssert initProgression(progLrcp, empty, 1, 1, budget, progression, feature) ==
    j2InvalidRequest
  doAssert feature == j2fPalette, "only a refused order names a feature"

block unsupportedOrders:
  const Names =
    [progRlcp: j2fRlcp, progRpcl: j2fRpcl, progPcrl: j2fPcrl, progCprl: j2fCprl]
  var refused: set[J2kFeature]
  for order, name in Names:
    var
      precincts = [1'i64]
      budget = workBudget(Ample)
      progression: Progression
      feature: J2kFeature
    doAssert initProgression(order, precincts, 0, 1, budget, progression, feature) ==
      j2UnsupportedFeature
    doAssert feature == name
    refused.incl name
  doAssert refused == OrderUnsupportedFeatures

block otherTable:
  # A table that is not the one the walk was started with is an error or a harmless walk.
  var precincts = [1'i64, 1, 1, 1]
  var progression = start(precincts, 1, 1)
  var
    budget = workBudget(Ample)
    packet: PacketKey
    done: bool
  doAssert next(progression, [1'i64, 1], budget, packet, done) == j2InvalidRequest
  doAssert next(progression, [1'i64, 1, 1, 1, 1], budget, packet, done) ==
    j2InvalidRequest
  doAssert progression.rest([low(int64), 1, 1, 1]).len == 0
  progression.startWithin(Everything)
  doAssert progression.rest([0'i64, 0, 0, 1]) == @[key(0, 1, 1, 0)]

block unstarted:
  var progression: Progression
  doAssert progression.rest([]).len == 0
