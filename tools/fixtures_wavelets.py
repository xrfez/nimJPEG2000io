"""The reference pictures whose components have wavelets of their own (T.800 A.6.2). Made by
tools/fixtures_opj.py.

opj_compress gives all components of a picture one wavelet, so these are spliced from pictures of
one wavelet each: the packets go together in LRCP order, and COC and QCC say what is different in
a component. The reference samples of a component are those that opj_decompress gives of the
picture it comes from. opj_decompress reads the spliced pictures too and has to give the same.
"""

import struct

from codestream_parts import (COC, COD, QCC, QCD, SIZ, SOD, codestream, packets, segments,
                              tile_part, write_codestream)
from opj_programs import check_header, decode, pgx, picture, reduced, run, save, stored, take

WIDTH, HEIGHT = 31, 22  # a raw file of 31x23 samples of an odd depth is refused
LAYERS = 2


def has_transform(cod):
    """Whether the body of a COD asks for the component transform (T.800 Table A.15)."""
    return cod[4] == 1


def decoded(folder, file, layout, transformed):
    """The samples of each component. One at a time (-c), as opj_decompress may turn three
    components of unlike spacings into RGB; but with -c it leaves out the component transform."""
    if transformed:
        run(folder, "opj_decompress", "-i", file, "-o", "all.pgx")
        return [pgx(folder, f"all_{c}.pgx")[4] for c in range(len(layout))]
    return [decode(folder, file, depth, signed, c)
            for c, (depth, signed, _, _) in enumerate(layout)]


