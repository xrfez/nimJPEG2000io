"""The pictures whose wrapper changes what the samples mean: palettes (T.800 I.5.3.4, I.5.3.5)
and channel definitions (I.5.3.6). Their codestreams are compressed by OpenJPEG; the boxes round
them are written here, byte by byte. Made by tools/fixtures_opj.py.

The reference samples are those of the channels in channel order, after palette and mapping: a
definition says what a channel means and changes no sample. Each codestream alone has to give its
components back. The boxes are read again by the reader below, which has to find the same
channels and meanings in them. opj_decompress has to give the channels of the whole file: it
applies a palette, and it puts the colours that a definition names in their order, which is undone
before the comparison. Where a mapping has more rows than the palette has columns, as in
pal53direct, it leaves the rows behind those out without a word."""

import os
import struct
from typing import NamedTuple

from opj_programs import compress, pgx, picture, run, save, stored

SIZE = (17, 13)  # small: the files are many, and their samples are committed
SRGB, GREYSCALE = 16, 17  # EnumCS, T.800 Table I.10
# Typ and Asoc of T.800 Tables I.16 and I.17, and the letter of a Typ in the manifest
COLOUR, OPACITY, PREMULTIPLIED, UNSPECIFIED = 0, 1, 2, 65535
WHOLE_PICTURE, NO_COLOUR = 0, 65535
LETTERS = {COLOUR: "c", OPACITY: "o", PREMULTIPLIED: "p", UNSPECIFIED: "u"}
SUPERBOXES = {b"jp2h"}


class Wrapped(NamedTuple):
    name: str
    planes: list  # the samples of each component of the codestream
    depth: int  # of each component
    colour_space: int = SRGB
    columns: tuple = ()  # the depth of each column of the palette
    entries: tuple = ()  # the palette, a tuple of values for each entry
    mapping: tuple = ()  # (CMP, MTYP, PCOL) for each channel
    definitions: tuple = ()  # (Cn, Typ, Asoc), the rows of cdef


def channels(want):
    """The samples of each channel, and its depth: after palette and mapping."""
    if not want.mapping:
        return want.planes, [want.depth] * len(want.planes)
    found, depths = [], []
    for component, kind, column in want.mapping:
        plane = want.planes[component]
        found.append([want.entries[i][column] for i in plane] if kind else plane)
        depths.append(want.columns[column] if kind else want.depth)
    return found, depths


def meaning(definitions, count):
    """(Typ, Asoc) of each of `count` channels. Without definitions the channels are the colours
    in their order (T.800 I.5.3.6)."""
    rows = {channel: (kind, asoc) for channel, kind, asoc in definitions}
    return [rows.get(c, (COLOUR, c + 1)) for c in range(count)]


def box(kind, *content):
    content = b"".join(content)
    return struct.pack(">I4s", 8 + len(content), kind) + content


def image_header(want):
    width, height = SIZE
    # T.800 I.5.3.1: HEIGHT, WIDTH, NC, BPC, C = 7, UnkC, IPR
    return box(b"ihdr", struct.pack(">IIHBBBB", height, width, len(want.planes), want.depth - 1,
                                    7, 0, 0))


def colour(space, approximation):
    return box(b"colr", struct.pack(">BBBI", 1, 0, approximation, space))  # METH 1: enumerated


