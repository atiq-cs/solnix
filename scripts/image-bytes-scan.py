#!/usr/bin/env python3
"""image-bytes-scan.py: the byte rules solnix-image-identity-gate.sh needs from Python (stdlib only, Python >= 3.9).

  image-bytes-scan.py s4 <file|dir>       S4 over every byte of a file, or of every regular file and symlink target under a
                                          dir: gate-checks.py's host contexts (imported, so they cannot drift) around every
                                          name in HOST_NAMES (the NAR gate's five and more); and in a file under a
                                          *-solnix-channel store path, every mention of a CHANNEL_NAMES name
  image-bytes-scan.py pools <file>        the ZFS vdevs of a disk image (any GPT partition whose labels decode, else the
                                          file as a bare vdev): the hostname/hostid of each of the four vdev labels
  image-bytes-scan.py carve <file> <offset> <length> <out>   copy a byte range to a sparse file (zdb -e reads it as a vdev)

One line per fact, values only where they are host names (never file content):
  S4 <name> <where>@<offset>               a host name in a host context; where = "" for a file, /<rel> under a dir
                                           (offset "link" for a symlink target); first 20 per file, then S4-MORE <n> <where>
  S4-CHAN <name> <where>@<offset>          a private name anywhere in the solnix-channel source copy (bare word, any case)
  LABEL <idx> <L0-3> <hostname|-> <hostid|->   (- = field absent; a label slot that does not decode: LABEL <idx> <Ln> BAD)
  POOL <idx> <offset> <length> <pool_guid> <pool-name>   (after its LABEL lines; only where at least one label decodes)
  ERR <why>
Exit 0 after a full scan (the caller judges the facts), 2 if anything could not be read.
"""
import importlib.util, os, re, struct, sys

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("gate_checks", os.path.join(HERE, "gate-checks.py"))
_gc = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(_gc)
# The private names an image must not carry (maintainer 2026-11-21: "the image should not name my machines"; no allowlist):
# his machines, and the EC2 burner accounts that label build hosts in notes. Two lists, by where a name can be judged.
# HOST_NAMES: S4 host contexts over every byte (the NAR gate's five plus the rest that are no common word: 0 hits outside
# the channel copy in the tui5 media, which ships illumos-gate-proto and binutils).
HOST_NAMES = (b"dixi", b"dixa", b"dixr", b"lixi", b"lixr", b"lixu", b"floki", b"werk", b"woof", b"kiwi", b"hotdog")
# CHANNEL_NAMES: also every bare mention, any case, but only in the solnix-channel source copy, the one text we write. The
# extra names are common words in third-party bytes (tui5: meh 65, fred 37, arnold 27 in illumos-gate-proto's man pages and
# gawk's tests; beef, bene, ouch; chiuso is Italian for "closed" and in glib's it/glib20.mo), so a host context outside our
# own text would flag other people's prose.
# shortcut: chef, compass, melody and numa are package names in the channel (cargo-chef, mullvad-compass, melody, libnuma),
#   so no word rule can tell them from an account label; the channel scrub removed those labels by hand. A rule that knows
#   package names would be needed to gate them.
CHANNEL_NAMES = HOST_NAMES + (b"arnold", b"meh", b"nuc", b"lava", b"fred", b"beef", b"bene", b"ouch", b"mala", b"chiuso")
NAMES = HOST_NAMES   # the prefilter of the host-context scan
HOSTNAME_RE = re.compile(_gc.HOSTNAME_RE.pattern.replace(_gc._S4N, rb"(?:" + b"|".join(HOST_NAMES) + rb")"))
assert _gc._S4N in _gc.HOSTNAME_RE.pattern and all(HOSTNAME_RE.search(b"on " + n + b" x") for n in HOST_NAMES), \
    "gate-checks.py HOSTNAME_RE no longer has the shape this widens"
CHANNEL_RE = re.compile(rb"(?i)(?<![A-Za-z0-9_\x80-\xff])(?:" + b"|".join(CHANNEL_NAMES) + rb")(?![A-Za-z0-9_\x80-\xff])")
CHANNEL_DIR = re.compile(r"(^|/)[0-9a-z]{32}-solnix-channel(/|$)")
CHUNK, CTX = 4 << 20, 32           # a match plus its look-around is < 20 bytes: CTX of context on each side is enough
LABEL, NVOFF, NVLEN = 256 << 10, 16 << 10, 112 << 10
err = 0

def s4_stream(f, where="", rx=HOSTNAME_RE, tag="S4"):
    """S4 over a binary stream. A match is taken from the buffer where it has CTX bytes of context on both sides (or
    the file edge), so a window edge can neither hide a match nor invent one from cut-off context."""
    seen, hits, base, prev = set(), 0, 0, b""
    while True:
        chunk = f.read(CHUNK)
        buf, last = prev + chunk, not chunk
        if rx is not HOSTNAME_RE or any(n in buf for n in NAMES):
            for m in rx.finditer(buf):
                s, e = m.start(), m.end()
                if (s >= CTX or base == 0) and (e <= len(buf) - CTX or last) and base + s not in seen:
                    seen.add(base + s); hits += 1
                    if hits <= 20: print(f"{tag} {m.group(0).decode().lower()} {where}@{base + s}")   # where: "" (a file) or /<rel> (a tree)
        if last: break
        keep = min(len(buf), 3 * CTX)   # a match deferred for want of right context has >= CTX of left context here
        base += len(buf) - keep; prev = buf[-keep:]
    if hits > 20: print(f"{tag}-MORE {hits - 20} {where}")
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
                        s4_stream(f, "/" + rel)
                        if CHANNEL_DIR.search(os.path.abspath(p)):
                            f.seek(0); s4_stream(f, "/" + rel, CHANNEL_RE, "S4-CHAN")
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
