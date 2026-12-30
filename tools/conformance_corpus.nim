## Prepares the pinned T.803 conformance corpus in a dedicated checkout.

import std/[os, osproc, strtabs, strutils]

const
  CorpusUrl = "https://github.com/uclouvain/openjpeg-data"
  CorpusCommit = "39524bd3a601d90ed8e0177559400d23945f96a9"
  PendingBranch = "openjpeg-conformance-" & CorpusCommit
  InputDir* = "input" / "conformance"
  BaselineDir* = "baseline" / "conformance"

proc git(dir: string, args: varargs[string]) =
  # Repository settings inherited from a Git hook must not redirect these commands.
  let env = newStringTable(modeCaseSensitive)
  for key, value in envPairs():
    if key.toUpperAscii notin [
      "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_INDEX_FILE", "GIT_CONFIG",
      "GIT_SHALLOW_FILE",
    ]:
      env[key] = value
  let command = quoteShellCommand(@["git", "--git-dir=.git", "--work-tree=."] & @args)
  let (output, code) = execCmdEx(command, env = env, workingDir = dir)
  if code != 0:
    raise newException(IOError, "git " & args[0] & " failed: " & output.strip())

proc prepareCorpus*(dir: string) =
  ## Fetches the pinned corpus into a new or unfinished folder. Raises IOError for a
  ## destination with existing data when the corpus is absent.
  if not (dirExists(dir / InputDir) and dirExists(dir / BaselineDir)):
    if not dirExists(dir.parentDir):
      raise newException(IOError, "corpus parent folder is missing: " & dir.parentDir)
    let
      refusal = "refusing to populate corpus folder containing existing data: " & dir
      metadata = dir / ".git"
      pendingHead = "ref: refs/heads/" & PendingBranch & "\n"
    if symlinkExists(dir):
      raise newException(IOError, refusal)
    createDir(dir)
    var empty = true
    for entry in walkDir(dir, relative = true, checkDir = true):
      if entry != (pcDir, ".git"):
        raise newException(IOError, refusal)
      empty = false
    if empty:
      # The dedicated unborn branch identifies setup that stopped before checkout.
      git(dir, "init", "--template=", "--initial-branch=" & PendingBranch)
    elif not fileExists(metadata / "HEAD") or
        getFileSize(metadata / "HEAD") != pendingHead.len or
        readFile(metadata / "HEAD") != pendingHead or
        fileExists(metadata / "refs" / "heads" / PendingBranch) or
        fileExists(metadata / "packed-refs"):
      raise newException(IOError, refusal)
    git(dir, "config", "remote.origin.url", CorpusUrl)
    git(
      dir,
      "sparse-checkout",
      "set",
      InputDir.replace('\\', '/'),
      BaselineDir.replace('\\', '/'),
    )
    git(
      dir, "fetch", "--depth=1", "--filter=blob:none", "--no-tags", "origin",
      CorpusCommit,
    )
    git(dir, "checkout", "--detach", CorpusCommit)
