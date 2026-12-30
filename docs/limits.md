# Limits, errors and mistakes

## What it cannot do

| It does not | Do this instead |
|---|---|
| write JPEG 2000 | Use another program, such as OpenJPEG's `opj_compress`. |
| decode Part 2 coding extensions, Motion JPEG 2000, JPM, JP3D, High-throughput JPEG 2000 or [JPX outside the supported subset](../README.md#what-is-refused) | Use a decoder that supports the file's features. |
| show CMYK, Lab or an unsupported colour or opacity layout as RGB or RGBA (`j2fDisplayChannels`), or apply an ICC profile | Ask for `j2pStored`. Check `info.colourSpaces` for `j2cCmyk`, `j2cLab` or an ICC profile, and convert the samples with colour management when needed. |
| blend a picture with opacity over a background | The opacity is a channel of its own: [blend it yourself](guide/decode.md#opacity). |
| decode directly from a stream | Read the stream into memory and pass the bytes to `decodeJ2k`. For a regular file, use `readJ2kFile` to decode or `peekJ2kFile` to inspect its headers. |
| give you XML or UUID boxes | Read those boxes with another program. |
| show a JPX file's later layers or codestreams | Only the first picture is decoded, when it is one whole codestream. |
| keep the smallest value of a 38-bit sample in a single reversible 5/3 coefficient without a colour transform: Part 1 allows at most 37 magnitude bit-planes | Expect that sample to be one higher than in the source picture. If you make the file yourself, avoid the smallest value or use the reversible colour transform, which can keep it. |

A refusal has the status `j2UnsupportedFeature`, and `describe` names the feature where it is known. All names
are those of [`J2kFeature`](api.md); `j2fUnspecified` stands for a feature without one, such as an unknown file
brand. `peekJ2k` tells it before you allocate anything.

A JPM brand reports `j2fJpm`. JP2 compatibility or a supported JPX first picture lets
the file open. A codestream signals `j2fJp3d` through an NSI marker in the main header,
or through the Part 10 bit of CAP when Rsiz announces CAP. An earlier header refusal keeps
its feature name.

A damaged file is not always noticed. JPEG 2000 has no checksum, so a changed byte often gives wrong pixels
with the status `j2Ok`. If you must know that the bytes are whole, check a hash of your own.

## Words of the file

- **Tile**: a rectangle of the picture coded on its own, with its own data. Any number is read. When
  a partial picture is returned, `J2kResult.gaps` locates unwritten tiles in output pixels. A stored
  channel is zero wherever it would show a sample of such a tile, which can extend past the tile edge.
  RGB and RGBA clear every channel in each gap, giving black and transparent pixels respectively.
- **Tile-part**: a piece of a tile's data with a header of its own. A tile can be split into up to 255, for
  example one for each quality layer. Any number is read.
- **Quality layer**: a part of the coded data that adds detail to the whole picture. Any number is read.
- **Precinct**: a rectangle of one resolution level, whose packets are kept together. Any size is read.
- **Packet order**: the order in which the packets follow each other in the file. This library reads
  LRCP (layer, resolution, component, precinct), RLCP (resolution, layer, component, precinct),
  RPCL (resolution, position, component, layer), PCRL (position, component, resolution, layer),
  and CPRL (component, position, resolution, layer).
  At a reduced size an RLCP or RPCL tile reads packets through the highest wanted resolution.
  PCRL and CPRL read to the end of each requested tile at every output size. RPCL, PCRL and CPRL
  need 88 bytes of position tables and heap per component and visited resolution, plus 8 bytes
  per component and visited resolution slot for the precinct state offsets when there are several layers.
  Setup and advancing the heap count toward `maxWork`.
- **Change of packet order** (POC): a tile can give its packets in several volumes, each with an order of its
  own and limits for layers, resolutions and components. A volume brings what those before it left out. Such a
  tile is read to its end at every output size, with 2 more bytes for each precinct. Packets that a volume
  passes over count toward `maxWork`. Packets that no volume holds are not in the file: the tile lacks their detail,
  with the status `j2Ok`. When bytes of the tile are left behind the last volume, the status is `j2BadPacket`.
- **SOP and EPH**: markers that a file can have before each packet and behind each packet header. They are read
  and checked, but a damaged tile is not taken up again at the next one: it ends at the fault.
- **Packet headers that stand apart** (PPM, PPT): a file can keep the headers of its packets in its main header
  or in those of tile-parts. They are read. Where a tile has them in several segments they are joined, and their
  bytes count toward `maxBytes`. When they end before the last packet that is needed, the status is `j2CutData`.
  The same status applies when the data for a wanted packet end after the first byte of an SOP marker.
  Bytes left over behind it are not looked at.
- **Code-block**: a rectangle of one band of the picture, coded on its own. A block has at most
  1,024 samples per side and 4,096 samples in all. Its data can be cut into many segments (TERMALL and
  BYPASS); every style of Part 1 is read.

- **Region of interest** (RGN): a part of the picture whose detail comes first in the file, by the Maxshift
  method. It is read, and where the region lies is not told. A block of it has up to 255 bit-planes more, and
  each pass over them counts toward `maxWork`. This is not the `region` of the options.
- **Settings of single components** (COC, QCC): a component can have levels, a quantisation and a wavelet of its
  own, in the whole picture or in one tile. Lossless components come out exactly, also beside lossy ones. A tile
  with both wavelets needs up to 8 more bytes for each sample of its largest component and about 8,200 for each
  component. The three components of a component transform must have one wavelet: anything else is `j2BadHeader`.

## Statuses

`written` gives the byte count of the whole output or zero. With zero bytes written, a caller-supplied
buffer keeps its contents and a `J2kImage` clears its pixels. The status gives the outcome and
distinguishes a successful empty region from a failure.

| Status | What happened | Is there a picture? | What to do |
|---|---|---|---|
| `j2Ok` | It worked. | Yes. A region so small that it holds no pixel has `written` 0. | Use it. |
| `j2NotJpeg2000` | The bytes are no JPEG 2000 file. | No. | Check which file or stream you read. |
| `j2BadBox` | The wrapper of a JP2 or JPX file holds a value that cannot be. | No. | Get the file again. |
| `j2BadHeader` | A header of the picture holds a value that cannot be. | Sometimes: usable tiles are shown when another has invalid settings, or when part of the file is damaged. | Look at `written`. Get the file again. |
| `j2BadPacket` | A piece of the coded picture is damaged. | Often. | Look at `written`. Show it as damaged, or reject it. |
| `j2CutData` | The file ends before a required length, a tile or an announced part is missing, or packet bytes run out without meeting the shortening rule below. | Often: blurred, in one flat tone, or 0 where a tile is missing. | Look at `written`. Get the whole file. |
| `j2DamagedData` | A part of the picture fails its own check. Only some files carry such checks. | Often. | Look at `written`. Show it as damaged, or reject it. |
| `j2UnsupportedFeature` | The file or requested pixel layout uses a feature named in `feature`. | No. | Try `j2pStored` for a refused display layout, or a decoder that supports the file's features. |
| `j2InvalidRequest` | The options are wrong for this picture: see [mistakes](#common-mistakes). | No. | Fix the options. |
| `j2LimitReached` | The picture or the work passes a limit of your options. | Only when it has several tiles and some were decoded before: the others are 0. | Look at `written`. Ask for less (`reduce`, `region`), or raise the limit if you trust the file. |
| `j2BufferTooSmall` | `dst` is shorter than the output. | No. | Make it `outputSize` bytes. |
| `j2IoFailed` | The file call could not open or read a regular file, or its size changed during the read. | No. | Check the path and read permissions, or retry once the file is complete. |
| `j2Stopped` | Your `stop` callback returned true. | As for `j2LimitReached`. | Nothing, you asked for it. |

T.800 B.11 allows a tile to omit bytes from the end of its packets. A decode reports
`info.incomplete` when it runs out of packet bytes in the tile's last part, all the tile's
announced parts and part lengths are present, and the codestream ends at an EOC marker.
The status is `j2Ok` if there is no fault. A damaged packet header that makes packets overrun
the last part can look the same as a shortened tile.
A tile whose packet headers stand apart (PPM, PPT) is never this case: data that end before its last wanted packet are `j2CutData`, whatever those headers still hold.

A last part with Psot zero runs to EOC and can qualify. If a bare codestream has no EOC
and the decoder runs out of wanted packet bytes, it reports `j2CutData`. A bare
codestream missing only EOC can still decode with `j2Ok` and `info.incomplete` false.

## Common mistakes

**Options changed after the buffer was made.** The size depends on `atLeast`, `reduce`, `region` and `pixels`.
With `atLeast`, pass `outputSize` the info from a peek with the same `atLeast` and `region`.

```nim fragment
# wrong
var pixels = newSeq[byte](outputSize(peek.info))
let picture = decodeJ2k(bytes, pixels, J2kOptions(reduce: 1)) # the width is not the peeked one

# right
let options = J2kOptions(reduce: 1)
var pixels = newSeq[byte](outputSize(peek.info, options))
let picture = decodeJ2k(bytes, pixels, options)
# picture.info.output has the width and height of what is in `pixels`.
```

**Guessing the buffer size.** A decoded sample can take up to eight bytes, and a picture can have any number of channels.

```nim fragment
# wrong
var pixels = newSeq[byte](width * height * 3)

# right
var pixels = newSeq[byte](outputSize(peek.info, options))
```

`outputSize` returns 0 when no pixels would come of it, for example when the picture passes `maxSamples`.
Give it the same options as the decode, so that it knows your limits.

**`reduce` above the levels of the picture.** The status is `j2InvalidRequest`.

```nim fragment
# wrong
let options = J2kOptions(reduce: 8)

# right
let options = J2kOptions(reduce: min(8, peek.info.mainLevels.int))
```

A tile or a component can have fewer levels than `mainLevels`. A peek with your options tells.
Use `atLeast` to choose by size and let the decoder respect the available levels. A positive
`atLeast` requires `reduce: 0`. A negative value for either option gives `j2InvalidRequest`.

**0 as "no limit" or "nothing allowed".** A limit of 0 is the default limit, so a `J2kOptions()` has
`DefaultMaxWidth`, `DefaultMaxHeight`, `DefaultMaxSamples`, `DefaultMaxBytes` and `DefaultMaxWork`
([values](api.md)). A limit can be raised, not turned off. A negative one is `j2InvalidRequest`.

**Not looking at `written` when `ok` is false.** A cut or damaged file often still gives a picture.

```nim fragment
# wrong: throws away what was decoded
if not picture.ok: quit picture.describe

# right
if picture.written == 0: quit picture.describe
if not picture.ok: echo "Only part of the picture: ", picture.describe
```

The same holds before the decode: a peek of a cut file is not `ok`, and the decode can still give a picture.

**Showing stored samples as RGB.** Three stored channels can be sYCC. Ask for `j2pRgb8` or `j2pRgba8` to convert them.

```nim fragment
# wrong
let picture = decodeJ2k(data, image)
saveAsRgb(image.pixels)

# right
let picture = decodeJ2k(data, image, J2kOptions(pixels: j2pRgb8))
if picture.written > 0:
  saveAsRgb(image.pixels)
```

A bare codestream names no colour space: what its channels mean, you have to know.

**Taking the first three channels for R, G and B.** A file can store them as B, G, R, or opacity before the
colours. `info.channels` says which is which.

```nim fragment
# wrong
let red = pixels[at]

# right
var red = 0
for channel in info.channels:
  if channel.kind == j2chColour and channel.association == 1:
    let place = info.outputChannels[int(channel.index)]
    red = sample(pixels, at + int(place.offset), place)
```

[Which channel is which](guide/decode.md#which-channel-is-which) has the loop for all three, and `sample`.

**A reduced size of a picture with a palette.** Its colours can be wrong. The file stores numbers of palette
entries, and the smaller sizes in it hold averages of those numbers, made by the program that wrote the file.
The average of entries 2 and 8 is entry 5, which can be any colour. When `info.paletteEntries` is above 0,
decode at full size and scale the colours down yourself. `atLeast` keeps any picture that uses
a palette at full resolution, including a picture whose other channels store samples directly.

```nim fragment
let peek = peekJ2k(bytes)
let options = J2kOptions(reduce: (if peek.info.paletteEntries > 0: 0 else: 2))
var pixels = newSeq[byte](outputSize(peek.info, options))
let picture = decodeJ2k(bytes, pixels, options)
```

**Measuring or shipping a debug build.** Plain `nim c` makes one. Build with `-d:release` for speed with
Nim's runtime checks enabled. [The README](../README.md#pixels-from-a-file) names the other flags.

## What a hostile file can cost

A file of a few hundred bytes can claim billions of pixels. What it can cost you:

- **The output buffer.** Use `J2kImage` to let the decoder size it, or use `outputSize` to size your own.
  `maxSamples` bounds it. A stored sample takes one byte through 8 bits, two through 16 bits, four
  through 32 bits, or eight through 38 bits.
- **The memory of the operation.** `maxBytes` counts workspace, including the lists in `info` and the
  stored-pixel buffer used for display conversion. A request of several tiles reserves 32 bytes per
  tile for `gaps`, in a peek too. Towards `maxWork` it counts at most 510 units per tile, and one unit
  per stored channel.
  The list is allocated only when a gap has pixels.
  `readJ2kFile` and `peekJ2kFile` also count the file size before
  reading it, and `readJ2kBytes` counts nothing else. The first two and `decodeJ2k` into a `J2kImage` count the requested output bytes. `peekJ2k` does not:
  such a decode counts `outputSize` bytes more. Outside the operation's budget are caller-supplied byte
  buffers, the storage that a `J2kImage` keeps from a larger picture and the memory that a kept
  `J2kDecoder` holds between calls.
  See [`J2kOptions.maxBytes`](api.md). The 16 to 19 bytes a sample there, and 8 without a level,
  are for one wavelet. A tile with both takes more: up to 8 more bytes for each sample of its
  largest component, above.
- **Time.** Set a deadline with `stop`, for a peek as well as for a decode. It is asked again and again while
  the tiles of a picture are checked and while it is decoded;
  [`J2kOptions.stop`](api.md) says when, and in which steps it is not. `maxWork` bounds the work as well, in
  units of the library's own, not in seconds. A unit takes 5 to 11 nanoseconds, measured on 2026-12-25 with
  `-d:release` on one desktop processor. With the default limit and no `stop`, a file of 80 kB made to be slow
  kept a decode busy for 23 seconds, and one of 0.9 MB with 65,025 tiles a peek for 37 seconds.

To set the limits, start from the largest picture your program needs. `maxSamples` is its width times height
times its channels, after reduction and region selection. For RGB and RGBA that is the larger count of the stored
and the display channels, and for `j2pComponents` the number of components alone. The samples are
counted in pixels: a picture whose components are all spaced 2 by
2 has a quarter as many as its points. `maxWidth` and `maxHeight` bound the size the file claims in points
(`info.image`), also when you ask for a small view of it. [A file you do not trust](guide/untrusted.md) is a
whole program.

Leave `maxWork` at its default, unless you raise `maxSamples` above its own: then set `maxWork` to 64 times
your `maxSamples`, as the defaults are. Whole pictures took up to 28 units a sample at 8 bits and 52 at 16
bits. Do not work out a lower limit from the size of a view: it refuses honest files. A small view can take
hundreds of units a sample, because each code-block it touches is decoded whole, and packets outside it are
read too.

## Lossy pictures on different processors

A picture coded with the 9/7 wavelet is computed with floating-point numbers. Its samples can differ in a
last bit between processors or compiler settings. Do not compare them byte for byte across machines. The 5/3
wavelet uses whole numbers only.

## Keeping a `J2kDecoder`

A kept `J2kDecoder` saves little, and holds memory that no limit counts: see [`J2kDecoder`](api.md#j2kdecoder).
