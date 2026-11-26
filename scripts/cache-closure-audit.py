#!/usr/bin/env python3
"""cache-closure-audit.py: every out the cache serves today whose runtime closure holds a build-time gate proto (READ-ONLY).

  cache-closure-audit.py [--cache URL] [--tsv FILE]   audit the LIVE served set
  cache-closure-audit.py selftest                     the rules against a crafted cache (no network but 127.0.0.1)

What it does, each run, from nothing cached:
  1. GETs <cache>/registry/recipes.tsv and <cache>/registry/ca-lane.tsv.
  2. GETs the narinfo of every path in the out and debug columns, then of every path their References name, until the
     closure is complete. A 404 means "not served": a row without a narinfo is skipped, and a served path whose reference
     has none is reported (the cache serves a closure it cannot complete).
  3. Runs gate-checks.py's B12 (check_closure, imported from beside this script, so the audit and the publish gate are one
     rule) on each served out, from the References alone: no NAR is read, no store is needed.
  4. For each failing out that references a gate proto or a compiler out itself, GETs its NAR and names the files
     (gate-checks.py's B20/B21), so the report says what to fix.

Why it reads the live set every time, never a saved list: a recipe can be published after a leak list is drawn up. On
2026-11-26 the served hcitest da411mm3 named the x86 proto in share/hcitest/check.log; it was published after the
2026-11-25 leak list (which called it unserved) was made, and a scan of narinfos cached before that would never have seen
it. The same week showed the other half of the trap: narinfos saved with plain `curl -o` (no -f) were 404 bodies, so the
outs published after the fetch were skipped in silence (arch5b). So this script keeps nothing between runs, accepts only
an HTTP 200 whose body is the narinfo of the path it asked for, and exits 2 if a fetch fails any other way: a partial
audit is not a pass.

Output: one line per finding, "<VERDICT> <out> <system> <pname>: <why>", with VERDICT one of LEAK (B12 fails), FILE (a
file of a LEAK out that names a toolchain path) and UNSERVED-REF (a reference with no narinfo); then a SUMMARY line.
--tsv FILE also writes out, system, pname, verdict, why. Exit 0: no finding and the audit is complete; 1: a LEAK or an
UNSERVED-REF; 2: the audit could not complete. WORKERS (default 16) sets the parallel fetches.
"""
import concurrent.futures as cf
import importlib.util
import io
import lzma
import os
import sys
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
_spec = importlib.util.spec_from_file_location("gate_checks", os.path.join(HERE, "gate-checks.py"))
gc = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(gc)
STORE = "/nix/store/"
UA = {"User-Agent": "solnix-cache-closure-audit/1"}   # the cache answers 403 to Python's default User-Agent


class FetchError(Exception):
    """A GET that returned neither the object nor a 404, after the retries."""


def http_get(url, tries=4, wait=5):
    """The body of url (bytes), or None on a 404.

    Anything else (a 5xx, Cloudflare's 52x, a timeout) is retried with a growing wait, then raises FetchError. This is
    curl -f's contract: an error status never reads as a body.
    """
    last = None
    for n in range(tries):
        if n:
            time.sleep(wait * n)
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=120) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
            last = f"HTTP {e.code}"
        except OSError as e:
            last = str(e)
    raise FetchError(f"{url}: {last}")


def parse_narinfo(path, body):
    """{key: value} of a narinfo body for store path `path`.

    Raises FetchError if the body is not that narinfo (an error page served with status 200, or another path's).
    """
    text = body.decode(errors="replace")
    kv = dict(line.split(": ", 1) for line in text.splitlines() if ": " in line)
    if kv.get("StorePath") != path:
        raise FetchError(f"{path}: the body is not its narinfo (StorePath {kv.get('StorePath', 'missing')!r})")
    return kv


