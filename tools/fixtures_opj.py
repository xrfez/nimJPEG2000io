"""Makes the reference pictures of other depths, signs and samplings in tests/fixtures, and those
of tile-parts, precincts, changes of progression order, code-block styles, resync markers, packed
packet headers, regions of interest, palettes, channel definitions and JPX files
(tools/fixtures_jp2.py), with OpenJPEG's own programs (opj_compress, opj_decompress, opj_dump;
library 2.5.0). Run by hand; the tests only read what is committed:

    python3 tools/fixtures_opj.py tests/fixtures

It adds its lines to manifest.txt and keeps those of other tools. tools/fixtures.py writes that
file anew, so run this one after it.

What OpenJPEG cannot do, and what the pictures look like because of it:

- opj_compress takes one depth and one sign for all components of a raw file: "-F
  <width>,<height>,<ncomp>,<bitdepth>,{s,u}@<dx1>x<dy1>:...". So a picture of components of
  different depths and signs is spliced here from pictures of one component each, and
  opj_decompress has to give every component of it back exactly.
- A raw file of 31x23 samples of an odd depth is refused ("Error: invalid raw image
  parameters"), so the pictures of 1 and 7 bits, and those of mixed depths, are 31x22.
- Of a raw file with subsampled components opj_compress reads width * height / (dx * dy)
  samples, rounded down, for each, although the component holds more. The samples it does not
  read are 0 in the picture.
- Of a raw file for a picture that does not begin at 0, opj_compress takes rows as long as those of
  one that does. A component with a sample less in a row then lacks the last one of each.
- opj_decompress turns components spaced like YCbCr into RGB, so those pictures are decoded
  one component at a time (-c).
- opj_decompress writes a signed sample to a raw file without its sign bits above the depth;
  they are put back here.
- Left out: precincts of 2x2 at every resolution. For "-c [2,2],[2,2],[2,2]" opj_compress says
  "Cannot encode tile". "-c [2,2]" alone halves them to 1x1 at a resolution above the lowest:
  opj_compress says "Size of code block data exceeds system limits", or opj_decompress refuses
  what it wrote with "Invalid precinct size".
- Left out: a change of progression order after some of the layers, as "-POC
  T1=0,0,1,3,3,RLCP/T1=0,0,2,3,3,CPRL". opj_compress reports no error, but of a volume that
  overlaps an earlier one it writes no packet, only an empty tile-part, and opj_decompress
  gives other samples. So the volumes here are apart in resolutions and components, and each
  holds both layers.
- opj_compress writes a change of order into a tile-part header only. For rgb53pocmain it is
  moved from there to the main header here.
- opj_compress has no option for packed packet headers (PPM, PPT). They are moved out of the
  packets here, and opj_decompress has to give the same samples.
- Left out: PPT segments numbered from 0 in each of two tile-parts of one tile. Zppt only orders
  the segments of one header (T.800 A.7.5), but opj_decompress joins those of all parts of a tile
  by their numbers and says "Zppt 0 already read". So in grey53pptparts the first tile-part of a
  tile holds the headers of both.
- opj_compress shifts every coefficient of a component given to -ROI, so it writes no
  background beside a region; grey53roiwholecomponent is such a picture, and a decoder that
  ignores RGN gives its samples too. For the other four a picture without RGN is given one and
  every second code-block with data is made background: the headers of its packets are written
  anew with more zero bit-planes, and the bodies stay. opj_decompress has to give the computed
  samples, with the 9/7 wavelet samples near them, and other ones without the RGN or with a shift one less.
- Left out: a shift that needs more than 31 bit-planes. opj_compress writes "-ROI c=0,U=24", but
  opj_decompress says "unsupported bpno_plus_one = 32 >= 31" and "Failed to decode".
"""

import os
import struct
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True  # no __pycache__ beside the tools

import fixtures_jp2  # noqa: E402
from opj_programs import (RESOLUTIONS, check_header, compress, decode, pgx,  # noqa: E402
                          picture, reduced, run, samples_between, save, stored, take, values)
from packet_headers import (band_grids, layers_of_blocks, new_bands, read_header,  # noqa: E402
                            write_header)

VERSION = "2.5.0"
WIDTH, HEIGHT = 31, 23  # odd, so that every level of the wavelet has an uneven split
DEPTHS = (1, 2, 4, 7, 10, 12, 16)
TILES = ["-t", "40,40", "-d", "5,3"]  # four tiles, each of another size
MIXED = ((8, False), (12, True), (5, False))  # depth and sign of each component

# the markers of T.800 Table A.2 that are looked for or written here
SOC, SOT, SOP, EPH, SOD, EOC = 0xFF4F, 0xFF90, 0xFF91, 0xFF92, 0xFF93, 0xFFD9
SIZ, COD, QCD, QCC, PLT, POC = 0xFF51, 0xFF52, 0xFF5C, 0xFF5D, 0xFF58, 0xFF5F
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


