"""OpenJPEG's programs and the files they read and write, for the tools that make reference
pictures."""

import os
import re
import subprocess
import sys

RESOLUTIONS = "3"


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


def samples_between(start, length, spacing):
    """How many multiples of `spacing` lie in `length` points from `start` on (T.800 B-12)."""
    return -(-(start + length) // spacing) + (-start // spacing)


def take(out, folder, name, samples, width, height, layout, kind, origin=(0, 0)):
    """Copies a picture and its reference samples to `out` and returns its manifest line. A
    channel of `layout` is its depth, its sign and its spacing across and down. `origin` is where
    the picture begins on the reference grid."""
    deepest = max(depth for depth, _, _, _ in layout)
    with open(os.path.join(folder, name + ".j2k"), "rb") as f:
        save(out, name + ".j2k", f.read())
    save(out, name + ".r0.raw", stored(samples, deepest))
    return manifest_line(name, 0, width, height, layout, kind, origin)


def manifest_line(name, reduction, width, height, layout, kind, origin):
    """The manifest line of the samples of `name` with `reduction` resolution levels left out,
    for a picture of `width` by `height` from `origin` on at that reduction. An origin of 0 is
    not written."""
    deepest = max(depth for depth, _, _, _ in layout)
    bits = 8 if deepest <= 8 else 16
    channels = ":".join(
        f"{'s' if signed else 'u'}{depth}@{dx}x{dy}" for depth, signed, dx, dy in layout)
    place = "" if origin == (0, 0) else f" {origin[0]},{origin[1]}"
    return (f"{name}.j2k {name}.r{reduction}.raw {width} {height} {len(layout)} {bits} "
            f"{reduction} {kind} {channels}{place}")


def reduced(out, folder, name, width, height, layout, kind, origin=(0, 0)):
    """Writes the samples of `name` with 1 and 2 resolution levels left out, and returns
    their manifest lines. `width` and `height` are those of the whole picture at `origin`."""
    deepest = max(depth for depth, _, _, _ in layout)
    lines = []
    for reduction in (1, 2):
        # T.800 B-12 and B-14: ceil(ceil(a / dx) / 2^r) = ceil(ceil(a / 2^r) / dx)
        left, top = (-(-start >> reduction) for start in origin)
        across, down = (samples_between(start, length, 1 << reduction)
                        for start, length in zip(origin, (width, height)))
        planes = []
        for c, (depth, signed, dx, dy) in enumerate(layout):
            run(folder, "opj_decompress", "-i", name + ".j2k", "-r", str(reduction), "-c", str(c),
                "-o", "only.pgx")
            got = pgx(folder, "only_0.pgx")
            size = samples_between(left, across, dx), samples_between(top, down, dy)
            assert got[:4] == (depth, signed, *size), (name, got[:4])
            planes.append(got[4])
        if all(dx == dy == 1 for _, _, dx, dy in layout):
            samples = [value for pixel in zip(*planes) for value in pixel]
        else:
            samples = [value for plane in planes for value in plane]
        save(out, f"{name}.r{reduction}.raw", stored(samples, deepest))
        lines.append(manifest_line(name, reduction, across, down, layout, kind, (left, top)))
    return lines


def compress(folder, file, source, size, depth, *options):
    """Compresses unsigned components of one size without loss. An option given here goes before
    the same one in `options`, which counts."""
    save(folder, "source.rawl", b"".join(stored(plane, depth) for plane in source))
    run(folder, "opj_compress", "-i", "source.rawl", "-o", file, "-n", RESOLUTIONS,
        "-F", f"{size[0]},{size[1]},{len(source)},{depth},u@1x1", "-mct", "0", *options)
