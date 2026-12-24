## Resource accounting and checked arithmetic for nonnegative counts.

import ./types

type
  Cost* = enum
    ## Budget dimensions for live bytes, cumulative work, and cumulative output samples.
    costMemory
    costWork
    costOutputSamples

  Budget* = object ## Per-operation limits and usage. A default budget has zero limits.
    limits, used: array[Cost, int64]

proc initBudget*(
    memoryBytes, workUnits, outputSamples: int64, budget: var Budget
): J2kStatus {.raises: [].} =
  ## Sets the limits and resets usage to zero. Negative limits leave the budget unchanged.
  if memoryBytes < 0 or workUnits < 0 or outputSamples < 0:
    result = j2InvalidRequest
  else:
    budget = Budget(limits: [memoryBytes, workUnits, outputSamples])
    result = j2Ok

proc charge*(budget: var Budget, kind: Cost, n: int64): J2kStatus {.raises: [].} =
  ## Charges a nonnegative amount. A refused charge leaves usage unchanged.
  if n < 0:
    result = j2InvalidRequest
  elif n > budget.limits[kind] - budget.used[kind]:
    result = j2LimitReached
  else:
    budget.used[kind] += n
    result = j2Ok

proc releaseMemory*(budget: var Budget, n: int64): J2kStatus {.raises: [].} =
  ## Gives back up to the number of live bytes. An invalid release leaves usage unchanged.
  if n < 0 or n > budget.used[costMemory]:
    result = j2InvalidRequest
  else:
    budget.used[costMemory] -= n
    result = j2Ok

func checkedAdd*(a, b: int64, value: var int64): J2kStatus {.raises: [].} =
  ## Adds two nonnegative counts. Returns a limit status on overflow.
  ## On failure, leaves `value` unchanged.
  if a < 0 or b < 0:
    result = j2InvalidRequest
  elif b > high(int64) - a:
    result = j2LimitReached
  else:
    value = a + b
    result = j2Ok

func checkedMul*(a, b: int64, value: var int64): J2kStatus {.raises: [].} =
  ## Multiplies two nonnegative counts. Returns a limit status on overflow.
  ## On failure, leaves `value` unchanged.
  if a < 0 or b < 0:
    result = j2InvalidRequest
  elif a != 0 and b > high(int64) div a:
    result = j2LimitReached
  else:
    value = a * b
    result = j2Ok

func checkedCeilDiv*(a, b: int64, value: var int64): J2kStatus {.raises: [].} =
  ## Divides a nonnegative count by a positive divisor, rounding up.
  ## On failure, leaves `value` unchanged.
  if a < 0 or b <= 0:
    result = j2InvalidRequest
  else:
    value = a div b + int64(a mod b != 0)
    result = j2Ok