class Cache:
    """The served cache, read through get(url) -> bytes | None (http_get, or the selftest's fake)."""

    def __init__(self, base, get=http_get, workers=16):
        self.base = base.rstrip("/")
        self.get = get
        self.workers = workers
        self.narinfo = {}   # store path -> {key: value}, or None if not served

    def registry(self, name):
        """The text of <cache>/registry/<name>; a 404 is a FetchError (the audit has nothing to read)."""
        body = self.get(f"{self.base}/registry/{name}")
        if body is None:
            raise FetchError(f"{self.base}/registry/{name}: 404")
        return body.decode()

    def fetch_narinfos(self, paths):
        """Fill self.narinfo for every path in paths and every reference of a served one (breadth first, in parallel)."""
        def one(p):
            body = self.get(f"{self.base}/{p[len(STORE):len(STORE) + 32]}.narinfo")
            return p, None if body is None else parse_narinfo(p, body)

        todo = sorted({p for p in paths if p not in self.narinfo})
        with cf.ThreadPoolExecutor(self.workers) as ex:
            while todo:
                nxt = set()
                for p, kv in ex.map(one, todo):
                    self.narinfo[p] = kv
                    for r in (kv or {}).get("References", "").split():
                        nxt.add(STORE + r)
                todo = sorted(nxt - set(self.narinfo))

    def refs(self, p):
        """The references of served path p ([] if it is not served)."""
        kv = self.narinfo.get(p)
        return [STORE + r for r in kv.get("References", "").split()] if kv else []

    def nar(self, p):
        """A readable NAR stream of served path p (xz or uncompressed, as its narinfo says)."""
        kv = self.narinfo[p]
        body = self.get(f"{self.base}/{kv['URL']}")
        if body is None:
            raise FetchError(f"{p}: its NAR {kv['URL']} is 404")
        if kv.get("Compression", "xz") == "xz":
            return lzma.open(io.BytesIO(body))
        return io.BytesIO(body)


def served_rows(recipes):
    """[(store path, system, pname)] of the out and debug columns of recipes.tsv, each path once."""
    lines = recipes.splitlines()
    head = lines[0].split("\t")
    col = {k: head.index(k) for k in ("pname", "system", "out", "debug")}
    rows, seen = [], set()
    for line in lines[1:]:
        c = line.split("\t")
        for k in ("out", "debug"):
            p = c[col[k]] if len(c) > col[k] else ""
            if p.startswith(STORE) and p not in seen:
                seen.add(p)
                rows.append((p, c[col["system"]], c[col["pname"]]))
    return rows


def closure_of(cache, out):
    """The runtime closure of out from the narinfos' References."""
    seen, todo = set(), [out]
    while todo:
        p = todo.pop()
        if p not in seen:
            seen.add(p)
            todo += cache.refs(p)
    return sorted(seen)


def file_findings(cache, out):
    """gate-checks.py's B20/B21 FAIL findings over the NAR of out: the files that name a toolchain path."""
    r = []
    for rel, kind, info in gc.nar_entries(cache.nar(out)):
        if kind == "link":
            r += gc.toolchain_findings(out, rel, target=info["target"])
        elif kind == "reg":
            r += gc.toolchain_findings(out, rel, data=info["data"])
    return [f for f in r if f[0] == "FAIL"]


def audit(cache, emit=print):
    """Run the audit against cache; emit(line) per finding. -> (exit code, [(out, system, pname, verdict, why)])."""
    # Step 1 and 2: the live registry and every narinfo it reaches.
    rows = served_rows(cache.registry("recipes.tsv"))
    lane = {line.split("\t")[0] for line in cache.registry("ca-lane.tsv").splitlines() if line.startswith(STORE)}
    cache.fetch_narinfos([p for p, _, _ in rows])
    served = [(p, s, n) for p, s, n in rows if cache.narinfo.get(p)]
    graph = {p: cache.refs(p) for p, kv in cache.narinfo.items() if kv}
    # Step 3: B12 on each served out's closure.
    found = []
    for out, system, pname in served:
        clo = closure_of(cache, out)
        gone = [p for p in clo if cache.narinfo.get(p) is None]
        if gone:
            why = f"{len(gone)} closure paths have no narinfo: {' '.join(gone[:3])}"
            found.append((out, system, pname, "UNSERVED-REF", why))
        for lvl, chk, why in gc.check_closure(out, clo, lane=lane, refs=graph):
            if lvl == "FAIL":
                found.append((out, system, pname, "LEAK", f"{chk}: {why}"))
    # Step 4: the files of each failing out that names a toolchain path itself. An out that fails only through a
    # dependency gets no FILE line: fixing the dependency fixes it.
    where = {p: (s, n) for p, s, n in served}
    for out in sorted({f[0] for f in found if f[3] == "LEAK"}):
        own = [r for r in cache.refs(out) if r != out and gc.toolchain_kind(r[len(STORE) + 33:])]
        if not own or gc.toolchain_kind(out[len(STORE) + 33:]):
            continue
        for _, chk, why in file_findings(cache, out):
            found.append((out, *where[out], "FILE", f"{chk}: {why}"))
    for out, system, pname, verdict, why in found:
        emit(f"{verdict} {out} {system} {pname}: {why}")
    bad = {f[0] for f in found if f[3] in ("LEAK", "UNSERVED-REF")}
    emit(f"SUMMARY {len(rows)} paths in recipes.tsv, {len(served)} served, {len(cache.narinfo)} narinfos read; "
         f"{len(bad)} served outs FAIL")
    return (1 if bad else 0), found


