#!/usr/bin/env python3
"""repro-category-check.py: do two builds of one out differ ONLY as an approved repro-exception category allows?

  repro-category-check.py --category a|b|e5 [options] <outA> <outB>
  repro-category-check.py detect [--vote ...] <outA> <outB>   label every difference with the (d)/(f) detectors
  repro-category-check.py nar <dir>                          the NarHash (sha256-<base64>) of a tree
  repro-category-check.py selftest                           synthetic POS/NEG cases for every rule
  repro-category-check.py selftest-real <cases.tsv>          the real evidence pairs (columns: expect label must argv)

<outA> is the builder's out at its real path.  <outB> is the second copy of the same drv's output: for (a) and (b) a
`nix-store --realise --check` copy (<out>.check, kept by -K or --option run-diff-hook true), or for (a) a build at
another real path (--path-b); for (e5) a second builder's real-path copy.  Every difference between the two trees
must be explained by a rule of the category, and the report names the rule; one unexplained byte FAILs.  Every
category also needs two votes (--vote) from different builders whose NarHash is <outA>'s.  The policy, the rules and
the evidence format are in docs/repro-exception-categories.md.

Options:
  --vote ID,KERNEL,NARHASH   a builder's real-path build of <outA>: builder id, its `uname -v`, the NarHash
  --out-path STOREPATH       the store path <outA> was built at (default: <outA> itself, if under /nix/store)
  --ghc PATH                 (a) the ghc that wrote the .hi files (ghc --show-iface)
  --path-b STOREPATH         (a) <outB> was built at this other real path: rewrite its hash part to <outA>'s
  --sibling NAME=H1,H2       (b) another output of the drv, with its NarHash from each build
  --drv DRV                  (b) the deriver: every other output of it needs a --sibling
  --log FILE                 (e5) the log of the --check that could not finish

Exit 0 PASS, 1 FAIL, 2 usage.  The last line carries the validator version (sha256 of this file) and the report's
sha256 (of every line above it), which an evidence row records.
"""

import argparse
import base64
import contextlib
import hashlib
import math
import mmap
import os
import re
import shutil
import stat
import struct
import subprocess
import sys
import tempfile

NIX32 = "0123456789abcdfghijklmnpqrsvwxyz"
STORE = "/nix/store/"
HASH32 = re.compile(r"^/nix/store/([0-9a-df-np-sv-z]{32})-")
FP = re.compile(r"\b[0-9a-f]{32}\b")
CHUNK = 64 << 20
SCOPE_SHOWN = 10  # scope failures listed one by one
SCAN_MAX = 16 << 20  # the byte-level detectors read files up to this size (pure Python)
SHT_NOBITS, SHF_ALLOC = 8, 0x2
DEBUG_FILE = re.compile(r"^lib/debug/\.build-id/[0-9a-f]{2}/[0-9a-f]{38}\.debug$")
DEBUG_LINK = re.compile(r"^lib/debug/\.build-id/[0-9a-f]{2}/[0-9a-f]{38}\.executable$")
GHC_HI = re.compile(r"\.(dyn_)?hi$")
GHC_CONF = re.compile(r"(^|/)package\.conf\.d/[^/]+\.conf$")
GHC_CACHE = re.compile(r"(^|/)package\.conf\.d/package\.cache$")
RESOURCE = re.compile(
    r"No space left on device|ENOSPC|Cannot allocate memory|out of memory|"
    r"virtual memory exhausted|std::bad_alloc|killed by signal 9|Disk quota exceeded"
)
NONDET = re.compile(r"may not be deterministic")
CONFIG_NAME = re.compile(
    r"(^|/)([^/]*config[^/]*\.h|Config[^/]*\.p[lm]|_sysconfigdata[^/]*\.py|rbconfig\.rb|"
    r"[^/]*\.pc|[^/]*-config|Makefile[^/]*|[^/]*\.cmake|config\.(status|log))$"
)


# ---- trees, NAR hashes, votes -----------------------------------------------------------------------------------


def walk(root):
    """{relpath: ('dir',) | ('reg', executable) | ('link', target) | ('other',)} for the tree at root ('' = root)."""
    out = {}

    def rec(p, rel):
        st = os.lstat(p)
        if stat.S_ISLNK(st.st_mode):
            out[rel] = ("link", os.readlink(p))
        elif stat.S_ISDIR(st.st_mode):
            out[rel] = ("dir",)
            for n in sorted(os.listdir(p), key=os.fsencode):
                rec(os.path.join(p, n), f"{rel}/{n}" if rel else n)
        elif stat.S_ISREG(st.st_mode):
            out[rel] = ("reg", bool(st.st_mode & 0o100))
        else:
            out[rel] = ("other",)

    rec(root, "")
    return out


def nar_hash(root):
    """The NarHash of the tree at root, as `nix path-info` prints it (sha256-<base64>), streamed."""
    h = hashlib.sha256()

    def s(x):
        x = x if isinstance(x, bytes) else os.fsencode(x)
        h.update(len(x).to_bytes(8, "little"))
        h.update(x)
        h.update(b"\0" * (-len(x) % 8))

    def node(p):
        st = os.lstat(p)
        s(b"(")
        s(b"type")
        if stat.S_ISLNK(st.st_mode):
            s(b"symlink")
            s(b"target")
            s(os.readlink(p))
        elif stat.S_ISDIR(st.st_mode):
            s(b"directory")
            for n in sorted(os.listdir(p), key=os.fsencode):
                s(b"entry")
                s(b"(")
                s(b"name")
                s(n)
                s(b"node")
                node(os.path.join(p, n))
                s(b")")
        elif stat.S_ISREG(st.st_mode):
            s(b"regular")
            if st.st_mode & 0o100:
                s(b"executable")
                s(b"")
            s(b"contents")
            h.update(st.st_size.to_bytes(8, "little"))
            with open(p, "rb") as f:
                for c in iter(lambda: f.read(CHUNK), b""):
                    h.update(c)
            h.update(b"\0" * (-st.st_size % 8))
        else:
            raise ValueError(f"{p}: not a file, directory or symlink, so it has no NAR form")
        s(b")")

    s(b"nix-archive-1")
    node(root)
    return "sha256-" + base64.b64encode(h.digest()).decode()


def nix32_decode(s):
    n = len(s) * 5 // 8
    out = bytearray(n)
    for i, ch in enumerate(reversed(s)):
        d = NIX32.index(ch)
        b, j = i * 5 // 8, i * 5 % 8
        out[b] |= (d << j) & 0xFF
        if b + 1 < n:
            out[b + 1] |= d >> (8 - j)
    return bytes(out)


def hash_bytes(h):
    """The digest of a NarHash in any of Nix's spellings (sha256-<base64>, sha256:<nix32>, sha256:<hex>)."""
    if h.startswith("sha256-"):
        return base64.b64decode(h[7:])
    if h.startswith("sha256:") and len(h) == 71:
        return bytes.fromhex(h[7:])
    if h.startswith("sha256:") and len(h) == 59:
        return nix32_decode(h[7:])
    raise ValueError(f"unrecognised NarHash {h!r}")


def check_votes(votes, nar_a, emit):
    """Two or more builders' real-path builds of outA, from different builder ids, all with outA's NarHash.
    Returns the number of failures.  Same-kernel votes pass here and are flagged: they cannot exclude (f)."""
    bad = 0
    for v in votes:
        same = hash_bytes(v[2]) == hash_bytes(nar_a)
        emit(f"VOTE {v[0]} kernel={v[1]} nar={v[2]} {'matches A' if same else 'DIFFERS from A'}")
        bad += not same
    if len({v[0] for v in votes}) < 2:
        emit("UNEXPLAINED votes: two votes from different builder ids are required")
        bad += 1
    if votes and len({v[1] for v in votes}) == 1:
        emit(
            f"NOTE votes share one kernel ({votes[0][1]}): independent for this category, not for (f)"
        )
    return bad


