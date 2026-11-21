#!/usr/bin/env python3
"""image-bytes-scan.py: the byte rules solnix-image-identity-gate.sh needs from Python (stdlib only, Python >= 3.9).

  image-bytes-scan.py s4 <file|dir>       S4 (gate-checks.py's HOSTNAME_RE, imported, so the rule cannot drift) over every
                                          byte of a file, or of every regular file and symlink target under a dir
  image-bytes-scan.py pools <file>        the ZFS vdevs of a disk image (any GPT partition whose labels decode, else the
                                          file as a bare vdev): the hostname/hostid of each of the four vdev labels
  image-bytes-scan.py carve <file> <offset> <length> <out>   copy a byte range to a sparse file (zdb -e reads it as a vdev)

One line per fact, values only where they are host names (never file content):
  S4 <name> <where>@<offset>               a host name in a host context; where = "" for a file, /<rel> under a dir
                                           (offset "link" for a symlink target); first 20 per file, then S4-MORE <n> <where>
  S4-ALLOWED <name> <where>@<offset> <reason>   the same, but its exact line is on GATE_S4_ALLOWLIST (below)

GATE_S4_ALLOWLIST=<file>: exact-content exemptions for S4, one per line: <path>TAB<sha256>TAB<reason>, where <path> is the
file's path inside its store path (pkgs/illumos/kernel-nd.nix) and <sha256> the hex digest of the hit's whole line (the
bytes between the newlines, or NULs, around it, without them). A hit is exempt only when its line's digest is on the list and,
under a dir, the file's path ends in /<path>. Raw bytes (a lone file: a disk image, a ramdisk, or a NAR/tar/cpio whose
members the gate also scans under their own paths) carry no path, so there the digest alone decides. A line that a compressed block has cut up never matches, so it stays a finding.
  LABEL <idx> <L0-3> <hostname|-> <hostid|->   (- = field absent; a label slot that does not decode: LABEL <idx> <Ln> BAD)
  POOL <idx> <offset> <length> <pool_guid> <pool-name>   (after its LABEL lines; only where at least one label decodes)
  ERR <why>
Exit 0 after a full scan (the caller judges the facts), 2 if anything could not be read.
"""
import hashlib, importlib.util, os, re, struct, sys

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("gate_checks", os.path.join(HERE, "gate-checks.py"))
_gc = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(_gc)
HOSTNAME_RE = _gc.HOSTNAME_RE
NAMES = (b"dixi", b"dixa", b"dixr", b"lixi", b"floki")   # prefilter only: the same names as gate-checks.py _S4N
assert all(HOSTNAME_RE.search(b"on " + n + b" x") for n in NAMES), "NAMES drifted from gate-checks.py HOSTNAME_RE"
CHUNK, CTX = 4 << 20, 32           # a match plus its look-around is < 20 bytes: CTX of context on each side is enough
LABEL, NVOFF, NVLEN = 256 << 10, 16 << 10, 112 << 10
err = 0

def s4_allowlist():
    """-> {sha256: [(path, reason)]} from GATE_S4_ALLOWLIST, or {} when it is unset. A malformed row is an error."""
    src = os.environ.get("GATE_S4_ALLOWLIST")
    if not src: return {}
    rows = {}
    with open(src) as f:
        for n, l in enumerate(f, 1):
            if not l.strip() or l.startswith("#"): continue
            c = l.rstrip("\n").split("\t")
            if len(c) != 3 or not c[0] or not c[2] or not re.fullmatch(r"[0-9a-f]{64}", c[1]):
                raise SystemExit(f"image-bytes-scan: {src}:{n}: want <path> TAB <sha256> TAB <reason>")
            rows.setdefault(c[1], []).append((c[0].lstrip("/"), c[2]))
    return rows
ALLOW = s4_allowlist()

def line_at(f, off):
    """The bytes of the line holding offset off (the newline or NUL around it excluded; at most 4 KiB on each side)."""
    pos = f.tell(); lo = max(0, off - 4096); f.seek(lo); b = f.read(off - lo + 4096); f.seek(pos)
    # NUL bounds a line too: in raw bytes (a NAR, tar, or image) a text file's first line follows binary headers.
    i = max(b.rfind(b"\n", 0, off - lo), b.rfind(b"\0", 0, off - lo)) + 1
    ends = [x for x in (b.find(b"\n", off - lo), b.find(b"\0", off - lo)) if x >= 0]
    return b[i:min(ends) if ends else len(b)]

def s4_exempt(f, off, path):
    """-> the reason if the hit at off is allowlisted (exact line digest; under a dir also the path), else None."""
    if not ALLOW: return None
    for p, why in ALLOW.get(hashlib.sha256(line_at(f, off)).hexdigest(), []):
        if path is None or path.endswith("/" + p): return why
    return None

def s4_stream(f, where="", path=None):
    """S4 over a binary stream. A match is taken from the buffer where it has CTX bytes of context on both sides (or
    the file edge), so a window edge can neither hide a match nor invent one from cut-off context."""
    seen, hits, base, prev = set(), 0, 0, b""
    while True:
        chunk = f.read(CHUNK)
        buf, last = prev + chunk, not chunk
        if any(n in buf for n in NAMES):
            for m in HOSTNAME_RE.finditer(buf):
                s, e = m.start(), m.end()
                if (s >= CTX or base == 0) and (e <= len(buf) - CTX or last) and base + s not in seen:
                    seen.add(base + s)
                    why = s4_exempt(f, base + s, path)
                    if why: print(f"S4-ALLOWED {m.group(0).decode()} {where}@{base + s} {why}"); continue
                    hits += 1
                    if hits <= 20: print(f"S4 {m.group(0).decode()} {where}@{base + s}")   # where: "" (a file) or /<rel> (a tree)
        if last: break
        keep = min(len(buf), 3 * CTX)   # a match deferred for want of right context has >= CTX of left context here
        base += len(buf) - keep; prev = buf[-keep:]
    if hits > 20: print(f"S4-MORE {hits - 20} {where}")
    return hits

