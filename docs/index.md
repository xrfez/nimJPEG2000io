# nimJPEG2000io: documentation

A JPEG 2000 decoder in plain Nim. The [README](../README.md) says what it is for and what it decodes.

| You want to ... | Read |
|---|---|
| load a picture from a file or bytes in memory | [Decode a picture](guide/decode.md), [pixels.nim](../examples/pixels.nim), [memory.nim](../examples/memory.nim) |
| identify a picture from its headers | [identify.nim](../examples/identify.nim) |
| show a small preview, or a part of a large picture | [Preview or part](guide/preview.md), [thumbnail.nim](../examples/thumbnail.nim), [region.nim](../examples/region.nim) |
| decode a file that you do not trust, or a cut or damaged one | [A file you do not trust](guide/untrusted.md), [untrusted.nim](../examples/untrusted.nim) |
| know what it cannot do, what the words of a file mean, what a status means, which mistakes are easy | [Limits, errors and mistakes](limits.md) |
| look up a type, a proc, a constant or a feature name | [The API](api.md) |
| change the library, or know how it works inside | [Architecture](architecture.md) |
