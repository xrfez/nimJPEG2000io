## For the tests that start programs from several threads: a program's output and error output in
## one, without a handle closed twice.

import std/[os, osproc]

proc execJoined*(
    args: openArray[string], workingDir: string
): tuple[output: string, exitCode: int] =
  ## Runs the program `args[0]`, looked for in PATH too, with the other `args`, to its end.
  ##
  ## On POSIX not with `poStdErrToStdOut`: `startProcess` then gives both outputs one descriptor
  ## (lib/pure/osproc.nim of Nim 2.4.4, line 1061) and `close` closes it twice (lines 1213 to
  ## 1228). Between the two another thread can get that number for a file or pipe of its own,
  ## which is then closed under it. So the shell that `execCmdEx` starts there joins the two. On
  ## Windows `execCmdEx` starts no shell, and `close` asks first whether the two differ (line 801).
  let command = quoteShellCommand(args)
  when defined(windows):
    execCmdEx(command, {poStdErrToStdOut, poUsePath}, workingDir = workingDir)
  else:
    execCmdEx(command & " 2>&1", {poUsePath}, workingDir = workingDir)
