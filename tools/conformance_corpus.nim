## Prepares the pinned T.803 conformance corpus in a dedicated checkout.
## The corpus folder must not exist yet: the fetch goes into a new sibling folder, which
## is renamed into place when the checkout is whole. Nothing that is there already is
## filled, replaced or deleted.

import std/[os, osproc, strtabs, strutils]

const
  CorpusUrl = "https://github.com/uclouvain/openjpeg-data"
  CorpusCommit = "39524bd3a601d90ed8e0177559400d23945f96a9"
  InputDir* = "input" / "conformance"
    ## Where the streams and their COPYRIGHT notice lie in the corpus folder.
  BaselineDir* = "baseline" / "conformance"
    ## Where the reference pictures (PGX) lie in the corpus folder.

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

proc isTaken(path: string): bool =
  # Any kind of entry counts, also a pipe or a link that leads nowhere.
  try:
    discard getFileInfo(path, followSymlink = false)
    result = true
  except OSError:
    result = false

proc prepareCorpus*(dir: string) =
  ## Uses `dir` as it is when both picture folders are there. Otherwise `dir` must not
  ## exist: the corpus is fetched into `dir` with `.part` added and renamed when it is
  ## whole. Raises IOError when anything else is at either path or the parent folder is
  ## missing, and IOError or OSError when the fetch or the rename fails. A fetch that
  ## ended early stays at the `.part` path.
  let
    place = dir.normalizedPath
    part = place & ".part"
  if not (dirExists(place / InputDir) and dirExists(place / BaselineDir)):
    if isTaken(place):
      raise newException(
        IOError,
        "not a corpus folder: " & place & "; give a path that does not exist yet",
      )
    if not dirExists(place.parentDir):
      raise newException(IOError, "corpus parent folder is missing: " & place.parentDir)
    if isTaken(part) or existsOrCreateDir(part):
      raise newException(
        IOError,
        part & " is in the way; if it is an unfinished fetch of this tool, delete it; " &
          "else choose another folder",
      )
    fetchCorpus(part)
    if isTaken(place):
      raise newException(
        IOError, place & " appeared during the fetch; the fetched corpus is at " & part
      )
    # Not moveDir: where the system refuses the rename because a folder has appeared,
    # its fallback on Windows copies into that folder. moveFile renames a folder too, and
    # fails; at most an empty folder is replaced (POSIX).
    moveFile(part, place)
