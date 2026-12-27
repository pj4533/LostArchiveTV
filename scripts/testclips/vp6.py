#!/usr/bin/env python3
"""vp6.py SOUND.mp3 OUT.flv    Writes a Flash film with VP6 pictures, which FFmpeg can read but not make.

12 s of 128x96 at 25 pictures a second: a dark square wanders over grey, and after one second, and
then every two seconds, the picture turns white for a fifth of a second. Each block of 8x8 dots has one colour, so only the first coefficient of a block is ever needed.
A keyframe comes every two seconds. The pictures between them hold what has changed.

SOUND is plain MP3 without a header of its own, all packets of the same kind. How the bits are read is in FFmpeg's vp6.c and vp56.c."""
import struct, sys

COLUMNS, ROWS, RATE, SECONDS, KEYFRAMES = 8, 6, 25, 12, 50
QUANTIZER, STEP = 40, 19 * 4        # the first coefficient counts in these steps

# How likely each part of the models stays as it is
VECTOR = [237, 246, 231, 243, 253, 253, 254, 254, 254, 254, 254, 245, 253, 254, 254, 254, 254, 254,
          254, 254, 254, 254, 254, 250, 250, 252, 254, 254, 254, 254, 254, 251, 251, 254]
FIRST = [146, 255, 181, 207, 232, 243, 238, 251, 244, 250, 249, 179, 255, 214, 240, 250, 255, 244, 255, 255, 255, 255]
RUNS = [219, 246, 238, 249, 232, 239, 249, 255, 248, 253, 239, 244, 241, 248, 198, 232, 251, 253, 219, 241, 253, 255, 248, 249, 244, 238, 251, 255]
# For three kinds of code, brightness and colour, and six groups of coefficients, eleven each. Nothing but 255 follows in a group
OTHERS = [
    [[227, 246, 230, 247, 244], [255, 255, 209, 231, 231, 249, 249, 253], [255, 255, 225, 242, 241, 251, 253], [255, 255, 241, 253, 252], [255, 255, 248], []],
    [[240, 255, 248], [255, 255, 240, 253], [], [], [], []],
    [[206, 203, 227, 239, 247, 255, 253], [207, 199, 220, 236, 243, 252, 252], [212, 219, 230, 243, 244, 253, 252], [236, 237, 247, 252, 253], [240, 240, 248], []],
    [[230, 233, 249], [238, 238, 250], [248, 251], [], [], []],
    [[225, 239, 227, 231, 244, 253, 243, 255, 255, 253], [232, 234, 224, 228, 242, 249, 242, 252, 251, 251], [235, 249, 238, 240, 251, 255, 249, 255, 253, 253],
     [249, 253, 251, 250], [251, 250, 249], []],
    [[243, 244, 250, 250], [249, 248, 250, 253], [253], [], [], []],
]
# From the likelihoods of a first coefficient (all 128 here) to those that depend on the blocks beside it
BESIDE = [[(122, 133), (0, 1), (78, 171), (139, 117), (168, 79)], [(133, 51), (0, 1), (169, 71), (214, 44), (210, 38)], [(142, -16), (0, 1), (221, -30), (246, -3), (203, 17)]]
LARGE = [[159], [145, 165], [140, 148, 173], [135, 140, 155, 176], [130, 134, 141, 157, 180], [129, 130, 133, 140, 153, 177, 196, 230, 243, 254, 254]]


class Coder:
    """Writes decisions, each with how likely a zero is (of 256)."""
    def __init__(self):
        self.out, self.range, self.bottom, self.bits = bytearray(), 255, 0, 24

    def put(self, bit, likely=128):
        split = 1 + ((self.range - 1) * likely >> 8)
        if bit:
            self.bottom += split
            self.range -= split
        else:
            self.range = split
        while self.range < 128:
            self.range <<= 1
            if self.bottom & 1 << 31:
                at = len(self.out) - 1
                while self.out[at] == 255:
                    self.out[at] = 0
                    at -= 1
                self.out[at] += 1
            self.bottom = self.bottom << 1 & 0xFFFFFFFF
            self.bits -= 1
            if not self.bits:
                self.out.append(self.bottom >> 24)
                self.bottom &= 0xFFFFFF
                self.bits = 8

    def end(self):
        for _ in range(32): self.put(0)
        return bytes(self.out)


def coefficient(coder, value, model):
    """The first coefficient of a block, and that no other follows."""
    if not value:
        for likely in (model[0], 128, 128): coder.put(0, likely)
        return
    size = abs(value)
    coder.put(1, model[0])
    coder.put(size > 1, model[2])
    if size > 1:
        coder.put(size > 4, model[3])
        if size <= 4:
            coder.put(size > 2, model[4])
            if size > 2: coder.put(size - 3)
        else:
            group = max(i for i, least in enumerate((5, 7, 11, 19, 35, 67)) if size >= least)
            for bit in {0: (0, 0), 1: (0, 1), 2: (1, 0, 0), 3: (1, 0, 1), 4: (1, 1, 0), 5: (1, 1, 1)}[group]: coder.put(bit)
            for i in reversed(range(len(LARGE[group]))): coder.put(size - (5, 7, 11, 19, 35, 67)[group] >> i & 1, LARGE[group][i])
    coder.put(value < 0)
    coder.put(0)
    coder.put(0)


