## tools/bench.nim passes `nim check`, so that a change in src/ cannot break it unnoticed: it is
## built only when a person measures. On Linux only, as it uses getrusage.
##
## Seen to fail with a wrong name put into tools/bench.nim.

import std/[assertions, os, osproc]

when defined(linux):
  let (output, code) = execCmdEx(
    quoteShellCommand(
      [
        getCurrentCompilerExe(), "check", "--hints:off", "--warnings:off",
        "tools/bench.nim",
      ]
    ),
    workingDir = currentSourcePath().parentDir.parentDir,
  )
  doAssert code == 0, output