def palette(want):
    """pclr (T.800 I.5.3.4) and cmap (I.5.3.5); nothing without a palette."""
    if not want.entries:
        return b""
    values = b"".join(value.to_bytes((depth + 7) // 8, "big")
                      for entry in want.entries for value, depth in zip(entry, want.columns))
    head = struct.pack(">HB", len(want.entries), len(want.columns))
    table = box(b"pclr", head, bytes(depth - 1 for depth in want.columns), values)
    return table + box(b"cmap", *(struct.pack(">HBB", *row) for row in want.mapping))


def definitions(want):
    if not want.definitions:
        return b""
    rows = (struct.pack(">HHH", *row) for row in want.definitions)
    return box(b"cdef", struct.pack(">H", len(want.definitions)), *rows)


def file_bytes(want, codestream):
    """The file of the picture: T.800 I.2.2, the signature, ftyp, jp2h and jp2c."""
    signature = box(b"jP  ", b"\r\n\x87\n")
    file_type = box(b"ftyp", b"jp2 ", struct.pack(">I", 0), b"jp2 ")
    header = box(b"jp2h", image_header(want), colour(want.colour_space, 0), palette(want),
                 definitions(want))
    return signature + file_type + header + box(b"jp2c", codestream)


def boxes(data, under=""):
    """(path, content) of the boxes in `data`, those of a superbox after it."""
    found, at = [], 0
    while at < len(data):
        length, kind = struct.unpack_from(">I4s", data, at)
        assert 8 <= length <= len(data) - at, (under, kind)
        content = data[at + 8:at + length]
        found.append((under + kind.decode(), content))
        if kind in SUPERBOXES:
            found += boxes(content, under + kind.decode() + "/")
        at += length
    return found


def only(found, kind):
    """The content of the box of the type `kind`, wherever it is, or None."""
    contents = [content for path, content in found if path.split("/")[-1] == kind]
    assert len(contents) <= 1, kind
    return contents[0] if contents else None


def palette_read(content):
    """The depths of the columns and the entries of a pclr box."""
    entries, count = struct.unpack_from(">HB", content)
    depths = [(b & 0x7F) + 1 for b in content[3:3 + count]]
    assert all(b < 0x80 for b in content[3:3 + count]), "a signed column"
    at, found = 3 + count, []
    for _ in range(entries):
        entry = []
        for depth in depths:
            size = (depth + 7) // 8
            entry.append(int.from_bytes(content[at:at + size], "big"))
            at += size
        found.append(tuple(entry))
    assert at == len(content), "bytes behind the palette"
    return depths, found


def boxes_say(found, planes, depth):
    """The channels that the boxes make of the components `planes`, their depths and what each
    means, read from the boxes alone."""
    depths = [depth] * len(planes)
    table, mapping = only(found, "pclr"), only(found, "cmap")
    assert (table is None) == (mapping is None), "T.800 I.5.3.4: a palette comes with a mapping"
    if table is not None:
        columns, entries = palette_read(table)
        made, depths = [], []
        for at in range(0, len(mapping), 4):
            component, kind, column = struct.unpack_from(">HBB", mapping, at)
            plane = planes[component]
            made.append([entries[i][column] for i in plane] if kind else plane)
            depths.append(columns[column] if kind else depth)
        planes = made
    rows = []
    definition = only(found, "cdef")
    if definition is not None:
        count, = struct.unpack_from(">H", definition)
        assert len(definition) == 2 + 6 * count, "cdef"
        rows = [struct.unpack_from(">HHH", definition, 2 + 6 * i) for i in range(count)]
    return planes, depths, meaning(rows, len(planes))


def decompressed(folder, file, stem):
    """(depth, samples) of every component that opj_decompress gives for a file."""
    for old in os.listdir(folder):
        if old.startswith(stem):
            os.remove(os.path.join(folder, old))
    run(folder, "opj_decompress", "-i", file, "-o", stem + ".pgx")
    names = sorted((n for n in os.listdir(folder) if n.startswith(stem)),
                   key=lambda n: (len(n), n))
    found = [pgx(folder, n) for n in names]
    assert all(not signed and (width, height) == SIZE for _, signed, width, height, _ in found)
    return [(depth, samples) for depth, _, _, _, samples in found]


def check_whole(folder, file, made, depths, meanings, read):
    """Stops unless opj_decompress gives the first `read` channels, the colours in the order of
    their associations."""
    found = decompressed(folder, file, "whole")
    assert len(found) == read, (file, len(found))
    for c, (kind, asoc) in enumerate(meanings[:read]):
        at = asoc - 1 if kind == COLOUR else c
        assert found[at] == (depths[c], made[c]), (file, "channel", c)


def make(out, folder, want):
    """Writes a picture and its samples to `out` and returns its manifest line."""
    stream = want.name + ".j2k"
    compress(folder, stream, want.planes, SIZE, want.depth)
    alone = decompressed(folder, stream, "alone")
    assert alone == [(want.depth, plane) for plane in want.planes], want.name
    with open(os.path.join(folder, stream), "rb") as f:
        data = file_bytes(want, f.read())
    file = want.name + ".jp2"
    save(folder, file, data)
    made, depths = channels(want)
    meanings = meaning(want.definitions, len(made))
    found = boxes(data)
    assert boxes_say(found, want.planes, want.depth) == (made, depths, meanings), want.name
    # OpenJPEG takes as many rows of cmap as the palette has columns: of pal53direct, whose
    # third channel is mapped directly, it gives the two from the palette
    check_whole(folder, file, made, depths, meanings,
                len(want.columns) if want.columns else len(made))
    return written(out, want.name, file, data, made, depths, meanings)


def written(out, name, file, data, made, depths, meanings):
    deepest = max(depths)
    save(out, file, data)
    samples = [value for pixel in zip(*made) for value in pixel]
    save(out, name + ".r0.raw", stored(samples, deepest))
    bits = 8 if deepest <= 8 else 16
    layout = ":".join(f"u{depth}@1x1" for depth in depths)
    said = ":".join(f"{LETTERS[kind]}{asoc}" for kind, asoc in meanings)
    width, height = SIZE
    return (f"{file} {name}.r0.raw {width} {height} {len(made)} {bits} 0 exact {layout} {said}")


def plane(depth, channel=0):
    return picture(*SIZE, depth, False, channel)


def index_plane(entries, depth=8):
    """Indices that name every one of `entries` entries, and no other."""
    found = [value % entries for value in plane(depth)]
    found[:entries] = range(entries)
    return found


def table(entries, *columns):
    """A palette of `entries` entries: each column of its own depth, its values all different
    from those of the other columns in the same entry."""
    return tuple(
        tuple((i * 37 + c * 91 + 5) % (1 << depth) if depth <= 8 else
              (i * 131 + c * 517 + 300) % (1 << depth)
              for c, depth in enumerate(columns))
        for i in range(entries))


def from_one(columns):
    """A mapping of component 0 to every column of the palette."""
    return tuple((0, 1, column) for column in range(columns))


def indexed(name, entries, columns, depth=8, **others):
    return Wrapped(name, [index_plane(entries, depth)], depth, columns=columns,
                   entries=table(entries, *columns), mapping=from_one(len(columns)), **others)


def palettes():
    direct = Wrapped("pal53direct", [index_plane(16), plane(8, 1)], 8, columns=(8, 8),
                     entries=table(16, 8, 8), mapping=((0, 1, 0), (0, 1, 1), (1, 0, 0)))
    return [
        indexed("pal53rgb", 200, (8, 8, 8)),
        indexed("pal53grey", 64, (8,), colour_space=GREYSCALE),
        indexed("pal53depths", 32, (8, 12, 8)),
        indexed("pal53index4", 10, (8, 8, 8), depth=4),
        direct,
    ]


def colours_then(last):
    """The rows of three colours in their order and of a fourth channel, `last` = (Typ, Asoc)."""
    return ((0, COLOUR, 1), (1, COLOUR, 2), (2, COLOUR, 3), (3, *last))


BLUE_GREEN_RED = ((0, COLOUR, 3), (1, COLOUR, 2), (2, COLOUR, 1))


def four_planes():
    return [plane(8, c) for c in range(4)]


def premultiplied():
    """Colours already multiplied by their opacity (T.800 I.5.3.6, equation I-5)."""
    *colours, opacity = four_planes()
    colours = [[(s * a + 127) // 255 for s, a in zip(found, opacity)] for found in colours]
    return colours + [opacity]


def channel_definitions():
    return [
        Wrapped("rgb53bgr", [plane(8, c) for c in range(3)], 8, definitions=BLUE_GREEN_RED),
        Wrapped("rgb53alpha", four_planes(), 8,
                definitions=colours_then((OPACITY, WHOLE_PICTURE))),
        Wrapped("rgb53premultiplied", premultiplied(), 8,
                definitions=colours_then((PREMULTIPLIED, WHOLE_PICTURE))),
        Wrapped("rgb53unspecified", four_planes(), 8,
                definitions=colours_then((UNSPECIFIED, NO_COLOUR))),
        indexed("pal53bgr", 8, (8, 8, 8), definitions=BLUE_GREEN_RED),
    ]


def pictures(out, folder):
    return [make(out, folder, want) for want in palettes() + channel_definitions()]
