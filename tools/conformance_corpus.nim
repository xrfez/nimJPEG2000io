## Prepares the pinned T.803 conformance corpus in a dedicated checkout.
## A missing or empty folder is filled from a sibling checkout that is renamed into
## place only when the checkout is whole. A leftover partial folder is refused.

import std/[os, osproc, strtabs, strutils]

const
  CorpusUrl = "https://github.com/uclouvain/openjpeg-data"
  CorpusCommit = "39524bd3a601d90ed8e0177559400d23945f96a9"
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

proc fetchCorpus(dir: string) =
  createDir(dir)
  git(dir, "init", "--template=")
  git(dir, "config", "remote.origin.url", CorpusUrl)
  git(
    dir,
    "sparse-checkout",
    "set",
    InputDir.replace('\\', '/'),
    BaselineDir.replace('\\', '/'),
  )
  git(
    dir, "fetch", "--depth=1", "--filter=blob:none", "--no-tags", "origin", CorpusCommit
  )
  git(dir, "checkout", "--detach", CorpusCommit)

proc prepareCorpus*(dir: string) =
  ## Uses `dir` when both picture folders are already there. Otherwise fills a missing
  ## or empty folder from a sibling checkout named with `.part`, renamed into place only
  ## after checkout. Raises IOError for other existing data, a symbolic link where a
  ## missing or empty folder was asked for, a missing parent, or a leftover `.part`
  ## (the tool does not delete it).
  let
    place = dir.normalizedPath
    part = place & ".part"
    refusal = "refusing to populate corpus folder containing existing data: " & place
    ready = dirExists(place / InputDir) and dirExists(place / BaselineDir)
  if not ready:
    if symlinkExists(place):
      raise newException(IOError, refusal)
    if not dirExists(place.parentDir):
      raise newException(IOError, "corpus parent folder is missing: " & place.parentDir)
    if dirExists(place):
      for entry in walkDir(place, relative = true):
        raise newException(IOError, refusal & " (" & entry.path & ")")
    if symlinkExists(part) or dirExists(part) or fileExists(part):
      raise newException(IOError, "delete the unfinished corpus folder: " & part)
    fetchCorpus(part)
    if dirExists(place):
      removeDir(place)
    moveDir(part, place)
