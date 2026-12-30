## Resource accounting, checked arithmetic for nonnegative counts, and when the caller is asked
## whether to stop.

import ./types

type
  Cost* = enum
    ## Budget dimensions for live bytes, cumulative work, and cumulative output samples.
    costMemory
    costWork
    costOutputSamples

  Budget* = object ## Per-operation limits and usage. A default budget has zero limits.
    limits, used: array[Cost, int64]

  StopAsked* = proc(): bool {.gcsafe, raises: [].}
    ## `J2kOptions.stop`: true ends the decode. Nil never does.

  Questions* = object
    ## Asks a `StopAsked` in step with the work that is done and the packets that are read, from
    ## `initQuestions` on.
    stop: StopAsked
    ahead: int64 ## What `finished` has not heard of yet of the work that was postponed.
    asked: int64
      ## The work at which the last question was due. The largest number when `stop` is nil: no
      ## work is that much later.

const WorkPerQuestion* = 1'i64 shl 20 ## Work units from one question to the next.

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

func memoryUsed*(budget: Budget): int64 {.inline, raises: [].} =
  ## The bytes currently charged for live storage.
  budget.used[costMemory]

proc ask*(stop: StopAsked): J2kStatus {.raises: [].} =
  ## Asks once, and returns `j2Stopped` when the answer is true. Nil is not asked.
  if stop != nil and stop(): j2Stopped else: j2Ok

func initQuestions*(stop: StopAsked, budget: Budget): Questions {.raises: [].} =
  ## The first question comes `WorkPerQuestion` units after what the budget has charged by now.
  Questions(
    stop: stop,
    asked:
      if stop == nil:
        high(int64)
      else:
        budget.used[costWork],
  )

proc askWhenDue*(
    questions: var Questions, budget: Budget, ahead = 0'i64, anyway = false
): J2kStatus {.inline, raises: [].} =
  ## Asks when another `WorkPerQuestion` units are done: all that is charged but the last
  ## `ahead`. `anyway` asks too when none is due; a question that is due is asked once.
  ## One call asks one question, so call it at least that often. After `j2Stopped` do not call
  ## it again.
  if budget.used[costWork] - ahead - questions.asked >= WorkPerQuestion:
    questions.asked += WorkPerQuestion
    result = ask(questions.stop)
  elif anyway:
    result = ask(questions.stop)
  else:
    result = j2Ok

proc askNow*(questions: Questions): J2kStatus {.raises: [].} =
  ## Asks a question between two of those that are due, for long steps that charge no work.
  ask(questions.stop)

proc postpone*(questions: var Questions, work: int64) {.inline, raises: [].} =
  ## Tells that the last `work` units charged are still to be done. `finished` tells when they
  ## are, in pieces. What it has not told by the next `askWhenDue` without `ahead` counts as done.
  questions.ahead = work

proc finished*(
    questions: var Questions, budget: Budget, work: int64
): J2kStatus {.raises: [].} =
  ## Tells that so many of the postponed units are done, and asks when a question is due.
  questions.ahead -= work
  result = questions.askWhenDue(budget, questions.ahead)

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
