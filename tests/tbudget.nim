## Without budget.nim the import fails. Removing the limit and arithmetic guards
## exposes overspending, invalid counts, overflow or division by zero.

import std/assertions
import nimJPEG2000io/[budget, types]

proc testCharges() =
  var b: Budget
  doAssert initBudget(9, 9, 9, b) == j2Ok
  for kind in Cost:
    doAssert b.charge(kind, 10) == j2LimitReached, "Charge above limit must be refused"
    doAssert b.charge(kind, 9) == j2Ok, "Charge of exactly the limit must succeed"
    doAssert b.charge(kind, 1) == j2LimitReached,
      "Charge beyond remaining limit must be refused"
    doAssert b.charge(kind, 0) == j2Ok, "Zero charge at the limit must succeed"
  doAssert b.releaseMemory(10) == j2InvalidRequest,
    "Cannot release more than live memory"
  doAssert b.charge(costMemory, 1) == j2LimitReached,
    "Failed release must preserve live memory"
  doAssert b.releaseMemory(9) == j2Ok
  doAssert b.charge(costMemory, 9) == j2Ok, "Released memory can be charged again"
  doAssert b.charge(costWork, 1) == j2LimitReached,
    "Releasing memory must preserve work spent"
  doAssert b.charge(costOutputSamples, 1) == j2LimitReached,
    "Releasing memory must preserve output samples spent"

  doAssert initBudget(0, high(int64), 0, b) == j2Ok
  doAssert b.charge(costWork, high(int64)) == j2Ok
  doAssert b.charge(costWork, 1) == j2LimitReached,
    "Adding to a full int64 budget must fail"
  doAssert b.charge(costMemory, 1) == j2LimitReached
  doAssert b.charge(costOutputSamples, 1) == j2LimitReached

proc testInvalidCounts() =
  var b: Budget
  doAssert initBudget(1, 1, 1, b) == j2Ok
  doAssert initBudget(-1, 1, 1, b) == j2InvalidRequest,
    "Negative memory limit must be refused"
  doAssert initBudget(1, -1, 1, b) == j2InvalidRequest,
    "Negative work limit must be refused"
  doAssert initBudget(1, 1, -1, b) == j2InvalidRequest,
    "Negative sample limit must be refused"
  doAssert b.charge(costMemory, -1) == j2InvalidRequest,
    "Negative charge must be refused"
  doAssert b.releaseMemory(-1) == j2InvalidRequest, "Negative release must be refused"
  doAssert b.charge(costMemory, 1) == j2Ok, "Invalid calls must preserve the budget"
  doAssert b.charge(costWork, 1) == j2Ok
  doAssert b.charge(costOutputSamples, 1) == j2Ok
  for kind in Cost:
    doAssert b.charge(kind, 1) == j2LimitReached

proc testArithmetic() =
  var value = 42'i64
  doAssert checkedAdd(high(int64), 1, value) == j2LimitReached,
    "Overflowing sum must fail"
  doAssert checkedMul(high(int64), 2, value) == j2LimitReached,
    "Overflowing product must fail"
  doAssert checkedAdd(-1, 1, value) == j2InvalidRequest,
    "Negative addend must be refused"
  doAssert checkedAdd(1, -1, value) == j2InvalidRequest
  doAssert checkedMul(-1, 1, value) == j2InvalidRequest,
    "Negative factor must be refused"
  doAssert checkedMul(1, -1, value) == j2InvalidRequest
  doAssert checkedCeilDiv(-1, 2, value) == j2InvalidRequest,
    "Negative dividend must be refused"
  doAssert checkedCeilDiv(1, 0, value) == j2InvalidRequest,
    "Zero divisor must be refused"
  doAssert checkedCeilDiv(1, -1, value) == j2InvalidRequest
  doAssert value == 42, "Failed arithmetic must preserve the output"

  doAssert checkedAdd(high(int64) - 1, 1, value) == j2Ok
  doAssert value == high(int64)
  doAssert checkedMul(high(int64), 1, value) == j2Ok
  doAssert value == high(int64)
  doAssert checkedMul(0, high(int64), value) == j2Ok
  doAssert value == 0
  doAssert checkedMul(high(int64), 0, value) == j2Ok
  doAssert value == 0
  doAssert checkedCeilDiv(high(int64), 2, value) == j2Ok
  doAssert value == high(int64) div 2 + 1,
    "Ceiling division must round up without overflowing"
  doAssert checkedCeilDiv(high(int64), 1, value) == j2Ok
  doAssert value == high(int64)
  doAssert checkedCeilDiv(0, 2, value) == j2Ok
  doAssert value == 0

proc main*() =
  testCharges()
  testInvalidCounts()
  testArithmetic()

when isMainModule:
  main()
