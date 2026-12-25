## Turns a row of palette indices into the samples of a channel (T.800 I.5.3.4). The values are
## read where they lie in the caller's data.

import std/endians
import ./[channels, types]

const IndexBytes* = sizeof(uint16)
  ## Bytes of an index in a row of them, the low one first.

func valueBytes(source: ChannelSource): int64 =
  ## The whole bytes that a value of a column takes. Only for a depth of 1 to 38.
  (source.depth + 7) div 8

func fits*(palette: Palette, dataLen: int): bool {.raises: [].} =
  ## Tells whether a palette has entries and all their values lie in `dataLen` bytes.
  let values = palette.values
  if palette.entries < 1 or palette.entryBytes < 1 or values.offset < 0:
    result = false
  else:
    result =
      values.len <= int64(dataLen) - values.offset and
      palette.entries <= values.len div palette.entryBytes

func fits*(source: ChannelSource, palette: Palette): bool {.raises: [].} =
  ## Tells whether the column that `source` names lies inside each entry. Its depth has to be
  ## one that `pixelFormat` accepts.
  source.offset >= 0 and source.offset <= palette.entryBytes - source.valueBytes

proc lookUp(
    Stored: typedesc,
    indices, values: openArray[byte],
    entryBytes: int,
    source: ChannelSource,
    bytes: var openArray[byte],
    step: int,
) =
  ## `lookUpRow` for values that take as many bytes as `Stored`.
  let first = int(source.offset)
  let mask = high(Stored) shr (8 * sizeof(Stored) - int(source.depth))
  let sign = Stored(
    if source.signed:
      1 shl (source.depth - 1)
    else:
      0
  )
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< indices.len div IndexBytes:
    var index: uint16
    littleEndian16(addr index, addr indices[i * IndexBytes])
    let at = int(index) * entryBytes + first
    var padded: Stored
    when Stored is byte:
      padded = values[at]
    else:
      bigEndian16(addr padded, addr values[at])
    # The value lies in the low bits. Taking the sign bit away twice extends it.
    let value = ((padded and mask) xor sign) - sign
    when Stored is byte:
      bytes[i * step] = value
    else:
      littleEndian16(addr bytes[i * step], addr value)
  {.pop.}

proc lookUpRow*(
    indices, values: openArray[byte],
    entryBytes: int,
    source: ChannelSource,
    bytes: var openArray[byte],
    step: int,
) {.raises: [].} =
  ## Writes the value that each of `indices` selects from the column of `source`, one every
  ## `step` bytes from the start of `bytes`: little-endian, in one byte for a depth up to 8
  ## and in two up to 16, extended by its sign or by zeros. `values` are those of the palette.
  ##
  ## Nothing is checked: `fits` has accepted the palette and the source, the depth is at most
  ## 16, every index is below the number of entries, and `bytes` has room for all.
  if source.depth <= 8:
    lookUp(byte, indices, values, entryBytes, source, bytes, step)
  else:
    lookUp(uint16, indices, values, entryBytes, source, bytes, step)
