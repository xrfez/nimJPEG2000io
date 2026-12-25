# nimJPEG2000io

A JPEG 2000 decoder in plain Nim: bytes in, pixels out, for input that cannot be trusted

This version tells what a picture is, from its headers. It does not give pixels yet.

- Reads JP2 files, bare codestreams, and JPX files whose first picture is given as in a JP2 file. All from
  memory, with the standard library only.
- No call raises. A result has a status, and `describe` puts it into a sentence.
- A file cannot claim its way to a large allocation: size, memory and work have limits, which you can set.

## What is in this file?

```nim
import nimJPEG2000io

let data = readFile("photo.jp2")
let peek = peekJ2k(data.toOpenArrayByte(0, data.high))
let info = peek.info

echo info.image.width, " x ", info.image.height   # 61 x 43
echo info.components.len, " components of ", info.components[0].depth, " bits"
                                                  # 3 components of 8 bits
for space in info.colourSpaces:
  echo space.kind                                 # j2cSrgb

# The bytes of the pixels at a quarter of the width and height.
echo outputSize(info, J2kOptions(reduce: 2))      # 528
```

`peek.ok` is false for a file that is damaged or cut, or uses something this library does not decode. Then
`peek.describe` says why, for example "This decoder does not support images with multiple tiles.", and
`peek.info` still holds what the headers told: check that a list has entries before you index it.

An embedded ICC profile (`space.kind` is `j2cIcc`) is not copied: `space.iccProfile` tells its `offset` and
`len` in the bytes you gave to the call.

`J2kOptions` also chooses a region, and the limits: `maxWidth`, `maxHeight`, `maxSamples`, `maxBytes` and
`maxWork`. Zero stands for the default of each.

See the [architecture](docs/architecture.md) for how it works inside.

## Build

    nim nimRelease     # native, optimised build into bin/
    nim winRelease     # Windows .exe, cross-compiled with zig cc
    nim test           # the test suite

Dependencies are pinned in `atlas.lock`; fetch them with `atlas rep atlas.lock`.

Without Nim on your machine: [contrib/devcontainer](contrib/devcontainer/README.md) is a small container that has
what is needed, for your editor or for Docker alone.