# ---- byte helpers --------------------------------------------------------------------------------------------------


@contextlib.contextmanager
def mapped(path):
    """The file's bytes as a read-only mmap (b'' for an empty file), so multi-GiB .debug files are not copied."""
    with open(path, "rb") as f:
        if os.fstat(f.fileno()).st_size == 0:
            yield b""
            return
        m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
        try:
            yield m
        finally:
            m.close()


def same_range(a, oa, b, ob, n):
    for k in range(0, n, CHUNK):
        m = min(CHUNK, n - k)
        if a[oa + k : oa + k + m] != b[ob + k : ob + k + m]:
            return False
    return True


def same_file(pa, pb):
    if os.path.getsize(pa) != os.path.getsize(pb):
        return False
    with mapped(pa) as a, mapped(pb) as b:
        return same_range(a, 0, b, 0, len(a))


def diff_runs(a, b, merge=4):
    """[(start, end)] of differing bytes of two equal-length buffers, runs closer than merge bytes joined."""
    runs = []
    for k in range(0, len(a), 4096):
        x, y = a[k : k + 4096], b[k : k + 4096]
        if x == y:
            continue
        for i in range(len(x)):
            if x[i] != y[i]:
                p = k + i
                if runs and p - runs[-1][1] < merge:
                    runs[-1][1] = p + 1
                else:
                    runs.append([p, p + 1])
    return [tuple(r) for r in runs]


def entropy(b):
    if not b:
        return 0.0
    n = len(b)
    return -sum(c / n * math.log2(c / n) for c in (b.count(x) for x in set(b)))


# ---- ELF ------------------------------------------------------------------------------------------------------------


class Elf:
    """Section headers of an ELF32/ELF64 file of either byte order: enough to name sections and compare them."""

    def __init__(self, data):
        if data[:4] != b"\x7fELF" or data[4] not in (1, 2) or data[5] not in (1, 2):
            raise ValueError("not an ELF file")
        e = "<" if data[5] == 1 else ">"
        if data[4] == 2:
            self.phoff, self.shoff = struct.unpack_from(e + "QQ", data, 0x20)
            hdr, self.shoff_at, self.shoff_len, shfmt = 0x34, 0x28, 8, e + "IIQQQQIIQQ"
        else:
            self.phoff, self.shoff = struct.unpack_from(e + "II", data, 0x1C)
            hdr, self.shoff_at, self.shoff_len, shfmt = 0x28, 0x20, 4, e + "IIIIIIIIII"
        (self.ehsize, self.phentsize, self.phnum, self.shentsize, self.shnum, self.shstrndx) = (
            struct.unpack_from(e + "HHHHHH", data, hdr)
        )
        if self.shnum == 0 or self.shstrndx >= self.shnum:
            raise ValueError("no section header table (or extended numbering)")
        raw = [
            struct.unpack_from(shfmt, data, self.shoff + i * self.shentsize)
            for i in range(self.shnum)
        ]
        stro = raw[self.shstrndx][4]
        self.secs = []
        for r in raw:  # name type flags addr offset size link info addralign entsize
            end = data.find(b"\0", stro + r[0])
            self.secs.append(
                {
                    "name": bytes(data[stro + r[0] : end]).decode("ascii", "replace"),
                    "type": r[1],
                    "flags": r[2],
                    "off": r[4],
                    "size": r[5],
                    "raw": r,
                }
            )

    def file_ranges(self):
        """[(offset, end)] of the header, program and section header tables, and every section with file bytes."""
        r = [
            (0, self.ehsize),
            (self.phoff, self.phoff + self.phnum * self.phentsize),
            (self.shoff, self.shoff + self.shnum * self.shentsize),
        ]
        r += [
            (s["off"], s["off"] + s["size"])
            for s in self.secs
            if s["type"] != SHT_NOBITS and s["size"]
        ]
        return sorted(r)


def gap_bytes(data, ranges):
    out, pos = bytearray(), 0
    for s, e in ranges:
        if s > pos:
            out += data[pos:s]
        pos = max(pos, e)
    return bytes(out + data[pos:])


def elf_section_diff(a, b):
    """The names of the sections whose bytes differ (by name, each file at its own offsets), or None if not ELF."""
    try:
        ea, eb = Elf(a), Elf(b)
    except (ValueError, struct.error, IndexError):
        return None
    bmap, seen, out = {}, {}, []
    for s in eb.secs:
        bmap.setdefault(s["name"], []).append(s)
    for s in ea.secs:
        k = seen[s["name"]] = seen.get(s["name"], -1) + 1
        t = bmap.get(s["name"], [])[k : k + 1]
        if not t:
            out.append(f"{s['name']}(only in A)")
        elif s["type"] == SHT_NOBITS:
            continue
        elif s["size"] != t[0]["size"] or not same_range(a, s["off"], b, t[0]["off"], s["size"]):
            out.append(s["name"])
    if a[: ea.ehsize] != b[: eb.ehsize]:
        out.append("<ELF header>")
    return out


def debug_elf_rule(a, b):
    """(b) inside one separate-debug ELF: everything equal but .debug_* section bytes and sizes and the offsets
    those sizes move.  Returns (the .debug_* sections that differ, problems)."""
    try:
        ea, eb = Elf(a), Elf(b)
    except (ValueError, struct.error, IndexError) as x:
        return [], [f"not a parseable ELF ({x})"]
    bad, dbg = [], []
    ha, hb = bytearray(a[: ea.ehsize]), bytearray(b[: eb.ehsize])
    for h, e in ((ha, ea), (hb, eb)):
        h[e.shoff_at : e.shoff_at + e.shoff_len] = bytes(e.shoff_len)
    if ha != hb:
        bad.append("the ELF header differs beyond e_shoff")
    if (
        a[ea.phoff : ea.phoff + ea.phnum * ea.phentsize]
        != b[eb.phoff : eb.phoff + eb.phnum * eb.phentsize]
    ):
        bad.append("the program headers differ")
    if len(ea.secs) != len(eb.secs):
        return dbg, bad + [f"{len(ea.secs)} vs {len(eb.secs)} sections"]
    other, loaded = [], []  # sections that are not .debug_* and differ; the first allocated one
    for i, (sa, sb) in enumerate(zip(ea.secs, eb.secs)):
        isdbg = sa["name"].startswith(".debug_")
        keep = [
            k for k in range(10) if k != 4 and not (isdbg and k == 5)
        ]  # sh_offset; sh_size of .debug_*
        if sa["name"] != sb["name"] or [sa["raw"][k] for k in keep] != [sb["raw"][k] for k in keep]:
            other.append(f"{sa['name']}(header)")
            continue
        if sa["flags"] & SHF_ALLOC and sa["type"] != SHT_NOBITS and not loaded:
            loaded.append(sa["name"])
            bad.append(
                f"{sa['name']}: an allocated section with file bytes, so not a separate-debug file"
            )
        if sa["type"] == SHT_NOBITS:
            continue
        if sa["size"] == sb["size"] and same_range(a, sa["off"], b, sb["off"], sa["size"]):
            continue
        if isdbg:
            dbg.append(sa["name"])
        else:
            other.append(sa["name"])
    if other:
        bad.append(f"sections that are not .debug_* differ: {' '.join(other[:20])}")
    ga, gb = gap_bytes(a, ea.file_ranges()), gap_bytes(b, eb.file_ranges())
    if ga != gb and (ga.strip(b"\0") or gb.strip(b"\0")):
        bad.append("bytes outside every section differ (and are not zero padding)")
    return dbg, bad


