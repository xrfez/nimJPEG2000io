## Checks T.800 B.10.1–B.10.5. Removing the stuffing check accepts a nonzero MSB.
## Skipping terminal FF alignment misses the stuffed byte. Removing the node
## threshold reads past the unary limit, and removing the work or memory
## reservations admits input at an exhausted budget.
import std/assertions
import nimJPEG2000io/[budget, packetbits, types]

proc makeBudget(memory = 1_000_000'i64, work = 100_000'i64): Budget =
  doAssert initBudget(memory, work, 0, result) == j2Ok

proc openBits(data: openArray[byte], bits: var Bits) =
  doAssert initBits(data, Span(len: int64(data.len)), bits) == j2Ok

proc pack(bits: openArray[bool]): seq[byte] =
  var
    current = 0'u8
    free = 8
  for value in bits:
    dec free
    current = current or (byte(value) shl free)
    if free == 0:
      result.add current
      free = if current == 0xFF: 7 else: 8
      current = 0
  if free != 8:
    result.add current

type
  EncoderNode = object
    value: int
    next: int
    sent: bool

  EncoderLevel = object
    width: int
    nodes: seq[EncoderNode]

proc encoder(width, height: int, values: openArray[int]): seq[EncoderLevel] =
  var bottom = EncoderLevel(width: width)
  for value in values:
    bottom.nodes.add EncoderNode(value: value)
  result.add bottom
  var rows = height
  while result[^1].nodes.len > 1:
    let children = result[^1]
    let columns = (children.width + 1) div 2
    var parents = EncoderLevel(width: columns)
    parents.nodes = newSeq[EncoderNode](columns * ((rows + 1) div 2))
    for node in parents.nodes.mitems:
      node.value = high(int)
    for i, child in children.nodes:
      let parent = (i div children.width div 2) * columns + (i mod children.width div 2)
      parents.nodes[parent].value = min(parents.nodes[parent].value, child.value)
    for i in 0..<children.nodes.len:
      let parent = (i div children.width div 2) * columns + (i mod children.width div 2)
      result[^1].nodes[i].next = parents.nodes[parent].value
    result.add parents
    rows = (rows + 1) div 2

proc emit(levels: var seq[EncoderLevel], leaf, threshold: int): seq[bool] =
  var
    x = leaf mod levels[0].width
    y = leaf div levels[0].width
    path: seq[int]
  for level in levels:
    path.add y * level.width + x
    x = x div 2
    y = y div 2
  for depth in countdown(levels.high, 0):
    let index = path[depth]
    template node: untyped = levels[depth].nodes[index]
    for value in node.next..<min(threshold, node.value):
      result.add false
      node.next = value + 1
    if node.value >= threshold:
      break
    if not node.sent:
      result.add true
      node.sent = true

proc checkTree(width, height: int, values, order: openArray[int]) =
  var
    b = makeBudget()
    tree: Tree
  doAssert initTree(width, height, b, tree) == j2Ok
  for cycle in 0..1:
    var enc = encoder(width, height, values)
    for threshold in [0, 1, 2, 5, 3, 6, 10, 10]:
      var
        payload: seq[bool]
        bits: Bits
      for leaf in order:
        payload.add enc.emit(leaf, threshold)
      payload.add @[true, false, true, false, true, false, true, false, true]
      let data = pack(payload)
      openBits(data, bits)
      for leaf in order:
        var found = values[leaf] >= threshold
        doAssert below(bits, tree, data, leaf, threshold, b, found) == j2Ok,
          "tag tree query should succeed"
        doAssert found == (values[leaf] < threshold), "tag tree threshold result"
      var tail: uint64
      doAssert readBits(bits, data, 9, b, tail) == j2Ok
      doAssert tail == 0x155, "tag tree must consume exactly the encoded bits"
    doAssert reset(tree) == j2Ok
  doAssert releaseTree(tree, b) == j2Ok

