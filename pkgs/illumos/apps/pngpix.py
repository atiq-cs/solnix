# pngpix.py <file.png> <x> <y> [<x> <y> ...] -- print "<w>x<h>" and the "r,g,b" of each named pixel of an 8-bit, non-interlaced
# RGB or RGBA PNG (what gdk-pixbuf and cairo write), so a recipe's in-build check can look at what a program rendered with no
# image library of its own. Exits 1 on any other PNG kind.
import struct
import sys
import zlib


def paeth(a, b, c):
    """The PNG Paeth predictor (RFC 2083 6.6)."""
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c


def decode(data):
    """Return (width, height, channels, rows) with every scanline unfiltered."""
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        sys.exit("not a PNG")
    pos, idat = 8, b""
    while pos < len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        if kind == b"IHDR":
            w, h, depth, ctype, _, _, interlace = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            idat += body
        pos += 12 + n
    if depth != 8 or ctype not in (2, 6) or interlace:
        sys.exit(f"unsupported PNG: depth {depth} colour type {ctype} interlace {interlace}")
    ch = 3 if ctype == 2 else 4
    raw, stride, rows, prev = zlib.decompress(idat), w * ch, [], bytearray(w * ch)

    # Undo each scanline's filter against the previous unfiltered line.
    for y in range(h):
        f, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for i in range(stride):
            a = line[i - ch] if i >= ch else 0
            c = prev[i - ch] if i >= ch else 0
            pred = (0, a, prev[i], (a + prev[i]) // 2, paeth(a, prev[i], c))[f]
            line[i] = (line[i] + pred) & 0xFF
        rows.append(line)
        prev = line
    return w, h, ch, rows


w, h, ch, rows = decode(open(sys.argv[1], "rb").read())
out = [f"{w}x{h}"]
for x, y in zip(sys.argv[2::2], sys.argv[3::2]):
    p = rows[int(y)][int(x) * ch:int(x) * ch + 3]
    out.append(",".join(str(v) for v in p))
print(" ".join(out))
