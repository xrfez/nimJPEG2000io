"""Makes the reference pictures in tests/fixtures: small JPEG 2000 files, and the samples OpenJPEG
decodes from them. Run once, by hand; the tests only read what is committed:

    python3 -m venv env && env/bin/pip install pillow==13.0.0
    env/bin/python tools/fixtures.py tests/fixtures

Pillow 13.0.0 brings OpenJPEG 2.5.4. manifest.txt says what is in each file. This tool writes
manifest.txt anew: run tools/fixtures_opj.py afterwards.
"""

import os
import sys

from PIL import Image, ImageFile, features

WIDTH, HEIGHT = 61, 43  # odd, so that every level of the wavelet has an uneven split


def picture(channels, width=WIDTH, height=HEIGHT, top=255, shift=(0, 0)):
    """Ramps, a hard edge, single extreme samples and a little noise; the same on every run.

    shift moves the coordinates the ramps, the edge and the extremes are computed from.
    (0, 0) keeps every other picture byte for byte the same.
    """
    seed, samples = 1, []
    x0, y0 = shift
    for y in range(height):
        for x in range(width):
            sx, sy = x + x0, y + y0
            for c in range(channels):
                seed = (seed * 1103515245 + 12345) & 0x7FFFFFFF
                value = (sx * (3 + c) + sy * (5 - c)) * top // 512 + (seed >> 16) % (top // 16)
                if width // 4 <= sx < width // 2 and height // 4 <= sy < height // 2:
                    value = (top, top // 6, top // 3, top // 2)[c]
                if (sx + 2 * sy + c) % 97 == 0:
                    value = (0, top)[(sx + sy) & 1]
                samples.append(min(max(value, 0), top))
    if top > 255:
        data = b"".join(s.to_bytes(2, "little") for s in samples)
        return Image.frombytes("I;16", (width, height), data)
    mode = {1: "L", 2: "LA", 3: "RGB", 4: "RGBA"}[channels]
    return Image.frombytes(mode, (width, height), bytes(samples))


def decode(path, reduction):
    """The picture with `reduction` resolution levels left out. Pillow's own `reduce` rounds the
    size to the nearest, the standard rounds up (T.800 B-14), and then Pillow refuses."""
    image = Image.open(path)
    if reduction:
        step = 1 << reduction
        image._size = tuple(-(-side // step) for side in image.size)
        codec, _, start, (kind, _, *rest) = image.tile[0]
        image.tile = [ImageFile._Tile(codec, (0, 0, *image.size), start, (kind, reduction, *rest))]
    image.load()
    return image


def main(out):
    assert features.version("jpg_2000") == "2.5.4", "another OpenJPEG gives other files"
    lines = []

    def save(name, image, reductions=(0,), **options):
        assert "offset" not in options or reductions == (0,)
        file = name + (".j2k" if options.get("no_jp2") else ".jp2")
        path = os.path.join(out, file)
        image.save(path, "JPEG2000", **options)
        for reduction in reductions:
            decoded = decode(path, reduction)
            raw = f"{name}.r{reduction}.raw"
            with open(os.path.join(out, raw), "wb") as f:
                f.write(decoded.tobytes())
            bits = 16 if decoded.mode.startswith("I") else 8
            whole = options.get("quality_layers", [1])[-1] == 1  # nothing thrown away
            # Full size and equal to the source is exact even with the irreversible
            # transform. A reduction keeps the label the options give.
            equal = reduction == 0 and decoded.tobytes() == image.tobytes()
            kind = "exact" if (whole and not options.get("irreversible")) or equal else "lossy"
            if reduction == 0 and kind == "exact":
                assert equal, name
            channels = len(decoded.getbands())
            lines.append(f"{file} {raw} {decoded.width} {decoded.height} {channels} {bits} {reduction} {kind}")

    grey, rgb = picture(1), picture(3)
    small = dict(num_resolutions=3)
    for kind, irreversible in (("53", False), ("97", True)):
        both = dict(irreversible=irreversible)
        save(f"grey{kind}", grey, (0, 1, 2, 5), **both)
        save(f"rgb{kind}", rgb, (0, 1), mct=0, **both)
        save(f"rgb{kind}mct", rgb, (0, 1, 3), mct=1, **both)
        save(f"rgb{kind}raw", rgb, no_jp2=True, mct=1, **both)
        save(f"grey{kind}level0", grey, num_resolutions=1, **both)
        save(f"grey{kind}blocks", grey, codeblock_size=(4, 16), **both)
        # (0, 0) is nearly black and the 1x1 is 0. (80, 0) is the mid-range ramp.
        for width, height in ((1, 1), (1, 9), (17, 1), (2, 2)):
            save(f"grey{kind}size{width}x{height}", picture(1, width, height, shift=(80, 0)), **both)
        # 61 = 2 * 30 + 1 and 43 = 2 * 21 + 1: the last tiles are one sample wide or high
        save(f"rgb{kind}thin", rgb, tile_size=(30, 21), mct=1, **small, **both)
        # Read small only where every tile corner divides by the step: Pillow 13.0.0 writes past
        # its buffer otherwise (seen: heap corruption).
        save(f"rgb{kind}tiles", rgb, (0, 1, 2), tile_size=(32, 24), mct=1, **small, **both)
        save(f"grey{kind}offset", grey, offset=(5, 3), tile_offset=(2, 1), tile_size=(32, 24), **small, **both)
        save(f"rgb{kind}layers", rgb, (0, 1), quality_layers=[12, 4, 1], mct=1, **both)
        save(f"rgb{kind}cut", rgb, quality_layers=[8], mct=1, **both)
        for order in ("LRCP", "RLCP", "RPCL", "PCRL", "CPRL"):
            reductions = (0, 1, 2) if order == "RLCP" else (0,)
            save(f"rgb{kind}{order.lower()}", rgb, reductions, progression=order, quality_layers=[8, 1],
                 precinct_size=(32, 32), codeblock_size=(16, 16), tile_size=(40, 40), mct=1, **small, **both)
    save("greyalpha53", picture(2))
    save("rgba53", picture(4), mct=0)
    save("grey16bit53", picture(1, top=65535), (0, 1))
    save("rgb53plt", rgb, mct=1, plt=True)
    with open(os.path.join(out, "manifest.txt"), "w", newline="\n") as f:
        f.write("# file, samples OpenJPEG 2.5.4 gives (interleaved rows, 16 bit little-endian), width,\n"
                "# height, channels, bits stored a sample, resolution levels left out, exact or lossy\n")
        f.write("\n".join(lines) + "\n")
    print(len(lines), "pictures")


main(sys.argv[1])
