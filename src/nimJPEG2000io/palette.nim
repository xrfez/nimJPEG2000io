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
  ## Tells whether `lookUpRow` can read the column that `source` names: a depth of 1 to 38,
  ## and all its bytes inside each entry. Any numbers can be asked about.
  if source.depth notin 1 .. 38 or palette.entryBytes < 0:
    result = false
  else:
    result =
      source.offset >= 0 and source.offset <= palette.entryBytes - source.valueBytes

proc lookUp(
    Stored: typedesc,
    inputBytes: static int,
    indices, values: openArray[byte],
    entryBytes: int,
    source: ChannelSource,
    bytes: var openArray[byte],
    step: int,
) =
  ## `lookUpRow` for values that take `inputBytes` in the file and `Stored` in the output.
  let first = int(source.offset)
  let mask = high(Stored) shr (8 * sizeof(Stored) - int(source.depth))
  let sign = Stored(
    if source.signed:
      1'u64 shl (source.depth - 1)
    else:
      0
  )
  {.push boundChecks: off, overflowChecks: off.}
  for i in 0 ..< indices.len div IndexBytes:
    var index: uint16
    littleEndian16(addr index, addr indices[i * IndexBytes])
    let at = int(index) * entryBytes + first
    var padded: Stored
    when inputBytes == 1:
      padded = values[at]
    elif inputBytes == 2:
      bigEndian16(addr padded, addr values[at])
    elif inputBytes == 3:
      padded =
        uint32(values[at]) shl 16 or uint32(values[at + 1]) shl 8 or
        uint32(values[at + 2])
    elif inputBytes == 4:
      bigEndian32(addr padded, addr values[at])
    else:
      var lowBytes: uint32
      bigEndian32(addr lowBytes, addr values[at + 1])
      padded = uint64(values[at]) shl 32 or uint64(lowBytes)
    # The value lies in the low bits. Taking the sign bit away twice extends it.
    let value = ((padded and mask) xor sign) - sign
    when Stored is byte:
      bytes[i * step] = value
    elif Stored is uint16:
      littleEndian16(addr bytes[i * step], addr value)
    elif Stored is uint32:
      littleEndian32(addr bytes[i * step], addr value)
    else:
      littleEndian64(addr bytes[i * step], addr value)
  {.pop.}

proc lookUpRow*(
    indices, values: openArray[byte],
    entryBytes: int,
    source: ChannelSource,
    bytes: var openArray[byte],
    step: int,
) {.raises: [].} =
  ## Writes the value that each of `indices` selects from the column of `source`, one every
  ## `step` bytes from the start of `bytes`. A value takes one byte up to 8 bits,
  ## two up to 16, four up to 32 and eight up to 38. Multi-byte values are little-endian,
  ## extended by their sign or by zeros.
  ## `values` are those of the palette.
  ##
  ## The second half of a pair, and it checks nothing itself. Call it only when both `fits`
  ## have accepted the palette and the source, with `values` the bytes that the palette's span
  ## names, every index below the number of entries, and `bytes` with room for all.
  if source.depth <= 8:
    lookUp(byte, 1, indices, values, entryBytes, source, bytes, step)
  elif source.depth <= 16:
    lookUp(uint16, 2, indices, values, entryBytes, source, bytes, step)
  elif source.depth <= 24:
    lookUp(uint32, 3, indices, values, entryBytes, source, bytes, step)
  elif source.depth <= 32:
    lookUp(uint32, 4, indices, values, entryBytes, source, bytes, step)
  else:
    lookUp(uint64, 5, indices, values, entryBytes, source, bytes, step)