def debug_only_elf(data):
    """None when data is an ELF whose every allocated section has no file bytes (a separate-debug file)."""
    try:
        e = Elf(data)
    except (ValueError, struct.error, IndexError) as x:
        return f"not a parseable ELF ({x})"
    loaded = [s["name"] for s in e.secs if s["flags"] & SHF_ALLOC and s["type"] != SHT_NOBITS]
    return f"allocated sections with file bytes: {' '.join(loaded[:6])}" if loaded else None


# ---- GHC (category a) -------------------------------------------------------------------------------------------


def uleb(n):
    out = bytearray()
    while n > 127:
        out.append((n & 127) | 128)
        n >>= 7
    out.append(n)
    return bytes(out)


def sleb(n):
    out = bytearray()
    while True:
        byte = n & 127
        n >>= 7
        if (n == 0 and not byte & 64) or (n == -1 and byte & 64):
            out.append(byte)
            return bytes(out)
        out.append(byte | 128)


def fp_bytes(h):
    """A GHC Fingerprint as GHC.Utils.Binary writes it: its two Word64 halves, each ULEB128."""
    return uleb(int(h[:16], 16)) + uleb(int(h[16:], 16))


FAKE_IFACE = {}  # the selftest's --show-iface output by file path


def iface_text(ghc, path):
    if path in FAKE_IFACE:
        return FAKE_IFACE[path]
    r = subprocess.run([ghc, "--show-iface", path], capture_output=True, text=True, timeout=600)
    if r.returncode:
        raise ValueError(f"ghc --show-iface failed: {r.stderr.strip()[:160]}")
    return r.stdout


def iface_header(text):
    """The interface hashes that only the module's own source and flags determine: src_hash, flag, opt, hpc and
    plugin hashes.  A path in the source moves src_hash; the others must never differ."""
    return dict(
        re.findall(
            r"^\s*(src_hash|flag hash|opt_hash|hpc_hash|plugin_hash): ([0-9a-f]{32})$", text, re.M
        )
    )


def tokenise(data, fps):
    """[(start, end, fingerprint)] of every occurrence of each fingerprint's encoding, by position, no overlaps."""
    hits = []
    for h in fps:
        enc = fp_bytes(h)
        i = data.find(enc)
        while i >= 0:
            hits.append((i, i + len(enc), h))
            i = data.find(enc, i + 1)
    out, end = [], 0
    for s, e, h in sorted(hits):
        if s >= end:
            out.append((s, e, h))
            end = e
    return out


def literals(n, toks):
    """[(start, end)] of the bytes between tokens (len(toks) + 1 of them, some empty)."""
    out, pos = [], 0
    for s, e, _ in toks:
        out.append((pos, s))
        pos = e
    return out + [(pos, n)]


def align_hi(a, b, ta, tb):
    """Check that a and b differ only in their fingerprint tokens and in the 4-byte big-endian Bin pointers
    (absolute offsets) those tokens' length changes move.  Returns (the aligned fingerprint pairs, problems)."""
    if len(ta) != len(tb):
        return [], [f"{len(ta)} vs {len(tb)} fingerprints"]
    la, lb = literals(len(a), ta), literals(len(b), tb)
    starts = [s for s, _ in la]

    def a2b(
        x,
    ):  # an A offset at or inside a literal (end included) -> B offset; None inside a token
        i = max(
            0,
            min(
                len(starts) - 1,
                next((k - 1 for k, s in enumerate(starts) if s > x), len(starts) - 1),
            ),
        )
        s, e = la[i]
        return lb[i][0] + x - s if s <= x <= e else None

    bad = []
    for (sa, ea), (sb, eb) in zip(la, lb):
        if ea - sa != eb - sb:
            bad.append(f"the bytes between fingerprints at A+{sa} change length")
            continue
        x, y, cov = a[sa:ea], b[sb:eb], -1
        if x == y:
            continue
        for p in (k for k in range(len(x)) if x[k] != y[k]):
            if p < cov:
                continue
            for s in range(max(0, p - 3), min(p, len(x) - 4) + 1):
                va, vb = int.from_bytes(x[s : s + 4], "big"), int.from_bytes(y[s : s + 4], "big")
                if va != vb and a2b(va) == vb:
                    cov = s + 4
                    break
            else:
                bad.append(f"byte A+{sa + p} differs and is no fingerprint or shifted pointer")
                if len(bad) > 3:
                    return [], bad
    return [(x[2], y[2]) for x, y in zip(ta, tb)], bad


def ghc_hi_rule(pa, pb, rels, ghc, out_path):
    """(a) GHC interfaces: each file differs only in fingerprints (and the pointers they move), the fingerprint
    renaming is one bijection across all files, and every changed module either names $out (a Paths_ module, whose
    src_hash and declaration hashes cover the path) or records a changed hash of one that does.
    Returns ({rel: detail} explained, {rel: why} unexplained)."""
    info, unexpl, fmap, rmap = {}, {}, {}, {}
    for rel in rels:
        try:
            txa, txb = (
                iface_text(ghc, os.path.join(pa, rel)),
                iface_text(ghc, os.path.join(pb, rel)),
            )
        except (ValueError, OSError, subprocess.TimeoutExpired) as x:
            unexpl[rel] = str(x)
            continue
        with open(os.path.join(pa, rel), "rb") as f:
            a = f.read()
        with open(os.path.join(pb, rel), "rb") as f:
            b = f.read()
        pairs, probs = align_hi(
            a, b, tokenise(a, set(FP.findall(txa))), tokenise(b, set(FP.findall(txb)))
        )
        if FP.sub("H", txa) != FP.sub("H", txb):
            probs.append("ghc --show-iface differs beyond fingerprints")
        for x, y in pairs:
            if fmap.setdefault(x, y) != y or rmap.setdefault(y, x) != x:
                probs.append(f"fingerprint {x} is renamed two ways")
        changed = {x for x, y in pairs if x != y}
        if not probs and not changed:
            probs.append("the bytes differ but no fingerprint does")
        ha, hb = iface_header(txa), iface_header(txb)
        for k in sorted(k for k in set(ha) | set(hb) if ha.get(k) != hb.get(k)):
            if k != "src_hash" or out_path not in txa:
                probs.append(
                    f"{k} differs"
                    + (", but the module source names no $out" if k == "src_hash" else "")
                )
        if probs:
            unexpl[rel] = "; ".join(probs[:3])
        else:
            info[rel] = (out_path in txa, changed, set(FP.findall(txa)))
    derived, ok = set(), {r for r, v in info.items() if v[0]}
    for r in ok:
        derived |= info[r][1]
    grew = True
    while grew:
        grew = False
        for r, (_, changed, seen) in info.items():
            if r not in ok and seen & derived:
                ok.add(r)
                derived |= changed
                grew = True
    expl = {}
    for r, (root, changed, _) in info.items():
        if r in ok:
            expl[r] = f"{len(changed)} fingerprints, " + (
                "the module names $out" if root else "downstream of a module that names $out"
            )
        else:
            unexpl[r] = (
                "fingerprints changed, but the module names no $out and records no changed hash"
            )
    return expl, unexpl


def conf_fields(text):
    """A Cabal installed-package .conf as {field: value} (continuation lines joined)."""
    out, key = {}, None
    for line in text.splitlines():
        m = re.match(r"^([A-Za-z-]+):\s*(.*)$", line)
        if m:
            key = m.group(1)
            out[key] = m.group(2)
        elif key and line[:1].isspace():
            out[key] += " " + line.strip()
    return out


