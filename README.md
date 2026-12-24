# nimJPEG2000io

A JPEG 2000 decoder in plain Nim: bytes in, pixels out, for input that cannot be trusted

The internal modules share status codes with user-readable messages.
A single budget tracks live memory, work, and output samples against caller limits.
Reads stay within byte spans over caller-owned buffers.
See the [architecture](docs/architecture.md).

## Build

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.
