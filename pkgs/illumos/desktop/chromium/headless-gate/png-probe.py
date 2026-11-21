#!/usr/bin/env python3
"""png-probe.py <shot.png>: check the gate page's screenshot pixel by pixel.

The page draws a 200x100 rgb(0,128,255) box at the top left, and below it a
200x100 canvas whose 20 px stripes lib.js paints red and green.  The probe
reads a pixel inside each region and exits non-zero unless every one has the
expected colour (within a small tolerance for colour management).  Only the
8-bit RGB and RGBA PNGs Chromium writes are handled.
"""

import struct
import sys
import zlib

# (x, y, expected rgb, what) for each probed pixel.
PROBES = [
    (100, 50, (0, 128, 255), "styled box"),
    (10, 150, (220, 0, 0), "canvas stripe 0 (red)"),
    (30, 150, (0, 200, 0), "canvas stripe 1 (green)"),
    (190, 150, (0, 200, 0), "canvas stripe 9 (green)"),
    (300, 50, (255, 255, 255), "page background"),
]
TOLERANCE = 3


def read_png(path):
    """Returns (width, height, channels, rows) with rows as bytes per scanline."""
    data = open(path, "rb").read()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise ValueError(f"{path}: not a PNG")
    pos, idat, header = 8, b"", None
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + length]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
        pos += 12 + length
    width, height, depth, colour, _, _, interlace = header
    if depth != 8 or colour not in (2, 6) or interlace:
        raise ValueError(f"{path}: unsupported PNG (depth {depth}, colour {colour})")
    channels = 3 if colour == 2 else 4
    return width, height, channels, unfilter(zlib.decompress(idat), width, height, channels)


def unfilter(raw, width, height, bpp):
    """Undoes the per-scanline PNG filters (None, Sub, Up, Average, Paeth)."""
    stride = width * bpp
    rows, prev, pos = [], bytearray(stride), 0
    for _ in range(height):
        kind, line = raw[pos], bytearray(raw[pos + 1:pos + 1 + stride])
        pos += 1 + stride
        for i in range(stride):
            a = line[i - bpp] if i >= bpp else 0
            b = prev[i]
            c = prev[i - bpp] if i >= bpp else 0
            if kind == 1:
                line[i] = (line[i] + a) & 0xFF
            elif kind == 2:
                line[i] = (line[i] + b) & 0xFF
            elif kind == 3:
                line[i] = (line[i] + (a + b) // 2) & 0xFF
            elif kind == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                pred = a if pa <= pb and pa <= pc else (b if pb <= pc else c)
                line[i] = (line[i] + pred) & 0xFF
        rows.append(bytes(line))
        prev = line
    return rows


def main():
    width, height, channels, rows = read_png(sys.argv[1])
    print(f"png {width}x{height}, {channels} channels")
    ok = True
    for x, y, want, what in PROBES:
        got = tuple(rows[y][x * channels:x * channels + 3])
        good = all(abs(g - w) <= TOLERANCE for g, w in zip(got, want))
        ok &= good
        print(f"{'ok ' if good else 'BAD'} ({x},{y}) {what}: {got}, want {want}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