def main(argv):
    base, tsv = "https://cache.solnix.io", None
    args = list(argv)
    while args:
        a = args.pop(0)
        if a == "--cache" and args:
            base = args.pop(0)
        elif a == "--tsv" and args:
            tsv = args.pop(0)
        elif a == "selftest":
            return selftest()
        else:
            print(__doc__, file=sys.stderr)
            return 2
    try:
        rc, found = audit(Cache(base, workers=int(os.environ.get("WORKERS", "16"))))
    except FetchError as e:
        print(f"ERROR the audit is incomplete: {e}")
        return 2
    if tsv:
        with open(tsv, "w") as fh:
            fh.write("out\tsystem\tpname\tverdict\twhy\n")
            for f in found:
                fh.write("\t".join(x.replace("\t", " ") for x in f) + "\n")
    return rc


def _fake_cache(graph, rows, nars, extra=None, drop=()):
    """A Cache over an in-memory site: recipes.tsv of rows [(pname, out, debug)], a ca-lane.tsv of every gate proto in
    graph, the narinfos of graph {path: [refs]} minus drop, the NARs {path: bytes}; extra: url -> body overrides."""
    head = "pname\tversion\turl\tsha256\tbuildsys\tdeps\tflags\tsystem\tout\tdebug\n"
    rec = head + "".join(f"{n}\t1\t-\t-\tmake\t\t\tx86_64-solaris\t{o}\t{d}\n" for n, o, d in rows)
    lane = "store_path\tca\n" + "".join(f"{p}\tfixed\n" for p in graph if gc.GATE_PROTO_NAME.match(p[44:]))
    site = {"https://c/registry/recipes.tsv": rec.encode(), "https://c/registry/ca-lane.tsv": lane.encode()}
    for p, refs in graph.items():
        if p in drop:
            continue
        h = p[len(STORE):len(STORE) + 32]
        ni = f"StorePath: {p}\nURL: nar/{h}.nar\nCompression: none\nReferences: {' '.join(r[11:] for r in refs)}\n"
        site[f"https://c/{h}.narinfo"] = ni.encode()
        if p in nars:
            site[f"https://c/nar/{h}.nar"] = nars[p]
    site.update(extra or {})
    return Cache("https://c", get=site.get, workers=2)


