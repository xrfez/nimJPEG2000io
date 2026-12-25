# nimJPEG2000io

A JPEG 2000 decoder in plain Nim: bytes in, pixels out, for input that cannot be trusted

See the [architecture](docs/architecture.md).

## Build

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.

Without Nim on your machine: [contrib/devcontainer](contrib/devcontainer/README.md) is a small container that has
what is needed, for your editor or for Docker alone.
