#!/usr/bin/env python3
"""mk-zfs-fixture.py <out> <hostname> [hostid] [--bare]: a sparse GPT disk image (or a bare vdev) whose one ZFS partition
carries four vdev labels with an XDR config nvlist {version, name, pool_guid, hostid?, hostname}: the label shape
image-bytes-scan.py reads. Not a pool zdb can open: the history check needs a real pool (made with zpool create on illumos)."""
import struct, sys

def xs(s):
    b = s.encode(); return struct.pack(">I", len(b)) + b + b"\0" * (-len(b) % 4)

def pair(name, typ, val):
    body = xs(name) + struct.pack(">ii", typ, 1) + (xs(val) if typ == 9 else struct.pack(">Q", val))
    return struct.pack(">ii", len(body) + 8, len(body) + 8) + body   # encoded size, decoded size (unused by the reader)

def nvlist(pairs):
    return b"\x01\x01\x00\x00" + struct.pack(">ii", 0, 1) + b"".join(pairs) + struct.pack(">ii", 0, 0)

def main(a):
    out, host = a[0], a[1]; hostid = int(a[2], 0) if len(a) > 2 and a[2] != "-" else None; bare = "--bare" in a
    ps = [pair("version", 8, 5000), pair("name", 9, "rpool"), pair("pool_guid", 8, 0x1234567890abcdef)]
    if hostid is not None: ps.append(pair("hostid", 8, hostid))
    ps.append(pair("hostname", 9, host))
    cfg = nvlist(ps); L = 256 << 10
    vsize = 8 << 20; first = 2048                   # 8 MiB vdev at LBA 2048 (1 MiB)
    with open(out, "wb") as f:
        base = 0 if bare else first * 512
        if not bare:
            f.seek(512); f.write(b"EFI PART" + bytes(64) + struct.pack("<QII", 2, 4, 128))
            e = bytes.fromhex("c38c896ad21db21199a6080020736631") + bytes(16) + struct.pack("<QQ", first, first + vsize // 512 - 1)
            f.seek(1024); f.write(e)
        for lo in (0, L, vsize - 2 * L, vsize - L):
            f.seek(base + lo + (16 << 10)); f.write(cfg)
        f.truncate(base + vsize + (0 if bare else 1 << 20))

if __name__ == "__main__":
    main(sys.argv[1:])
