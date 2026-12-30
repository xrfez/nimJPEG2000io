"""Codestreams of JPEG 2000 taken apart into marker segments, tile-parts and packets, and put
together again, for the tools that splice reference pictures."""

import os
import struct

from opj_programs import save

# the markers of T.800 Table A.2 that are looked for or written by the tools
SOC, SOT, SOP, EPH, SOD, EOC = 0xFF4F, 0xFF90, 0xFF91, 0xFF92, 0xFF93, 0xFFD9
SIZ, COD, COC, QCD, QCC = 0xFF51, 0xFF52, 0xFF53, 0xFF5C, 0xFF5D
PLT, POC = 0xFF58, 0xFF5F
PPM, PPT = 0xFF60, 0xFF61
RGN = 0xFF5E


def marker(code):
    return struct.pack(">H", code)


def segment(code, body):
    """A marker segment: its length counts itself and the body, not the marker."""
    return marker(code) + struct.pack(">H", len(body) + 2) + body


def segments(data, start, last):
    """The marker segments from `start` to the marker `last`, as (marker, body), and where
    `last` is."""
    found, at = [], start
    while True:
        code, = struct.unpack_from(">H", data, at)
        if code == last:
            return found, at
        length, = struct.unpack_from(">H", data, at + 2)
        found.append((code, data[at + 4:at + 2 + length]))
        at += 2 + length


def codestream(folder, file):
    """The marker segments of the main header, and each tile-part whole."""
    with open(os.path.join(folder, file), "rb") as f:
        data = f.read()
    header, at = segments(data, 2, SOT)
    parts = []
    while data[at:at + 2] == marker(SOT):
        length, = struct.unpack_from(">I", data, at + 6)
        parts.append(data[at:at + length])
        at += length
    assert data[at:] == marker(EOC), file
    return header, parts


def packets(part):
    """The packets of a tile-part, by the lengths its PLT segments give (T.800 A.7.3)."""
    header, at = segments(part, 0, SOD)
    lengths, length = [], 0
    for code, body in header:
        if code == PLT:
            for byte in body[1:]:
                length = length << 7 | byte & 0x7F
                if byte < 0x80:
                    lengths.append(length)
                    length = 0
    result, at = [], at + 2
    for length in lengths:
        result.append(part[at:at + length])
        at += length
    assert at == len(part), "the packets do not fill the tile-part"
    return result


def write_codestream(folder, file, header, parts):
    """A codestream of the marker segments of its main header, as (marker, body), and of whole
    tile-parts."""
    save(folder, file, marker(SOC) + b"".join(segment(*s) for s in header) + b"".join(parts)
         + marker(EOC))


def tile_part(part, header, data):
    """The tile-part `part` with another header and other data. The first of the segments in
    `header` is SOT, whose length of the tile-part (Psot, T.800 A.4.2) is set anew."""
    (code, start), *others = header
    assert code == SOT, part[:12]
    rest = b"".join(segment(*s) for s in others) + marker(SOD) + data
    return segment(SOT, start[:2] + struct.pack(">I", 12 + len(rest)) + start[6:]) + rest