block stuffedPositions:
  for position in 0..6:
    let data = [0xA5'u8, 0xFF, byte(1 shl position), 0x80]
    var
      b = makeBudget()
      bits: Bits
      value: uint64
    doAssert initBits(data, Span(offset: 1, len: 3), bits) == j2Ok
    doAssert readBits(bits, data, 8, b, value) == j2Ok
    doAssert value == 0xFF
    for i in countdown(6, 0):
      var one = i != position
      doAssert bit(bits, data, b, one) == j2Ok
      doAssert one == (i == position), "stuffed bit must not shift payload"
    doAssert readBits(bits, data, 8, b, value) == j2Ok
    doAssert value == 0x80, "normal width must resume after a stuffed byte"

block finishHeader:
  let data = [0x33'u8, 0xFF, 0x00, 0x80, 0x7E]
  var
    b = makeBudget()
    bits: Bits
    next = -1'i64
    value: uint64
  doAssert initBits(data, Span(offset: 1, len: 3), bits) == j2Ok
  doAssert readBits(bits, data, 8, b, value) == j2Ok
  doAssert finish(bits, data, b, next) == j2Ok
  doAssert next == 3, "terminal FF must consume its stuffed byte"
  doAssert readBits(bits, data, 1, b, value) == j2Ok
  doAssert value == 1
  doAssert finish(bits, data, b, next) == j2Ok
  doAssert next == 4, "finish must discard just the buffered padding"
  var one = true
  doAssert bit(bits, data, b, one) == j2CutData, "read must stop at the span boundary"
  doAssert one

  doAssert initBits(data, Span(offset: 1, len: 1), bits) == j2Ok
  doAssert readBits(bits, data, 8, b, value) == j2Ok
  doAssert finish(bits, data, b, next) == j2CutData, "terminal FF needs a stuffed byte"
  doAssert next == 4

  let bad = [0xFF'u8, 0x80]
  openBits(bad, bits)
  doAssert readBits(bits, bad, 8, b, value) == j2Ok
  doAssert bit(bits, bad, b, one) == j2BadPacket, "stuffed MSB must be zero on bit read"
  doAssert finish(bits, bad, b, next) == j2BadPacket, "stuffed MSB must be zero on finish"

block numberBounds:
  let data = [0xFE'u8, 0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66]
  var
    b = makeBudget()
    bits: Bits
    value = 9'u64
  openBits(data, bits)
  doAssert readBits(bits, data, -1, b, value) == j2InvalidRequest, "negative bit count"
  doAssert readBits(bits, data, 65, b, value) == j2InvalidRequest, "unrepresentable bit count"
  doAssert value == 9
  doAssert readBits(bits, data, 0, b, value) == j2Ok
  doAssert value == 0
  doAssert readBits(bits, data, 64, b, value) == j2Ok
  doAssert value == 0xFE00112233445566'u64

block byteBudget:
  let data = [0xF0'u8, 0x00]
  var
    b = makeBudget(work = 1)
    bits: Bits
    value = 9'u64
  openBits(data, bits)
  doAssert readBits(bits, data, 8, b, value) == j2Ok
  doAssert value == 0xF0
  doAssert readBits(bits, data, 1, b, value) == j2LimitReached, "each byte needs work"
  doAssert value == 0xF0
  b = makeBudget()
  doAssert readBits(bits, data, 1, b, value) == j2Ok
  doAssert value == 0, "refused byte must remain unread"

block spanBounds:
  let data = [0xFF'u8, 0x00]
  var
    b = makeBudget()
    bits: Bits
    one: bool
  doAssert initBits(data, Span(offset: -1, len: 1), bits) == j2InvalidRequest, "negative offset"
  doAssert initBits(data, Span(len: -1), bits) == j2InvalidRequest, "negative span size"
  doAssert initBits(data, Span(offset: high(int64), len: 1), bits) == j2CutData,
    "span outside input"
  openBits(data, bits)
  doAssert bit(bits, [], b, one) == j2CutData, "refill must check the supplied buffer"
  doAssert bit(bits, data, b, one) == j2Ok
  doAssert one
  doAssert initBits(data, Span(len: 3), bits) == j2CutData
  doAssert bit(bits, data, b, one) == j2Ok
  doAssert one, "failed init must keep buffered bits"

block standardTree:
  # T.800 B.10.2 codes 01111, 001, 101 for q3(0,0), q3(1,0), q3(2,0).
  let data = [0b01111001'u8, 0b10100000]
  for length in 0..data.len:
    var
      b = makeBudget()
      bits: Bits
      tree: Tree
      value = -1
      status: J2kStatus
    doAssert initBits(data, Span(len: length), bits) == j2Ok
    doAssert initTree(8, 1, b, tree) == j2Ok
    for leaf, expected in [1, 3, 2]:
      status = readValue(bits, tree, data, leaf, 4, b, value)
      if status != j2Ok:
        break
      doAssert value == expected, "T.800 B.10.2 leaf value"
    let expected = if length == data.len: j2Ok else: j2CutData
    doAssert status == expected, "every proper prefix of the tag tree must be cut"

block treeShapes:
  checkTree(1, 1, [4], [0])
  checkTree(1, 5, [4, 1, 8, 0, 3], [3, 0, 4, 2, 1, 3, 0])
  checkTree(5, 3, [3, 6, 8, 8, 1, 4, 2, 9, 3, 4, 0, 7, 5, 1, 0],
    [14, 2, 10, 4, 8, 1, 5, 7, 13, 9, 0, 12, 3, 11, 6, 4, 14])

block bitPrefixes:
  let data = [0xFF'u8, 0x7F, 0xFF, 0x00]
  for length in 0..data.len:
    var
      b = makeBudget()
      bits: Bits
      value: uint64
      next = -1'i64
    doAssert initBits(data, Span(len: length), bits) == j2Ok
    let status = readBits(bits, data, 23, b, value)
    if length < 3:
      doAssert status == j2CutData, "each proper bit-field prefix must be cut"
    else:
      doAssert status == j2Ok and value == 0x7FFFFF
      let expected = if length == data.len: j2Ok else: j2CutData
      doAssert finish(bits, data, b, next) == expected

block treeLimits:
  let data = [0x00'u8, 0x80]
  var
    b = makeBudget()
    bits: Bits
    tree: Tree
    value = -1
    found = true
  doAssert below(bits, tree, data, 0, 1, b, found) == j2InvalidRequest, "empty tree has no leaves"
  doAssert initTree(1, 1, b, tree) == j2Ok
  openBits(data, bits)
  doAssert below(bits, tree, data, -1, 1, b, found) == j2InvalidRequest, "negative leaf"
  doAssert below(bits, tree, data, 1, 1, b, found) == j2InvalidRequest, "leaf beyond tree"
  doAssert below(bits, tree, data, 0, -1, b, found) == j2InvalidRequest, "negative threshold"
  doAssert readValue(bits, tree, data, 0, 8, b, value) == j2LimitReached, "zero run limit"
  doAssert value == -1
  doAssert readValue(bits, tree, data, 1, 8, b, value) == j2InvalidRequest,
    "readValue must propagate invalid leaves"
  doAssert readValue(bits, tree, data, 0, 9, b, value) == j2Ok
  doAssert value == 8, "value exactly at previous exclusive limit"
  openBits([], bits)
  doAssert readValue(bits, tree, [], 0, 9, b, value) == j2Ok, "known value consumes no bits"

block treeWork:
  let data = [0x80'u8]
  var
    bits: Bits
    tree: Tree
    found = false
    memory = makeBudget()
  doAssert initTree(2, 2, memory, tree) == j2Ok
  openBits(data, bits)
  var work = makeBudget(work = 1)
  doAssert below(bits, tree, data, 0, 0, work, found) == j2LimitReached,
    "tree path steps must be charged before reading"
  work = makeBudget(work = 3)
  doAssert below(bits, tree, data, 0, 1, work, found) == j2LimitReached,
    "tree bit work must be charged before reading"
  work = makeBudget()
  doAssert below(bits, tree, data, 0, 1, work, found) == j2Ok
  doAssert not found, "refused tree query must leave its unread bits available"

block treeMemory:
  var
    tree: Tree
    b = makeBudget(memory = 0)
  doAssert initTree(1, 1, b, tree) == j2LimitReached, "reserve before allocating a node"
  doAssert initTree(0, 1, b, tree) == j2InvalidRequest, "zero width"
  doAssert initTree(1, -1, b, tree) == j2InvalidRequest, "negative height"
  b = makeBudget(memory = high(int64))
  doAssert initTree(high(int64), 2, b, tree) == j2LimitReached, "overflowing node count"

  var nodeBytes = 0'i64
  for size in 1'i64..64'i64:
    var probe = makeBudget(memory = size)
    if initTree(1, 1, probe, tree) == j2Ok:
      nodeBytes = size
      doAssert releaseTree(tree, probe) == j2Ok
      break
  doAssert nodeBytes > 0
  b = makeBudget(memory = 24 * nodeBytes - 1)
  doAssert initTree(5, 3, b, tree) == j2LimitReached, "charge all levels, including odd parents"
  b = makeBudget(memory = 24 * nodeBytes)
  doAssert initTree(5, 3, b, tree) == j2Ok
  doAssert initTree(1, 1, b, tree) == j2InvalidRequest, "live tree cannot be initialized twice"
  doAssert charge(b, costMemory, 1) == j2LimitReached, "tree keeps its reservation when live"
  doAssert reset(tree) == j2Ok, "reset needs no fresh reservation"
  doAssert charge(b, costMemory, 1) == j2LimitReached, "reset retains its reservation"
  var other = makeBudget()
  doAssert releaseTree(tree, other) == j2InvalidRequest, "failed release keeps the tree live"
  doAssert releaseTree(tree, b) == j2Ok
  doAssert charge(b, costMemory, 24 * nodeBytes) == j2Ok, "release returns all node bytes"
