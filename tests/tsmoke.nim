## The package's public entry point compiles and answers: a first user, who sees nothing but
## `import nimJPEG2000io`, asks about the worked example of T.800 J.10.
## Without the calls it does not compile; seen to fail with the sample sizes swapped, and with
## `written` left at zero. Also with `pixelSpacing` not filled, with a picture spaced 2 by 2
## told in points of the reference grid, and with `refusal` refusing that picture.

import nimJPEG2000io

const Example = [
  0xFF'u8, 0x4F, 0xFF, 0x51, 0, 0x29, 0, 0, 0, 0, 0, 1, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 1, 0, 0, 0, 9, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 7, 1, 1, 0xFF, 0x5C, 0, 7,
  0x40, 0x40, 0x48, 0x48, 0x50, 0xFF, 0x52, 0, 12, 0, 0, 0, 1, 0, 1, 4, 4, 0, 1, 0xFF,
  0x90, 0, 10, 0, 0, 0, 0, 0, 0x1E, 0, 1, 0xFF, 0x93, 0xC7, 0xD4, 0x0C, 1, 0x8F, 0x0D,
  0xC8, 0x75, 0x5D, 0xC0, 0x7C, 0x21, 0x80, 0x0F, 0xB1, 0x76, 0xFF, 0xD9,
]

proc main*() =
  let peek = peekJ2k(Example)
  doAssert peek.ok and peek.status == j2Ok, peek.describe
  doAssert peek.info.image == J2kRect(width: 1, height: 9)
  doAssert peek.info.pixelSpacing == 1 and peek.info.output == peek.info.image
  doAssert peek.info.wrapper == j2wCodestream
  doAssert peek.info.components[0].depth == 8 and not peek.info.components[0].signed
  doAssert outputSize(peek.info) == 9

  let half = J2kOptions(reduce: 1)
  doAssert outputSize(peek.info, half) == 5
  doAssert peekJ2k(Example, half).info.output.height == 5

  var pixels = newSeq[byte](outputSize(peek.info))
  let picture = decodeJ2k(Example, pixels)
  doAssert picture.ok and picture.written == pixels.len, picture.describe
  doAssert pixels == @[101'u8, 103, 104, 105, 96, 97, 96, 102, 109]

  # The lower half at half the size, with a decoder that is used again.
  var decoder: J2kDecoder
  let part = J2kOptions(region: J2kRect(y: 4, width: 1, height: 5), reduce: 1)
  doAssert decoder.decodeJ2k(Example, pixels, half).written == 5
  let lower = pixels[2 .. 4]
  doAssert decoder.decodeJ2k(Example, pixels, part).written == 3
  doAssert pixels[0 .. 2] == lower

  # The same picture with its one component spaced 2 by 2 has half as many pixels a side.
  const SpacingAt = 43 # XRsiz and YRsiz (T.800 A.5.1).
  var spaced = Example
  spaced[SpacingAt] = 2
  spaced[SpacingAt + 1] = 2
  let sparse = peekJ2k(spaced)
  doAssert sparse.ok and sparse.info.pixelSpacing == 2
  doAssert sparse.info.image == J2kRect(width: 1, height: 9)
  doAssert sparse.info.output == J2kRect(width: 1, height: 5)
  doAssert outputSize(sparse.info) == 5
  # Its one sample covers one pixel: the grid of pixels is its own.
  let channel = sparse.info.outputChannels[0]
  doAssert channel.xRepeat == 1 and channel.yRepeat == 1
  doAssert decoder.decodeJ2k(spaced, pixels).written == 5

  doAssert peekJ2k([1'u8, 2, 3]).status == j2NotJpeg2000

when isMainModule:
  main()