def selftest():
    """Each served-set shape the audit must report, and each fetch failure it must not pass."""
    def P(c, name):
        return f"{STORE}{c * 32}-{name}"
    proto, gcc, lib = P("a", "illumos-gate-proto"), P("b", "gcc-15.3.0"), P("c", "gcc-15.3.0-lib")
    libc, leak, app = P("d", "libc"), P("f", "hcitest"), P("g", "app-1")
    gcc16, a64 = P("h", "gcc-16.1.0"), P("k", "illumos-aarch64-gate-proto")
    okapp, debug = P("i", "zlib-1.3.2"), P("j", "zlib-1.3.2-debug")
    graph = {proto: [], a64: [], gcc: [proto, lib], lib: [libc], libc: [], leak: [lib, libc, proto], app: [leak, libc],
             gcc16: [a64], okapp: [libc], debug: []}
    log = {"type": "reg", "exec": False, "data": f"gcc -I{proto}/usr/include t.c\n".encode()}
    nars = {leak: gc.nar_bytes({"type": "dir", "entries": {"share": {"type": "dir", "entries": {"check.log": log}}}})}
    # (label, recipes rows, narinfos to drop, want exit, want verdicts)
    cases = [
        ("a clean served set PASSes", [("zlib", okapp, debug)], (), 0, []),
        ("the hcitest shape (da411mm3): a direct leak, its file named", [("hcitest", leak, "")], (), 1, ["FILE", "LEAK"]),
        ("an app on the leak FAILs too, with no FILE line (the fix is the dependency's)", [("app", app, "")], (), 1, ["LEAK"]),
        ("gcc-15.3.0 is a compiler on the list: PASS", [("gcc", gcc, "")], (), 0, []),
        ("a new compiler gcc-16.1.0 FAILs until it is on the list", [("gcc", gcc16, "")], (), 1, ["LEAK"]),
        ("a row whose path is 404 is not served: skipped", [("zlib", okapp, P("z", "never-served"))], (), 0, []),
        ("a served out whose reference is 404 FAILs (an incomplete closure)", [("zlib", okapp, "")], (libc,), 1,
         ["UNSERVED-REF"]),
    ]
    bad = 0
    for label, rows, drop, want_rc, want in cases:
        lines = []
        try:
            rc, found = audit(_fake_cache(graph, rows, nars, drop=drop), emit=lines.append)
        except FetchError as e:
            rc, found = 2, []
            lines.append(f"ERROR {e}")
        got = sorted({f[3] for f in found})
        ok = rc == want_rc and got == want
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} {label}: rc {rc} {got}" + ("" if ok else "\n    " + "\n    ".join(lines)))
    # An error page served with status 200 (the 404-body trap's cousin), another path's narinfo, or a missing registry file
    # stops the audit with exit 2. The leak's narinfo is the one replaced: a scan that skipped it would pass.
    hf = leak[len(STORE):len(STORE) + 32]
    other, page = b"StorePath: " + libc.encode() + b"\n", b'{"error":"404"}'
    for label, extra in (("a 200 whose body is an error page is an ERROR, not a pass", {f"https://c/{hf}.narinfo": page}),
                         ("a narinfo naming another path is an ERROR", {f"https://c/{hf}.narinfo": other}),
                         ("recipes.tsv 404 is an ERROR", {"https://c/registry/recipes.tsv": None})):
        try:
            rc, _ = audit(_fake_cache(graph, [("hcitest", leak, "")], nars, extra=extra), emit=lambda line: None)
        except FetchError:
            rc = 2
        ok = rc == 2
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} {label}: rc {rc}")
    bad += _selftest_http()
    print(f"SELFTEST {'PASS' if not bad else 'FAIL'} ({bad} bad)")
    return 1 if bad else 0


def _selftest_http():
    """http_get against a local server: 200 is the body, 404 is None, a transient 503 is retried, a lasting 523 raises."""
    import http.server
    import threading
    hits = {}

    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            hits[self.path] = hits.get(self.path, 0) + 1
            code = {"/ok": 200, "/missing": 404, "/down": 523}.get(self.path, 503 if hits[self.path] == 1 else 200)
            body = b"StorePath: x\n" if code == 200 else b'{"error":"x"}'
            self.send_response(code)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    srv = http.server.HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    u = f"http://127.0.0.1:{srv.server_port}"
    bad = 0
    for label, f in (("200 is the body", lambda: http_get(u + "/ok", wait=0) == b"StorePath: x\n"),
                     ("404 is None, never its body", lambda: http_get(u + "/missing", wait=0) is None),
                     ("a transient 503 is retried", lambda: http_get(u + "/flaky", wait=0) == b"StorePath: x\n")):
        ok = f()
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} http_get: {label}")
    try:
        http_get(u + "/down", tries=2, wait=0)
        ok = False
    except FetchError:
        ok = True
    bad += not ok
    print(f"{'ok ' if ok else 'BAD'} http_get: a lasting 523 raises FetchError")
    srv.shutdown()
    return bad


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