def conf_abi(tree, text, ghc, out_path):
    """What `ghc --abi-hash` gives for the conf's exposed modules read from tree: md5 over the Binary encodings of
    hiVersion (an Integer) and each module's ABI hash.  Re-exports ("X from unit:Y") are not the package's own."""
    f = conf_fields(text)
    idir = f.get("import-dirs", "").split()
    if len(idir) != 1 or not idir[0].startswith(out_path):
        raise ValueError(f"import-dirs {idir} is not one directory under {out_path}")
    base = tree + idir[0][len(out_path) :]
    data, toks, ver = b"", re.split(r"[\s,]+", f.get("exposed-modules", "").strip()), None
    for i, mod in enumerate(toks):
        if (
            not mod
            or mod == "from"
            or "from" in toks[max(0, i - 1) : i]
            or toks[i + 1 : i + 2] == ["from"]
        ):
            continue
        t = iface_text(ghc, os.path.join(base, mod.replace(".", "/") + ".hi"))
        m, v = (
            re.search(r"ABI hash: ([0-9a-f]{32})", t),
            re.search(r"^interface \S+ (\d+)$", t, re.M),
        )
        if not m or not v or ver not in (None, v.group(1)):
            raise ValueError(f"{mod}: no ABI hash or interface version in --show-iface")
        data, ver = data + fp_bytes(m.group(1)), v.group(1)
    if ver is None:
        raise ValueError("no exposed module of the package's own")
    return hashlib.md5(b"\0" + sleb(int(ver)) + data).hexdigest()  # hiVersion is put_ as an Integer


def ghc_conf_rule(pa, pb, rel, ghc, out_path):
    """(a) a package.conf.d entry: only its abi: line differs, and each side's abi is ghc --abi-hash of that
    side's interfaces.  Returns ((abiA, abiB), None) or (None, why)."""
    with open(os.path.join(pa, rel)) as f:
        ta = f.read()
    with open(os.path.join(pb, rel)) as f:
        tb = f.read()
    la, lb = ta.splitlines(), tb.splitlines()
    if len(la) != len(lb) or any(
        x != y and not (x.startswith("abi:") and y.startswith("abi:")) for x, y in zip(la, lb)
    ):
        return None, "lines other than abi: differ"
    abis = []
    for tree, text in ((pa, ta), (pb, tb)):
        rec = conf_fields(text).get("abi", "")
        try:
            calc = conf_abi(tree, text, ghc, out_path)
        except (ValueError, OSError, subprocess.TimeoutExpired) as x:
            return None, f"cannot recompute abi: {x}"
        if calc != rec:
            return None, f"abi {rec} is not ghc --abi-hash of its modules ({calc})"
        abis.append(rec)
    return tuple(abis), None


# ---- the categories -----------------------------------------------------------------------------------------------


def rewritten_copy(src, old, new, dst):
    """Copy the tree src to dst replacing the 32-character hash part old with new in names, symlink targets and file
    bytes, as Nix's RewritingSink does to a NAR."""
    ob, nb = old.encode(), new.encode()
    for rel, kind in walk(src).items():
        p, q = os.path.join(src, rel), os.path.join(dst, rel.replace(old, new))
        if kind[0] == "dir":
            os.makedirs(q, exist_ok=True)
        elif kind[0] == "link":
            os.symlink(kind[1].replace(old, new), q)
        else:
            with open(p, "rb") as f, open(q, "wb") as g:
                g.write(f.read().replace(ob, nb))
            os.chmod(q, 0o755 if kind[1] else 0o644)


def tree_diff(pa, pb):
    """(regular files whose bytes differ, structural differences) between two trees."""
    ta, tb = walk(pa), walk(pb)
    files, other = [], []
    for rel in sorted(set(ta) | set(tb)):
        x, y = ta.get(rel), tb.get(rel)
        if x != y:
            other.append(f"{rel or '.'}: {x} vs {y}")
        elif x[0] == "reg" and not same_file(os.path.join(pa, rel), os.path.join(pb, rel)):
            files.append(rel)
    return files, other


def describe(pa, pb, rel, hosts):
    """Why a differing file is suspicious: its differing ELF sections or first line, and the (d)/(f) detectors."""
    with mapped(os.path.join(pa, rel)) as a, mapped(os.path.join(pb, rel)) as b:
        secs = elf_section_diff(a, b)
        if secs is not None:
            what = (
                "ELF sections differ: " + " ".join(secs[:12]) + (" ..." if len(secs) > 12 else "")
            )
        elif len(a) != len(b) or len(a) > SCAN_MAX:
            what = f"{len(a)} vs {len(b)} bytes"
        else:
            what = f"{sum(e - s for s, e in diff_runs(a, b, 1))} bytes differ"
        sus = []
        if len(a) == len(b) and len(a) <= SCAN_MAX:
            runs = [
                (s, e)
                for s, e in diff_runs(a, b)
                if e - s >= 16 and entropy(a[s:e]) >= 3.3 and entropy(b[s:e]) >= 3.3
            ]
            if runs:
                sus.append(
                    f"(d) {len(runs)} high-entropy equal-length runs, first {runs[0][1] - runs[0][0]} "
                    f"bytes at {runs[0][0]}: a per-build key or seed looks like this"
                )
        if CONFIG_NAME.search(rel):
            sus.append(
                "(f) a build-configuration record differs: look for a value probed from the running kernel"
            )
        for h in hosts:
            if a.find(h.encode()) >= 0 or b.find(h.encode()) >= 0:
                sus.append(f"(f) names the builder environment {h!r}")
    return what + "".join(f"; SUSPECT {s}" for s in sus)


def drv_outputs(drv):
    """{output name: store path} from a .drv file's ATerm."""
    with open(drv) as f:
        head = f.read(1 << 20)
    m = re.match(r"Derive\(\[(.*?)\]\s*,\s*\[", head, re.S)
    return dict(re.findall(r'\("([^"]+)","(/nix/store/[^"]+)"', m.group(1))) if m else {}


def scope_b(pa, opt, emit):
    """(b) scope: a -debug output holding only separate-debug ELF files, and every sibling output identical
    between the two builds.  Returns the number of failures."""
    bad, name = 0, os.path.basename(opt.out_path)
    if not name.endswith("-debug"):
        emit(f"UNEXPLAINED scope: {name} is not a -debug output")
        bad += 1
    for rel, kind in walk(pa).items():
        if kind[0] == "dir":
            continue
        why = None
        if kind[0] == "link":
            why = (
                None
                if DEBUG_LINK.match(rel)
                else "a symlink outside lib/debug/.build-id/xx/*.executable"
            )
        elif kind[0] != "reg" or not DEBUG_FILE.match(rel):
            why = "not a lib/debug/.build-id/xx/<id>.debug file"
        else:
            with mapped(os.path.join(pa, rel)) as d:
                why = debug_only_elf(d)
        if why:
            bad += 1
            if bad <= SCOPE_SHOWN:
                emit(f"UNEXPLAINED scope {rel}: {why}")
    if bad > SCOPE_SHOWN:
        emit(f"UNEXPLAINED scope: {bad - SCOPE_SHOWN} more files outside the debug layout")
    sibs = dict(opt.sibling)
    for n, (h1, h2) in sorted(sibs.items()):
        same = hash_bytes(h1) == hash_bytes(h2)
        emit(f"{'EXPLAINED b-sibling-same' if same else 'UNEXPLAINED sibling'} {n}: {h1} vs {h2}")
        bad += not same
    if opt.drv:
        outs = drv_outputs(opt.drv)
        mine = [n for n, p in outs.items() if p == opt.out_path]
        missing = sorted(set(outs) - set(mine) - set(sibs))
        if not mine:
            emit(f"UNEXPLAINED scope: {opt.out_path} is not an output of {opt.drv}")
            bad += 1
        if missing:
            emit(f"UNEXPLAINED scope: no --sibling for output(s) {' '.join(missing)}")
            bad += 1
    elif not sibs:
        emit("UNEXPLAINED scope: no --sibling: every other output must be shown identical")
        bad += 1
    return bad