def one_component(out, folder, depth, signed, wavelet):
    width, height = WIDTH, HEIGHT - (depth % 2)
    source = picture(width, height, depth, signed)
    sign = "s" if signed else "u"
    name = f"grey{wavelet}{sign}{depth}"
    save(folder, "source.rawl", stored(source, depth))
    irreversible = ["-I"] if wavelet == "97" else []
    run(folder, "opj_compress", "-i", "source.rawl", "-o", name + ".j2k", "-n", RESOLUTIONS,
        "-F", f"{width},{height},1,{depth},{sign}@1x1", *irreversible)
    layout = [(depth, signed, 1, 1)]
    check_header(folder, name + ".j2k", layout)
    decoded = decode(folder, name + ".j2k", depth, signed)
    assert min(source) == (-(1 << (depth - 1)) if signed else 0), name
    assert max(source) - min(source) == (1 << depth) - 1, name
    if wavelet == "53":
        assert decoded == source, name
    kind = "exact" if decoded == source else "lossy"
    return take(out, folder, name, decoded, width, height, layout, kind)


def subsampled(out, folder, name, spacings, wavelet="53", size=(WIDTH, HEIGHT), *options,
               origin=(0, 0)):
    """Three 8-bit components, at least one of them smaller than the picture. `origin` is where
    the options put the picture on the reference grid."""
    width, height = size
    source, raw = [], b""
    for channel, (dx, dy) in enumerate(spacings):
        # as many as a picture at 0 has, which is what opj_compress takes from the file
        across, down = -(-width // dx), -(-height // dy)
        read = width * height // (dx * dy)
        samples = picture(across, down, 8, False, channel)
        samples[read:] = [0] * (across * down - read)
        # the largest value was in the last sample, which may be one that is not read
        samples[1] = 255
        # elsewhere it can have a column and a row less (T.800 B-12), which are the last ones
        columns, rows = samples_between(origin[0], width, dx), samples_between(origin[1], height, dy)
        source.append([samples[y * across + x] for y in range(rows) for x in range(columns)])
        raw += bytes(samples[:read])
    save(folder, "source.rawl", raw)
    layout = ":".join(f"{dx}x{dy}" for dx, dy in spacings)
    irreversible = ["-I"] if wavelet == "97" else []
    run(folder, "opj_compress", "-i", "source.rawl", "-o", name + ".j2k", "-n", RESOLUTIONS,
        "-F", f"{width},{height},3,8,u@{layout}", "-mct", "0", *irreversible, *options)
    return finish_subsampled(out, folder, name, spacings, source, size, origin)


def all_spaced(out, folder, name):
    """Three 8-bit components all spaced 2x2: opj_compress -s on a PPM of their size."""
    across, down = -(-WIDTH // 2), -(-HEIGHT // 2)
    source = [picture(across, down, 8, False, channel) for channel in range(3)]
    pixels = bytes(value for pixel in zip(*source) for value in pixel)
    save(folder, "source.ppm", f"P6\n{across} {down}\n255\n".encode() + pixels)
    run(folder, "opj_compress", "-i", "source.ppm", "-o", name + ".j2k", "-n", RESOLUTIONS,
        "-s", "2,2", "-mct", "0")
    return finish_subsampled(out, folder, name, [(2, 2)] * 3, source)


def finish_subsampled(out, folder, name, spacings, source, size=(WIDTH, HEIGHT), origin=(0, 0)):
    """The lines of the whole picture and of it reduced. Only the 9/7 wavelet may lose samples."""
    layout = [(8, False, dx, dy) for dx, dy in spacings]
    check_header(folder, name + ".j2k", layout)
    planes = [decode(folder, name + ".j2k", 8, False, c) for c in range(len(spacings))]
    assert planes == source or "97" in name, name
    kind = "exact" if planes == source else "lossy"
    samples = [value for plane in planes for value in plane]
    return [take(out, folder, name, samples, *size, layout, kind, origin),
            *reduced(out, folder, name, *size, layout, kind, origin)]


def subsampled_tiles(out, folder):
    """Nine tiles whose seams lie between the samples of the wider components, in a picture that
    begins before the first of these."""
    origin = (5, 3)
    tiles = ["-d", "5,3", "-T", "2,1", "-t", "17,13"]
    lines = []
    for wavelet in ("53", "97"):
        for kind, spacings in (("sub2x2", [(1, 1), (2, 2), (2, 2)]),
                               ("sub2x1", [(1, 1), (2, 1), (2, 1)]),
                               ("all2x2", [(2, 2)] * 3)):
            lines += subsampled(out, folder, f"rgb{wavelet}{kind}tiles", spacings, wavelet,
                                (41, 31), *tiles, origin=origin)
    return lines


def splice(folder, name, files, spacings):
    """Writes one codestream of the components in `files`: pictures of one component, one tile,
    one precinct a resolution, order LRCP and the same coding options, with PLT segments."""
    headers, parts = zip(*(codestream(folder, file) for file in files))
    headers = [dict(header) for header in headers]
    assert all(header[COD] == headers[0][COD] for header in headers), name
    assert all(len(part) == 1 for part in parts), name
    layers, levels = struct.unpack_from(">H", headers[0][COD], 2)[0], headers[0][COD][5]
    # T.800 A.5.1: 36 bytes about the grid, the number of components, then 3 bytes for each
    grid = headers[0][SIZ][:34]
    components = b"".join(
        header[SIZ][36:37] + bytes(spacing) for header, spacing in zip(headers, spacings))
    header = [
        segment(SIZ, grid + struct.pack(">H", len(files)) + components),
        segment(COD, headers[0][COD]),
        segment(QCD, headers[0][QCD]),
    ]
    # the exponents of the sub-bands follow from the depth, so each other component has its own
    header += [segment(QCC, bytes([c]) + headers[c][QCD]) for c in range(1, len(files))]
    planes = [packets(part[0]) for part in parts]
    assert all(len(plane) == layers * (levels + 1) for plane in planes), name
    # T.800 B.12.1.1: layer, then resolution, then component
    body = marker(SOD) + b"".join(packet for step in zip(*planes) for packet in step)
    start = segment(SOT, struct.pack(">HIBB", 0, 12 + len(body), 0, 1))
    save(folder, name + ".j2k",
         marker(SOC) + b"".join(header) + start + body + marker(EOC))


def mixed(out, folder, name, spacings):
    """Three components of different depths and signs, each compressed alone and then spliced."""
    width, height = WIDTH, HEIGHT - 1  # a raw file of 31x23 samples of 5 bits is refused
    layout = [(*channel, *spacing) for channel, spacing in zip(MIXED, spacings)]
    source, files = [], []
    for channel, (depth, signed, dx, dy) in enumerate(layout):
        across, down = -(-width // dx), -(-height // dy)
        samples = picture(across, down, depth, signed, channel)
        source.append((depth, signed, across, down, samples))
        save(folder, "source.rawl", stored(samples, depth))
        files.append(f"component{channel}.j2k")
        run(folder, "opj_compress", "-i", "source.rawl", "-o", files[-1], "-n", RESOLUTIONS,
            "-F", f"{across},{down},1,{depth},{'s' if signed else 'u'}@1x1", "-r", "3,1", "-PLT")
    splice(folder, name, files, spacings)
    check_header(folder, name + ".j2k", layout)
    if all(spacing == (1, 1) for spacing in spacings):
        run(folder, "opj_decompress", "-i", name + ".j2k", "-o", "decoded.pgx")
        decoded = [pgx(folder, f"decoded_{c}.pgx") for c in range(len(layout))]
        samples = [value for pixel in zip(*(plane[4] for plane in decoded)) for value in pixel]
    else:
        decoded = []
        for c in range(len(layout)):
            run(folder, "opj_decompress", "-i", name + ".j2k", "-c", str(c), "-o", "only.pgx")
            decoded.append(pgx(folder, "only_0.pgx"))
        samples = [value for plane in decoded for value in plane[4]]
    assert decoded == source, name
    lines = [take(out, folder, name, samples, width, height, layout, "exact")]
    if any(spacing != (1, 1) for spacing in spacings):
        lines += reduced(out, folder, name, width, height, layout, "exact")
    return lines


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


def order_in_main_header(folder, file):
    """Moves the change of progression order (POC) of the first tile-part to the end of the main
    header, where it holds for every tile without one of its own (T.800 A.6.6)."""
    header, (first, *others) = codestream(folder, file)
    own, at = segments(first, 0, SOD)
    moved = [s for s in own if s[0] == POC]
    assert len(moved) == 1, file
    kept = [s for s in own if s[0] != POC]
    changed = tile_part(first, kept, first[at + 2:])
    write_codestream(folder, file, header + moved, [changed, *others])


def take_turns(folder, file):
    """Puts part 0 of every tile first, then part 1 of every tile, and so on. Each tile-part is
    moved whole, so its SOT stays right."""
    _, parts = codestream(folder, file)
    with open(os.path.join(folder, file), "rb") as f:
        data = f.read()
    header = data[:len(data) - 2 - sum(map(len, parts))]
    # T.800 A.4.2: Isot is in bytes 4 and 5 of a tile-part, TPsot in byte 10
    turns = sorted(parts, key=lambda part: (part[10], part[4:6]))
    assert turns != parts, file
    save(folder, file, header + b"".join(turns) + marker(EOC))


def arranged(out, folder, name, channels, *options, size=(61, 43), depth=8, change=None, origin=(0, 0),
             kind="exact"):
    """A picture of unsigned components, coded and its packets arranged as the options say, and
    then the file changed by `change`. The samples of an exact one are the source, those of a
    lossy one what opj_decompress gives, which is near the source."""
    width, height = size
    source = [picture(width, height, depth, False, channel) for channel in range(channels)]
    compress(folder, name + ".j2k", source, size, depth, *options)
    if change:
        change(folder, name + ".j2k")
    layout = [(depth, False, 1, 1)] * channels
    check_header(folder, name + ".j2k", layout)
    for part in codestream(folder, name + ".j2k")[1]:
        _, at = segments(part, 0, SOD)
        assert at + 2 < len(part), f"{name}: a tile-part without packets"
    # a raw file holds one component after another, the reference samples are interleaved
    decoded = decode(folder, name + ".j2k", depth, False)
    wanted = [value for plane in source for value in plane]
    if kind == "exact":
        assert decoded == wanted, name
    else:
        assert max(abs(a - b) for a, b in zip(decoded, wanted, strict=True)) <= 2, name
    count = width * height
    planes = [decoded[start:start + count] for start in range(0, len(decoded), count)]
    samples = [value for pixel in zip(*planes) for value in pixel]
    return take(out, folder, name, samples, width, height, layout, kind, origin)


def arrangements(out, folder):
    """Tile-parts, precincts and changes of progression order."""
    by_resolution = [*TILES, "-p", "RLCP", "-TP", "R"]
    layers = ["-r", "3,1"]
    # first resolution, first component, layers, end of resolutions and of components, order
    three_volumes = ["-POC", "T1=0,0,2,2,3,RLCP/T1=2,0,2,3,1,LRCP/T1=2,1,2,3,3,CPRL"]
    lines = [
        arranged(out, folder, "rgb53tpr", 3, *by_resolution),
        arranged(out, folder, "rgb53tpl", 3, *TILES, *layers, "-p", "LRCP", "-TP", "L"),
        arranged(out, folder, "rgb53tpc", 3, *TILES, "-p", "CPRL", "-TP", "C"),
        arranged(out, folder, "rgb53tpturns", 3, *by_resolution, change=take_turns),
        # one tile: a part for each layer, and one for each resolution of each layer
        arranged(out, folder, "rgb53onetpl", 3, "-d", "5,3", *layers, "-TP", "L"),
        arranged(out, folder, "rgb53onetpr", 3, "-d", "5,3", *layers, "-TP", "R"),
        # the highest resolution first
        arranged(out, folder, "grey53prec", 1, "-d", "5,3", "-b", "16,16",
                 "-c", "[64,32],[8,16],[4,8]"),
        arranged(out, folder, "grey53prectiny", 1, "-d", "5,3", "-b", "16,16",
                 "-c", "[16,16],[8,8],[2,2]"),
        arranged(out, folder, "rgb53poc2", 3, *TILES, *layers,
                 "-POC", "T1=0,0,2,2,3,RLCP/T1=2,0,2,3,3,CPRL"),
        arranged(out, folder, "rgb53poc3", 3, *layers, *three_volumes),
        arranged(out, folder, "rgb53pocmain", 3, *layers, *three_volumes,
                 change=order_in_main_header),
    ]
    for name in ("rgb53tpr", "rgb53tpturns", "rgb53tpc"):
        lines += reduced(out, folder, name, 61, 43, [(8, False, 1, 1)] * 3, "exact",
                         origin=(5, 3))
    return lines


def position_pictures(out, folder):
    """Offset tiles and three precinct sizes, including different component spacings."""
    origin = (5, 3)
    layout = [(8, False, 1, 1)] * 3
    options = ["-d", "5,3", "-T", "2,1", "-t", "47,39", "-b", "8,8",
               "-c", "[32,16],[8,16],[4,4]", "-r", "4,1"]
    name = "rgb53rpclparts"
    lines = [arranged(out, folder, name, 3, *options, "-p", "RPCL", "-TP", "R", size=(88, 64),
                      origin=origin)]
    lines += reduced(out, folder, name, 88, 64, layout, "exact", origin)
    lines += subsampled(out, folder, "rgb53rpclsubtiles", [(1, 1), (2, 2), (2, 1)],
                        "53", (88, 64), *options, "-p", "RPCL", origin=origin)
    lines += subsampled(out, folder, "rgb53pcrlsubtiles", [(1, 1), (2, 2), (2, 1)],
                        "53", (88, 64), *options, "-p", "PCRL", origin=origin)
    lines += subsampled(out, folder, "rgb53cprlsubparts", [(1, 1), (2, 2), (2, 1)],
                        "53", (88, 64), *options, "-p", "CPRL", "-TP", "C", origin=origin)
    return lines


def reduced_position_jp2(out, folder, order):
    """Reduced samples of the position-ordered JP2 pictures made by tools/fixtures.py."""
    lines = []
    for wavelet, kind in (("53", "exact"), ("97", "lossy")):
        name = f"rgb{wavelet}{order}"
        file = name + ".jp2"
        path = os.path.join(out, file)
        if not os.path.exists(path):
            continue
        for r in (1, 2):
            run(folder, "opj_decompress", "-i", os.path.abspath(path), "-r", str(r),
                "-o", "rgb.pgx")
            width, height = (samples_between(0, side, 1 << r) for side in (61, 43))
            planes = [pgx(folder, f"rgb_{c}.pgx") for c in range(3)]
            assert all(plane[:4] == (8, False, width, height) for plane in planes), file
            samples = bytes(s for pixel in zip(*(plane[4] for plane in planes)) for s in pixel)
            raw = f"{name}.r{r}.raw"
            save(out, raw, samples)
            lines.append(f"{file} {raw} {width} {height} 3 8 {r} {kind}")
    return lines


def packet_data(folder, file):
    """What follows SOD in the only tile-part."""
    _, (part,) = codestream(folder, file)
    return part[segments(part, 0, SOD)[1] + 2:]


def styled(out, folder, name, style, *options, size=(31, 40)):
    """A grey picture of 12 bits whose code-blocks have the style `style` (T.800 Table A.19). It
    has more than the four coded bit-planes after which the bypass begins."""
    line = arranged(out, folder, name, 1, *options, "-M", str(style), size=size, depth=12)
    source = [picture(*size, 12, False)]
    compress(folder, "plain.j2k", source, size, 12, *options)
    assert packet_data(folder, name + ".j2k") != packet_data(folder, "plain.j2k"), name
    if "-r" in options:
        header = dict(codestream(folder, name + ".j2k")[0])
        layers = layers_of_blocks(header[SIZ], header[COD], packet_data(folder, name + ".j2k"))
        assert layers and all(found == [0, 1] for found in layers), (name, layers)
    return line


def block_styles(out, folder):
    """Each style of the code-blocks alone, the pairs that change each other's meaning, and all
    of them."""
    bypass, reset, termall, causal, pterm, segsym = 1, 2, 4, 8, 16, 32
    # The bands of the first level have the rows 15 to 34 and 14 to 33, so blocks of 16 rows, which
    # are counted from row 0, leave some of 1, 2 and 3 rows at the edges.
    place = ["-d", "5,29"]
    small = [*place, "-b", "16,16"]
    large = [*place, "-b", "64,64"]
    layers = ["-r", "3,1"]
    every = bypass + reset + termall + causal + pterm + segsym
    return [
        styled(out, folder, "grey53bypass", bypass, *small),
        styled(out, folder, "grey53reset", reset, *small),
        styled(out, folder, "grey53termall", termall, *small),
        styled(out, folder, "grey53causal", causal, *small),
        styled(out, folder, "grey53pterm", pterm, *small),
        styled(out, folder, "grey53segsym", segsym, *small),
        styled(out, folder, "grey53bypasstermall", bypass + termall, *small),
        styled(out, folder, "grey53resettermall", reset + termall, *small),
        styled(out, folder, "grey53termallcausal", termall + causal, *small),
        styled(out, folder, "grey53termallpterm", termall + pterm, *small),
        styled(out, folder, "grey53allstyles", every, *small),
        styled(out, folder, "grey53bypass64", bypass, *large),
        styled(out, folder, "grey53causal64", causal, *large),
        # no wavelet level, so the whole picture is one block of the largest size
        styled(out, folder, "grey53allstyles64", every, "-n", "1", size=(64, 64)),
        styled(out, folder, "grey53bypasslayers", bypass, *large, *layers),
        styled(out, folder, "grey53termalllayers", termall, *large, *layers),
    ] + styled_tiles(out, folder, "grey53bypasstiles", bypass) + styled_tiles(
        out, folder, "grey53termallparts", termall, *layers, "-TP", "L")


def styled_tiles(out, folder, name, style, *options):
    """A grey picture of 12 bits in four small tiles whose code-blocks have the style `style`, and
    its samples at a half and a quarter of the size."""
    size, origin = (31, 23), (5, 3)
    line = arranged(out, folder, name, 1, "-t", "20,20", "-d", "5,3", "-b", "16,16", *options,
                    "-M", str(style), size=size, depth=12, origin=origin)
    return [line, *reduced(out, folder, name, *size, [(12, False, 1, 1)], "exact", origin)]


def resync_markers(out, folder):
    """SOP before each packet, EPH after each packet header (T.800 A.8)."""
    size, layers = (WIDTH, HEIGHT), ["-r", "3,1"]
    return [
        arranged(out, folder, "grey53sop", 1, "-SOP", size=size),
        arranged(out, folder, "grey53eph", 1, "-EPH", size=size),
        arranged(out, folder, "grey53sopeph", 1, "-SOP", "-EPH", *layers, size=size),
        # the packets of a tile are counted on from its first tile-part to its second
        arranged(out, folder, "grey53sopephtiles", 1, "-SOP", "-EPH", *layers, *TILES,
                 "-TP", "L"),
    ]


def taken_apart(part, eph):
    """The packet headers and the packet bodies of a tile-part made with -EPH and -PLT. The headers
    keep their EPH only when `eph` says so. SOP stays with the body (T.800 A.8.1)."""
    headers, bodies = [], []
    for packet in packets(part):
        # EPH ends the header; no header holds such a pair of bytes (T.800 B.10.1)
        start = 6 if packet.startswith(marker(SOP)) else 0
        end = packet.index(marker(EPH))
        headers.append(packet[start:end + 2 if eph else end])
        bodies.append(packet[:start] + packet[end + 2:])
    return headers, bodies


def cut_in_two(pieces, headers):
    """The joined `pieces` in two, cut before the longest of `headers`, which are some of them,
    where the header before it ends: every PPM and PPT segment has to end with a completed one
    (T.800 A.7.4, A.7.5)."""
    before = pieces.index(max(headers, key=len)) - 1
    assert before >= 0 and pieces[before] in headers, "no header ends before the longest one"
    at = sum(map(len, pieces[:before + 1]))
    data = b"".join(pieces)
    return [data[:at], data[at:]]


def numbered(code, pieces):
    """PPM or PPT segments: each starts with its number, Zppm or Zppt."""
    return [(code, bytes([i]) + piece) for i, piece in enumerate(pieces)]


def without_eph(header):
    """A main header whose COD says that no EPH is used (bit 2 of Scod, T.800 Table A.13)."""
    return [(code, bytes([body[0] & ~4]) + body[1:] if code == COD else body)
            for code, body in header]


def packed_in_tile_parts(folder, file, split=False, eph=False, early=False):
    """Moves the packet headers into PPT segments (T.800 A.7.5): one a tile-part, or two. With
    `early` the first tile-part of a tile holds the headers of all its parts, as A.7.5 allows. The
    PLT segments, which measured the whole packets, go."""
    header, parts = codestream(folder, file)
    taken = [taken_apart(part, eph) for part in parts]
    changed = []
    for part, (headers, bodies) in zip(parts, taken):
        # T.800 A.4.2: Isot is in bytes 4 and 5 of a tile-part, TPsot in byte 10
        if early:
            headers = [h for other, (of_other, _) in zip(parts, taken)
                       if part[10] == 0 and other[4:6] == part[4:6] for h in of_other]
        pieces = cut_in_two(headers, headers) if split else [b"".join(headers)]
        pieces = [piece for piece in pieces if piece]
        own = [s for s in segments(part, 0, SOD)[0] if s[0] != PLT]
        changed.append(tile_part(part, own + numbered(PPT, pieces), b"".join(bodies)))
    write_codestream(folder, file, header if eph else without_eph(header), changed)


def packed_in_main_header(folder, file):
    """Moves the packet headers of all tile-parts into two PPM segments of the main header (T.800
    A.7.4), and drops EPH and PLT."""
    header, parts = codestream(folder, file)
    changed, runs, every = [], [], []
    for part in parts:
        headers, bodies = taken_apart(part, False)
        # Nppm, the length of this tile-part's headers, stands before them
        runs += [struct.pack(">I", sum(map(len, headers))), *headers]
        every += headers
        own = [s for s in segments(part, 0, SOD)[0] if s[0] != PLT]
        changed.append(tile_part(part, own, b"".join(bodies)))
    write_codestream(folder, file, without_eph(header) + numbered(PPM, cut_in_two(runs, every)),
                     changed)


def packed_headers(out, folder):
    """Packet headers apart from the packets, in the tile-parts or in the main header."""
    options = ["-r", "3,1", "-EPH", "-PLT"]
    return [
        arranged(out, folder, "grey53ppt", 1, *options, *TILES, change=packed_in_tile_parts),
        arranged(out, folder, "grey53pptsplit", 1, *options, size=(WIDTH, HEIGHT),
                 change=lambda folder, file: packed_in_tile_parts(folder, file, split=True,
                                                                  eph=True)),
        arranged(out, folder, "grey53pptparts", 1, *options, *TILES, "-TP", "L",
                 change=lambda folder, file: packed_in_tile_parts(folder, file, early=True)),
        arranged(out, folder, "grey53pptsop", 1, *options, *TILES, "-SOP",
                 change=packed_in_tile_parts),
        arranged(out, folder, "grey53ppm", 1, *options, *TILES, "-TP", "L",
                 change=packed_in_main_header),
    ]


def most_planes(header):
    """The largest Mb of the bands: guard bits and exponent less 1 (T.800 E.1, equation E-2)."""
    qcd = dict(header)[QCD]
    # a step is a byte without quantisation, else two, and starts with the exponent (Table A.28)
    exponents = qcd[1:] if qcd[0] & 31 == 0 else qcd[1::2]
    return (qcd[0] >> 5) + max(value >> 3 for value in exponents) - 1


def with_background(part, siz, cod, shifts):
    """A tile-part made with -EPH and -PLT, without either, in whose components `shifts` names
    every second code-block that has data is background: it has that many more zero bit-planes
    (T.800 H.1). A component's `shifts` entry is the shift. The bodies stay."""
    components = struct.unpack_from(">H", siz, 34)[0]
    tile = struct.unpack_from(">H", part, 4)[0]
    grids = [band_grids(siz, cod, tile, c) for c in range(components)]
    # LRCP and one layer: resolution, then component
    order = [(r, c) for r in range(cod[5] + 1) for c in range(components)]
    found = packets(part)
    assert len(found) == len(order), "not one packet a resolution and component"
    data, met, background = [], dict.fromkeys(shifts, 0), 0
    for (resolution, c), packet in zip(order, found):
        end = packet.index(marker(EPH))
        blocks, length = read_header(packet[:end], 0, new_bands(grids[c][resolution]), cod[8])
        assert length == end, "the header is not read to its end"
        if any(blocks):
            # the headers that are written anew are those read, when nothing is changed
            assert write_header(blocks, grids[c][resolution]) == packet[:end], "not rewritten"
            if c in shifts:
                for i, block in enumerate(blocks):
                    if block:
                        met[c] += 1
                        if met[c] % 2 == 0:
                            blocks[i] = block._replace(zero_planes=block.zero_planes + shifts[c])
                            background += 1
            data.append(write_header(blocks, grids[c][resolution]))
        else:
            data.append(packet[:end])
        data.append(packet[end + 2:])
    assert background and all(count > 1 for count in met.values()), "no block beside a region"
    own = [s for s in segments(part, 0, SOD)[0] if s[0] != PLT]
    return tile_part(part, own, b"".join(data))


def region(component, shift):
    """An RGN segment of the style Maxshift (T.800 A.6.3)."""
    return (RGN, bytes([component, 0, shift]))


def backgrounds(folder, file, component=0, tile=None):
    """Gives a picture made without a region of interest, with -EPH and -PLT, a background in one
    component: RGN in the main header with the largest Mb as the shift. With `tile`, that tile has
    an RGN of its own, with a shift 3 larger."""
    header, parts = codestream(folder, file)
    siz, cod = dict(header)[SIZ], dict(header)[COD]
    shift = most_planes(header)
    changed = []
    for part in parts:
        number = struct.unpack_from(">H", part, 4)[0]
        own = shift + 3 if number == tile else shift
        part = with_background(part, siz, cod, {component: own})
        if number == tile:
            found, at = segments(part, 0, SOD)
            part = tile_part(part, found + [region(component, own)], part[at + 2:])
        changed.append(part)
    write_codestream(folder, file, without_eph(header) + [region(component, shift)], changed)


def needs_shift(folder, name, depth=8):
    """Stops unless opj_decompress gives other samples for `name` with any of its RGN segments
    removed, and with its shift one less. With the file as it is they are the computed ones."""
    header, parts = codestream(folder, name + ".j2k")
    right = decode(folder, name + ".j2k", depth, False)
    tried = 0
    for where in range(1 + len(parts)):
        if where == 0:
            found, data = header, None
        else:
            found, at = segments(parts[where - 1], 0, SOD)
            data = parts[where - 1][at + 2:]
        for i, (code, body) in enumerate(found):
            if code != RGN:
                continue
            tried += 1
            for other in ([], [(RGN, body[:-1] + bytes([body[-1] - 1]))]):
                changed = found[:i] + other + found[i + 1:]
                new_header, new_parts = header, list(parts)
                if where == 0:
                    new_header = changed
                else:
                    new_parts[where - 1] = tile_part(parts[where - 1], changed, data)
                write_codestream(folder, "other.j2k", new_header, new_parts)
                got = decode(folder, "other.j2k", depth, False)
                assert got != right, (name, where, other)
    assert tried, name


def regions(out, folder):
    """Regions of interest (Maxshift, T.800 Annex H): four with a background beside the region,
    whose samples need the shift, and one whose whole component opj_compress shifted."""
    options = ["-EPH", "-PLT"]
    lines = [
        arranged(out, folder, "grey53roiwholecomponent", 1, "-ROI", "c=0,U=12",
                 size=(WIDTH, HEIGHT)),
    ]
    large, blocks = (61, 43), ["-b", "16,16"]
    for name, channels, size, made, change, kind in (
        ("grey53roi", 1, large, blocks, backgrounds, "exact"),
        ("grey53roitile", 1, large, [*blocks, *TILES],
         lambda folder, file: backgrounds(folder, file, tile=1), "exact"),
        # a smaller picture, with smaller blocks so that its bands still have several
        ("rgb53roi", 3, (WIDTH, HEIGHT), ["-b", "8,8"],
         lambda folder, file: backgrounds(folder, file, component=1), "exact"),
        ("grey97roi", 1, large, [*blocks, "-I"], backgrounds, "lossy"),
    ):
        lines.append(arranged(out, folder, name, channels, *options, *made, size=size,
                              change=change, kind=kind))
        needs_shift(folder, name)
        if name == "grey53roi":
            lines += reduced(out, folder, name, *size, [(8, False, 1, 1)], kind)
    return lines


def write_manifest(out, lines, jp2_reductions):
    path = os.path.join(out, "manifest.txt")
    ours = {line.split()[0] for line in lines}
    reduced_samples = {line.split()[1] for line in jp2_reductions}
    others = []
    if os.path.exists(path):
        with open(path) as f:
            others = [l for l in f.read().splitlines() if not l.startswith("#") and
                      l.split()[0] not in ours and l.split()[1] not in reduced_samples]
    head = [
        "# The samples are those of OpenJPEG 2.5.4 (tools/fixtures.py) or 2.5.0",
        "# (tools/fixtures_opj.py, the lines with a channel field and the reduced RLCP, RPCL, PCRL and CPRL JP2 samples).",
        "# The fields of a line:",
        "# file, samples, width, height, channels, bits stored a sample (8 or 16), resolution",
        "# levels left out, exact or lossy, for some a channel field: the channels, separated",
        "# by ':', and for some of those the place x,y of the picture on the reference grid, at",
        "# this reduction, or a field of meanings, one a channel.",
        "# A channel is u (unsigned) or s (signed, two's complement), its depth, '@', its spacing",
        "# dx x dy: it has a sample on every multiple of these from x,y on, or from 0,0 on without a",
        "# place: ceil((x + width) / dx) - ceil(x / dx) in a row. Without the channel field every",
        "# channel is unsigned, of the stored depth and spaced 1x1. 16-bit samples are",
        "# little-endian. Samples are interleaved rows; when a channel is not spaced 1x1, the",
        "# channels follow one another instead, each in its own rows.",
        "# A meaning is c (colour), o (opacity), p (premultiplied opacity) or u (unspecified), then",
        "# the association of T.800 I.5.3.6: the number of a colour, 0 for the whole picture or",
        "# 65535 for none. The samples are those of the channels, after palette and component",
        "# mapping, in channel order: a meaning moves and changes no sample.",
        "# Not OpenJPEG's output: the samples of jpx53palette.jpf and the third channel of",
        "# pal53direct.jp2 are computed by tools/fixtures_jp2.py from the palette and the mapping.",
        "# OpenJPEG passes over the palette in jpch, and gives only as many channels of a mapping as",
        "# the palette has columns; pal53direct's third channel is mapped directly, so it is left out.",
    ]
    with open(path, "w", newline="\n") as f:
        f.write("\n".join(head + others + lines + jp2_reductions) + "\n")


def main(out):
    assert f"openjp2 library v{VERSION}" in subprocess.run(
        ["opj_compress", "-h"], capture_output=True, text=True
    ).stdout, "another OpenJPEG gives other files"
    os.makedirs(out, exist_ok=True)
    lines = []
    # the programs run in a folder of their own with plain names: no path gets into a file
    with tempfile.TemporaryDirectory() as folder:
        for wavelet in ("53", "97"):
            for depth in DEPTHS:
                for signed in (False, True):
                    lines.append(one_component(out, folder, depth, signed, wavelet))
        for spacing in ((2, 2), (2, 1), (1, 2)):
            name = f"rgb53sub{spacing[0]}x{spacing[1]}"
            lines += subsampled(out, folder, name, [(1, 1), spacing, spacing])
        lines += all_spaced(out, folder, "rgb53all2x2")
        # 4:2:0 with the 9/7 wavelet: of an odd size, whose last colour samples cover one point,
        # and of an even one
        lines += subsampled(out, folder, "rgb97sub2x2", [(1, 1), (2, 2), (2, 2)], "97")
        lines += subsampled(out, folder, "rgb97sub2x2even", [(1, 1), (2, 2), (2, 2)], "97",
                            (WIDTH + 1, HEIGHT + 1))
        lines += subsampled_tiles(out, folder)
        lines += mixed(out, folder, "mixed53", [(1, 1), (1, 1), (1, 1)])
        lines += mixed(out, folder, "mixed53sub", [(1, 1), (2, 1), (2, 2)])
        lines += arrangements(out, folder)
        lines += position_pictures(out, folder)
        lines += block_styles(out, folder)
        lines += resync_markers(out, folder)
        lines += packed_headers(out, folder)
        lines += regions(out, folder)
        lines += fixtures_jp2.pictures(out, folder)
        jp2_reductions = (reduced_position_jp2(out, folder, "rpcl") +
                          reduced_position_jp2(out, folder, "pcrl") +
                          reduced_position_jp2(out, folder, "cprl"))
    write_manifest(out, lines, jp2_reductions)
    print(len(lines), "pictures")


main(sys.argv[1])
