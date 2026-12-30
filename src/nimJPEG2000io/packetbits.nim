## Reads stuffed packet header bits and incremental tag trees (T.800 B.10).

import ./[budget, source, types]

const
  MaxLevels = 64 # An int64 axis reaches one in at most 63 ceil-halvings.
  RowsAtOnce = 16 # Rows of nodes made between two looks at whether a question is due.
  NodesAtOnce = 1 shl 14 # Nodes cleared between two.

type
  Bits* = object
    ## Packet header cursor and buffered byte. The caller supplies the bytes on each read.
    cursor: Cursor
    current: uint8
    left: int

  Node = object
    parent: int
    lower: int
    known: bool

  Level = object
    start, width, height: int

  Tree* = object
    ## Tag tree for one precinct and sub-band, with row-major leaves starting at zero.
    ## Keep one owner for its budgeted storage and reuse it across packet headers.
    nodes: seq[Node]
    leaves, depth: int

const NodeBytes* = sizeof(Node) ## Memory of one tag tree node.

proc initBits*(
    data: openArray[byte], span: Span, bits: var Bits
): J2kStatus {.raises: [].} =
  ## Starts a header at `span.offset` within `data`. A failed span check preserves `bits`.
  var fresh: Bits
  result = initCursor(data, span.offset, span.len, fresh.cursor)
  if result == j2Ok:
    bits = fresh

proc refill(bits: var Bits, data: openArray[byte], budget: var Budget): J2kStatus =
  var
    cursor = bits.cursor
    value: uint8
  result = cursor.readU8(data, value)
  if result == j2Ok:
    # T.800 B.10.1: the MSB after FF is a stuffed zero, leaving seven payload bits.
    let stuffed = bits.current == 0xFF
    if stuffed and value >= 0x80:
      result = j2BadPacket
    else:
      result = budget.charge(costWork, 1)
      if result == j2Ok:
        bits = Bits(cursor: cursor, current: value, left: 8 - int(stuffed))

proc takeBit(bits: var Bits, value: var bool) {.inline.} =
  dec bits.left
  value = ((bits.current shr bits.left) and 1) != 0

proc bit*(
    bits: var Bits, data: openArray[byte], budget: var Budget, value: var bool
): J2kStatus {.inline, raises: [].} =
  ## Reads the next payload bit, most significant first. Charges one work unit per fetched byte.
  ## Returns `j2CutData` at the span end or `j2BadPacket` for a nonzero stuffed MSB.
  if bits.left != 0:
    bits.takeBit(value)
    result = j2Ok
  else:
    result = bits.refill(data, budget)
    if result == j2Ok:
      bits.takeBit(value)

proc readBits*(
    bits: var Bits,
    data: openArray[byte],
    count: int,
    budget: var Budget,
    value: var uint64,
): J2kStatus {.raises: [].} =
  ## Reads 0 to 64 payload bits as an unsigned integer. On failure, successful bits stay consumed
  ## and `value` is unchanged.
  if count < 0 or count > 64:
    result = j2InvalidRequest
  else:
    var number = 0'u64
    for i in 0 ..< count:
      var one: bool
      result = bits.bit(data, budget, one)
      if result != j2Ok:
        return
      number = (number shl 1) or uint64(one)
    value = number
    result = j2Ok

proc finish*(
    bits: var Bits, data: openArray[byte], budget: var Budget, next: var int64
): J2kStatus {.raises: [].} =
  ## Discards padding and returns the absolute byte offset after the header in `next`.
  ## A terminal FF requires one more byte with a zero MSB (T.800 B.10.1).
  result =
    if bits.current == 0xFF:
      bits.refill(data, budget)
    else:
      j2Ok
  if result == j2Ok:
    bits.left = 0
    next = bits.cursor.position

proc treeLayout(
    width, height: int64,
    levels: var array[MaxLevels, Level],
    depth: var int,
    count: var int64,
): J2kStatus =
  # Include room for the sequence header in the native allocation size.
  const MaxNodes = (int64(high(int)) - 2 * sizeof(int)) div sizeof(Node)
  var
    w = width
    h = height
  while true:
    if w > (MaxNodes - count) div h:
      return j2LimitReached
    levels[depth] = Level(start: int(count), width: int(w), height: int(h))
    count += w * h
    inc depth
    if w == 1 and h == 1:
      break
    w = w div 2 + w mod 2
    h = h div 2 + h mod 2
  result = j2Ok

func treeNodes*(width, height: int64, nodes: var int64): J2kStatus {.raises: [].} =
  ## Counts the nodes of a tree with positive dimensions. `initTree` charges `NodeBytes` for
  ## each, and nothing else. A tree that cannot be allocated returns `j2LimitReached`.
  if width <= 0 or height <= 0:
    result = j2InvalidRequest
  else:
    var
      levels: array[MaxLevels, Level]
      count: int64
      depth: int
    result = treeLayout(width, height, levels, depth, count)
    if result == j2Ok:
      nodes = count

proc fill(
    nodes: var openArray[Node],
    levels: openArray[Level],
    depth: int,
    budget: Budget,
    questions: var Questions,
): J2kStatus {.inline.} =
  ## Writes every node, level by level: nothing is known of it but its parent.
  result = j2Ok
  for level in 0 ..< depth - 1:
    let
      child = levels[level]
      parent = levels[level + 1]
    var index = child.start
    for y in 0 ..< child.height:
      let row = parent.start + (y div 2) * parent.width
      for x in 0 ..< child.width:
        nodes[index] = Node(parent: row + x div 2)
        inc index
      if y mod RowsAtOnce == RowsAtOnce - 1:
        result = questions.finished(budget, RowsAtOnce * child.width)
        if result != j2Ok:
          return
  nodes[^1] = Node()