def check_a(pa, pb, files, opt, emit):
    """(a) self-path hashing.  Returns the differing files left unexplained."""
    left, subst = [], []
    for rel in [f for f in files if GHC_CONF.search(f)]:
        abis, why = ghc_conf_rule(pa, pb, rel, opt.ghc, opt.out_path)
        if why:
            emit(f"UNEXPLAINED {rel}: {why}")
            left.append(rel)
        else:
            subst.append(abis)
            emit(
                f"EXPLAINED a-ghc-conf-abi {rel}: abi {abis[0]} -> {abis[1]}, each "
                "ghc --abi-hash of its own interfaces"
            )
    his = [f for f in files if GHC_HI.search(f)]
    expl, unexpl = ghc_hi_rule(pa, pb, his, opt.ghc, opt.out_path) if his and opt.ghc else ({}, {})
    for rel in his:
        if rel in expl:
            emit(f"EXPLAINED a-ghc-hi {rel}: {expl[rel]}")
        else:
            emit(f"UNEXPLAINED {rel}: {unexpl.get(rel, 'no --ghc to read the interface')}")
            left.append(rel)
    for rel in [f for f in files if GHC_CACHE.search(f)]:
        with open(os.path.join(pa, rel), "rb") as f:
            a = f.read()
        with open(os.path.join(pb, rel), "rb") as f:
            b = f.read()
        for x, y in subst:
            a = a.replace(x.encode(), y.encode())
        if subst and a == b:
            emit(
                f"EXPLAINED a-ghc-package-cache {rel}: only the {len(subst)} conf abi strings differ"
            )
        else:
            emit(f"UNEXPLAINED {rel}: differs beyond the explained conf abi strings")
            left.append(rel)
    done = set(his) | {f for f in files if GHC_CONF.search(f) or GHC_CACHE.search(f)}
    return left + [f for f in files if f not in done]


def check_b(pa, pb, files, emit):
    """(b) debug-only toolchain nondeterminism, inside each differing file.  Returns files left unexplained."""
    left = []
    for rel in files:
        with mapped(os.path.join(pa, rel)) as a, mapped(os.path.join(pb, rel)) as b:
            dbg, bad = debug_elf_rule(a, b)
        if not DEBUG_FILE.match(rel):
            bad.insert(0, "not a lib/debug/.build-id/xx/<id>.debug file")
        if bad:
            emit(f"UNEXPLAINED {rel}: {'; '.join(bad)}")
            left.append(rel)
        else:
            emit(
                f"EXPLAINED b-debug-sections {rel}: only {' '.join(dbg)} differ (and the offsets they move)"
            )
    return left


def check_e5(nar_a, nar_b, opt, emit):
    """(e5) resource-limited: a vote, not a diff.  Returns the number of failures."""
    bad = 0
    if hash_bytes(nar_b) != hash_bytes(nar_a):
        emit(f"UNEXPLAINED NarHash: B {nar_b} differs from A; (e5) needs two builds that agree")
        bad += 1
    text = ""
    if opt.log:
        with open(opt.log, errors="replace") as f:
            text = f.read()
    if NONDET.search(text):
        emit(
            "UNEXPLAINED log: the check ran to the end and found a difference, so it is not resource-limited"
        )
        bad += 1
    m = RESOURCE.search(text)
    if m:
        emit(f"EXPLAINED e5-resource log: {m.group(0)!r}")
    else:
        emit("UNEXPLAINED log: no --log showing the check fail for lack of disk or memory")
        bad += 1
    emit(
        "NOTE (e5) is a vote, not a diff: it shows two builders agree, not why --check could not finish"
    )
    return bad


def run_category(cat, pa, pb, opt, emit):
    """Emit the report lines for one category check of the pair.  Returns the number of failures."""
    # The report names content (store path, NarHashes), never where the copies sit, so that a publisher who
    # re-runs it on its own copy of the evidence gets the same report hash.
    nar_a = nar_hash(pa)
    emit(f"A out-path={opt.out_path} nar={nar_a}")
    nar_b = nar_hash(pb)
    emit(f"B nar={nar_b}" + (f" built-at={opt.path_b}" if opt.path_b else ""))
    bad = check_votes(opt.vote, nar_a, emit)
    hosts = sorted({v[0] for v in opt.vote})  # builder ids; a kernel string is in every crt ident
    if cat == "e5":
        return bad + check_e5(nar_a, nar_b, opt, emit)
    if cat == "b":
        bad += scope_b(pa, opt, emit)
    tmp = None
    try:
        if cat == "a" and opt.path_b:
            old, new = HASH32.match(opt.path_b), HASH32.match(opt.out_path)
            if not old or not new:
                raise SystemExit(
                    f"--path-b {opt.path_b} and --out-path {opt.out_path} must both be store paths"
                )
            tmp = tempfile.mkdtemp(prefix="rcc-")
            pb = os.path.join(tmp, "b")
            rewritten_copy(opt.b_orig, old.group(1), new.group(1), pb)
            emit(f"NOTE B rewritten {old.group(1)} -> {new.group(1)} (Nix's hash rewrite)")
        elif cat == "a" and not opt.b_orig.endswith(".check"):
            emit(
                "UNEXPLAINED B: neither a --check copy (*.check) nor built at another path (--path-b), so no "
                "path-dependent byte can differ"
            )
            bad += 1
        files, other = tree_diff(pa, pb)
        for o in other:
            emit(f"UNEXPLAINED tree {o}")
            bad += 1
        left = check_a(pa, pb, files, opt, emit) if cat == "a" else check_b(pa, pb, files, emit)
        for rel in left:
            emit(f"UNEXPLAINED {rel}: {describe(pa, pb, rel, hosts)}")
        emit(f"NOTE {len(files)} differing files, {len(files) - len(left)} explained")
        return bad + len(left)
    finally:
        if tmp:
            shutil.rmtree(tmp)


def run_detect(pa, pb, opt, emit):
    """Label every difference with the (d)/(f) detectors; any difference at all FAILs (nothing is excepted)."""
    emit(f"A nar={nar_hash(pa)}")
    emit(f"B nar={nar_hash(pb)}")
    if opt.vote and len({v[1] for v in opt.vote}) == 1:
        emit(f"NOTE votes share one kernel ({opt.vote[0][1]}): they cannot detect (f)")
    files, other = tree_diff(pa, pb)
    hosts = sorted({v[0] for v in opt.vote})  # builder ids; a kernel string is in every crt ident
    for o in other:
        emit(f"UNEXPLAINED tree {o}")
    for rel in files:
        emit(f"UNEXPLAINED {rel}: {describe(pa, pb, rel, hosts)}")
    return len(files) + len(other)


