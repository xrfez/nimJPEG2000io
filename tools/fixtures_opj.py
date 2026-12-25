"""Makes the reference pictures of other depths, signs and samplings in tests/fixtures with
OpenJPEG's own programs (opj_compress, opj_decompress, opj_dump; library 2.5.0). Run by hand;
the tests only read what is committed:

    python3 tools/fixtures_opj.py tests/fixtures

It adds its lines to manifest.txt and keeps those of other tools. tools/fixtures.py writes that
file anew, so run this one after it.

What OpenJPEG cannot do, and what the pictures look like because of it:

- Left out: three components of different depths and signs (8 unsigned, 12 signed, 5
  unsigned). opj_compress takes one depth and one sign for all components of a raw file:
  "-F <width>,<height>,<ncomp>,<bitdepth>,{s,u}@<dx1>x<dy1>:...".
- A raw file of 31x23 samples of an odd depth is refused ("Error: invalid raw image
  parameters"), so the pictures of 1 and 7 bits are 31x22.
- Of a raw file with subsampled components opj_compress reads width * height / (dx * dy)
  samples, rounded down, for each, although the component holds more. The samples it does not
  read are 0 in the picture.
- opj_decompress turns components spaced like YCbCr into RGB, so those pictures are decoded
  one component at a time (-c).
- opj_decompress writes a signed sample to a raw file without its sign bits above the depth;
  they are put back here.
"""

import os
import re
import subprocess
import sys
import tempfile

VERSION = "2.5.0"
WIDTH, HEIGHT = 31, 23  # odd, so that every level of the wavelet has an uneven split
RESOLUTIONS = "3"
DEPTHS = (1, 2, 4, 7, 10, 12, 16)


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


def check_header(folder, file, depth, signed, spacings):
    """Stops unless opj_dump finds the depth, the sign and the spacings asked for."""
    said = run(folder, "opj_dump", "-i", file)
    component = r"dx=(\d+), dy=(\d+)\s+prec=(\d+)\s+sgnd=(\d)"
    found = [tuple(map(int, c)) for c in re.findall(component, said)]
    wanted = [(dx, dy, depth, int(signed)) for dx, dy in spacings]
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


def take(out, folder, name, samples, width, height, channels, depth, signed, spacings, kind):
    """Copies a picture and its reference samples to `out` and returns its manifest line."""
    with open(os.path.join(folder, name + ".j2k"), "rb") as f:
        save(out, name + ".j2k", f.read())
    save(out, name + ".r0.raw", stored(samples, depth))
    bits = 8 if depth <= 8 else 16
    sign = "s" if signed else "u"
    layout = ":".join(f"{sign}{depth}@{dx}x{dy}" for dx, dy in spacings)
    return f"{name}.j2k {name}.r0.raw {width} {height} {channels} {bits} 0 {kind} {layout}"


def one_component(out, folder, depth, signed, wavelet):
    width, height = WIDTH, HEIGHT - (depth % 2)
    source = picture(width, height, depth, signed)
    sign = "s" if signed else "u"
    name = f"grey{wavelet}{sign}{depth}"
    save(folder, "source.rawl", stored(source, depth))
    irreversible = ["-I"] if wavelet == "97" else []
    run(folder, "opj_compress", "-i", "source.rawl", "-o", name + ".j2k", "-n", RESOLUTIONS,
        "-F", f"{width},{height},1,{depth},{sign}@1x1", *irreversible)
    check_header(folder, name + ".j2k", depth, signed, [(1, 1)])
    decoded = decode(folder, name + ".j2k", depth, signed)
    assert min(source) == (-(1 << (depth - 1)) if signed else 0), name
    assert max(source) - min(source) == (1 << depth) - 1, name
    if wavelet == "53":
        assert decoded == source, name
    kind = "exact" if decoded == source else "lossy"
    return take(out, folder, name, decoded, width, height, 1, depth, signed, [(1, 1)], kind)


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
    check_header(folder, name + ".j2k", 8, False, spacings)
    planes = [decode(folder, name + ".j2k", 8, False, c) for c in range(len(spacings))]
    assert planes == source, name
    samples = [value for plane in planes for value in plane]
    return take(out, folder, name, samples, WIDTH, HEIGHT, len(planes), 8, False, spacings, "exact")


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
    write_manifest(out, lines)
    print(len(lines), "pictures")


main(sys.argv[1])