def picture(blocks, before):
    """- blocks: for every macroblock four times brightness and two colours, as first coefficients. before: the same, or None."""
    coder = Coder()
    if before is None:
        head = bytes([QUANTIZER << 1, 6 << 3 | 6, ROWS, COLUMNS, ROWS, COLUMNS])
        for _ in range(4): coder.put(0)         # size on screen, no filter
    else:
        head = bytes([0x80 | QUANTIZER << 1])
        coder.put(0)                            # not a picture to go back to
        coder.put(0)                            # edges stay as they are
    coder.put(0)                                # these codes, not Huffman's
    if before is not None:
        for _ in range(3): coder.put(0, 174); coder.put(0, 254)
        for likely in VECTOR: coder.put(0, likely)
    for likely in FIRST: coder.put(0, likely)
    coder.put(0)
    for likely in RUNS: coder.put(0, likely)
    for kind in OTHERS:
        for group in kind:
            for likely in (group + [255] * 11)[:11]: coder.put(0, likely)

    above = [[None] * (2 * COLUMNS)] + [[None] * COLUMNS for _ in range(2)]
    last = [0, 128, 128] if before is None else [0, 0, 0]
    models = [[min(255, max(1, (128 * a + 128 >> 8) + b)) for a, b in row] for row in BESIDE]
    for row in range(ROWS):
        left = [None] * 4
        for column in range(COLUMNS):
            number = row * COLUMNS + column
            if before is not None: coder.put(1, 10)     # the same place in the picture before
            for block in range(6):
                plane, beside = max(0, block - 3), (0, 0, 1, 1, 2, 3)[block]
                over = 2 * column + block % 2 if plane == 0 else column
                near = [x[0] for x in (left[beside], above[plane][over]) if x]
                expected = last[plane] if not near else near[0] if len(near) == 1 else int(sum(near) / 2)
                wanted = blocks[number][block] - (before[number][block] if before is not None else 0)
                context = sum(1 for x in (left[beside], above[plane][over]) if x and x[1])
                coefficient(coder, wanted - expected, models[context])
                last[plane] = wanted
                left[beside] = above[plane][over] = (wanted, wanted != expected)
    return head + coder.end()


def look(number):
    second, part = divmod(number, RATE)
    if second % 2 and part < RATE // 5: return [[level(235)] * 4 + [0, 0]] * (ROWS * COLUMNS)
    x, y = number // 3 % (2 * COLUMNS), number // 11 % (2 * ROWS)
    def block(column, row): return level(30 if abs(column - x) < 3 and abs(row - y) < 3 else 90 + 4 * column)
    return [[block(2 * c, 2 * r), block(2 * c + 1, 2 * r), block(2 * c, 2 * r + 1), block(2 * c + 1, 2 * r + 1), level(120), level(136)]
            for r in range(ROWS) for c in range(COLUMNS)]


def level(value): return round((value - 128) * 32 / STEP)


def tag(kind, time, data):
    head = bytes([kind]) + len(data).to_bytes(3, "big") + (time & 0xFFFFFF).to_bytes(3, "big") + bytes([time >> 24]) + bytes(3)
    return head + data + struct.pack(">I", len(head) + len(data))


def number(value): return b"\0" + struct.pack(">d", value)


# What the film says about itself, as every encoder writes it in front
about = b"\2\0\x0AonMetaData\x08" + struct.pack(">I", 4)
for name, value in (("duration", SECONDS), ("width", 16 * COLUMNS), ("height", 16 * ROWS), ("framerate", RATE)):
    about += struct.pack(">H", len(name)) + name.encode() + number(value)
sound, tags = open(sys.argv[1], "rb").read(), [(0, -1, tag(18, 0, about + b"\0\0\x09"))]
at, count = 0, 0
while at + 4 <= len(sound):
    head = struct.unpack(">I", sound[at:at + 4])[0]
    assert head >> 17 == 0x7FF9, "not MPEG 2, layer III"
    rate = (22050, 24000, 16000)[head >> 10 & 3]
    size = 72000 * (0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160)[head >> 12 & 15] // rate + (head >> 9 & 1)
    assert rate == 22050
    tags.append((round(count * 576000 / rate), 1, tag(8, round(count * 576000 / rate), bytes([0x2A]) + sound[at:at + size])))
    at, count = at + size, count + 1
before = None
for count in range(RATE * SECONDS):
    is_key, blocks = count % KEYFRAMES == 0, look(count)
    tags.append((count * 1000 // RATE, 0, tag(9, count * 1000 // RATE, bytes([0x14 if is_key else 0x24, 0]) + picture(blocks, None if is_key else before))))
    before = blocks
open(sys.argv[2], "wb").write(b"FLV\1\5\0\0\0\x09\0\0\0\0" + b"".join(x[2] for x in sorted(tags, key=lambda x: x[:2])))