def xdr_top(b):
    """Top-level pairs of an XDR-encoded nvlist (the vdev label's config), {name: str|int}, or None if it is not one."""
    if len(b) < 12 or b[0] != 1: return None
    p, out = 12, {}
    while p + 8 <= len(b):
        esz, dsz = struct.unpack(">ii", b[p:p + 8])
        if esz == 0 and dsz == 0: return out
        if esz < 16 or p + esz > len(b): return None
        q = p + 8; nl = struct.unpack(">I", b[q:q + 4])[0]; name = b[q + 4:q + 4 + nl].decode(errors="replace")
        q += 4 + ((nl + 3) & ~3); typ, _nel = struct.unpack(">ii", b[q:q + 8]); q += 8
        if typ == 9: sl = struct.unpack(">I", b[q:q + 4])[0]; out[name] = b[q + 4:q + 4 + sl].decode(errors="replace")
        elif typ == 8: out[name] = struct.unpack(">Q", b[q:q + 8])[0]
        p += esz
    return None

def pools(f, size):
    """[(offset, length)] where a ZFS vdev may be: every GPT partition (any type: the labels decide), else the whole file."""
    for ss in (512, 4096):
        f.seek(ss); h = f.read(92)
        if h[:8] != b"EFI PART": continue
        el, n, es = struct.unpack("<QII", h[72:88])
        f.seek(el * ss); t = f.read(n * es); v = []
        for i in range(n):
            e = t[i * es:(i + 1) * es]
            first, lastlba = struct.unpack("<QQ", e[32:48])
            if e[:16] != bytes(16) and lastlba >= first: v.append((first * ss, (lastlba - first + 1) * ss))
        return v
    return [(0, size)]

def s4_file(path):
    global err
    try:
        with open(path, "rb") as f: s4_stream(f)
    except OSError as e:
        print(f"ERR {path}: {e.strerror}"); err = 1

def pools_file(path):
    global err
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as f:
            for i, (off, ln) in enumerate(pools(f, size)):
                psz = ln - ln % LABEL
                if psz < 4 * LABEL: continue
                res = []
                for lo in (0, LABEL, psz - 2 * LABEL, psz - LABEL):
                    f.seek(off + lo + NVOFF); res.append(xdr_top(f.read(NVLEN)))
                good = [c for c in res if c and "pool_guid" in c]
                if not good: continue   # no label decodes: not a vdev (an ESP, an unformatted scratch partition)
                for li, c in enumerate(res):
                    print(f"LABEL {i} L{li} BAD" if not c or "pool_guid" not in c else f"LABEL {i} L{li} {c.get('hostname') or '-'} {c.get('hostid', '-')}")
                print(f"POOL {i} {off} {ln} {good[0].get('pool_guid', '-')} {good[0].get('name', '-')}")
    except OSError as e:
        print(f"ERR {path}: {e.strerror}"); err = 1

def scan_dir(root):
    global err
    def onerr(e):
        global err
        print(f"ERR {e.filename}: {e.strerror}"); err = 1
    for d, dirs, files in os.walk(root, onerror=onerr):
        for n in files + [x for x in dirs if os.path.islink(os.path.join(d, x))]:
            p = os.path.join(d, n); rel = os.path.relpath(p, root)
            try:
                if os.path.islink(p):
                    t = os.readlink(p).encode(errors="surrogateescape")
                    for m in HOSTNAME_RE.finditer(t): print(f"S4 {m.group(0).decode()} /{rel}@link")
                elif os.path.isfile(p):
                    with open(p, "rb") as f:
                        # A container file (NAR, tar, cpio) is also opened and its members scanned under their own
                        # paths, so its raw bytes take the digest-only rule; the members still face the path rule.
                        head = f.read(512); f.seek(0)
                        box = head[8:21] == b"nix-archive-1" or head[257:262] == b"ustar" or head[:5] == b"07070"
                        s4_stream(f, "/" + rel, None if box else os.path.abspath(p))
            except OSError as e:
                print(f"ERR {rel}: {e.strerror}"); err = 1

def carve(src, off, ln, out):
    with open(src, "rb") as f, open(out, "wb") as o:
        f.seek(off); left = ln; z = bytes(1 << 20)
        while left > 0:
            b = f.read(min(1 << 20, left))
            if not b: raise SystemExit(f"carve: {src} ends before {off + ln}")
            if b == z[:len(b)]: o.seek(len(b), 1)
            else: o.write(b)
            left -= len(b)
        o.truncate(ln)

def main(a):
    if len(a) >= 2 and a[0] == "s4":
        for p in a[1:]: scan_dir(p) if os.path.isdir(p) and not os.path.islink(p) else s4_file(p)
        return 2 if err else 0
    if len(a) >= 2 and a[0] == "pools":
        for p in a[1:]: pools_file(p)
        return 2 if err else 0
    if len(a) == 5 and a[0] == "carve": carve(a[1], int(a[2]), int(a[3]), a[4]); return 0
    print(__doc__, file=sys.stderr); return 2

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