proc initTree*(
    width, height: int64, budget: var Budget, questions: var Questions, tree: var Tree
): J2kStatus {.raises: [].} =
  ## Allocates a tree with positive dimensions after reserving memory for its `treeNodes`.
  ## The tree must be empty. A refused or stopped request preserves the tree and budget.
  ## Charges no work. Tells `questions`, in pieces and for large trees only, that a unit for each
  ## node is finished.
  if width <= 0 or height <= 0 or tree.nodes.len != 0:
    result = j2InvalidRequest
  else:
    var
      levels: array[MaxLevels, Level]
      count: int64
      depth: int
    result = treeLayout(width, height, levels, depth, count)
    if result == j2Ok:
      result = budget.charge(costMemory, count * NodeBytes)
      if result == j2Ok:
        var nodes = newSeqUninit[Node](int(count)) # `fill` writes them all.
        result = fill(nodes, levels, depth, budget, questions)
        if result == j2Ok:
          tree = Tree(nodes: move(nodes), leaves: int(width * height), depth: depth)
        else:
          discard budget.releaseMemory(count * NodeBytes) # Charged just above.

proc clear(nodes: var openArray[Node]) {.inline.} =
  for node in nodes.mitems:
    node.lower = 0
    node.known = false

proc clearInPieces(
    nodes: var openArray[Node], budget: Budget, questions: var Questions
): J2kStatus =
  var first = 0
  result = j2Ok
  while result == j2Ok and first < nodes.len:
    let past = min(first + NodesAtOnce, nodes.len)
    clear(nodes.toOpenArray(first, past - 1))
    result = questions.finished(budget, past - first)
    first = past

proc clear*(
    tree: var Tree, budget: Budget, questions: var Questions
): J2kStatus {.inline, raises: [].} =
  ## Forgets all decoded values while retaining the shape, storage, and reservation.
  ## Charges no work, and tells `questions` as `initTree` does. After a stop some of the values
  ## are still there: clear the tree again before it is read.
  if tree.nodes.len <= NodesAtOnce:
    clear(tree.nodes)
    result = j2Ok
  else:
    result = clearInPieces(tree.nodes, budget, questions)

proc raiseRoot*(tree: var Tree, least: int) {.raises: [].} =
  ## Tells a tree that no value in it is below `least`, for a caller who has read the zero bits
  ## that say so before there was a tree (T.800 B.10.2). A lower bound than the known one changes
  ## nothing, and an empty tree stays empty.
  if tree.nodes.len > 0:
    tree.nodes[^1].lower = max(tree.nodes[^1].lower, least)

proc releaseTree*(tree: var Tree, budget: var Budget): J2kStatus {.raises: [].} =
  ## Drops the tree and returns its storage charge to the budget used by `initTree`.
  result = budget.releaseMemory(int64(tree.nodes.len) * NodeBytes)
  if result == j2Ok:
    tree = Tree()

proc decodeNode(
    bits: var Bits,
    node: var Node,
    data: openArray[byte],
    inherited, threshold: int,
    budget: var Budget,
): J2kStatus =
  # T.800 B.10.2: a parent's minimum is the starting bound for each child.
  node.lower = max(node.lower, inherited)
  while not node.known and node.lower < threshold:
    result = bits.bit(data, budget, node.known)
    if result != j2Ok:
      return
    node.lower += int(not node.known)
  result = j2Ok

proc below*(
    bits: var Bits,
    tree: var Tree,
    data: openArray[byte],
    leaf, threshold: int,
    budget: var Budget,
    found: var bool,
): J2kStatus {.raises: [].} =
  ## Reports whether the leaf value is strictly below `threshold`. Charges one work unit for
  ## every node on the path, and `bit` one for each byte of tree bits it fetches. Zero bits can
  ## raise a bound only up to the threshold.
  ## On failure, the tree retains successfully read information and `found` is unchanged.
  if leaf < 0 or leaf >= tree.leaves or threshold < 0:
    result = j2InvalidRequest
  else:
    result = budget.charge(costWork, tree.depth)
    if result == j2Ok:
      var path {.noinit.}: array[MaxLevels, int] # Filled up to the depth just below.
      path[0] = leaf
      for level in 1 ..< tree.depth:
        path[level] = tree.nodes[path[level - 1]].parent
      var lower = 0
      for level in countdown(tree.depth - 1, 0):
        let index = path[level]
        result = decodeNode(bits, tree.nodes[index], data, lower, threshold, budget)
        if result != j2Ok:
          return
        lower = tree.nodes[index].lower
      found = lower < threshold

func knownValue*(tree: Tree, leaf: int): int {.inline, raises: [].} =
  ## The value of a leaf that `readValue` has read since the tree was made or cleared. Charges no
  ## work. Of any other leaf it is only a lower bound.
  tree.nodes[leaf].lower

proc readValue*(
    bits: var Bits,
    tree: var Tree,
    data: openArray[byte],
    leaf, limit: int,
    budget: var Budget,
    value: var int,
): J2kStatus {.raises: [].} =
  ## Reads a tag value, such as the number of zero bit-planes (T.800 B.10.5).
  ## Returns `j2BadPacket` if the value is at or above the exclusive `limit`, so a caller can tell
  ## a damaged header from an exhausted budget. The zero bits read up to the limit stay consumed.
  var found: bool
  result = below(bits, tree, data, leaf, limit, budget, found)
  if result == j2Ok:
    if found:
      value = tree.nodes[leaf].lower
    else:
      result = j2BadPacket
