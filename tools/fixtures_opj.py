"""Makes the reference pictures of other depths, signs and samplings in tests/fixtures, and those
of tile-parts, precincts, changes of progression order, code-block styles, resync markers, packed
packet headers and regions of interest, with OpenJPEG's own programs (opj_compress,
opj_decompress, opj_dump; library 2.5.0). Run by hand; the tests only read what is committed:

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
- Left out: PPT segments in two tile-parts of one tile. T.800 A.7.5 counts Zppt within a
  header, so each starts at 0, but opj_decompress says "Zppt 0 already read". So in
  grey53pptparts the first tile-part of a tile holds the headers of both.
- opj_compress shifts every coefficient of a component given to -ROI, so it writes no
  background beside a region; grey53roiwholecomponent is such a picture, and a decoder that
  ignores RGN gives its samples too. For the other three a picture without RGN is given one and
  every second code-block with data is made background: the headers of its packets are written
  anew with more zero bit-planes, and the bodies stay. opj_decompress has to give the computed
  samples, and other ones without the RGN or with a shift one less.
- Left out: a shift that needs more than 31 bit-planes. opj_compress writes "-ROI c=0,U=24", but
  opj_decompress says "unsupported bpno_plus_one = 32 >= 31" and "Failed to decode".
"""

import os
import re
import struct
import subprocess
import sys
import tempfile

VERSION = "2.5.0"
WIDTH, HEIGHT = 31, 23  # odd, so that every level of the wavelet has an uneven split
RESOLUTIONS = "3"
DEPTHS = (1, 2, 4, 7, 10, 12, 16)
TILES = ["-t", "40,40", "-d", "5,3"]  # four tiles, each of another size
MIXED = ((8, False), (12, True), (5, False))  # depth and sign of each component

# the markers of T.800 Table A.2 that are looked for or written here
SOC, SOT, SOP, EPH, SOD, EOC = 0xFF4F, 0xFF90, 0xFF91, 0xFF92, 0xFF93, 0xFFD9
SIZ, COD, QCD, QCC, PLT, POC = 0xFF51, 0xFF52, 0xFF5C, 0xFF5D, 0xFF58, 0xFF5F
PPM, PPT = 0xFF60, 0xFF61
RGN = 0xFF5E


def run(folder, *command):
    """The output of an OpenJPEG program run in `folder`; stops when it fails."""
    done = subprocess.run(command, cwd=folder, capture_output=True, text=True)
    said = done.stdout + done.stderr
    if done.returncode != 0:
        sys.exit(f"{' '.join(command)}\n{said}")
    return said