class Source:
    """A picture that opj_compress makes, taken apart: `channels` are the depth, sign and spacing
    of each component."""

    def __init__(self, folder, name, channels, wavelet, levels, *options, seed=0):
        (depth, signed, dx, dy), self.levels = channels[0], levels
        self.channels, self.file = channels, name + ".j2k"
        size = -(-WIDTH // dx), -(-HEIGHT // dy)
        planes = [picture(*size, depth, signed, seed + c) for c in range(len(channels))]
        save(folder, "source.rawl", b"".join(stored(plane, depth) for plane in planes))
        run(folder, "opj_compress", "-i", "source.rawl", "-o", self.file, "-n", str(levels + 1),
            "-F", f"{size[0]},{size[1]},{len(channels)},{depth},{'s' if signed else 'u'}@1x1",
            "-r", "4,1" if wavelet == "53" else "12,4", "-PLT",
            *(["-I"] if wavelet == "97" else []), *options)
        header, self.parts = codestream(folder, self.file)
        only = dict(header)
        self.siz, self.cod = only[SIZ], only[COD]
        self.samples = decoded(folder, self.file, channels, has_transform(self.cod))
        assert (self.samples == planes) == (wavelet == "53"), name
        # a QCC of the picture itself counts before its QCD
        own = {body[0]: body[1:] for code, body in header if code == QCC}
        self.quant = [own.get(c, only[QCD]) for c in range(len(channels))]

    def packet(self, tile, layer, resolution, component):
        """One packet in LRCP order, of a picture with one precinct a resolution."""
        found = packets(self.parts[tile])
        count = len(self.channels)
        assert len(found) == LAYERS * (self.levels + 1) * count, self.file
        return found[(layer * (self.levels + 1) + resolution) * count + component]


def own_settings(main, source, component, number):
    """COC and QCC for a component that becomes `number` in a picture coded like `main`."""
    coding = bytes([number, source.cod[0] & 1]) + source.cod[5:]
    return [(COC, coding), (QCC, bytes([number]) + source.quant[component])]


def together(tile, chosen):
    """The packets of a tile of the components in `chosen`, as (source, component)."""
    levels = max(source.levels for source, _ in chosen)
    return b"".join(source.packet(tile, layer, resolution, component)
                    for layer in range(LAYERS) for resolution in range(levels + 1)
                    for source, component in chosen if resolution <= source.levels)


def beside(out, folder, name, sources):
    """One tile with the components of all `sources`. The first one gives COD and QCD, also its
    component transform."""
    first = sources[0]
    chosen = [(source, c) for source in sources for c in range(len(source.channels))]
    layout = [source.channels[c] for source, c in chosen]
    grid = first.siz[:34] + struct.pack(">H", len(chosen))
    header = [(SIZ, grid + b"".join(
        bytes([depth - 1 | signed << 7, dx, dy]) for depth, signed, dx, dy in layout)),
        (COD, first.cod), (QCD, first.quant[0])]
    for number, (source, c) in enumerate(chosen):
        if source is not first:
            header += own_settings(first, source, c, number)
        elif source.quant[c] != first.quant[0]:
            header.append((QCC, bytes([number]) + source.quant[c]))
    start, _ = segments(first.parts[0], 0, SOD)
    part = tile_part(first.parts[0], start[:1], together(0, chosen))
    write_codestream(folder, name + ".j2k", header, [part])
    return finish(out, folder, name, layout, [source.samples[c] for source, c in chosen],
                  has_transform(first.cod))


def in_one_tile(out, folder, name):
    """Four tiles of three components: in the first the second component has the 9/7 wavelet, in
    the third all have, and the others are as the main header says."""
    tile, layout = (16, 11), [(8, False, 1, 1)] * 3
    options = ["-mct", "0", "-t", f"{tile[0]},{tile[1]}"]
    exact = Source(folder, "exact", layout, "53", 2, *options)
    lossy = Source(folder, "lossy", layout, "97", 2, *options)
    header, parts = codestream(folder, exact.file)
    header = [s for s in header if s[0] in (SIZ, COD, QCD, QCC)]
    chosen = {0: [(exact, 0), (lossy, 1), (exact, 2)], 2: [(lossy, c) for c in range(3)]}
    settings = {0: own_settings(exact, lossy, 1, 1),
                2: [(COD, lossy.cod), (QCD, lossy.quant[0])]}
    assert lossy.quant == [lossy.quant[0]] * 3 and exact.quant == [exact.quant[0]] * 3
    whole = [(exact, c) for c in range(3)]
    result = []
    for number, part in enumerate(parts):
        start, _ = segments(part, 0, SOD)
        result.append(tile_part(part, start[:1] + settings.get(number, []),
                                together(number, chosen.get(number, whole))))
    write_codestream(folder, name + ".j2k", header, result)
    samples = [[chosen.get(at // WIDTH // tile[1] * 2 + at % WIDTH // tile[0], whole)[c]
                [0].samples[c][at] for at in range(WIDTH * HEIGHT)] for c in range(3)]
    return finish(out, folder, name, layout, samples)


def finish(out, folder, name, layout, samples, transformed=False):
    """The lines of a spliced picture whose components have these `samples`. Of one with a
    component transform only the whole picture, as `reduced` takes one component at a time."""
    check_header(folder, name + ".j2k", layout)
    assert decoded(folder, name + ".j2k", layout, transformed) == samples, name
    if all(channel[2:] == (1, 1) for channel in layout):
        flat = [value for pixel in zip(*samples) for value in pixel]
    else:
        flat = [value for plane in samples for value in plane]
    lines = [take(out, folder, name, flat, WIDTH, HEIGHT, layout, "lossy")]
    if not transformed:
        lines += reduced(out, folder, name, WIDTH, HEIGHT, layout, "lossy")
    return lines


def pictures(out, folder):
    """The lines of all pictures: 9/7 between two components with 5/3, 5/3 between two with 9/7
    in components of unlike spacings, the reversible transform with 9/7 behind it, and a COC in one
    tile of four."""
    def one(name, channel, wavelet, levels, seed):
        return Source(folder, name, [channel], wavelet, levels, seed=seed)

    rgb = Source(folder, "rgb", [(8, False, 1, 1)] * 3, "53", 2, "-mct", "1")
    return [
        *beside(out, folder, "wave539753", [
            one("a", (8, False, 1, 1), "53", 2, 0), one("b", (12, True, 1, 1), "97", 3, 1),
            one("c", (5, False, 1, 1), "53", 2, 2)]),
        *beside(out, folder, "wave975397sub", [
            one("a", (8, False, 1, 1), "97", 2, 0), one("b", (12, True, 2, 1), "53", 3, 1),
            one("c", (5, False, 2, 2), "97", 2, 2)]),
        *beside(out, folder, "wave53mct97", [rgb, one("d", (10, False, 1, 1), "97", 3, 3)]),
        *in_one_tile(out, folder, "wave53tilecoc"),
    ]
