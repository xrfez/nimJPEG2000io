# nimJPEG2000io

A JPEG 2000 decoder in plain Nim: bytes in, pixels out, for input that cannot be trusted

The entropy decoder tables define the arithmetic coder states and coefficient
contexts for JPEG 2000 Part 1.

## Build

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.
