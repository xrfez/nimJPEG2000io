# A file you do not trust

No call raises on any input. What is left to you: say how much a file may cost, and look at what came back.
What the example asserts is true when `photo.jp2` is `tests/fixtures/rgb53.jp2`; for a file of your own, take
`load` alone.

```nim
import std/monotimes, std/times
import nimJPEG2000io

proc load(data: openArray[byte], seconds: int): (J2kResult, seq[byte]) =
  ## Decodes with limits for a program that shows pictures of up to 4 million pixels.
  let deadline = getMonoTime() + initDuration(seconds = seconds)
  let options = J2kOptions(
    maxWidth: 20_000,
    maxHeight: 20_000,
    maxSamples: 4_000_000 * 3,
    maxBytes: 384 * 1024 * 1024, # up to 28 bytes a sample
    stop: proc(): bool {.gcsafe, raises: [].} =
      getMonoTime() > deadline,
  )
  let peek = peekJ2k(data, options)
  # Not `peek.ok`: a cut file is not ok, and can still give a picture.
  let size = outputSize(peek.info, options)
  if size == 0:
    result = (peek, @[])
  else:
    var pixels = newSeq[byte](size)
    let picture = decodeJ2k(data, pixels, options)
    if picture.written == 0:
      pixels = @[]
    result = (picture, pixels)

let text = readFile("photo.jp2")
var data = newSeq[byte](text.len)
for i, c in text:
  data[i] = byte(c)

# The file as it is.
let (whole, pixels) = load(data, seconds = 10)
doAssert whole.ok, whole.describe
doAssert whole.written == pixels.len

# Half of the file: a picture still, with less detail.
let (cut, cutPixels) = load(data[0 ..< data.len div 2], seconds = 10)
doAssert cut.status == j2CutData
doAssert cut.written == pixels.len
doAssert cutPixels != pixels

# Too little of it for a picture.
let (stump, none) = load(data[0 ..< 100], seconds = 10)
doAssert stump.status == j2CutData
doAssert stump.written == 0 and none.len == 0

# Not a picture at all.
var junk = data
junk[0] = 0xff
doAssert load(junk, seconds = 10)[0].status == j2NotJpeg2000

# A deadline that has passed.
doAssert load(data, seconds = -1)[0].status == j2Stopped

# A limit that this picture passes.
var small = newSeq[byte](pixels.len)
let refused = decodeJ2k(data, small, J2kOptions(maxBytes: 1000))
doAssert refused.status == j2LimitReached and refused.written == 0
```

## What comes out

For each file a status and, when `written` is not 0, a whole output buffer. What a cut or damaged file leaves
of the picture:

- `written` is the full size of the output. No byte of it is older than the call.
- Where data is missing, the picture is blurred, or shows the middle of the range where nothing is known.
- A tile cut right behind its header gives one flat tone.
- When another tile was written, `gaps` locates missing tiles, tiles with invalid settings, and tiles left
  after a stop or a limit. The rectangles are in output pixels, relative to the output's top left corner.
  They include pixels where any channel repeats a sample across a tile edge. RGB clears them to black
  and RGBA to transparent black. Stored and component
  output clear the missing samples in each channel separately.
- Invalid settings of a requested tile give `j2BadHeader`, whatever else is cut, missing or damaged. If no
  other requested tile can be read, `written` is 0 and the buffer keeps its previous contents.
- An unsupported feature refuses the whole picture and is named in `feature`. In a picture of
  several tiles, one on a tile that is still checked is told before invalid settings of another tile,
  and so are a limit, a stop and a request that is not valid. A tile skipped for invalid settings
  can leave an unsupported feature of that tile untold.

After `readJ2kFile` fills `image`, a viewer can leave the missing tiles open:

```nim fragment
if picture.written > 0:
  view.draw(image)
  for gap in picture.gaps:
    view.leaveOpen(gap.x, gap.y, gap.width, gap.height)
```

The deadline holds for both calls. A peek decodes nothing, but it checks every tile that you ask for, and a
file of 1 MB can claim 65,000 of them.

The example leaves `maxWork` at its default and bounds the time with `stop`. A lower `maxWork` can refuse
honest files, above all when you ask for a small part of a picture.

`reduce`, `region` and the limits are described in [Preview or part](preview.md) and in
[limits](../limits.md#what-a-hostile-file-can-cost).

## What can go wrong

- A damaged file can decode with `j2Ok` and wrong pixels: JPEG 2000 has no checksum.
- A limit that is too low refuses honest files with `j2LimitReached`. A decode can reach `maxBytes` or
  `maxWork` after a peek said `j2Ok`.
- A step that has begun is finished, so a call can end later than your deadline by the time of one step.
  [`J2kOptions.stop`](../api.md) names the steps.
- A `J2kDecoder` that you keep holds memory that no limit counts.