def self_hash():
    with open(os.path.abspath(__file__), "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()[:16]


def parse(argv):
    p = argparse.ArgumentParser(prog="repro-category-check.py", add_help=False)
    p.add_argument("--category", choices=["a", "b", "e5", "detect"])
    p.add_argument("--vote", action="append", default=[], type=lambda s: s.split(",", 2))
    p.add_argument(
        "--sibling",
        action="append",
        default=[],
        type=lambda s: (s.split("=", 1)[0], tuple(s.split("=", 1)[1].split(",", 1))),
    )
    for o in ("--out-path", "--ghc", "--path-b", "--drv", "--log"):
        p.add_argument(o)
    p.add_argument("A")
    p.add_argument("B")
    opt = p.parse_args(argv)
    if any(len(v) != 3 for v in opt.vote) or any(len(h) != 2 for _, h in opt.sibling):
        p.error("--vote ID,KERNEL,NARHASH; --sibling NAME=H1,H2")
    opt.b_orig = opt.B.rstrip("/")
    opt.out_path = opt.out_path or os.path.realpath(opt.A)
    if opt.category != "detect" and not opt.out_path.startswith(STORE):
        p.error("--out-path: the store path outA was built at")
    return opt


def check(argv, out=print):
    """Run one check; print the report.  Returns 0 PASS, 1 FAIL."""
    opt = parse(argv)
    lines = []
    lines.append(f"repro-category-check {self_hash()} category={opt.category}")
    if opt.category == "detect":
        bad = run_detect(opt.A, opt.b_orig, opt, lines.append)
    else:
        bad = run_category(opt.category, opt.A, opt.b_orig, opt, lines.append)
    rep = hashlib.sha256("\n".join(lines).encode()).hexdigest()
    lines.append(
        f"{'PASS' if bad == 0 else 'FAIL'} category={opt.category} failures={bad} "
        f"validator={self_hash()} report={rep}"
    )
    for line in lines:
        out(line)
    return 0 if bad == 0 else 1


# ---- selftest: every rule PASSes its good case and FAILs a crafted bad one ----------------------------------------


def mkelf(secs):
    """A minimal little-endian ELF64 ET_DYN: secs = [(name, type, flags, data | size for SHT_NOBITS)], laid out in
    order after the header, then .shstrtab and the section header table."""
    names = b"\0" + b"".join(n.encode() + b"\0" for n, *_ in secs) + b".shstrtab\0"
    body, hdrs, pos, noff = bytearray(), [struct.pack("<IIQQQQIIQQ", *[0] * 10)], 64, 1
    for name, typ, flags, data in secs + [(".shstrtab", 3, 0, names)]:
        size = data if typ == SHT_NOBITS else len(data)
        hdrs.append(struct.pack("<IIQQQQIIQQ", noff, typ, flags, 0, pos, size, 0, 0, 1, 0))
        noff += len(name) + 1
        if typ != SHT_NOBITS:
            body += data
            pos += len(data)
    ident = b"\x7fELF" + bytes([2, 1, 1]) + bytes(9)
    head = ident + struct.pack(
        "<HHIQQQIHHHHHH", 3, 62, 1, 0, 0, pos, 0, 64, 56, 0, 64, len(hdrs), len(hdrs) - 1
    )
    return head + bytes(body) + b"".join(hdrs)


def debug_elf(info=b"\x11" * 40, symtab=b"\0sym_a\0", text=None):
    """A separate-debug ELF as gobjcopy --only-keep-debug writes it: allocated sections NOBITS."""
    secs = [
        (".text", 1, 6, text) if text else (".text", SHT_NOBITS, 6, 0x100),
        (".comment", 1, 0, b"GCC\0"),
        (".debug_info", 1, 0x800, info),
        (".note.gnu.build-id", 7, 0, b"\4\0\0\0\24\0\0\0\3\0\0\0GNU\0" + bytes(20)),
        (".symtab", 2, 0, symtab),
        (".strtab", 3, 0, b"\0"),
    ]
    return mkelf(secs)


def put(root, files):
    """Write {rel: bytes | ('link', target) | ('exec', bytes)} under root."""
    for rel, v in files.items():
        p = os.path.join(root, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        if isinstance(v, tuple) and v[0] == "link":
            os.symlink(v[1], p)
        else:
            with open(p, "wb") as f:
                f.write(v[1] if isinstance(v, tuple) else v)
            os.chmod(p, 0o755 if isinstance(v, tuple) else 0o644)


def fake_hi(fps, ptr_at_end=True):
    """Bytes shaped like a .hi: a header, the fingerprints' encodings between literal bytes, a 4-byte big-endian
    pointer to the trailing dictionary, and the dictionary (a module name)."""
    b = bytearray(b"\x01\xfa\xce\x64\x04" + b"9103" + b"\0")
    for h in fps:
        b += fp_bytes(h) + b"LIT"
    at = len(b)
    b += b"\0\0\0\0" + b"payload-bytes"
    b[at : at + 4] = (len(b)).to_bytes(4, "big") if ptr_at_end else b"\0\0\0\7"
    return bytes(b + b"Paths_x getBinDir")


def iface(mod, src, ih, abi, path=None, imports=()):
    """--show-iface text for a fake module (its fingerprints, optionally naming path, importing (mod, abi) pairs)."""
    t = (
        f"interface {mod} 9103\n  interface hash: {ih}\n  ABI hash: {abi}\n  flag hash: {'f' * 32}\n"
        f"  src_hash: {src}\n"
    )
    t += "".join(f"import safe {m} {h}\n" for m, h in imports)
    return t + (f'  getBinDir = "{path}/bin"\n' if path else "")


def selftest_a(tmp, run):
    out = STORE + "a" * 32 + "-hs-1.0"

    def H(c, big=True):
        """A fingerprint whose ULEB encoding is 9-10 bytes per half (big) or 1 byte per half."""
        return (c * 16 if big else "0" * 15 + c) * 2

    s1, s2, i1, i2, b1, b2 = H("1", False), H("e"), H("2"), H("3", False), H("4"), H("5")
    j1, j2, k1 = H("6"), H("7"), H("8")

    def pair(tag, a_files, b_files, texts):
        pa, pb = os.path.join(tmp, tag, "A"), os.path.join(tmp, tag, out[11:] + ".check")
        put(pa, a_files)
        put(pb, b_files)
        for rel, (ta, tb) in texts.items():
            FAKE_IFACE[os.path.join(pa, rel)] = ta
            FAKE_IFACE[os.path.join(pb, rel)] = tb
        return pa, pb

    paths = {"P.hi": (fake_hi([s1, i1, b1]), fake_hi([s2, i2, b2]))}
    ptxt = {"P.hi": (iface("P", s1, i1, b1, out), iface("P", s2, i2, b2, out))}
    imp = {"I.hi": (fake_hi([j1, b1, k1]), fake_hi([j2, b2, k1]))}
    itxt = {
        "I.hi": (
            iface("I", k1, j1, k1, None, [("P", b1)]),
            iface("I", k1, j2, k1, None, [("P", b2)]),
        )
    }
    base = ["--category", "a", "--ghc", "fake", "--out-path", out]
    for label, want, files, texts, must in (
        (
            "POS Paths module: src_hash, hashes and the pointer they shift",
            True,
            paths,
            ptxt,
            "a-ghc-hi P.hi",
        ),
        (
            "POS an importer that records the Paths module's new ABI hash",
            True,
            {**paths, **imp},
            {**ptxt, **itxt},
            "downstream",
        ),
        (
            "NEG a non-hash byte flipped (in the dictionary)",
            False,
            {"P.hi": (paths["P.hi"][0], paths["P.hi"][1][:-1] + b"q")},
            ptxt,
            "no fingerprint or shifted pointer",
        ),
        (
            "NEG a pointer that does not follow the shift",
            False,
            {"P.hi": (fake_hi([s1, i1, b1]), fake_hi([s2, i2, b2], ptr_at_end=False))},
            ptxt,
            "UNEXPLAINED P.hi",
        ),
        (
            "NEG src_hash changed in a module that names no $out",
            False,
            paths,
            {"P.hi": (iface("P", s1, i1, b1), iface("P", s2, i2, b2))},
            "names no $out",
        ),
        (
            "NEG a changed module that records no changed hash",
            False,
            {"I.hi": (fake_hi([j1, k1]), fake_hi([j2, k1]))},
            {"I.hi": (iface("I", k1, j1, k1), iface("I", k1, j2, k1))},
            "records no changed hash",
        ),
        (
            "NEG the flag hash differs",
            False,
            paths,
            {"P.hi": (ptxt["P.hi"][0], ptxt["P.hi"][1].replace("f" * 32, "c" * 32))},
            "flag hash differs",
        ),
        (
            "NEG a differing file the category has no rule for",
            False,
            {**paths, "bin/tool": (b"\x7fELF-x", b"\x7fELF-y")},
            ptxt,
            "UNEXPLAINED bin/tool",
        ),
    ):
        pa, pb = pair(
            label[:3] + str(len(FAKE_IFACE)),
            {k: v[0] for k, v in files.items()},
            {k: v[1] for k, v in files.items()},
            texts,
        )
        vote = vote_args(pa)
        run(f"(a) {label}", want, base + vote + [pa, pb], must)
    return selftest_a_conf(tmp, run, out, base)


def selftest_a_conf(tmp, run, out, base):
    """(a) package.conf.d abi: and package.cache, and B built at another real path (--path-b)."""
    h1, h2, h3 = "9" * 32, "8" * 32, "7" * 32

    def conf_tree(root, abi_mod, abi_rec, extra=b""):
        idir = out + "/lib/x"
        put(
            root,
            {
                "lib/x/M.hi": fake_hi([abi_mod]),
                "pkg/package.conf.d/p.conf": (
                    f"name: p\nabi: {abi_rec}\nexposed-modules:\n    M, R from q:R\n"
                    f"import-dirs:\n    {idir}\n"
                ).encode(),
                "pkg/package.conf.d/package.cache": b"\0\0" + abi_rec.encode() + b"\0" + extra,
            },
        )
        FAKE_IFACE[os.path.join(root, "lib/x/M.hi")] = iface("M", h3, abi_mod, abi_mod, out)
        return root

    def abi(h):
        return hashlib.md5(b"\0" + sleb(9103) + fp_bytes(h)).hexdigest()

    for label, want, (ma, ra), (mb, rb), extra, must in (
        (
            "POS conf abi = ghc --abi-hash on both sides; package.cache only those strings",
            True,
            (h1, abi(h1)),
            (h2, abi(h2)),
            b"",
            "a-ghc-package-cache",
        ),
        (
            "NEG conf abi that is not the modules' abi hash",
            False,
            (h1, abi(h1)),
            (h2, abi(h1 + "")[:31] + "0"),
            b"",
            "is not ghc --abi-hash",
        ),
        (
            "NEG package.cache differs beyond the abi strings",
            False,
            (h1, abi(h1)),
            (h2, abi(h2)),
            b"x",
            "beyond the explained",
        ),
    ):
        d = os.path.join(tmp, "conf" + label[:3] + str(len(FAKE_IFACE)))
        pa = conf_tree(os.path.join(d, "A"), ma, ra)
        pb = conf_tree(os.path.join(d, out[11:] + ".check"), mb, rb, extra)
        run(f"(a) {label}", want, base + vote_args(pa) + [pa, pb], must)
    other = STORE + "p" * 32 + "-hs-1.0"
    d = os.path.join(tmp, "pathb")
    put(os.path.join(d, "A"), {"share/x": (out + "/share").encode(), "l": ("link", out + "/share")})
    put(
        os.path.join(d, "B"),
        {"share/x": (other + "/share").encode(), "l": ("link", other + "/share")},
    )
    run(
        "(a) POS B built at another real path, rewritten to A's",
        True,
        base
        + vote_args(os.path.join(d, "A"))
        + ["--path-b", other, os.path.join(d, "A"), os.path.join(d, "B")],
        "rewritten",
    )
    run(
        "(a) NEG B is neither a .check copy nor --path-b",
        False,
        base + vote_args(os.path.join(d, "A")) + [os.path.join(d, "A"), os.path.join(d, "B")],
        "neither a --check",
    )


def vote_args(pa, ids=("x1", "x2"), kernels=("k1", "k1")):
    h = nar_hash(pa)
    return [a for i, k in zip(ids, kernels) for a in ("--vote", f"{i},{k},{h}")]


def selftest_b(tmp, run):
    out = STORE + "b" * 32 + "-p-1.0-debug"
    dbg = "lib/debug/.build-id/ab/" + "c" * 38
    sib = ["--sibling", "out=sha256-" + "A" * 43 + "=,sha256-" + "A" * 43 + "="]

    def case(label, want, fa, fb, must, extra=sib, name=None):
        d = os.path.join(tmp, "b" + str(len(os.listdir(tmp))))
        pa, pb = os.path.join(d, "A"), os.path.join(d, os.path.basename(name or out) + ".check")
        put(pa, fa)
        put(pb, fb)
        run(
            f"(b) {label}",
            want,
            ["--category", "b", "--out-path", name or out] + vote_args(pa) + extra + [pa, pb],
            must,
        )

    exe = {dbg + ".executable": ("link", STORE + "e" * 32 + "-p-1.0/lib/libp.so")}
    a = {dbg + ".debug": debug_elf(), **exe}
    case(
        "POS only .debug_info differs (bytes and size)",
        True,
        a,
        {dbg + ".debug": debug_elf(info=b"\x12" * 52), **exe},
        "b-debug-sections",
    )
    case(
        "NEG .symtab differs (a .llvm.<n> suffix: the crabtime class)",
        False,
        a,
        {dbg + ".debug": debug_elf(symtab=b"\0sym_b\0"), **exe},
        "not .debug_* differ: .symtab",
    )
    case(
        "NEG an allocated .text with file bytes differs",
        False,
        {dbg + ".debug": debug_elf(text=b"\x90" * 8)},
        {dbg + ".debug": debug_elf(text=b"\x91" * 8)},
        "not .debug_* differ: .text",
    )
    case(
        "NEG the output is not -debug",
        False,
        a,
        {dbg + ".debug": debug_elf(info=b"\x12" * 52), **exe},
        "is not a -debug output",
        name=STORE + "b" * 32 + "-p-1.0",
    )
    case(
        "NEG a sibling output differs",
        False,
        a,
        {dbg + ".debug": debug_elf(info=b"\x12" * 52), **exe},
        "UNEXPLAINED sibling",
        extra=["--sibling", "out=sha256-" + "A" * 43 + "=,sha256-" + "B" * 43 + "="],
    )
    case(
        "NEG no sibling shown identical",
        False,
        a,
        {dbg + ".debug": debug_elf(info=b"\x12" * 52), **exe},
        "no --sibling",
        extra=[],
    )
    case(
        "NEG a file outside lib/debug/.build-id differs",
        False,
        {**a, "share/x": b"1"},
        {**a, "share/x": b"2"},
        "UNEXPLAINED share/x",
    )


def selftest_e5_votes(tmp, run):
    d = os.path.join(tmp, "e5")
    put(os.path.join(d, "A"), {"bin/x": ("exec", b"code")})
    put(os.path.join(d, "B"), {"bin/x": ("exec", b"code")})
    put(os.path.join(d, "C"), {"bin/x": ("exec", b"cod3")})
    logs = {
        "oom": "g++: fatal error: Killed signal terminated program cc1plus\nvirtual memory exhausted\n",
        "plain": "error: builder failed with exit code 2\n",
        "nondet": "error: derivation '/nix/store/x.drv' may not be deterministic: output differs\nENOSPC\n",
    }
    for k, v in logs.items():
        with open(os.path.join(d, k + ".log"), "w") as f:
            f.write(v)
    A, B, C, L = (
        os.path.join(d, "A"),
        os.path.join(d, "B"),
        os.path.join(d, "C"),
        lambda k: os.path.join(d, k + ".log"),
    )
    e5 = ["--category", "e5", "--out-path", STORE + "c" * 32 + "-big-1.0"]
    run(
        "(e5) POS second builder agrees, the check ran out of memory",
        True,
        e5 + vote_args(A) + ["--log", L("oom"), A, B],
        "e5-resource",
    )
    run(
        "(e5) NEG the second builder's NarHash differs",
        False,
        e5 + vote_args(A) + ["--log", L("oom"), A, C],
        "UNEXPLAINED NarHash",
    )
    run(
        "(e5) NEG the log shows no resource failure",
        False,
        e5 + vote_args(A) + ["--log", L("plain"), A, B],
        "no --log showing",
    )
    run(
        "(e5) NEG the check finished and found a difference",
        False,
        e5 + vote_args(A) + ["--log", L("nondet"), A, B],
        "not resource-limited",
    )
    run(
        "votes NEG two votes from one builder id",
        False,
        e5 + vote_args(A, ("x1", "x1")) + ["--log", L("oom"), A, B],
        "different builder ids",
    )
    run(
        "votes NEG a vote whose NarHash is not A's",
        False,
        e5 + vote_args(C)[:2] + vote_args(A)[2:] + ["--log", L("oom"), A, B],
        "DIFFERS from A",
    )
    run(
        "votes NOTE one kernel: independent here, not for (f)",
        True,
        e5 + vote_args(A) + ["--log", L("oom"), A, B],
        "not for (f)",
    )


def selftest_detect(tmp, run):
    d = os.path.join(tmp, "det")
    key_a, key_b = bytes(range(7, 71)), bytes((x * 37 + 11) % 256 for x in range(64))
    put(
        os.path.join(d, "A"),
        {
            "etc/key": b"KEY:" + key_a + b"\n",
            "lib/perl/Config_heavy.pl": b"sig_name='RTMAX'",
            "share/info": b"built on dixi-x2-20261120",
        },
    )
    put(
        os.path.join(d, "B"),
        {
            "etc/key": b"KEY:" + key_b + b"\n",
            "lib/perl/Config_heavy.pl": b"sig_name='NUM73'",
            "share/info": b"built on dixi-x1-20261120",
        },
    )
    A, B = os.path.join(d, "A"), os.path.join(d, "B")
    v = [
        "--vote",
        "dixi-x2-20261120,k1,sha256-" + "A" * 43 + "=",
        "--vote",
        "dixi-x1-20261120,k1,sha256-" + "A" * 43 + "=",
    ]
    run(
        "(d) NEG a per-build key: flagged, FAIL",
        False,
        ["--category", "detect"] + v + [A, B],
        "SUSPECT (d)",
    )
    run(
        "(f) NEG a configuration record differs: flagged, FAIL",
        False,
        ["--category", "detect"] + v + [A, B],
        "SUSPECT (f) a build-configuration",
    )
    run(
        "(f) NEG a builder name in the output: flagged, FAIL",
        False,
        ["--category", "detect"] + v + [A, B],
        "names the builder environment",
    )
    for c in ("a", "b"):
        run(
            f"({c}) NEG the same pair fails category {c}",
            False,
            ["--category", c, "--ghc", "fake", "--out-path", STORE + "d" * 32 + "-p-debug"]
            + vote_args(A)
            + [A, B],
            "UNEXPLAINED",
        )


def selftest_nar(tmp, run_ok):
    """The NAR serialisation against a NarHash Nix computed (nix-store --dump | sha256sum, werk, 2026-11-26)."""
    d = os.path.join(tmp, "nar")
    put(d, {"a": b"hi\n", "d/e": ("exec", b"x"), "l": ("link", "a")})
    want = bytes.fromhex("3194a47b10631d69e2070183138efc40ce016f94287c2b43c8195c07a0511a6c")
    run_ok(
        "nar POS matches Nix's NarHash of a dir/exec/symlink tree", hash_bytes(nar_hash(d)) == want
    )
    run_ok(
        "nar POS nix32 and base64 spellings decode alike",
        hash_bytes("sha256:0v0sa6h0fp0rr11jnz18jiph3kj0zj7170q10zi6j7b321xs951i")
        == hash_bytes(nar_hash(d)),
    )


def selftest():
    bad = [0]

    def run(label, want_pass, argv, must=None):
        lines = []
        rc = check(argv, out=lines.append)
        ok = (rc == 0) == want_pass and (must is None or any(must in line for line in lines))
        bad[0] += not ok
        print(
            f"{'ok ' if ok else 'BAD'} {label}: {'PASS' if rc == 0 else 'FAIL'}"
            + ("" if ok else "\n    " + "\n    ".join(lines[-14:]))
        )

    def run_ok(label, ok):
        bad[0] += not ok
        print(f"{'ok ' if ok else 'BAD'} {label}")

    tmp = tempfile.mkdtemp(prefix="rcc-selftest-")
    try:
        selftest_nar(tmp, run_ok)
        selftest_a(tmp, run)
        selftest_b(tmp, run)
        selftest_e5_votes(tmp, run)
        selftest_detect(tmp, run)
    finally:
        shutil.rmtree(tmp)
    return bad[0]


def selftest_real(table):
    """Each row of table: expect (PASS|FAIL), label, a string the report must contain ('-' for none), argv (shell
    words).  The rows are the real evidence pairs on a builder (docs/repro-exception-categories.md)."""
    import shlex

    bad = 0
    print(f"validator={self_hash()}")
    with open(table) as f:
        rows = [
            line.rstrip("\n").split("\t") for line in f if line.strip() and not line.startswith("#")
        ]
    for expect, label, must, argv in rows:
        lines = []
        rc = check(shlex.split(argv), out=lines.append)
        ok = (rc == 0) == (expect == "PASS") and (
            must == "-" or any(must in line for line in lines)
        )
        bad += not ok
        print(
            f"{'ok ' if ok else 'BAD'} {label}: {'PASS' if rc == 0 else 'FAIL'} ({lines[-1].split()[-1]})"
        )
        for line in lines[:-1]:
            if line.startswith(("UNEXPLAINED", "EXPLAINED", "VOTE", "NOTE")):
                print("    " + line[:200])
    return bad


def main(argv):
    if len(argv) >= 2 and argv[1] == "selftest":
        bad = selftest()
        print(f"SELFTEST {'PASS' if bad == 0 else 'FAIL'} ({bad} bad)")
        return 1 if bad else 0
    if len(argv) == 3 and argv[1] == "selftest-real":
        bad = selftest_real(argv[2])
        print(f"SELFTEST-REAL {'PASS' if bad == 0 else 'FAIL'} ({bad} bad)")
        return 1 if bad else 0
    if len(argv) == 3 and argv[1] == "nar":
        print(nar_hash(argv[2]))
        return 0
    if len(argv) >= 2 and argv[1] == "detect":
        return check(["--category", "detect"] + argv[2:])
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        print(__doc__)
        return 2
    return check(argv[1:])


if __name__ == "__main__":
    sys.exit(main(sys.argv))