def picture(width, height, depth, signed, channel=0):
    """Ramps, a hard edge, noise, and the smallest and largest value of the depth; the same on
    every run."""
    span = (1 << depth) - 1
    lowest = -(1 << (depth - 1)) if signed else 0
    seed, samples = 1 + channel, []
    for y in range(height):
        for x in range(width):
            seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
            ramp = (x * (3 + channel) + y * (5 - channel)) * (span + 1) // 128
            value = (ramp + (seed >> 16) % (span // 16 + 2)) % (span + 1)
            if width // 4 <= x < width // 2 and height // 4 <= y < height // 2:
                value = span * 2 // 3
            samples.append(lowest + value)
    samples[0], samples[-1] = lowest, lowest + span
    return samples


def stored(samples, depth):
    """Little-endian, two's complement, 1 byte a sample up to 8 bits and 2 above."""
    size = 1 if depth <= 8 else 2
    return b"".join((s & ((1 << 8 * size) - 1)).to_bytes(size, "little") for s in samples)


def values(data, depth, signed):
    """The samples in a raw file of opj_decompress: the bits above the depth do not count."""
    size = 1 if depth <= 8 else 2
    result = []
    for i in range(0, len(data), size):
        value = int.from_bytes(data[i:i + size], "little") & ((1 << depth) - 1)
        if signed and value >> (depth - 1):
            value -= 1 << depth
        result.append(value)
    return result


def pgx(folder, file):
    """Depth, sign, size and samples of a PGX file of opj_decompress."""
    with open(os.path.join(folder, file), "rb") as f:
        head, data = f.read().split(b"\n", 1)
    order, sign, depth, width, height = re.fullmatch(
        rb"PG (ML|LM) ?([+-]) ?(\d+) (\d+) (\d+)", head).groups()
    size = 1 if int(depth) <= 8 else 2
    assert len(data) == int(width) * int(height) * size, (file, head)
    samples = [
        int.from_bytes(data[i:i + size], "big" if order == b"ML" else "little", signed=sign == b"-")
        for i in range(0, len(data), size)
    ]
    return int(depth), sign == b"-", int(width), int(height), samples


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


def check_header(folder, file, layout):
    """Stops unless opj_dump finds the spacing, depth and sign asked for in every component."""
    said = run(folder, "opj_dump", "-i", file)
    component = r"dx=(\d+), dy=(\d+)\s+prec=(\d+)\s+sgnd=(\d)"
    found = [tuple(map(int, c)) for c in re.findall(component, said)]
    wanted = [(dx, dy, depth, int(signed)) for depth, signed, dx, dy in layout]
    assert found == wanted, (file, found, wanted)


def decode(folder, file, depth, signed, component=None):
    """The samples of the whole picture, or of one component of it."""
    only = [] if component is None else ["-c", str(component)]
    run(folder, "opj_decompress", "-i", file, *only, "-o", "decoded.rawl")
    with open(os.path.join(folder, "decoded.rawl"), "rb") as f:
        return values(f.read(), depth, signed)


def save(out, name, data):
    with open(os.path.join(out, name), "wb") as f:
        f.write(data)


def take(out, folder, name, samples, width, height, layout, kind):
    """Copies a picture and its reference samples to `out` and returns its manifest line. A
    channel of `layout` is its depth, its sign and its spacing across and down."""
    deepest = max(depth for depth, _, _, _ in layout)
    with open(os.path.join(folder, name + ".j2k"), "rb") as f:
        save(out, name + ".j2k", f.read())
    save(out, name + ".r0.raw", stored(samples, deepest))
    bits = 8 if deepest <= 8 else 16
    channels = ":".join(
        f"{'s' if signed else 'u'}{depth}@{dx}x{dy}" for depth, signed, dx, dy in layout)
    return f"{name}.j2k {name}.r0.raw {width} {height} {len(layout)} {bits} 0 {kind} {channels}"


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


def subsampled(out, folder, name, spacings):
    """Three 8-bit components, at least one of them smaller than the picture."""
    source, raw = [], b""
    for channel, (dx, dy) in enumerate(spacings):
        across, down = -(-WIDTH // dx), -(-HEIGHT // dy)
        read = WIDTH * HEIGHT // (dx * dy)
        samples = picture(across, down, 8, False, channel)
        samples[read:] = [0] * (across * down - read)
        # the largest value was in the last sample, which may be one that is not read
        samples[1] = 255
        source.append(samples)
        raw += bytes(samples[:read])
    save(folder, "source.rawl", raw)
    layout = ":".join(f"{dx}x{dy}" for dx, dy in spacings)
    run(folder, "opj_compress", "-i", "source.rawl", "-o", name + ".j2k", "-n", RESOLUTIONS,
        "-F", f"{WIDTH},{HEIGHT},3,8,u@{layout}", "-mct", "0")
    return finish_subsampled(out, folder, name, spacings, source)


def all_spaced(out, folder, name):
    """Three 8-bit components all spaced 2x2: opj_compress -s on a PPM of their size."""
    across, down = -(-WIDTH // 2), -(-HEIGHT // 2)
    source = [picture(across, down, 8, False, channel) for channel in range(3)]
    pixels = bytes(value for pixel in zip(*source) for value in pixel)
    save(folder, "source.ppm", f"P6\n{across} {down}\n255\n".encode() + pixels)
    run(folder, "opj_compress", "-i", "source.ppm", "-o", name + ".j2k", "-n", RESOLUTIONS,
        "-s", "2,2", "-mct", "0")
    return finish_subsampled(out, folder, name, [(2, 2)] * 3, source)


def finish_subsampled(out, folder, name, spacings, source):
    layout = [(8, False, dx, dy) for dx, dy in spacings]
    check_header(folder, name + ".j2k", layout)
    planes = [decode(folder, name + ".j2k", 8, False, c) for c in range(len(spacings))]
    assert planes == source, name
    samples = [value for plane in planes for value in plane]
    return take(out, folder, name, samples, WIDTH, HEIGHT, layout, "exact")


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
    return take(out, folder, name, samples, width, height, layout, "exact")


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


def compress(folder, file, source, size, depth, *options):
    """Compresses unsigned components of one size without loss. An option given here goes before
    the same one in `options`, which counts."""
    save(folder, "source.rawl", b"".join(stored(plane, depth) for plane in source))
    run(folder, "opj_compress", "-i", "source.rawl", "-o", file, "-n", RESOLUTIONS,
        "-F", f"{size[0]},{size[1]},{len(source)},{depth},u@1x1", "-mct", "0", *options)


def arranged(out, folder, name, channels, *options, size=(61, 43), depth=8, change=None):
    """A picture of unsigned components, coded and its packets arranged as the options say, and
    then the file changed by `change`."""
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
    assert decoded == [value for plane in source for value in plane], name
    samples = [value for pixel in zip(*source) for value in pixel]
    return take(out, folder, name, samples, width, height, layout, "exact")


def arrangements(out, folder):
    """Tile-parts, precincts and changes of progression order."""
    by_resolution = [*TILES, "-p", "RLCP", "-TP", "R"]
    layers = ["-r", "3,1"]
    # first resolution, first component, layers, end of resolutions and of components, order
    three_volumes = ["-POC", "T1=0,0,2,2,3,RLCP/T1=2,0,2,3,1,LRCP/T1=2,1,2,3,3,CPRL"]
    return [
        arranged(out, folder, "rgb53tpr", 3, *by_resolution),
        arranged(out, folder, "rgb53tpl", 3, *TILES, *layers, "-p", "LRCP", "-TP", "L"),
        arranged(out, folder, "rgb53tpc", 3, *TILES, "-p", "CPRL", "-TP", "C"),
        arranged(out, folder, "rgb53tpturns", 3, *by_resolution, change=take_turns),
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
        layers = layers_of_blocks(folder, name + ".j2k")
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
    ]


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


def band_grids(siz, cod, tile, component):
    """For each resolution of a component in a tile, the number of code-blocks across and down in
    each of its bands (T.800 B.3, B.5, B.7)."""
    width, height, left, top, across, down, tile_left, tile_top = struct.unpack_from(
        ">8I", siz, 2)
    dx, dy = siz[37 + 3 * component], siz[38 + 3 * component]
    levels, block_wide, block_high = cod[5], 4 << cod[6], 4 << cod[7]
    column, row = tile % -(-(width - tile_left) // across), tile // -(-(width - tile_left) // across)
    ends = [  # of the tile in this component: left, top, right, bottom
        -(-max(left, tile_left + column * across) // dx),
        -(-max(top, tile_top + row * down) // dy),
        -(-min(width, tile_left + (column + 1) * across) // dx),
        -(-min(height, tile_top + (row + 1) * down) // dy),
    ]

    def grid(level, high_across, high_down):
        half = 1 << level >> 1
        x0, y0, x1, y1 = (
            -(-(end - half * high) // (1 << level))
            for end, high in zip(ends, (high_across, high_down) * 2))
        if x1 <= x0 or y1 <= y0:
            return 0, 0
        return -(-x1 // block_wide) - x0 // block_wide, -(-y1 // block_high) - y0 // block_high

    result = [[grid(levels, 0, 0)]]
    for level in range(levels, 0, -1):
        result.append([grid(level, 1, 0), grid(level, 0, 1), grid(level, 1, 1)])
    return result


class BitReader:
    """The bits of a packet header: after a byte 0xFF the next one gives 7 (T.800 B.10.1)."""

    def __init__(self, data):
        self.data, self.at, self.byte, self.left = data, 0, 0, 0

    def bit(self):
        if self.left == 0:
            self.left = 7 if self.byte == 0xFF else 8
            self.byte = self.data[self.at]
            self.at += 1
        self.left -= 1
        return self.byte >> self.left & 1

    def bits(self, count):
        return [self.bit() for _ in range(count)]

    def length(self):
        """The bytes of the header, with the one stuffed after a last 0xFF."""
        return self.at + (self.byte == 0xFF)


def header_bytes(bits):
    """The bits of a packet header as bytes, stuffed (T.800 B.10.1)."""
    result, at = [], 0
    while at < len(bits):
        width = 7 if result[-1:] == [0xFF] else 8
        group = bits[at:at + width]
        result.append(int("".join(map(str, group)), 2) << width - len(group))
        at += width
    if result[-1:] == [0xFF]:
        result.append(0)
    return bytes(result)


class TagTree:
    """A tag tree (T.800 B.10.2) of the blocks of a band, `across` by `down`, as far as the
    headers have told it."""

    def __init__(self, across, down):
        self.widths, size = [], (across, down)
        while True:
            self.widths.append(size[0])
            if size[0] <= 1 and size[1] <= 1:
                break
            size = ((size[0] + 1) // 2, (size[1] + 1) // 2)
        self.low, self.value = {}, {}

    def path(self, x, y):
        """The nodes from the root to the leaf of a block."""
        return [(level, (y >> level) * width + (x >> level))
                for level, width in reversed(list(enumerate(self.widths)))]

    def read(self, bits, x, y, threshold):
        """Whether the value of a block is below `threshold`."""
        low = 0
        for node in self.path(x, y):
            low = max(low, self.low.get(node, 0))
            while low < threshold and node not in self.value:
                if bits.bit():
                    self.value[node] = low
                else:
                    low += 1
            self.low[node] = low
        return self.value.get(node, threshold) < threshold

    def set(self, values):
        """Takes the values of the blocks, by (x, y); a node has the least of those below it."""
        for (x, y), value in values.items():
            for node in self.path(x, y):
                self.value[node] = min(value, self.value.get(node, value))
        self.told = set()

    def write(self, x, y, threshold):
        """The bits that tell a reader what `read` asks for, after `set`."""
        bits, low = [], 0
        for node in self.path(x, y):
            low = max(low, self.low.get(node, 0))
            while low < threshold:
                if low >= self.value[node]:
                    if node not in self.told:
                        bits.append(1)
                        self.told.add(node)
                    break
                bits.append(0)
                low += 1
            self.low[node] = low
        return bits


def read_passes(bits):
    """The number of new coding passes of a block (T.800 B.10.6, Table B.4), and its bits."""
    taken = bits.bits(1)
    passes = 1
    if taken[-1]:
        taken += bits.bits(1)
        passes = 2
        if taken[-1]:
            taken += bits.bits(2)
            passes = 3 + 2 * taken[-2] + taken[-1]
            if passes == 6:
                taken += bits.bits(5)
                passes = 6 + int("".join(map(str, taken[-5:])), 2)
                if passes == 37:
                    taken += bits.bits(7)
                    passes = 37 + int("".join(map(str, taken[-7:])), 2)
    return taken, passes


def segment_passes(style, before, new):
    """The passes of each codeword segment among `new` passes that follow `before` others, in a
    block of the style `style`: with termination of every pass each is one, with the bypass they
    end after the tenth pass, and from there after each pair of raw passes and each cleanup
    (T.800 D.4, D.6, B.10.7.2)."""
    result, count = [], 0
    for index in range(before, before + new):
        count += 1
        if style & 4 or style & 1 and index >= 9 and (index - 9) % 3 != 1:
            result.append(count)
            count = 0
    return result + [count] if count else result


def read_lengths(bits, lblock, segment_counts):
    """The increase of Lblock and the length of each codeword segment (T.800 B.10.7): the bits
    read, the new Lblock and the sum of the lengths."""
    taken = bits.bits(1)
    while taken[-1]:
        lblock += 1
        taken += bits.bits(1)
    total = 0
    for count in segment_counts:
        length = bits.bits(lblock + count.bit_length() - 1)
        total += int("".join(map(str, length)), 2)
        taken += length
    return taken, lblock, total


def read_header(data, grids):
    """A packet header of the only layer: the blocks of its bands in order, each None when the
    packet does not hold it, else its zero bit-planes and the rest of its bits."""
    bits = BitReader(data)
    nonempty = bits.bit()
    blocks = []
    for across, down in grids:
        included, zero = TagTree(across, down), TagTree(across, down)
        for y in range(down):
            for x in range(across):
                if not (nonempty and included.read(bits, x, y, 1)):
                    blocks.append(None)
                    continue
                planes = 1
                while not zero.read(bits, x, y, planes):
                    planes += 1
                taken, passes = read_passes(bits)
                blocks.append((planes - 1, taken + read_lengths(bits, 3, [passes])[0]))
    return blocks, bits.length()


class Block:
    """What the headers of earlier layers have told of a code-block."""

    def __init__(self):
        self.layers, self.passes, self.lblock = [], 0, 3


def read_layer(data, layer, bands, style):
    """A packet header of a layer, read into the blocks of its `bands`, each its two tag trees and
    its blocks by (x, y). Returns the bytes of the header and of the body."""
    bits = BitReader(data)
    body = 0
    if bits.bit():
        for included, zero, blocks in bands:
            for (x, y), block in blocks.items():
                first = not block.layers
                if not (included.read(bits, x, y, layer + 1) if first else bits.bit()):
                    continue
                planes = 1
                while first and not zero.read(bits, x, y, planes):
                    planes += 1
                passes = read_passes(bits)[1]
                _, block.lblock, length = read_lengths(
                    bits, block.lblock, segment_passes(style, block.passes, passes))
                block.layers.append(layer)
                block.passes += passes
                body += length
    return bits.length(), body


def layers_of_blocks(folder, file):
    """For each code-block that has passes the layers that hold them, read from a picture of one
    component in one tile-part, in the order LRCP, without SOP, EPH and precincts."""
    header, (part,) = codestream(folder, file)
    siz, cod = dict(header)[SIZ], dict(header)[COD]
    resolutions = [
        [(TagTree(across, down), TagTree(across, down),
          {(x, y): Block() for y in range(down) for x in range(across)})
         for across, down in grids]
        for grids in band_grids(siz, cod, 0, 0)]
    at = segments(part, 0, SOD)[1] + 2
    for layer in range(struct.unpack_from(">H", cod, 2)[0]):
        for bands in resolutions:
            length, body = read_layer(part[at:], layer, bands, cod[8])
            at += length + body
    assert at == len(part), "the packets are not read to their end"
    return [block.layers for bands in resolutions for _, _, blocks in bands
            for block in blocks.values() if block.layers]


def write_header(blocks, grids):
    """The header that `read_header` reads `blocks` from."""
    bits = [1]
    rest = iter(blocks)
    for across, down in grids:
        band = {(x, y): next(rest) for y in range(down) for x in range(across)}
        included, zero = TagTree(across, down), TagTree(across, down)
        included.set({at: 0 if block else 1 for at, block in band.items()})
        # a block that is not included is never asked for, and must not lower a node
        zero.set({at: block[0] if block else 99 for at, block in band.items()})
        for (x, y), block in band.items():
            bits += included.write(x, y, 1)
            if block:
                bits += zero.write(x, y, block[0] + 1) + block[1]
    return header_bytes(bits)


def most_planes(header):
    """The largest Mb of the bands: guard bits and exponent less 1 (T.800 E.1, equation E-2)."""
    qcd = dict(header)[QCD]
    return (qcd[0] >> 5) + max(value >> 3 for value in qcd[1:]) - 1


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
        blocks, length = read_header(packet[:end], grids[c][resolution])
        assert length == end, "the header is not read to its end"
        if any(blocks):
            # the headers that are written anew are those read, when nothing is changed
            assert write_header(blocks, grids[c][resolution]) == packet[:end], "not rewritten"
            if c in shifts:
                for i, block in enumerate(blocks):
                    if block:
                        met[c] += 1
                        if met[c] % 2 == 0:
                            blocks[i] = (block[0] + shifts[c], block[1])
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


def decoded_or_refused(folder, header, parts, depth):
    """The samples opj_decompress gives for a codestream of these pieces, or None."""
    write_codestream(folder, "other.j2k", header, parts)
    done = subprocess.run(["opj_decompress", "-i", "other.j2k", "-o", "other.rawl"], cwd=folder,
                          capture_output=True, text=True)
    if done.returncode != 0:
        return None
    with open(os.path.join(folder, "other.rawl"), "rb") as f:
        return values(f.read(), depth, False)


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
                got = decoded_or_refused(folder, new_header, new_parts, depth)
                assert got is not None and got != right, (name, where, other, got is None)
    assert tried, name


def regions(out, folder):
    """Regions of interest (Maxshift, T.800 Annex H): three with a background beside the region,
    whose samples need the shift, and one whose whole component opj_compress shifted."""
    options = ["-EPH", "-PLT"]
    lines = [
        arranged(out, folder, "grey53roiwholecomponent", 1, "-ROI", "c=0,U=12",
                 size=(WIDTH, HEIGHT)),
    ]
    large, blocks = (61, 43), ["-b", "16,16"]
    for name, channels, size, made, change in (
        ("grey53roi", 1, large, blocks, backgrounds),
        ("grey53roitile", 1, large, [*blocks, *TILES],
         lambda folder, file: backgrounds(folder, file, tile=1)),
        # a smaller picture, with smaller blocks so that its bands still have several
        ("rgb53roi", 3, (WIDTH, HEIGHT), ["-b", "8,8"],
         lambda folder, file: backgrounds(folder, file, component=1)),
    ):
        lines.append(arranged(out, folder, name, channels, *options, *made, size=size,
                              change=change))
        needs_shift(folder, name)
    return lines


def write_manifest(out, lines):
    path = os.path.join(out, "manifest.txt")
    ours = {line.split()[0] for line in lines}
    others = []
    if os.path.exists(path):
        with open(path) as f:
            others = [l for l in f.read().splitlines() if not l.startswith("#") and l.split()[0] not in ours]
    head = [
        "# The samples are those of OpenJPEG 2.5.4 (tools/fixtures.py) or 2.5.0",
        "# (tools/fixtures_opj.py, the lines with a channel field). The fields of a line:",
        "# file, samples, width, height, channels, bits stored a sample (8 or 16), resolution",
        "# levels left out, exact or lossy, and for some a channel field: the channels, separated",
        "# by ':'.",
        "# A channel is u (unsigned) or s (signed, two's complement), its depth, '@', its spacing",
        "# dx x dy: it has ceil(width / dx) by ceil(height / dy) samples. Without this field every",
        "# channel is unsigned, of the stored depth and spaced 1x1. 16-bit samples are",
        "# little-endian. Samples are interleaved rows; when a channel is not spaced 1x1, the",
        "# channels follow one another instead, each in its own rows.",
    ]
    with open(path, "w", newline="\n") as f:
        f.write("\n".join(head + others + lines) + "\n")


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
            lines.append(subsampled(out, folder, name, [(1, 1), spacing, spacing]))
        lines.append(all_spaced(out, folder, "rgb53all2x2"))
        lines.append(mixed(out, folder, "mixed53", [(1, 1), (1, 1), (1, 1)]))
        lines.append(mixed(out, folder, "mixed53sub", [(1, 1), (2, 1), (2, 2)]))
        lines += arrangements(out, folder)
        lines += block_styles(out, folder)
        lines += resync_markers(out, folder)
        lines += packed_headers(out, folder)
        lines += regions(out, folder)
    write_manifest(out, lines)
    print(len(lines), "pictures")


main(sys.argv[1])
