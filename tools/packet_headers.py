"""The packet headers of JPEG 2000 (T.800 B.10), as far as tools/fixtures_opj.py reads and
writes them: the grids of code-blocks, the stuffed bits and the tag trees."""

import collections
import struct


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
        self.low, self.value, self.told = {}, {}, set()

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


class Block:
    """What the headers of earlier layers have told of a code-block."""

    def __init__(self):
        self.layers, self.passes, self.lblock = [], 0, 3


def new_bands(grids):
    """The bands of the `grids` before any header: two tag trees and the blocks by (x, y)."""
    return [(TagTree(across, down), TagTree(across, down),
             {(x, y): Block() for y in range(down) for x in range(across)})
            for across, down in grids]


# What a header says of a code-block: the zero bit-planes (None after its first layer), the bits
# that follow them, the new coding passes and the bytes of the body they have.
Coded = collections.namedtuple("Coded", "zero_planes rest passes length")


def read_header(data, layer, bands, style):
    """A packet header of a layer, read into the blocks of its `bands`. Returns the blocks in
    order, each None when the packet does not hold it, else a `Coded`, and the bytes of the
    header."""
    bits = BitReader(data)
    nonempty = bits.bit()
    found = []
    for included, zero, blocks in bands:
        for (x, y), block in blocks.items():
            first = not block.layers
            if not (nonempty and
                    (included.read(bits, x, y, layer + 1) if first else bits.bit())):
                found.append(None)
                continue
            planes = None
            if first:
                threshold = 1
                while not zero.read(bits, x, y, threshold):
                    threshold += 1
                planes = threshold - 1
            taken, passes = read_passes(bits)
            more, block.lblock, length = read_lengths(
                bits, block.lblock, segment_passes(style, block.passes, passes))
            block.layers.append(layer)
            block.passes += passes
            found.append(Coded(planes, taken + more, passes, length))
    return found, bits.length()


def layers_of_blocks(siz, cod, data):
    """For each code-block that has passes the layers that hold them, read from the packets
    `data` of a picture of one component in one tile-part, in the order LRCP, without SOP, EPH
    and precincts."""
    resolutions = [new_bands(grids) for grids in band_grids(siz, cod, 0, 0)]
    at = 0
    for layer in range(struct.unpack_from(">H", cod, 2)[0]):
        for bands in resolutions:
            found, length = read_header(data[at:], layer, bands, cod[8])
            at += length + sum(block.length for block in found if block)
    assert at == len(data), "the packets are not read to their end"
    return [block.layers for bands in resolutions for _, _, blocks in bands
            for block in blocks.values() if block.layers]


def write_header(blocks, grids):
    """The header of the only layer that `read_header` reads `blocks` from."""
    bits = [1]
    rest = iter(blocks)
    for across, down in grids:
        band = {(x, y): next(rest) for y in range(down) for x in range(across)}
        included, zero = TagTree(across, down), TagTree(across, down)
        included.set({at: 0 if block else 1 for at, block in band.items()})
        # a block that is not included is never asked for, and must not lower a node
        zero.set({at: block.zero_planes if block else 99 for at, block in band.items()})
        for (x, y), block in band.items():
            bits += included.write(x, y, 1)
            if block:
                bits += zero.write(x, y, block.zero_planes + 1) + block.rest
    return header_bytes(bits)
