#!/usr/bin/env python3
"""gate-checks.py: the defensive checks on what may reach cache.solnix.io (stdlib only, Python >= 3.9).

  gate-checks.py drv [--closure|--leaf] <drv>...   A. every derivation in the .drv closure of <drv> (--leaf: only those
                                         not yet served) builds from the store only
  gate-checks.py nar <out> [<nar>]       B. the published bytes: walk the NAR (nix-store --dump <out>, or a .nar/.nar.xz)
  gate-checks.py store <out>...          B5/B11 on the host's store copy (the NAR cannot carry them; see below)
  gate-checks.py closure <out>...        B12. no path of the runtime closure is marked not-for-cache, and a gate proto or a
                                         compiler out is in it only through the outs TOOLCHAIN_FILES names
  gate-checks.py log <out> <log|-> [<drv>]  L. the build log shows no host tool found or used (LOOPHOLES classes 1-3, 5);
                                         <drv> = the out's deriver: if bootstrap-exempt, L1/L3/L4/L5 are WARN, not FAIL
  gate-checks.py stampkey <NarHash>      the stamp name pre-submit-check.sh writes and cache-submit.py --stamps requires
  gate-checks.py inputs <drv>            the non-fixed-output input outs a build of <drv> needs (pre-submit-check.sh --eval)
  gate-checks.py selftest                every check against a crafted bad input (must FAIL) and a good one (must PASS)

Prints one line per finding: "FAIL <check> <path>: <why>", "EXEMPT <check> <path>: <why>" or "WARN ...", then
"PASS|FAIL <path>". Exit 0 iff no FAIL. The exemption lists below are the only exemptions; each names its reason.

Why some checks are store-side (measured on dixi, nix 2.24.15, 2026-11-02): the NAR format records only "executable"
for a regular file, so chmod 4755, 0755 and 0777 dump to the same NAR, and nix-store --dump of a FIFO fails
("unsupported type"). setuid/setgid/sticky/world-writable bits, devices, FIFOs, sockets, owners and mtimes therefore
can never reach the cache in a NAR; on the host they mean the store path is not in Nix's canonical form (or was
tampered with after registration), which is what `store` checks before the host exports it.
"""
import base64, functools, hashlib, io, json, lzma, os, re, stat, subprocess, sys, time, zlib

STORE = "/nix/store/"
HASH = r"[0-9a-df-np-sv-z]{32}"
STORE_RE = re.compile(r"/nix/store/(" + HASH + r")-([A-Za-z0-9+._?=-]+)")

# ---- exemptions (the only ones) ------------------------------------------------------------------------------------
# Two files, one list each (orchestrator 2026-11-03): the bootstrap set is pkgs/illumos/bootstrap-exempt.tsv (wave6's
# closed list: name regex + structural marker), and exact store paths are scripts/gate2-exemptions.tsv. Nothing else.
HERE = os.path.dirname(os.path.abspath(__file__))
def _rows(p):
    with open(p) as f:
        return [l.rstrip("\n").split("\t") for l in f if l.strip() and not l.startswith("#")]

def exempt_outs():
    p = os.environ.get("GATE_EXEMPT_PATHS") or os.path.join(HERE, "gate2-exemptions.tsv")
    return {r[0]: (r[1] if len(r) > 1 else "") for r in _rows(p)}

def bootstrap_rules():
    p = os.environ.get("GATE_BOOTSTRAP_EXEMPT") or os.path.join(HERE, "..", "pkgs", "illumos", "bootstrap-exempt.tsv")
    return [(re.compile(r[0]), r[1], r[2] if len(r) > 2 else "") for r in _rows(p)]

PSLICE_KEYS = {"PATH", "allowUnresolvedArg", "binsArg", "builder", "depsArg", "elfdump", "elfedit", "extraArg", "extraRunpathArg", "gate",
               "hardlinkArg", "name", "out", "system", "wantClosure"}   # mk-proto-slice.nix's derivation attrs, exactly
PSLICE_PATH = "/usr/gnu/bin:/usr/bin:/usr/sbin:/sbin"
# the frozen aarch64 seed (pkgs/illumos/aarch64/seed-main): its mk-src-pkg drvs' env keys, exactly (measured on all 17 of its seed drvs,
# cmake 7avb487w ncurses nf7yxl9p readline pafsiqrd zlib f75xj6cl ...; x86's seed drvs have 26: + debug docOutputsArg hostPathAllow outputs)
A64SEED_KEYS = {"PATH", "SOURCE_DATE_EPOCH", "abisArg", "btPath", "build", "buildKey", "builder", "depsArg", "gate", "gcc", "gccLib",
                "gstripCands", "linkDepsArg", "name", "out", "pname", "rtDirs", "selfRp", "srcSha256", "srcTar", "stage0", "system"}
A64GLIBS_KEYS = {"builder", "gate", "libc", "name", "out", "roots", "system", "zlib"}   # seed-main src.nix mkGateLibs (8wdlmw06), exactly
# sparcv9's gcc 14 (pkgs/illumos/sparcv9/gcc-src.nix, stage0 OI's /usr/gcc/13): its env keys, exactly (measured on 0a3imb4l, sv9gcc)
SV9GCC_KEYS = {"PATH", "SOURCE_DATE_EPOCH", "buildKey", "builder", "gate", "gccSrc", "gmpSrc", "ldBin", "lib", "libcDir", "mpcSrc", "mpfrSrc",
               "name", "out", "outputs", "stage0", "system", "tsErrnoPatch", "version", "zeroChecksum"}

def _pname_key(env):
    """{"pname"} when env's pname is its name: 0871ebc3 gave every plain x86 derivation() a pname, which the exact-key markers
    (pslice, libcx) must not count as an extra key. A pname that differs from the name is an extra key as before."""
    return {"pname"} if env.get("pname") == env.get("name") else set()

def _marker(m, d, clo):
    """The markers of bootstrap-exempt.tsv. They agree with wave6's pkgs/illumos/path-gate.sh --exempt-check, except pslice, a64seed,
    a64glibs and sv9gccseed, which path-gate.sh lacks until the next drv-moving change (see the shortcut at pslice below)."""
    env = d["env"]
    if m == "seed": return "btPath" in env and env["btPath"] == ""
    # x86 only: aarch64's gcc 14 is exempt by exact path (gate2-exemptions.tsv), sparcv9's by sv9gccseed; without the system test a
    # sparcv9 drv naming stage0 /usr/gcc/14 passed here (sv9gcc selftest)
    if m == "gccseed": return (env.get("stage0") == "/usr/gcc/14" and "gccSrc" in env and "btPath" not in env
                               and d["system"] == "x86_64-solaris")
    if m == "slice": return "gate" in env and "filesArg" in env
    # shortcut: path-gate.sh --exempt-check lacks pslice, a64seed, a64glibs and sv9gccseed until the next drv-moving change (it is an
    # inputSrc of every store-only drv); until then it reports those drvs FAIL (unknown marker: fail closed); drv-gate.sh (this
    # function) is authoritative.
    if m == "pslice":   # mk-proto-slice (wave6v; its env keys measured on illumos-early/-zfs/-smf): exact keys, exact PATH, and every
        # input drv is the gate proto's, a slice/pslice, or an output named in depsArg (zlib/libxml2: judged as themselves)
        if set(env) - _pname_key(env) != PSLICE_KEYS or d["builder"] != "/usr/bin/bash" or env.get("PATH") != PSLICE_PATH: return False
        deps = set(env.get("depsArg", "").split())
        for i in d["inputDrvs"]:
            if i not in clo: return False
            x = clo[i]
            if x["env"].get("name") in ("illumos-gate-proto", "illumos-aarch64-gate-proto") or _marker("slice", x, clo) or _marker("pslice", x, clo): continue
            if not any(o["path"] in deps for o in x["outputs"].values()): return False
        return True
    if m == "world": return "gate" in env and "dirsArg" in env and "sharedLibsArg" in env
    if m == "libcx": return set(env) - _pname_key(env) == {"builder", "gate", "libc", "name", "out", "system"}
    # the frozen aarch64 seed's mk-src-pkg drvs: the seed shape (btPath "", stage0 /usr/gcc/14) on aarch64 only, with its exact keys
    if m == "a64seed":
        return (set(env) == A64SEED_KEYS and d["system"] == env["system"] == "aarch64-solaris" and d["builder"] == "/usr/bin/bash"
                and env["btPath"] == "" and env["stage0"] == "/usr/gcc/14")
    # the frozen aarch64 seed's mkGateLibs: exact keys, no sources, and its input drvs are exactly three, each the out its env key names:
    # the pinned aarch64 gate proto (gate), the libc slice (libc), the aarch64 seed zlib (zlib)
    if m == "a64glibs":
        if (set(env) != A64GLIBS_KEYS or d["system"] != "aarch64-solaris" or env["system"] != "aarch64-solaris"
                or d["builder"] != "/usr/bin/bash" or d["inputSrcs"]): return False
        role = {"gate": lambda x: x["env"].get("name") == "illumos-aarch64-gate-proto" and _marker("fod", x, clo),
                "libc": lambda x: x["env"].get("name") == "libc" and _marker("slice", x, clo),
                "zlib": lambda x: x["env"].get("pname") == "zlib" and _marker("a64seed", x, clo)}
        got = []
        for i in d["inputDrvs"]:
            if i not in clo or clo[i]["system"] != "aarch64-solaris": return False
            x = clo[i]; op = x["outputs"].get("out", {}).get("path")
            got.append(next((k for k, ok in role.items() if op == env[k] and ok(x)), None))
        return sorted(got, key=str) == sorted(role)
    # sparcv9's gcc 14 compiled by OI's IPS gcc-13 (gccseed's twin: OI's sparc catalog has no gcc-14): exact keys, sparcv9 only
    if m == "sv9gccseed":
        return (set(env) == SV9GCC_KEYS and d["system"] == env["system"] == "sparcv9-solaris" and d["builder"] == "/usr/bin/bash"
                and env["stage0"] == "/usr/gcc/13")
    # sparcv9's seed tools that the generic `seed` rule does not name (gawk: sparcv9 has no world awk, aarch64 and x86 do): the seed
    # shape (btPath "") on sparcv9 only, so the row exempts nothing on x86 or aarch64
    if m == "sv9seed": return env.get("btPath") == "" and d["system"] == env.get("system") == "sparcv9-solaris"
    if m == "fod": return env.get("outputHashMode") == "recursive" and len(env.get("outputHash", "")) + 1 > 40 and "btPath" not in env
    if m == "seedenv":   # every path it links is an output of an input drv that is itself seed, gccseed or seedenv
        ps = (env.get("paths", "") + " " + env.get("gnutar", "")).split()
        if not ps: return False
        for p in ps:
            if not any(p in {o["path"] for o in clo[i]["outputs"].values()} and
                       any(_marker(x, clo[i], clo) for x in ("seed", "gccseed", "seedenv"))
                       for i in d["inputDrvs"] if i in clo):
                return False
        return True
    raise ValueError(f"bootstrap-exempt.tsv: unknown marker {m!r}")

def bootstrap_class(name, d, clo, rules=None):
    """The bootstrap-exempt.tsv reason a derivation is exempt for, or None: its name matches a rule AND the marker holds."""
    for rx, m, why in (rules if rules is not None else bootstrap_rules()):
        if rx.fullmatch(name) and _marker(m, d, clo):
            return f"{m}: {why}"
    return None

_LANE = None
def ca_lane():
    """Fixed-output CA-lane paths, exempt by exact path (pinned by hash; the infra team stages them: the gate proto and
    sources). The SERVED registry/ca-lane.tsv is the one list; GATE_CA_LANE names a local file instead (tests, offline)."""
    global _LANE
    if _LANE is not None: return _LANE
    src = os.environ.get("GATE_CA_LANE")
    try:
        if src: text = open(src).read()
        else:
            import urllib.request
            req = urllib.request.Request("https://cache.solnix.io/registry/ca-lane.tsv", headers={"User-Agent": "solnix-gate-checks/1"})
            with urllib.request.urlopen(req, timeout=60) as r: text = r.read().decode()
        _LANE = {l.split("\t")[0] for l in text.splitlines() if l.startswith(STORE)}
    except OSError as e:
        print(f"WARN ca-lane: cannot read {src or 'the served ca-lane.tsv'} ({e}); no CA-lane exemption", file=sys.stderr)
        _LANE = set()
    return _LANE

# ---- ATerm .drv parser ---------------------------------------------------------------------------------------------
def parse_drv(text):
    """Derive([outputs],[inputDrvs],[inputSrcs],system,builder,[args],[env]) -> dict."""
    i = 0
    def ws():
        nonlocal i
        while i < len(text) and text[i] in " \n\t": i += 1
    def expect(s):
        nonlocal i
        ws()
        if not text.startswith(s, i): raise ValueError(f"drv parse: expected {s!r} at {i}: {text[i:i+30]!r}")
        i += len(s)
    def string():
        nonlocal i
        expect('"'); out = []
        while text[i] != '"':
            c = text[i]
            if c == "\\":
                i += 1; c = {"n": "\n", "t": "\t", "r": "\r"}.get(text[i], text[i])
            out.append(c); i += 1
        i += 1
        return "".join(out)
    def lst(item):
        nonlocal i
        expect("["); r = []; ws()
        if text[i] == "]": i += 1; return r
        while True:
            r.append(item()); ws()
            if text[i] == ",": i += 1; continue
            expect("]"); return r
    def tup(*items):
        expect("("); r = []
        for k, it in enumerate(items):
            if k: expect(",")
            r.append(it())
        expect(")"); return r
    expect("Derive")
    expect("(")
    outs = lst(lambda: tup(string, string, string, string)); expect(",")
    idrvs = lst(lambda: tup(string, lambda: lst(string))); expect(",")
    srcs = lst(string); expect(",")
    system = string(); expect(",")
    builder = string(); expect(",")
    args = lst(string); expect(",")
    env = dict(lst(lambda: tup(string, string))); expect(")")
    return {"outputs": {o[0]: {"path": o[1], "hashAlgo": o[2], "hash": o[3]} for o in outs},
            "inputDrvs": {d: o for d, o in idrvs}, "inputSrcs": srcs, "system": system,
            "builder": builder, "args": args, "env": env}

FAKE = {}   # selftest: path -> text, consulted before the filesystem

def read_text(p):
    if p in FAKE: return FAKE[p]
    with open(p, errors="replace") as f:
        return f.read()

def read_drv(p):
    return parse_drv(read_text(p))

def drv_closure(roots):
    seen, todo = {}, list(roots)
    while todo:
        p = todo.pop()
        if p in seen: continue
        seen[p] = read_drv(p)
        todo.extend(seen[p]["inputDrvs"])
    return seen

# ---- A: derivation checks ------------------------------------------------------------------------------------------
HOST_DIR = re.compile(r"^/(usr|opt|var|tmp|bin|sbin|lib|etc|home|root|export|sw|run|Users)(/|$)")
# PATH entries that are the builder's own scratch, not the host: build dir variables and $out.
OWN = re.compile(r"^\$\{?(W|PWD|TMPDIR|NIX_BUILD_TOP|SRC|S|S0|T|out|HOME|D|B|dir|tmp|bdir|srcdir|here)\}?(/|$)")
TOOL_VARS = ("MAKE", "SHELL", "CONFIG_SHELL", "M4", "INSTALL")
COMPILERS = re.compile(r"(^|/)(gcc|g\+\+|cc|c\+\+|clang|rustc|go|ld|as|gas|cpp)$")

def expand(s, env, depth=0):
    """Expand $x / ${x} / ${x:+word} / @x@ from the drv env (what the builder starts with); unknown vars stay literal.
    ${x:+word} with x unknown becomes word, the part that can reach PATH (nixpkgs setup.sh's PATH=$PATH${PATH:+:}$i/bin:
    left literal, its ':' split the entry and a lone '+' read as a relative host entry); nested ones reduce from the
    inside out.  @x@ is substituteAll's placeholder, which the builder replaces with env x (cc-wrapper.sh's
    PATH="@coreutils_bin@/bin:@gnugrep_bin@/bin"); an @x@ with no env x stays literal, so it still fails as relative."""
    def alt(m):   # ${name:+word}
        name, word = m.group(1), m.group(2)
        if name not in env: return word
        return expand(word, env, depth + 1) if env[name] else ""
    def var(m):   # $name / ${name}
        name = m.group(1)
        if name not in env: return m.group(0)
        return expand(env[name], env, depth + 1) if depth < 4 else env[name]
    s = re.sub(r"@(\w+)@", lambda m: env.get(m.group(1), m.group(0)), s)
    while True:
        t = re.sub(r"\$\{(\w+):\+([^{}]*)\}", alt, s)
        if t == s: break
        s = t
    return re.sub(r"\$\{?(\w+)\}?", var, s)

def _open_quote(code, i):
    """The quote (' or ") still open at code[i], reading the shell line code from its start unquoted, or ""."""
    q, j = "", 0
    while j < i:
        c = code[j]
        if c == "\\" and q != "'":
            j += 2
            continue
        if not q and c in "'\"":
            q = c
        elif c == q:
            q = ""
        j += 1
    return q

def _value(code, m, g):
    """The value (regex group g) of the NAME= assignment m on one shell line. When the = ends a quoted string (grep -e
    '^PATH=' -e x), the shell word goes on after that closing quote, if at all: read the value from there, not the
    ' -e ' between that quote and the next one."""
    v, q = m.group(g), _open_quote(code, m.start())
    if q and v.startswith(q):
        v = re.match(r"\"[^\"]*\"|'[^']*'|[^\s;)&|]*", code[m.start(g) + 1:]).group(0)
    return v.strip("\"'")

def path_assignments(text):
    """Every PATH=... in builder text: (value, line). Shell comments are dropped first."""
    out = []
    for line in text.splitlines():
        code = line if not line.lstrip().startswith("#") else ""
        code = re.sub(r"\s#.*$", "", code)
        for m in re.finditer(r"(?<![\w$])PATH=(\"[^\"]*\"|'[^']*'|[^\s;)&|]*)", code):
            out.append((_value(code, m, 1), line.strip()[:160]))
    return out

def tool_assignments(text):
    out = []
    for line in text.splitlines():
        code = re.sub(r"\s#.*$", "", line if not line.lstrip().startswith("#") else "")
        for m in re.finditer(r"(?<![\w$./-])(" + "|".join(TOOL_VARS) + r")=(\"[^\"]*\"|'[^']*'|[^\s;)&|]*)", code):
            out.append((m.group(1), _value(code, m, 2), line.strip()[:160]))
    return out

def bad_path_entries(value, env):
    bad = []
    for e in expand(value, env).split(":"):
        if e.startswith(STORE) or e in ("$PATH", "${PATH}") or OWN.match(e) or e == "": continue
        if "$" in e and not HOST_DIR.match(e): continue   # an unexpanded var we cannot resolve: not provably host
        if HOST_DIR.match(e) or not e.startswith("/"): bad.append(e)
    return bad

def builder_texts(d):
    """The builder's code: -c args, and every inputSrc .sh file passed as an argument or in env (the shared builders)."""
    texts = [a for a in d["args"]]
    for s in d["inputSrcs"]:
        if s.endswith(".sh") and (s in d["args"] or s in d["env"].values()):
            try: texts.append(read_text(s))
            except OSError: pass
    return texts

def check_drv(dp, d, ca_ok):
    """-> list of (level, check, why). level FAIL | WARN."""
    env, r = d["env"], []
    # A1: the builder's PATH
    if "PATH" in env:
        bad = bad_path_entries(env["PATH"], env)
        if bad: r.append(("FAIL", "A1-path", f"env PATH has host entries {' '.join(bad)}"))
    for t in builder_texts(d):
        for val, line in path_assignments(t):
            bad = bad_path_entries(val, env)
            if bad: r.append(("FAIL", "A1-path", f"builder sets PATH with host entries {' '.join(sorted(set(bad)))}: {line}"))
        for var, val, line in tool_assignments(t):
            v = expand(val, env)
            if v.startswith("/") and not v.startswith(STORE):
                r.append(("FAIL", "A1-tool", f"{var}={v} is a host path: {line}"))
    for var in TOOL_VARS:
        v = env.get(var)
        if v and v.startswith("/") and not v.startswith(STORE): r.append(("FAIL", "A1-tool", f"env {var}={v}"))
    # A2: impure environment
    for k, v in env.items():
        if re.match(r"^(LD_LIBRARY_PATH|LD_PRELOAD|LD_AUDIT|LD_CONFIG)", k): r.append(("FAIL", "A2-env", f"env {k}={v[:60]}"))
        if k in ("NIX_REMOTE", "NIX_PATH", "NIX_SSL_CERT_FILE_HOST"): r.append(("FAIL", "A2-env", f"env {k}={v[:60]}"))
        if k in ("TMPDIR", "TMP", "TEMP", "HOME") and HOST_DIR.match(v) and v != "/homeless-shelter":
            r.append(("FAIL", "A2-env", f"env {k}={v} (a host path)"))
    for t in builder_texts(d):
        for line in t.splitlines():
            code = re.sub(r"\s#.*$", "", line if not line.lstrip().startswith("#") else "")
            for m in re.finditer(r"(?<![\w$])(LD_PRELOAD\w*|LD_AUDIT\w*|NIX_REMOTE|NIX_PATH)=([^\s;]+)", code):
                r.append(("FAIL", "A2-env", f"builder sets {m.group(1)}={m.group(2)[:60]}"))
            for m in re.finditer(r"(?<![\w$])(LD_LIBRARY_PATH\w*)=(\"[^\"]*\"|[^\s;]+)", code):
                v = expand(m.group(2).strip('"'), env)
                if any(HOST_DIR.match(x) for x in v.split(":")):
                    r.append(("FAIL", "A2-env", f"builder sets {m.group(1)} to a host dir: {line.strip()[:120]}"))
            for m in re.finditer(r"(?<![\w$])(HOME|TMPDIR)=(\"[^\"]*\"|[^\s;]+)", code):
                v = expand(m.group(2).strip('"'), env)
                if HOST_DIR.match(v) and not v.startswith(("/var/tmp/", "/tmp/")) and v != "/homeless-shelter":
                    r.append(("FAIL", "A2-env", f"builder sets {m.group(1)}={v}"))
    # A3: builder + inputs are store paths
    b = d["builder"]
    if not (b.startswith(STORE) or b.startswith("builtin:") or b == "/usr/bin/bash"):
        r.append(("FAIL", "A3-builder", f"builder {b} is not a store path"))
    # A3b: a store path the builder names must be one Nix knows it depends on (an input drv's output, an inputSrc,
    # or its own output). Anything else is a builtins.storePath-style smuggle or a hard-coded path from another host:
    # Nix neither builds nor substitutes it, so the build only works where it happens to exist.
    known = {s[:44] for s in d["inputSrcs"]} | {o["path"][:44] for o in d["outputs"].values()}
    for idp, onames in d["inputDrvs"].items():
        try: dd = read_drv(idp)
        except OSError: continue
        known |= {dd["outputs"][o]["path"][:44] for o in onames if o in dd["outputs"]}
    named = {m.group(0)[:44] for t in list(env.values()) + d["args"] for m in STORE_RE.finditer(t)}
    for n in sorted(named - known):
        r.append(("FAIL", "A3-undeclared", f"names {n} but it is not an input of the derivation"))
    for s in d["inputSrcs"]:
        if not s.startswith(STORE): r.append(("FAIL", "A3-input", f"input {s} is not a store path")); continue
        ok = ca_ok(s)
        if ok is False: r.append(("FAIL", "A3-input", f"inputSrc {s} is neither content-addressed nor the output of a derivation (builtins.storePath of a built path?)"))
        if ok is None: r.append(("WARN", "A3-input", f"inputSrc {s}: not in this store, CA not checked"))
    # A4: fixed-output derivations
    if any(o["hashAlgo"] and not o["hash"] for o in d["outputs"].values()):
        r.append(("FAIL", "A4-fod", "content-addressed output without a pinned hash (no outputHash: floating CA, not used here)"))
    fod = [o for o in d["outputs"].values() if o["hash"]]
    if fod:
        if any(set(o["hash"]) <= {"0"} for o in fod) or set(env.get("outputHash", "x").split("-")[-1]) <= {"0", "A", "="}:
            r.append(("FAIL", "A4-fod", "fixed-output drv with the all-zero placeholder hash (lib.fakeHash): nothing is pinned"))
        hd = sorted({e for val in [env.get("PATH", "")] + [v for t in builder_texts(d) for v, _ in path_assignments(t)]
                     for e in expand(val, env).split(":") if e.startswith(("/usr/", "/opt/"))})
        if hd: r.append(("FAIL", "A4-fod", f"FOD builder PATH has host dirs {' '.join(hd)} (a fetcher may run only store fetch tools)"))
        for t in builder_texts(d):
            for m in re.finditer(r"(?<![\w$./-])(/usr/[\w/.+-]*|/opt/[\w/.+-]*)", t):
                if COMPILERS.search(m.group(1)): r.append(("FAIL", "A4-fod", f"FOD builder runs host compiler {m.group(1)}"))
    seen, uniq = set(), []
    for f in r:
        if f not in seen: seen.add(f); uniq.append(f)
    return uniq

def served_narinfo(p, _cache={}, tries=3, wait=10):
    """True iff cache.solnix.io has a narinfo for store path p (HTTP 200), False on 404, None if unreachable.
    Any other answer (a timeout, a 429 or 5xx while the cache is busy) is asked again, `tries` times in all, `wait` s more each
    time: a single blip made leaf mode's A0 probe miss a served CA-lane path and FAIL a good drv (cargo-readme, a solnix
    build host, 2026-11-18 18:18Z; the same probe saw the path served minutes later)."""
    if p in _cache: return _cache[p]
    import urllib.request, urllib.error
    url = "https://cache.solnix.io/" + p[len(STORE):len(STORE) + 32] + ".narinfo"
    for n in range(tries):
        if n: time.sleep(wait * n)
        try:
            # a User-Agent is required: the cache answers 403 to Python's default one (measured 2026-11-03; curl gets 200)
            req = urllib.request.Request(url, method="HEAD", headers={"User-Agent": "solnix-gate-checks/1"})
            with urllib.request.urlopen(req, timeout=30) as r: _cache[p] = r.status == 200
        except urllib.error.HTTPError as e: _cache[p] = False if e.code == 404 else None
        except OSError: _cache[p] = None
        if _cache[p] is not None: break
    return _cache[p]

def run_drv(drvs, out=print, ca_ok=None, mode="closure", served=None):
    """mode closure (strict; host first publishing via pre-submit-check.sh): every drv in the deriver's closure.
    mode leaf (the orchestrator's cache-submit path): the deriver plus every input drv with an output that is NOT served
    (what a substituting build would actually run); served inputs were judged when they were submitted. Leaf mode prints
    the closure's host-PATH drv count as INFO so the debt stays visible."""
    nix_ok = subprocess.run(["sh", "-c", "command -v nix-store"], capture_output=True).returncode == 0
    served = served or served_narinfo
    cache = {}
    def _ca_ok(p):
        if p in cache: return cache[p]
        if not nix_ok or not os.path.exists(p): cache[p] = None; return None
        q = subprocess.run(["nix-store", "-q", "--deriver", p], capture_output=True, text=True)
        j = subprocess.run(["nix", "--extra-experimental-features", "nix-command", "path-info", "--json", p],
                           capture_output=True, text=True)
        try:
            info = json.loads(j.stdout); info = info[p] if isinstance(info, dict) else info[0]
            cache[p] = bool(info.get("ca")) or (q.stdout.strip() not in ("", "unknown-deriver") and q.stdout.strip().endswith(".drv")) \
                or (not info.get("references") and source_path(info.get("narHash", ""), p[44:]) == p)
        except (ValueError, KeyError, IndexError, TypeError):
            cache[p] = None
        return cache[p]
    ca_ok = ca_ok or _ca_ok
    rc = 0; lane = ca_lane(); exact = exempt_outs(); rules = bootstrap_rules()
    for root in drvs:
        if not (root.startswith(STORE) and root.endswith(".drv") and (root in FAKE or os.path.exists(root))):
            out(f"FAIL A0 {root}: not an existing .drv"); rc = 1; continue
        clo = drv_closure([root]); nfail = nex = 0; exempt_roots = set(); by_class = {}
        if mode == "leaf":
            # the probe must see a served path as served, else 'unserved' means nothing (the urllib User-Agent 403 made
            # every input look unserved, 2026-11-03): a CA-lane path is served by definition
            ctl = sorted(lane)[:1]
            if not ctl or served(ctl[0]) is not True:
                out(f"FAIL A0 {root}: the served-state probe does not see the served CA-lane path {ctl[0] if ctl else '(none: ca-lane.tsv unreadable)'}; leaf mode cannot judge")
                rc = 1; continue
            # walk from the root, descending only into input drvs that have an unserved output
            judged, todo, unknown = set(), [root], 0
            while todo:
                dp = todo.pop()
                if dp in judged: continue
                judged.add(dp)
                for idp, onames in clo[dp]["inputDrvs"].items():
                    if idp in judged: continue
                    ops = [clo[idp]["outputs"][o]["path"] for o in onames if o in clo[idp]["outputs"]]
                    sv = [served(op) for op in ops]
                    if None in sv: unknown += 1
                    if not all(sv): todo.append(idp)
            if unknown:
                out(f"FAIL A0 {root}: {unknown} input(s) with unknown served state (cache unreachable or refusing): leaf mode cannot judge")
                nfail += 1
        else:
            judged = set(clo)
        host_debt = 0
        for dp, d in sorted(clo.items()):
            outs = {o["path"] for o in d["outputs"].values()}
            name = d["env"].get("name", dp[44:-4])
            findings = check_drv(dp, d, ca_ok)
            hard = [f for f in findings if f[0] == "FAIL"]
            if dp not in judged:
                host_debt += bool(hard); continue
            ex = next((exact[o] for o in outs if o in exact), None)
            if not ex and outs & lane and all(o["hash"] for o in d["outputs"].values()):
                ex = "CA-lane fixed-output path (pinned by hash, served ca-lane.tsv)"
            bc = bootstrap_class(name, d, clo, rules) if hard and not ex else None
            if hard and (ex or bc):
                nex += 1; exempt_roots.add(dp)
                if ex and not ex.startswith("CA-lane"):
                    # an exact-path exemption is always listed by path (orchestrator, 2026-11-02)
                    out(f"EXEMPT {dp}: {name} by exact out path ({'; '.join(sorted(set(h[1] for h in hard)))}): {ex}")
                else:
                    by_class.setdefault(ex or bc, []).append(name)
                continue
            for lvl, chk, why in findings:
                out(f"{lvl} {chk} {dp}: {name}: {why}")
            if hard: nfail += 1
        for why_, names_ in sorted(by_class.items()):
            out(f"EXEMPT class {why_}: {len(names_)} drvs: {' '.join(sorted(set(names_)))}")
        if mode == "leaf":
            out(f"INFO A0 {root}: leaf mode judged {len(judged)} of {len(clo)} drvs (the rest have served outs); "
                f"{host_debt} served drvs in the closure fail A1-A4 (judged when they were submitted: the debt)")
        verdict = "PASS" if nfail == 0 else "FAIL"
        out(f"{verdict} {root} ({mode} mode: {len(judged)} drvs judged of {len(clo)}: {nfail} failing, {nex} exempt"
            f"{'; the root itself is EXEMPT' if root in exempt_roots else ''})")
        rc |= nfail != 0
    return rc


# ---- B: out checks over the NAR (the published bytes) ------------------------------------------------------------------
class NarError(Exception): pass

def nar_entries(f):
    """Yield (relpath, kind, info) for a NAR stream: kind in 'dir' 'reg' 'link'; info = {'exec': bool, 'data': bytes} for
    reg (data = the whole contents; files here are < 1 GB), {'target': str} for link. Raises NarError on bad framing."""
    def rd(n):
        b = f.read(n)
        if len(b) != n: raise NarError("truncated NAR")
        return b
    def num(): return int.from_bytes(rd(8), "little")
    def string():
        n = num(); b = rd(n); rd((8 - n % 8) % 8); return b
    def expect(x):
        got = string()
        if got != x: raise NarError(f"expected {x!r}, got {got[:40]!r}")
    expect(b"nix-archive-1")
    def node(path):
        expect(b"("); expect(b"type"); t = string()
        if t == b"regular":
            ex, tag = False, string()
            if tag == b"executable": expect(b""); ex = True; tag = string()
            if tag != b"contents": raise NarError("no contents")
            n = num(); data = rd(n); rd((8 - n % 8) % 8); expect(b")")
            yield path, "reg", {"exec": ex, "data": data}
        elif t == b"symlink":
            expect(b"target"); tg = string().decode("utf-8", "surrogateescape"); expect(b")")
            yield path, "link", {"target": tg}
        elif t == b"directory":
            yield path, "dir", {}
            while True:
                tag = string()
                if tag == b")": break
                if tag != b"entry": raise NarError("bad directory entry")
                expect(b"("); expect(b"name"); name = string().decode("utf-8", "surrogateescape"); expect(b"node")
                yield from node(f"{path}/{name}" if path else name)
                expect(b")")
        else:
            raise NarError(f"unknown node type {t!r}")
    yield from node("")

def open_nar(src):
    """src: a store path (nix-store --dump), or a .nar / .nar.xz file."""
    if src.endswith(".nar.xz"): return lzma.open(src, "rb")
    if src.endswith(".nar"): return open(src, "rb")
    pr = subprocess.Popen(["nix-store", "--dump", src], stdout=subprocess.PIPE)
    return io.BufferedReader(pr.stdout, 1 << 20)

# B13: absolute host paths that configure/libtool bake (jq 1.8.2 MAKE=/usr/gnu/bin/make; diffutils /usr/gnu/bin/pr).
HOST_STR = re.compile(rb"(/usr/gnu/|/opt/ooce|/opt/nixboot|/usr/gcc/|/usr/local/|/var/tmp/big)")
# /usr/local is the upstream default everywhere (XDG_DATA_DIRS fallback /usr/local/share:/usr/share, libtool's search
# table, wgetrc/neomuttrc examples): nixpkgs ships the same strings (measured: dbus-1.14.10 bin/dbus-daemon, wget-1.25.0
# etc/wgetrc) and neither dixi nor a NixOS host has it, so it is WARN. The others exist only on an OI build host.
WARN_ONLY = (b"/usr/local/",)
# Upstream compiled-in defaults: a whole NUL-terminated C string in an ELF, exactly one of these, is an upstream search
# default, not a tool path configure baked. GNU make's src/read.c default_include_directories ("/usr/gnu/include" beside
# "/usr/local/include", "/usr/include") is in the served x86 gnumake yc7i5s3r and aarch64 kipf3wwd, and in nixpkgs' make.
# Exact strings only: anything else under /usr/gnu still FAILs.
UPSTREAM_DEFAULTS = {b"/usr/gnu/include"}
# Upstream template TEXT shipped as data (not run on this platform): an exact line of libtool.m4's sysv5*/SCO/UnixWare
# branch (libtool.m4:3168), which every libtool's share/aclocal/libtool.m4 and share/libtool/configure carry, the served
# x86 6f1im3pn included. Matched as the whole literal text, only in the file named; any other /usr/gnu text FAILs.
UPSTREAM_TEXT = {
    ("share/aclocal/libtool.m4", b"sys_lib_search_path_spec='/usr/local/lib /usr/gnu/lib /usr/ccs/lib /usr/lib /lib'"),
    ("share/libtool/configure", b"sys_lib_search_path_spec='/usr/local/lib /usr/gnu/lib /usr/ccs/lib /usr/lib /lib'"),
    # golang.org/x/sys's constant generator, its solaris branch, in a vendored Go source tree (typescript-7.0.2-tsc 5n4ydclv)
    ("vendor/golang.org/x/sys/unix/mkerrors.sh", b"# Assumes GNU versions of utilities in PATH.\n\texport PATH=/usr/gnu/bin:$PATH\n"),
}
def upstream_text(rel, data, at):
    for f, t in UPSTREAM_TEXT:
        if rel.endswith(f):
            if data.find(t, max(0, at - len(t) + 1), at + len(t)) >= 0: return True   # the whole text, with the hit inside it
    return False
def upstream_default(data, at):
    a = data.rfind(b"\0", 0, at) + 1; b = data.find(b"\0", at); b = len(data) if b < 0 else b
    return data[a:b] in UPSTREAM_DEFAULTS
TOKEN_CH = set(b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.+-/${}()")
def search_list(data, at):
    """True if the hit sits in a ':'-separated list of >= 4 absolute dirs inside one NUL-terminated string: an upstream
    compiled-in search path (texinfo's DEFAULT_INFOPATH /usr/local/info:...:/usr/gnu/info:/opt/gnu/info, measured in
    nixpkgs texinfo-interactive-7.2 too), not a tool path configure baked."""
    a = data.rfind(b"\0", 0, at) + 1; b = data.find(b"\0", at); b = len(data) if b < 0 else b
    parts = [x for x in data[a:b].split(b":") if x not in (b"", b".", b"PATH")]   # texinfo's list starts with its "PATH" placeholder
    return len(parts) >= 4 and all(x.startswith(b"/") for x in parts)

def host_hits(data, pos=0):
    """HOST_STR matches that are a host path, not a subpath of a store path (/nix/store/<h>-world/usr/gnu/...) or of a
    variable ($out/usr/local, ${prefix}/usr/gnu): scan back to the start of the token and skip those two."""
    for m in HOST_STR.finditer(data, pos):
        i = m.start()
        while i > 0 and data[i - 1] in TOKEN_CH: i -= 1
        tok = data[i:m.start()]
        tok = tok.lstrip(b"-").lstrip(b"ILRDW").lstrip(b",") if tok[:1] == b"-" else tok   # -L/opt/ooce, -Wl,-R/usr/gcc
        if tok.startswith(b"/nix/store/") or tok.startswith(b"$") or tok.startswith(b"@"): continue
        if tok and not tok.startswith(b"/") and tok[:1] not in (b"=", b"'", b'"'):
            if b"/" in tok: continue   # a relative path that ends in .../usr/gnu/: under some prefix, not the host's
        yield m
# B8: build-dir strings: the unmapped fixed build dirs of our builders FAIL. /build/ is the prefix-map target
# (-ffile-prefix-map=$W=/build, NixOS's sandbox build dir): NixOS ships it outside debug files too (measured on floki:
# nixpkgs zstd-1.5.7 bin has /build/source/programs/util.c from an assert's __FILE__; python3-3.13.14 /build/deepfreeze.py),
# so it is counted (INFO), not failed.
BUILD_STR = re.compile(rb"/var/tmp/(srcpkg|cargo|go|rust|gccsrc|gate-build|proto)-[A-Za-z0-9.]+|(?:(?<![A-Za-z0-9_.+/-])|(?<=-[IL]))/build/")
# B8 split (orchestrator 2026-11-03). DRV-KEYED: our builders' fixed dir /var/tmp/<kind>-<buildKey>, buildKey = 16 hex of
# sha256(drv attrs) (mk-src-pkg.nix), so the string is the same on every host and every run (jq/wget/socat: identical NARs
# from two hosts). HOST/RUN-SPECIFIC: anything else (a random mktemp suffix, Nix's /tmp/nix-build-<name>-<n>, the
# big-disk scratch, a home dir): those FAIL.
DRV_KEYED = re.compile(rb"^/var/tmp/(srcpkg|cargo|go|rust|gccsrc)-[0-9a-f]{16}$")
# A home dir counts only for the accounts that build or check here (gburd on floki/dixi/lixi, root on the OI hosts,
# the nixbld users); upstream example text names other homes (gdb's "/home/user/hello.c", CPAN's "/home/ftp/", also in
# nixpkgs gdb-16.3's bin/gdb), so a general /home/* rule failed real outs (measured 2026-11-03). GATE_HOME_USERS adds
# names (space-separated).
_HOMES = sorted({"gburd", "nixbld"} | set(os.environ.get("GATE_HOME_USERS", "").split()))
RUN_DIR_STR = re.compile(rb"(?:/private)?/tmp/nix-build-[A-Za-z0-9+._?=-]+|/var/tmp/big(?=/|\b)"
                         rb"|(?<![A-Za-z0-9_.+-])/(?:export/)?home/(?:" + "|".join(re.escape(h) for h in _HOMES).encode() + rb")[0-9]*(?=/|\b)"
                         # root's build caches only: a path INTO them is what a root build leaks (cargo registry sources, a
                         # rustup toolchain, go's build cache); "rm /root/.cache/nix/..." in nix's globals.hh comment and
                         # flyctl's help text (also in nixpkgs flyctl-0.4.108) is upstream text (measured 2026-11-03)
                         rb"|(?<![A-Za-z0-9_.+-])/root/\.(?:cargo/(?:registry|git)|rustup/toolchains|cache/go-build|cache/go-mod)/")
# B9: #! interpreters allowed outside the store (POSIX sh and env, as in nixpkgs before patchShebangs). /usr/bin/sh too:
# on illumos /bin is a symlink to /usr/bin, so it is the same always-present system shell as /bin/sh (orchestrator
# 2026-11-03, quilt spec-filters/obs). Only that one: /usr/bin/bash, /usr/bin/perl, /usr/bin/python* still FAIL.
SHEBANG_OK = {"/bin/sh", "/usr/bin/sh", "/usr/bin/env"}
# B18: a private key / secret baked into an out or image. The incident 2026-11-06: a released raw image carried the
# maintainer's unencrypted OpenSSH private key. A marker alone is not proof (the openssh binaries carry the literal header
# string, sshd_config names ~/.ssh/id_ed25519 as text) -> require real key MATERIAL: an OpenSSH key body (b3BlbnNzaC1rZXkt
# is base64 "openssh-key-"), a PEM body line, a PuTTY key's private lines, an age secret, an inline sops ciphertext, or a
# non-root crypt hash in a shadow-shaped line. Documentation (man/doc/info) that merely shows a header is allowed (DOC_RE),
# as for B13. A PuTTY match needs the file's shape: PuTTY-User-Key-File-<n>: <alg>, then a Private-Lines: <n> line and base64
# within 64 lines (a 16384-bit RSA key has it at line 48). What precedes the header does not matter: a key compiled into a
# program follows a zero byte, a pasted one a quote. Code that writes or parses the format names the header in a string or a
# regex (node-forge's ssh.js, ssh2-streams' keyParser.js), lacks the key's own lines and does not match.
SECRET_BODY = re.compile(rb"b3BlbnNzaC1rZXkt"                                   # OpenSSH private key body (any type incl ed25519)
                         rb"|-----BEGIN (?:RSA|EC|DSA|ENCRYPTED) PRIVATE KEY-----\s*\n[A-Za-z0-9+/]{40}"  # PEM body present
                         rb"|-----BEGIN PGP PRIVATE KEY BLOCK-----\r?\n(?:[\x21-\x7e]+: [^\r\n]*\r?\n)*\r?\n[A-Za-z0-9+/]{40}"  # PGP armour + body
                         # a PuTTY .ppk: the header, then Private-Lines: <n> and its base64 within 64 lines
                         rb"|PuTTY-User-Key-File-\d+: [!-~]{1,64}\r?\n"
                         rb"(?:[^\r\n]{0,1024}\r?\n){0,64}?[ \t]*Private-Lines: \d+\r?\n[ \t]*[A-Za-z0-9+/]{16}"
                         # the same key as one source line, its line ends written out as \n or \r\n
                         rb"|Private-Lines: \d{1,4}(?:\\r)?\\n[A-Za-z0-9+/]{16}"
                         rb"|AGE-SECRET-KEY-1[0-9A-Z]{20,}"                      # age identity (secret half)
                         rb"|ENC\[AES256_GCM,data:")                            # inline sops ciphertext
# a crypt hash ($1$/$2a|b|y$/$5$/$6$/$y$) immediately after "<user>:" at the start of a line = a shadow entry with a set
# password. Allowed only for root (a shipped root hash is itself a finding, but B18 targets NON-root accounts baked in;
# root is covered by the image gate's shadow rule). Here, any non-root user with a hash FAILs.
SHADOW_HASH = re.compile(rb"(?m)^([A-Za-z0-9_][A-Za-z0-9_.-]*):\$(?:1|2[aby]|5|6|y|gy)\$[./A-Za-z0-9]")
# B18 key review (protocol agreed with infra 2026-11-09): a few upstream packages ship key material on purpose (Go's crypto test
# fixtures, goproxy's demo MITM CA). A B18 match is skipped ONLY when all three hold: the digest of its whole armour block (BEGIN..END
# inclusive, CRLF -> LF, sha256) is on infra's served registry/b18-allowlist.tsv, the out's pname matches the row's pnames (exact or a
# short glob), and the row's state is approved. A human approves every row; there is no pattern for "looks like a test key".
# shortcut: only PEM/OpenSSH armour blocks can be allowlisted; an age/PuTTY/sops/PGP match always FAILs. Add a token rule when a
# request needs one.
B18_BLOCK = re.compile(rb"-----BEGIN ((?:RSA|EC|DSA|ENCRYPTED|OPENSSH) PRIVATE KEY)-----\r?\n.*?-----END \1-----", re.S)
B18_COLS = ("digest", "kind", "pnames", "upstream", "why", "state", "reviewer", "decided_utc", "request")
_B18_ALLOW = {}
def b18_allowlist():
    """-> {(digest, pnames): row} from the SERVED registry/b18-allowlist.tsv (GATE_B18_ALLOWLIST: a local file instead: tests,
    offline), read once per process and only when a B18 match needs it; append-only, so the last row of a (digest, pnames) wins
    (a revocation is a later row). -> None if it cannot be read (HTTP 404 included): then nothing is exempt (fail closed)."""
    src = os.environ.get("GATE_B18_ALLOWLIST") or "https://cache.solnix.io/registry/b18-allowlist.tsv"
    if src in _B18_ALLOW: return _B18_ALLOW[src]
    try:
        if "://" in src:
            import urllib.request
            req = urllib.request.Request(src, headers={"User-Agent": "solnix-gate-checks/1"})
            with urllib.request.urlopen(req, timeout=60) as r: text = r.read().decode()
        else: text = open(src).read()
    except (OSError, UnicodeDecodeError) as e:
        print(f"WARN b18-allowlist: cannot read {src} ({e}): no B18 exemption", file=sys.stderr)
        _B18_ALLOW[src] = None; return None
    rows, cols = {}, B18_COLS
    for l in text.splitlines():
        f = l.split("\t")
        if not l.strip() or l.startswith("#"): continue
        if f[0] == "digest": cols = tuple(f); continue   # a header names the columns
        row = dict(zip(cols, f))
        if re.fullmatch(r"[0-9a-f]{64}", row.get("digest", "")): rows[(row["digest"], row.get("pnames", ""))] = row
    _B18_ALLOW[src] = rows; return rows

def drv_pname(name):
    """builtins.parseDrvName's name: up to the first '-' not followed by a letter (go-1.26.8 -> go, flyctl-0.4.52-debug -> flyctl)."""
    m = re.search(r"-[^A-Za-z]", name)
    return name[:m.start()] if m else name

def b18_exempt(digest, pname):
    """-> (True, request) if an approved row covers digest for pname; else (False, why)."""
    import fnmatch
    rows = b18_allowlist()
    if rows is None: return False, "the B18 allowlist is unreadable"
    hit = [r for (d, _), r in rows.items() if d == digest]
    for r in hit:
        if r.get("state") == "approved" and any(fnmatch.fnmatchcase(pname, g) for g in re.split(r"[,\s]+", r.get("pnames", "").strip()) if g):
            return True, r.get("request", "?")
    if not hit: return False, "not on the B18 allowlist"
    return False, "on the B18 allowlist but not approved for pname " + pname + " (" + ", ".join(f"{r.get('pnames')}={r.get('state')}" for r in hit) + ")"

# B13 allowlist: text that merely MENTIONS a host path (documentation), not a path the program uses.
DOC_RE = re.compile(r"(^|/)share/(man|info|doc|gtk-doc|help|licenses)/|(^|/)(man|doc)/|\.(1|3|5|7|8|[1-9][a-z]*|info|html|txt|md|rst|pdf)(\.gz)?$")

def is_elf(b): return b[:4] == b"\x7fELF"

def elf_live_strings(data):
    """For a 64/32-bit ELF of either byte order: the .dynstr byte range and a predicate 'offset is the start of, or inside, a
    string some DT_NEEDED/SONAME/RPATH/RUNPATH entry points at'. None if it cannot be parsed. Used only to tell a stale
    string (the gate's original RUNPATH left behind when elfedit wrote the store one: measured on rtld libld.so.4, the
    /usr/gcc/10/lib/amd64 at .dynstr+0x4ca5 with DT_RUNPATH at +0x4cbb) from a live one. Big-endian (sparcv9) as elf_dynamic: it
    returned None there, so every stale string was a FAIL (sv9gcc: gcc 14's libcc1 kept gcc-13's -R in .dynstr, RUNPATH the store's)."""
    import struct
    try:
        if data[4] not in (1, 2) or data[5] not in (1, 2): return None
        is64, end = data[4] == 2, "<" if data[5] == 1 else ">"
        if is64: shoff, shentsize, shnum = struct.unpack_from(end + "Q", data, 0x28)[0], *struct.unpack_from(end + "HH", data, 0x3A)
        else: shoff, shentsize, shnum = struct.unpack_from(end + "I", data, 0x20)[0], *struct.unpack_from(end + "HH", data, 0x2E)
        secs = []
        for i in range(shnum):
            o = shoff + i * shentsize
            if is64: _, typ, _, _, off, size, link = struct.unpack_from(end + "IIQQQQI", data, o)
            else: _, typ, _, _, off, size, link = struct.unpack_from(end + "IIIIIII", data, o)
            secs.append((typ, off, size, link))
        dyn = next((s for s in secs if s[0] == 6), None)   # SHT_DYNAMIC
        if not dyn: return None
        _, doff, dsize, link = dyn; _, soff, ssize, _ = secs[link]
        ent = 16 if is64 else 8; used = []
        for k in range(dsize // ent):
            tag, val = struct.unpack_from(end + ("qQ" if is64 else "iI"), data, doff + k * ent)
            if tag in (1, 14, 15, 29): used.append(soff + val)   # NEEDED SONAME RPATH RUNPATH
        ends = {u: data.index(b"\0", u) for u in used}
        return {"dynstr": range(soff, soff + ssize), "used": lambda x: any(u <= x < e for u, e in ends.items())}
    except (struct.error, IndexError, ValueError):
        return None

# B16: compressed debug sections are read decompressed, streamed (infra 20261112T193000 s3: no per-section cap, a budget per NAR).
# The scans see the same text as the old in-memory gate (the file with each compressed section masked to NUL, a NUL, the sections
# decompressed and NUL-joined, an unreadable one as UNREADABLE), cut into windows that end just after a NUL: no pattern but
# UNREADABLE can match across a NUL, so a match lies inside one window, and DZ_CARRY bytes of context on both sides give the
# finding text the same bytes (S4 reads 20, B19 120). A NUL-free run is held whole, so it is capped (DZ_RUN). So a new pattern (a
# linux-package-hints.tsv row too) must not match a NUL: selftest_b16's random texts check the scans against one in-memory pass.
DZ_CHUNK = 4 << 20                                                # inflate output step and window size
DZ_CARRY = 256                                                    # context kept before and after each window
DZ_RUN = 1 << 30                                                  # longest NUL-free run of text the scan holds
DZ_BYTES = int(os.environ.get("GATE_DZ_BYTES") or 64 << 30)       # decompressed bytes per NAR
DZ_SECONDS = float(os.environ.get("GATE_DZ_SECONDS") or 4 * 3600)  # wall time per NAR for the decompressed scans
UNREADABLE = b"\0GATE-UNREADABLE-COMPRESSED-SECTION\0"

def elf_compressed_sections(data):
    """(byte ranges, zlib streams as memoryviews, the sizes their headers claim, why some section can't be read) of an ELF's
    compressed sections (SHF_COMPRESSED + Elf_Chdr zlib, as gobjcopy --compress-debug-sections=zlib writes them, ch_size; and GNU
    .zdebug_* 'ZLIB'+8-byte BE size); ([], [], [], []) when not an ELF, none, or unparseable. Unreadable: an SHF_COMPRESSED section
    shorter than its Elf_Chdr (which made the whole file unparseable, so no section was read), or compressed with anything but zlib
    (ELFCOMPRESS_ZSTD: no zstd in Python 3.13's stdlib), whose bytes would be scanned compressed. The content scans (S3 S4 B8 B13) read the real text: scanning zlib bytes gives false hits (wave6t: 'lixi' in a seed
    binutils .debug) and hides real ones (a host name inside a compressed .debug_str)."""
    import struct
    try:
        if data[:4] != b"\x7fELF": return [], [], [], []
        is64, end = data[4] == 2, "<" if data[5] == 1 else ">"
        if is64:
            shoff = struct.unpack_from(end + "Q", data, 0x28)[0]; shentsize, shnum, shstrndx = struct.unpack_from(end + "HHH", data, 0x3A)
        else:
            shoff = struct.unpack_from(end + "I", data, 0x20)[0]; shentsize, shnum, shstrndx = struct.unpack_from(end + "HHH", data, 0x2E)
        secs = []
        for i in range(shnum):
            o = shoff + i * shentsize
            if is64: name, typ, flags, _, off, size = struct.unpack_from(end + "IIQQQQ", data, o)
            else: name, typ, flags, _, off, size = struct.unpack_from(end + "IIIIII", data, o)
            secs.append((name, typ, flags, off, size))
        stro = secs[shstrndx][3] if shstrndx < len(secs) else 0
        mv, zs, rng, want, odd = memoryview(data), [], [], [], []
        for name, typ, flags, off, size in secs:
            if typ == 8 or size == 0: continue   # SHT_NOBITS
            sec = mv[off:off + size]
            nm = data[stro + name:data.index(b"\0", stro + name)] if stro else b""
            if flags & 0x800:   # SHF_COMPRESSED: Elf64_Chdr (24 bytes) / Elf32_Chdr (12), ch_type 1 = ELFCOMPRESS_ZLIB
                hl = 24 if is64 else 12
                if len(sec) < hl: odd.append(f"an SHF_COMPRESSED section of {len(sec)} bytes, shorter than its {hl}-byte header"); continue
                ct = struct.unpack_from(end + "I", sec, 0)[0]
                if ct != 1: odd.append(f"a compressed section of type {ct} ({'zstd' if ct == 2 else 'unknown'}): the gate reads zlib only"); continue
                if ct == 1:
                    zs.append(sec[hl:]); rng.append((off, off + size)); want.append(struct.unpack_from(end + ("Q" if is64 else "I"), sec, 8 if is64 else 4)[0])
            elif nm.startswith(b".zdebug") and sec[:4] == b"ZLIB":
                zs.append(sec[12:]); rng.append((off, off + size)); want.append(struct.unpack_from(">Q", sec, 4)[0])
        return rng, zs, want, odd
    except (struct.error, IndexError, ValueError):
        return [], [], [], []

def inflate_stream(z, emit):
    """Inflate the zlib stream z in DZ_CHUNK pieces of output, each passed to emit; stops at the stream's end or when emit returns
    False (-> False). Raises zlib.error if corrupt. A truncated stream yields what it holds. -> (bytes out, reached the stream's
    end, bytes after it)."""
    d, o, tail, n = zlib.decompressobj(), 0, b"", 0
    while not d.eof:
        if not tail:
            if o >= len(z):   # input done: drain what zlib still holds
                out = d.decompress(b"", DZ_CHUNK)
                if not out: break
                n += len(out)
                if emit(out) is False: return False
                continue
            tail = z[o:o + DZ_CHUNK]; o += DZ_CHUNK
        out = d.decompress(tail, DZ_CHUNK); tail = d.unconsumed_tail; n += len(out)
        if out and emit(out) is False: return False
    return n, d.eof, len(d.unused_data) + max(0, len(z) - o) if d.eof else 0

class DzBudget:
    """One NAR's budget for the decompressed scans: DZ_BYTES of inflated text, DZ_SECONDS of wall time."""
    def __init__(self): self.left, self.t0 = DZ_BYTES, time.monotonic()
    def spend(self, b): self.left -= len(b); return self.left >= 0 and self.time_ok()
    def time_ok(self): return time.monotonic() - self.t0 <= DZ_SECONDS
    def why(self):
        return (f"decompressing its sections passes the gate's budget ({DZ_BYTES >> 20} MiB of text, {DZ_SECONDS:.0f} s per NAR): "
                "the rest is not scanned")

class TextScan:
    """The scans that read a file's text, in one pass over windows of it: S3 S4 B8 B13 (compressed sections) B16 (UNREADABLE) B19.
    feed(buf, pos, end, base): buf[pos:end] is the next window and base the text offset of buf[0]; a match belongs to the window
    it starts in. over: a B16 finding when the text was not read whole (budget, NUL-free run). zbad: a B16 finding when a section
    is not exactly its header's size of one whole zlib stream."""
    def __init__(self, rel, data):
        self.rel, self.dlen, self.elf = rel, len(data), data[:4] == b"\x7fELF"
        self.marker = self.s3 = self.s4 = self.b8 = self.run_dir = self.b13c = self.over = self.zbad = None
        self.b8_stop, self.mapped, self.b19, self.b19_seen = False, 0, [], set()
    def feed(self, buf, pos, end, base):
        if self.marker is None and UNREADABLE in buf: self.marker = True   # a marker spans <= 2 windows: buf holds both parts
        if self.s3 is None:
            m = BUILDHOST_RE.search(buf, pos)
            if m and m.start() < end: self.s3 = (m.group(0), base + m.start())
        if self.s4 is None:
            for m in HOSTNAME_RE.finditer(buf, pos):
                if m.start() >= end: break
                if not self.elf and s4_upstream(self.rel, buf, m): continue
                self.s4 = (m.group(0), buf[max(0, m.start() - 20):m.end() + 20]); break
        if not self.b8_stop:
            for m in BUILD_STR.finditer(buf, pos):
                if m.start() >= end: break
                g = m.group(0)
                if g == b"/build/": self.mapped += 1; continue
                if DRV_KEYED.match(g) and not g.startswith(b"/var/tmp/srcpkg-"):
                    # WARN: the cargo, go, rust and gcc builders' dirs (wave6t step5, measured: rg and rustc name their cargo target
                    # dir, gcc's driver the gcc 14 libstdc++ build dir it links statically). drv-keyed, so the same on every host.
                    # shortcut: WARN for those four until their builders remap the dir (--remap-path-prefix, -ffile-prefix-map); then FAIL.
                    self.b8 = self.b8 or ("WARN", "B8-builddir", f"{self.rel} names {g.decode()} (drv-keyed build dir: same on every host)")
                elif DRV_KEYED.match(g):
                    # mk-src-pkg's dir: wave6 records the compiler by name (gcc, not $W/cc64), so nothing shipped may name it
                    self.b8 = ("FAIL", "B8-builddir", f"{self.rel} names {g.decode()} (mk-src-pkg's build dir: a recorded CC or path)"); self.b8_stop = True; break
                else:
                    self.b8 = ("FAIL", "B8-builddir", f"{self.rel} names {g.decode(errors='replace')} (a build dir that is not drv-keyed)"); self.b8_stop = True; break
        if self.run_dir is None:
            m = RUN_DIR_STR.search(buf, pos)
            if m and m.start() < end: self.run_dir = m.group(0)
        p = max(pos, self.dlen + 1 - base)   # B13 here reads the decompressed sections only (the file itself is checked below)
        if self.b13c is None and p < end:
            for m in host_hits(buf, p):
                if m.start() >= end: break
                if m.group(0) not in WARN_ONLY: self.b13c = m.group(0); break
        rows = linux_hints()[0]
        if rows is not None and len(self.b19_seen) < len(rows):
            self.b19 += b19_findings(self.rel, [(buf, pos, end)], self.b19_seen)

class _Windows:
    """Cut a text stream into windows that end just after a NUL and pass each to ts.feed with DZ_CARRY bytes of the text before
    and after it. push(b) -> False once the scan stops (a NUL-free run over DZ_RUN, or the time budget)."""
    def __init__(self, ts, budget):
        self.ts, self.budget, self.carry, self.pend, self.base, self.clean, self.stop = ts, budget, b"", bytearray(), 0, 0, False
    def push(self, b):
        if self.stop: return False
        self.pend += b
        if len(self.pend) < DZ_CHUNK + DZ_CARRY: return True
        lim = len(self.pend) - DZ_CARRY
        j = self.pend.rfind(b"\0", self.clean, lim)   # pend[:clean] is known to hold no NUL
        if j >= 0: self.emit(j + 1); self.clean = max(0, lim - j - 1)
        else:
            self.clean = lim
            if lim > DZ_RUN:
                self.ts.over = f"its decompressed text has a NUL-free run over {DZ_RUN >> 20} MiB: the rest is not scanned (windows are cut only at NULs)"
                self.stop = True
        if not self.budget.time_ok(): self.ts.over = self.ts.over or self.budget.why(); self.stop = True
        return not self.stop
    def emit(self, n):
        c = self.carry; buf = c + bytes(self.pend[:n + DZ_CARRY])
        self.ts.feed(buf, len(c), len(c) + n, self.base - len(c))
        self.carry = buf[max(0, len(c) + n - DZ_CARRY):len(c) + n]
        del self.pend[:n]; self.base += n
    def close(self):
        if self.pend and not self.stop: self.emit(len(self.pend))

def text_scan(rel, data, budget):
    """-> TextScan of data's text. Pass 1 inflates each compressed section to /dev/null (is it zlib? within the budget?), pass 2
    streams the text through the scans; a section that does not inflate is UNREADABLE in the text, as in the old gate."""
    ts = TextScan(rel, data)
    rng, zs, want, odd = elf_compressed_sections(data)
    ts.zbad = odd[0] if odd else None
    if not rng: ts.feed(data, 0, len(data), 0); return ts
    ok = []
    for z, ch in zip(zs, want):
        if budget.left < 0 or not budget.time_ok(): ts.over = budget.why(); break
        if ch > budget.left:   # a claim past the budget: not inflated at all (a bomb's header, or a lie: a FAIL either way)
            ts.over = f"a compressed section's header claims {ch >> 20} MiB, more than is left of the gate's budget ({DZ_BYTES >> 20} MiB of text per NAR): not read"; break
        try:
            r = inflate_stream(z, budget.spend)
            if not r: ts.over = budget.why(); break
            ok.append(True)
            # a section is one whole zlib stream of exactly the size its header claims: a truncated stream (the old gate scanned the
            # part it holds) or bytes after it (never scanned as text) is not what a linker writes
            n, eof, trail = r
            ts.zbad = ts.zbad or (None if eof else f"a compressed section's zlib stream is truncated (it ends after {n} bytes of text, before its end)") \
                or (f"a compressed section has {trail} bytes after its zlib stream" if trail else None) \
                or (f"a compressed section inflates to {n} bytes, its header claims {ch}" if n != ch else None)
        except zlib.error:
            ok.append(False)
    w = _Windows(ts, budget)
    if all(hi <= len(data) for _, hi in rng):
        def masked():
            for o in range(0, len(data), DZ_CHUNK):
                b = bytearray(data[o:o + DZ_CHUNK])
                for lo, hi in rng:
                    a, e = max(lo, o), min(hi, o + DZ_CHUNK)
                    if a < e: b[a - o:e - o] = bytes(e - a)
                yield b
    else:   # a section past the end of the file: the old gate's slice assignment grew its masked copy; keep those bytes
        b = bytearray(data)
        for lo, hi in rng: b[lo:hi] = bytes(hi - lo)
        masked = lambda: (b[o:o + DZ_CHUNK] for o in range(0, len(b), DZ_CHUNK))
    for b in masked():
        if not w.push(b): break
    w.push(b"\0")
    for i, good in enumerate(ok):
        if (i and not w.push(b"\0")) or not (inflate_stream(zs[i], w.push) if good else w.push(UNREADABLE)): break
    w.close()
    return ts

MAN_STUB = b"unable to create a proper manual page"

def gunzip_bounded(data, limit=1 << 24):
    """a gzip'd man page's text, at most 16 MiB of it; the raw bytes when it does not inflate"""
    import zlib
    try: return zlib.decompressobj(16 + zlib.MAX_WBITS).decompress(data, limit)
    except zlib.error: return data

# B19: a user-visible string telling the user to install a Linux/vendor package or to use a Linux package manager
# ("Backend not found. Install system76-power or power-profiles-daemon.": cosmic-settings 1.11's power page, all 41
# locales of it inside the ELF, i18n-embed bundles). The patterns and the solnix answer for each are
# scripts/linux-package-hints.tsv (GATE_LINUX_HINTS: another file, for tests). The fix is a per-app fixup that rewrites the
# message. WARN at first, as it hits every COSMIC out today; the orchestrator makes it FAIL by setting B19_LEVEL. INFO in
# documentation and debug files (text about Linux, not a message the program shows). An unreadable list is a B19_LEVEL
# finding, so B19 fails closed once it is FAIL.
B19_LEVEL = "WARN"
B19_COLS = ("id", "regex", "solnix", "example")
_B19 = {}
def linux_hints():
    """-> (rows [(id, regex, solnix, example)], combined compiled regex with one named group per row) or (None, why)."""
    src = os.environ.get("GATE_LINUX_HINTS") or os.path.join(HERE, "linux-package-hints.tsv")
    if src in _B19: return _B19[src]
    try:
        rows = []
        for ln in open(src, encoding="utf-8"):
            ln = ln.rstrip("\n")
            if not ln or ln.startswith("#"): continue
            c = ln.split("\t")
            if tuple(c) == B19_COLS: continue
            if len(c) != len(B19_COLS) or not re.fullmatch(r"[a-z0-9-]+", c[0]): raise ValueError(f"bad row {ln[:60]!r}")
            re.compile(c[1].encode()); rows.append(tuple(c))
        if not rows: raise ValueError("no rows")
        rx = re.compile(b"|".join(b"(?P<b19_%d>%s)" % (i, r[1].encode()) for i, r in enumerate(rows)))
        _B19[src] = (rows, rx)
    except (OSError, ValueError, re.error) as e:
        _B19[src] = (None, f"cannot read {src} ({e})")
    return _B19[src]

def b19_findings(rel, bufs, seen=None):
    """B19 lines for one file: one per hint row, at its first hit, with the message around it (to a NUL or newline). bufs:
    buffers, or windows (buf, pos, end): the matches starting in buf[pos:end]. seen: the rows already reported."""
    rows, rx = linux_hints()
    if rows is None: return [(B19_LEVEL, "B19-linux-hint", f"{rel}: {rx}: no B19 scan")]
    lvl = "INFO" if (DOC_RE.search(rel) or "/lib/debug/" in "/" + rel or rel.endswith(".debug")) else B19_LEVEL
    seen, r = set() if seen is None else seen, []
    for buf in bufs:
        buf, pos, end = buf if isinstance(buf, tuple) else (buf, 0, len(buf))
        for m in rx.finditer(buf, pos):
            if m.start() >= end: break
            i = int(m.lastgroup[4:])
            if i in seen: continue
            seen.add(i)
            lo = max(buf.rfind(b"\0", max(0, m.start() - 120), m.start()), buf.rfind(b"\n", max(0, m.start() - 120), m.start())) + 1
            ends = [e for e in (buf.find(b"\0", m.end(), m.end() + 120), buf.find(b"\n", m.end(), m.end() + 120)) if e != -1]
            ctx = buf[lo or max(0, m.start() - 60):min(ends) if ends else m.end() + 60].decode(errors="replace").strip()
            r.append((lvl, "B19-linux-hint", f"{rel}: {rows[i][0]}: \"{ctx[:160]}\" (solnix: {rows[i][2]})"))
    return r

def check_nar(out, src=None):
    """-> (findings, counts). findings: (level, check, why)."""
    r, n = [], {"files": 0, "links": 0, "dirs": 0, "shebang_exceptions": {}}
    inside = lambda t: t.startswith(STORE)
    names, links = set(), {}
    def resolve(rel):
        """Follow rel (a symlink in the out) component by component: 'in' (lands on an entry of this out), 'store'
        (an absolute /nix/store/ path that exists here or whose store path is absent, so unknown), or a failure:
        'host', 'dangling', 'out-of-tree', 'loop'."""
        st, comps, hops = [], rel.split("/") if rel else [], 0
        if rel == "":   # the out itself is a symlink
            t = links[""]; return "store" if inside(t) else "host"
        while comps:
            x = comps.pop(0)
            if x in ("", "."): continue
            if x == "..":
                if not st: return "out-of-tree"
                st.pop(); continue
            st.append(x); cur = "/".join(st)
            if cur in links:
                hops += 1
                if hops > 40: return "loop"
                t = links[cur]; st.pop()
                if t.startswith("/"):
                    if t == out or t.startswith(out + "/"):
                        st, comps = [], t[len(out) + 1:].split("/") + comps; continue
                    if not inside(t): return "host"
                    full = t + ("/" + "/".join(comps) if comps else "")
                    top = STORE + t[len(STORE):].split("/")[0]
                    return "dangling" if os.path.isdir(top) and not os.path.lexists(full) else "store"
                comps = t.split("/") + comps
            elif cur not in names:
                return "dangling"
        return "in"
    shebangs = {}
    pname = drv_pname(os.path.basename(out)[33:])   # B18's allowlist scope: the store name's pname, as recipes.tsv names the row
    budget = DzBudget()
    try:
      for rel, kind, info in nar_entries(open_nar(src or out)):   # streamed: one file's data in memory at a time
        names.add(rel)
        if kind == "dir": n["dirs"] += 1; continue
        if kind == "link":
            n["links"] += 1; links[rel] = info["target"]; r.extend(server_checks(rel, target=info["target"]))
            r.extend(toolchain_findings(out, rel, target=info["target"])); continue
        n["files"] += 1
        data, top = info["data"], rel.split("/")[0]
        ts = text_scan(rel, data, budget)   # the text scans, over the file with its compressed sections decompressed
        if ts.marker:   # a section that does not inflate: the scans can't read it
            r.append(("FAIL", "B16-compressed", f"{rel}: a compressed section that cannot be decompressed (corrupt)"))
        if ts.over: r.append(("FAIL", "B16-compressed", f"{rel}: {ts.over}"))
        if ts.zbad: r.append(("FAIL", "B16-compressed", f"{rel}: {ts.zbad}"))
        r.extend(server_checks(rel, data=data, ts=ts, out=out))
        r.extend(config_record_findings(rel, data))
        r.extend(toolchain_findings(out, rel, data=data))   # B20/B21: a gate proto or compiler out named in any file
        # B18: real private-key / secret material. SECRET_BODY matches only actual material (an openssh/PEM key BODY, an age
        # secret, an inline sops ciphertext), never a bare header, so it is checked in EVERY file regardless of extension: a
        # real key in a .txt or a man page is still a leak (DOC_RE would wrongly skip keys.txt). The crypt-hash rule is also
        # unconditional (a shadow file is not documentation).
        # Every match must lie in an armour block that infra's key review approved for this out's pname (b18_exempt); else FAIL.
        for buf in (data,) + ((gunzip_bounded(data),) if rel.endswith(".gz") else ()):
            hits = list(SECRET_BODY.finditer(buf))
            if not hits: continue
            blocks = [(b.start(), b.end(), hashlib.sha256(b.group(0).replace(b"\r\n", b"\n")).hexdigest()) for b in B18_BLOCK.finditer(buf)]
            bad, okd = None, {}
            for mb in hits:
                blk = next((b for b in blocks if b[0] <= mb.start() < b[1]), None)
                if blk is None: bad = (mb, None, "not an armoured PEM/OpenSSH block (never allowlisted)"); break
                ok_, why = b18_exempt(blk[2], pname)
                if not ok_: bad = (mb, blk[2], why); break
                okd[blk[2]] = why
            if bad:
                mb, dg, why = bad
                kind = mb.group(0)[:24].decode(errors="replace")
                r.append(("FAIL", "B18-secret", f"{rel}: private key / secret material ({kind}...)" + (f" block sha256 {dg}: {why}" if dg else f": {why}")))
                break
            for dg, req in okd.items():
                r.append(("INFO", "B18-allowlisted", f"{rel}: block sha256 {dg[:16]}.. approved for pname {pname} (key review {req})"))
        sh = SHADOW_HASH.search(data)
        if sh and sh.group(1) != b"root":
            r.append(("FAIL", "B18-secret", f"{rel}: crypt hash for non-root account '{sh.group(1).decode(errors='replace')}'"))
        # B17: help2man's fallback page. With no perl at configure, GNU's doc/dummy-man writes an "OOPS!" stub instead of the
        # page (wave6 gnused mcfr18qx, served 4g8qn63n; infra 20261104-help2man-oops-stub-pages). Man pages only, .gz inflated.
        if "share/man/" in "/" + rel and MAN_STUB in (gunzip_bounded(data) if rel.endswith(".gz") else data):
            r.append(("FAIL", "B17-man-stub", f"{rel}: help2man's stub page (\"unable to create a proper manual page\"): no perl at configure"))
        # B19: a message telling the user to install a Linux package (see linux_hints); .gz inflated
        r.extend(ts.b19 + b19_findings(rel, (gunzip_bounded(data),) if rel.endswith(".gz") else (), ts.b19_seen)
                 if linux_hints()[0] is not None else b19_findings(rel, ()))
        # B7: bin/ and sbin/ hold executables (libtool 2.5.4 shipped bin/libtool 0444; gzip zgrep)
        if top in ("bin", "sbin") and rel.count("/") == 1 and not info["exec"]:
            r.append(("FAIL", "B7-exec", f"{rel} is not executable"))
        dbg = "/lib/debug/" in "/" + rel or rel.endswith(".debug")
        # B8: build directories (read in TextScan.feed: /build/ counted, drv-keyed WARN, the rest FAIL; then a run dir FAILs)
        n["mapped_build"] = n.get("mapped_build", 0) + (0 if dbg else ts.mapped)
        b8 = ts.b8
        if ts.run_dir:
            b8 = ("FAIL", "B8-builddir", f"{rel} names {ts.run_dir.decode(errors='replace')} (a host- or run-specific dir)")
        if b8: r.append(b8)
        # B9: #! interpreter of an EXECUTABLE file (what the kernel runs; NixOS patchShebangs also only touches executables).
        # A relative interpreter (#!perl, #!./perl in perl's own .pm templates) names no host path: not checked.
        if data[:2] == b"#!" and info["exec"]:
            line = data[2:200].split(b"\n")[0].strip().decode(errors="replace")
            interp = line.split()[0] if line.split() else ""
            if interp.startswith("/") and not inside(interp):
                if interp in SHEBANG_OK: shebangs[interp] = shebangs.get(interp, 0) + 1
                else: r.append(("FAIL", "B9-shebang", f"{rel}: #!{line[:80]}"))
        # B10: bytecode
        if rel.endswith((".pyc", ".pyo")):
            # PEP 552 flags word at bytes 4..8: 0 = timestamp pyc (host mtime baked; an install-time or root import
            # wrote it); 1/3 = hash-based (deterministic, what NixOS and wave3's python-nopyc ship).
            if len(data) >= 16 and int.from_bytes(data[4:8], "little") == 0:
                r.append(("FAIL", "B10-pyc", f"{rel}: timestamp-mode pyc (written by an import during the build, not compileall --invalidation-mode checked-hash)"))
        # B13: host tool paths baked into the out: report the first FAIL-class hit, else the first WARN-class one. In the
        # decompressed sections (debug info) every hit but WARN_ONLY is FAIL: the WARN cases are .rodata/.dynstr/text-file shapes.
        if ts.b13c: r.append(("FAIL", "B13-hostpath", f"{rel} (compressed section) names {ts.b13c.decode(errors='replace')}"))
        hits = list(host_hits(data))
        if hits:
            elf = is_elf(data)
            live = elf_live_strings(data) if elf else None
            def lvl(m):
                if m.group(0) in WARN_ONLY: return "WARN"
                if elf and search_list(data, m.start()): return "WARN"
                if elf and upstream_default(data, m.start()): return "WARN"
                if not elf and upstream_text(rel, data, m.start()): return "WARN"
                if elf and live is not None and m.start() in live["dynstr"] and not live["used"](m.start()): return "INFO"
                return "WARN" if (not elf and DOC_RE.search(rel)) else "FAIL"
            order = {"FAIL": 0, "WARN": 1, "INFO": 2}
            m = min(hits, key=lambda h: (order[lvl(h)], h.start()))
            L_ = lvl(m)
            if elf: ctx = data[m.start():m.end() + 40].split(b"\0")[0].decode(errors="replace")
            else: ctx = "..." + data[max(0, m.start() - 30):m.end() + 30].decode(errors="replace").replace("\n", " ") + "..."
            why = " (a stale .dynstr string no dynamic entry uses)" if L_ == "INFO" else ""
            r.append((L_, "B13-hostpath", f"{rel}{' (ELF)' if elf else ''} names {ctx}{why}"))
    except NarError as e:
        return [("FAIL", "B0-nar", f"NAR unreadable: {e}")], n
    for rel in sorted(links):
        v = resolve(rel)
        if v == "host": r.append(("FAIL", "B6-symlink", f"{rel} -> {links[rel]} (outside the store)"))
        elif v not in ("in", "store"): r.append(("FAIL", "B6-symlink", f"{rel} -> {links[rel]} ({v})"))
    n["shebang_exceptions"] = shebangs
    if n.get("mapped_build"):
        r.append(("INFO", "B8-builddir", f"{n['mapped_build']} non-debug files name the mapped build dir /build/ (prefix map; NixOS normal)"))
    if shebangs:
        r.append(("INFO", "B9-shebang", "exceptions: " + ", ".join(f"#!{k} x{v}" for k, v in sorted(shebangs.items()))))
    # cap repeated findings per check so one bad tree stays readable. FAIL lines are never dropped: the verdict comes from
    # this list, and capping before it turned a FAIL after 20 INFO/WARN lines of the same check into a PASS (infra
    # 20261103-content-gate-b6-b7-b13 s2: illumos-userland's minconn.so B13 FAIL hid behind 20 stale-.dynstr INFOs).
    capped, per = [], {}
    for f in r:
        per[f[1]] = per.get(f[1], 0) + 1
        if f[0] == "FAIL" or per[f[1]] <= 20: capped.append(f)
    for k, v in per.items():
        if v > 20: capped.append(("INFO", k, f"... {v - 20} more (FAIL lines are all kept)"))
    return capped, n

# ---- S: mirror of the server's NAR content gate (infra k8s/validate-nar-content.py, 05e799c; 20261103-v2b-live s6) --------
# Enforced for tier 1, log-only for tier 2. Ours is at least as strict, so nothing we submit is rejected there.
#  S1 every DT_RUNPATH / DT_RPATH entry is under /nix/store/ or starts with $ORIGIN
#  S2 PT_INTERP is under /nix/store/, or {/lib,/usr/lib}/{,64/,amd64/,sparcv9/,aarch64/}ld.so.1, $ORIGIN/..., empty, or
#     /.SUNWnative/usr/lib/... (the sn1 brand).  One exception (infra 200500 item 2): illumos-userland's `lx` output may
#     name the store libc's loader through /native/nix/store (LX_INTERP), in its two lx_brand.so.1 files only
#  S3 build-host strings in any file or symlink target, case-insensitive: *.compute.internal, *.ec2.internal,
#     solnix-builder-build
#  S4 host names, case-sensitive, not inside a longer word: dixi dixa dixr lixi floki lixu lixr (the publisher's list, infra
#     20261203T191908), in a host context only (gl1 2026-11-13: goLorem's
#     Latin word list holds `\ndixi\n`, gotemplate's bin/gotemplate; wiki-go's UTF-8 `dixi\xc3\xa8me`): after . @ / = : NUL or a quote,
#     `= `/`: ` (key = value), a banner word and a space (on at from by host hostname node sunos linux: `built on dixi`, uname -a),
#     a digit and a blank (a hosts line); or before .label :port NUL -x or a quote; or the whole text (`dixi\n`). A bare word in
#     prose or a word list is not a host. Bytes >= 0x80 are word bytes: no UTF-8 word is cut into a host name.
INTERP_OK = re.compile(r"^(/nix/store/.*|(/lib|/usr/lib)/(64/|amd64/|sparcv9/|aarch64/)?ld\.so\.1|\$ORIGIN.*|/\.SUNWnative/usr/lib/.*|)$")
# The lx brand library runs inside an lx zone, where platform.xml lofs-mounts the global /nix/store at /native/nix/store,
# so its loader is /native/nix/store/<libc>/lib{,/64}/ld.so.1: the 32-bit file takes lib/, the amd64 one lib/64/.  Only
# these two files of only the `lx` output qualify; the same string anywhere else is an S2 FAIL.
LX_OUT = "illumos-userland-lx"
LX_INTERP = {rel: re.compile(r"^/native/nix/store/" + HASH + r"-[A-Za-z0-9+._?=-]+/lib/" + sub + r"ld\.so\.1$")
             for rel, sub in (("usr/lib/lx_brand.so.1", ""), ("usr/lib/amd64/lx_brand.so.1", "64/"))}

def interp_ok(out, rel, interp):
    """True if PT_INTERP interp is allowed for the file rel of the out named out (a store path, or None)."""
    if INTERP_OK.match(interp): return True
    lx = LX_INTERP.get(rel)
    return lx is not None and out is not None and os.path.basename(out)[33:] == LX_OUT and bool(lx.match(interp))

# DNS label boundaries: no letter, digit or - on either side of the domain, so `rec2.internalFuncName`, a JavaScript
# property access in V8's tick processor (inside node's bin/node), is not a host (node6 2026-11-12).
BUILDHOST_RE = re.compile(rb"(?<![A-Za-z0-9-])(?:compute|ec2)\.internal(?![A-Za-z0-9-])|solnix-builder-build", re.I)
_S4W, _S4N = rb"A-Za-z0-9_\x80-\xff", rb"(?:dixi|dixa|dixr|lixi|floki|lixu|lixr)"
_S4L = b"|".join([rb"(?<=[.@/=:\x00\x22\x27])", rb"(?<=[=:] )", rb"(?<=[0-9] )", rb"(?<=[0-9]\t)"] +
                 [rb"(?<=(?<![" + _S4W + rb"])(?i:" + w + rb") )" for w in (b"on", b"at", b"from", b"by", b"host", b"hostname", b"node", b"sunos", b"linux")])
HOSTNAME_RE = re.compile(rb"(?<![" + _S4W + rb"])(?:(?:" + _S4L + rb")" + _S4N + rb"|" + _S4N + rb"(?=\.[A-Za-z0-9]|:|\x00|-[A-Za-z0-9]|[\x22\x27])|\A"
                         + _S4N + rb"(?=\r?\n?\Z))(?![" + _S4W + rb"])")
# S4 upstream data: a string an upstream data file ships that happens to spell a host name where S4 reads one. Emacs's
# Ziranma input method (leim/quail/ZIRANMA.elc, compiled from CXTERM-DIC/ZIRANMA.tit) maps the key sequences "lixr", "lixi"
# and "dixi" to Chinese phrases, each a quoted string closing a cons cell: (#27156# . "lixr"), (#27167# . #27168="lixi").
# They are emacs-nox 30.2's only S4 hits (y5qlvs4s). (file regex, the whole cell the hit must close): that file, those keys,
# that shape; the same word anywhere else in the file, or in any other file, FAILs. Not part of the S4 regexes above.
S4_UPSTREAM = (
    (re.compile(r"share/emacs/[0-9.]+/lisp/leim/quail/ZIRANMA\.elc"), re.compile(rb'\(#[0-9]+# \. (?:#[0-9]+=)?"(?:lixr|lixi|dixi)"\)')),
)
def s4_upstream(rel, buf, m):
    """True iff the S4 hit m in buf closes one of rel's own upstream cells (S4_UPSTREAM)."""
    for frx, crx in S4_UPSTREAM:
        if frx.fullmatch(rel):
            a = buf.rfind(b"(", 0, m.start())
            if a >= 0 and crx.fullmatch(buf, a, m.end() + 2): return True
    return False

def elf_dynamic(data, tags=(15, 29)):
    """(entries [(tag name, value)], interp or None) for an ELF of either class/endianness, or None if unparseable. tags: the
    string-valued dynamic tags to return (default DT_RPATH, DT_RUNPATH; 1 = DT_NEEDED)."""
    import struct
    try:
        if data[:4] != b"\x7fELF": return None
        is64, end = data[4] == 2, "<" if data[5] == 1 else ">"
        if is64:
            phoff, shoff = struct.unpack_from(end + "QQ", data, 0x20)
            phentsize, phnum, shentsize, shnum = struct.unpack_from(end + "HHHH", data, 0x36)
        else:
            phoff, shoff = struct.unpack_from(end + "II", data, 0x1C)
            phentsize, phnum, shentsize, shnum = struct.unpack_from(end + "HHHH", data, 0x2A)
        interp, rp = None, []
        for i in range(phnum):
            o = phoff + i * phentsize
            typ = struct.unpack_from(end + "I", data, o)[0]
            if typ == 3:   # PT_INTERP
                off, size = (struct.unpack_from(end + "QQQQ", data, o + 8)[0], struct.unpack_from(end + "Q", data, o + 32)[0]) if is64 \
                    else (struct.unpack_from(end + "I", data, o + 4)[0], struct.unpack_from(end + "I", data, o + 16)[0])
                interp = data[off:off + size].split(b"\0")[0].decode(errors="replace")
        secs = []
        for i in range(shnum):
            o = shoff + i * shentsize
            if is64: _, typ, _, _, off, size, link = struct.unpack_from(end + "IIQQQQI", data, o)
            else: _, typ, _, _, off, size, link = struct.unpack_from(end + "IIIIIII", data, o)
            secs.append((typ, off, size, link))
        for typ, off, size, link in secs:
            if typ != 6: continue   # SHT_DYNAMIC
            soff = secs[link][1]; ent = 16 if is64 else 8
            for k in range(size // ent):
                tag, val = struct.unpack_from(end + ("qQ" if is64 else "iI"), data, off + k * ent)
                if tag == 0: break
                if tag in tags:
                    v = data[soff + val:data.index(b"\0", soff + val)].decode(errors="replace")
                    rp.append(({1: "DT_NEEDED", 15: "DT_RPATH", 29: "DT_RUNPATH"}[tag], v))
        return rp, interp
    except (struct.error, IndexError, ValueError):
        return None

def server_checks(rel, data=None, target=None, ts=None, out=None):
    """-> [(level, check, why)] for one NAR entry: a regular file (data) or a symlink (target). ts: its TextScan.
    out: the store path the entry belongs to (S2's lx exception keys on its name)."""
    r = []
    if target is not None:
        if BUILDHOST_RE.search(target.encode(errors="surrogateescape")):
            r.append(("FAIL", "S3-buildhost", f"{rel}: symlink target {target} names a build host"))
        if HOSTNAME_RE.search(target.encode(errors="surrogateescape")):
            r.append(("FAIL", "S4-hostname", f"{rel}: symlink target {target} names a host"))
        return r
    if data[:4] == b"\x7fELF":
        dyn = elf_dynamic(data)
        if dyn:
            rp, interp = dyn
            for tag, v in rp:
                for e in v.split(":"):
                    if not (e.startswith(STORE) or e.startswith("$ORIGIN")):
                        r.append(("FAIL", "S1-runpath", f"{rel}: {tag} entry {e!r} is not under /nix/store or $ORIGIN"))
            if interp is not None and not interp_ok(out, rel, interp):
                r.append(("FAIL", "S2-interp", f"{rel}: PT_INTERP {interp} is not the store or the illumos ld.so.1"))
    # S3/S4 read the real text: an ELF's compressed sections decompressed, never the zlib bytes (wave6t, orchestrator 2026-11-03)
    ts = ts or text_scan(rel, data, DzBudget())
    if ts.s3:
        g, at = ts.s3
        r.append(("FAIL", "S3-buildhost", f"{rel}: contains {g.decode(errors='replace')!r} (@{at}{', decompressed' if at >= len(data) else ''})"))
    if ts.s4:
        g, ctx = ts.s4
        r.append(("FAIL", "S4-hostname", f"{rel}: names host {g.decode()!r}: ...{ctx.decode(errors='replace').replace(chr(10), ' ')}..."))
    return r


# ---- L: the build log (LOOPHOLES.md classes 1, 2, 3, 5: a store-only PATH that still reached the host) ----------------
# The log exists only where the out was built (nix log <drv>), so pre-submit-check.sh runs this on the host. Each rule
# is a line shape a real build printed (recipes1 LOOPHOLES.md + chef logs, 2026-11-03); the store-only wave6 jq
# fvf9shlz log matches none of them (negative control on real data).
# Classified by WHERE the path points (measured on dixi + chef logs, 2026-11-03):
#  OI-only dirs (/usr/gnu /opt /usr/gcc /usr/local /usr/sfw /usr/ccs): never on a solnix host, so a hit means the build
#    used the OI host's tool: FAIL (jq "checking whether /usr/gnu/bin/make sets $(MAKE)"; automake sh=/usr/gnu/bin/sh).
#  other system dirs (/usr/bin /usr/sbin /usr/xpg4 /bin /sbin): mostly configure's hard-coded runtime defaults (w3m's
#    /usr/bin/firefox and rsync's /usr/bin/fakeroot do not exist on dixi; openssh's /usr/sbin/groupadd): WARN, listed.
#  /bin/sh, /usr/bin/sh: the system shell (as B9): not reported.
#  cmake/meson "Found X: /usr/..." is their own system-prefix search past PATH (LOOPHOLES class 5): FAIL for any host
#    path, since those are tools the build then runs.
# Only a line whose result is a path (+ flags) counts: "checking for X... /bin/sh ./libtool --mode=..." is make output
# interleaved into configure's line (gdb), not a result.
OI_ONLY = re.compile(r"^/(usr/(gnu|gcc|local|sfw|ccs)|opt)(/|$)")
SYS_SHELL = ("/bin/sh", "/usr/bin/sh")
_CONF_RES = re.compile(r"^checking (.*?)\.\.\. (?:\(cached\) )?(/[^\s]+)((?:\s+-[\w-]+)*)\s*$")
_CONF_WHETHER = re.compile(r"^checking whether (/[^\s]+) ")
_CMAKE = re.compile(r"^-- (?:Found|Check for working|Looking for|Using) .*?(?<![\w./-])(/(?:usr|opt|bin|sbin)/[\w.+/-]+)")
_MESON = re.compile(r"^Program .* found: YES \((/(?:usr|opt|bin|sbin)/[^)\s]+)")

def _classify(path):
    if path.startswith(STORE) or path in SYS_SHELL: return None
    if OI_ONLY.match(path): return "FAIL"
    if re.match(r"^/(usr/(bin|sbin|xpg4|xpg6|ucb)|bin|sbin)(/|$)", path): return "WARN"
    return None

# L4: a host-state configure probe that pkgs/illumos/config.site pins must come out "(cached)" (the pinned answer). If it RAN, the
# build did not read config.site, and its answer came from the build host (wave6t: gcc15's libstdc++ configure ran "checking for
# working iconv": yes on chef, no on dixi, and libstdc++.so differed). The probe message of each pinned cache variable:
PINNED_PROBES = {
    "for working iconv": "am_cv_func_iconv_works",
    "for working fcntl.h": "gl_cv_header_working_fcntl_h",
    "for a traditional french locale": "gt_cv_locale_fr",
    "for a french Unicode locale": "gt_cv_locale_fr_utf8", "for a transitional chinese locale": "gt_cv_locale_zh_CN",
    "for a traditional japanese locale": "gt_cv_locale_ja", "for a turkish Unicode locale": "gt_cv_locale_tr_utf8",
    "ipv6 stack type": "cf_cv_ipv6type", "for remote shell": "tar_cv_path_RSH",
    # pinned in pkgs/illumos/config.site, which the seed gcc 14.3.0 recipes (x86's and seed-main's gcc-src.nix) never load (no CONFIG_SITE: they build outside
    # mk-src-pkg). Harmless: its autoconf 2.69 answers from <limits.h> (endian1: serial re-runs 28/28 "no"; the "yes" lines were
    # splices). A gcc14 log still shows the probe: WARN when spliced, or when its deriver is bootstrap-exempt (log <out> <log> <drv>).
    "whether byte ordering is bigendian": "ac_cv_c_bigendian",
    "endianness": "gnupg_cv_c_endian",
}
_PINNED = re.compile(r"^checking (" + "|".join(re.escape(k) for k in PINNED_PROBES) + r")\.\.\. (\(cached\) )?(\S.*)$")
# A message that more than one configure prints, where only one has the cache variable: the probe is pinnable only in a log
# from that configure. "ipv6 stack type" is lynx's CF_CHECK_IPV6 (cf_cv_ipv6type); CPython's configure prints the same words
# with no cache variable (it reads /etc/netconfig, the same 'solaris' on every illumos host), so config.site can't pin it there
# (a64r, python3 3.13.9: a false L4 FAIL). A log is from a cf_ (Thomas Dickey) configure when it asks "checking if you want to use".
# Measured: CPython 3.13.9's log has "checking for curses function ..." lines, so a curses pattern would not tell them apart.
PINNED_ONLY_IF = {"ipv6 stack type": re.compile(r"^checking if you want to use ", re.M)}   # Dickey's cf_ configures ask this; CPython's never does
# Parallel sub-configures (gcc, binutils: make -j over libiberty/zlib/...) write into one log, so a prompt and its answer can land on
# different lines (endian1, measured: gcc 15.3.0's and binutils 2.47's "bigendian... yes" are splices; their autoconf 2.69 answers
# "no" from <limits.h>, serial re-runs 28/28 no). For these probes: a line whose answer is another prompt, or that holds two
# prompts, is skipped; and once a log shows a spliced prompt of the probe, its other answers in that log cannot be attributed either
# (binutils 2.47: the prompt at line 518 dangles, line 919's "yes" is 400 lines later): WARN, still visible. Other pinned probes stay
# strict (gcc 15's iconv L4 FAIL on dixi was real). With config.site pinning it, the probe prints "(cached)" and none of this applies.
PINNED_SPLICE_TOLERANT = {"whether byte ordering is bigendian"}
_SPLICE_OK = ("yes", "no", "universal", "unknown")   # what AC_C_BIGENDIAN itself prints
def _spliced(m, line): return m.group(3) not in _SPLICE_OK or line.count("checking ") > 1

def _log_line(line):
    """-> [(level, check, why)] for one log line."""
    m = _PINNED.match(line)
    if m and not m.group(2):
        return [("FAIL", "L4-probe-ran", f"a host-state probe config.site pins ({PINNED_PROBES[m.group(1)]}) ran: answer '{m.group(3)}' came from the build host")]
    m = _CONF_RES.match(line) or _CONF_WHETHER.match(line)
    if m:
        path = m.group(2) if m.re is _CONF_RES else m.group(1)
        lv = _classify(path)
        if lv: return [(lv, "L1-configure", f"configure used {'an OI-host' if lv == 'FAIL' else 'a system'} path {path}")]
    m = _CMAKE.match(line) or _MESON.match(line)
    if m and not m.group(1).startswith(STORE) and m.group(1) not in SYS_SHELL:
        return [("FAIL", "L5-cmake" if m.re is _CMAKE else "L5-meson", f"found on the host past PATH: {m.group(1)}")]
    if re.match(r"^Configure: ignoring -D \w+=", line):
        # not a defect by itself: perl-5.42.2 (no-sys-dirs) prints it with a clean Config; B15 judges the recorded Config
        return [("WARN", "L2-configure-ignored", "perl Configure ignored a -D (use -U); B15 checks what Config recorded")]
    m = re.match(r"^Checking compatibility between (/\S+)", line)
    if m and _classify(m.group(1)) == "FAIL": return [("FAIL", "L2-configure-host", f"perl Configure probed {m.group(1)}")]
    if re.search(r"no POSIX shell found", line):
        return [("FAIL", "L3-missing", "a tool the store PATH lacks")]
    # a probe that did not find a tool on the store-only PATH is that PATH working: the host's tool was NOT used (a host
    # path would be an L1 hit). Counted, not failed (fleet3, dixa 2026-11-03: 11 of the 86 a64h logs, all non-fatal probes:
    # autobuild.m4 AB_INIT `hostname` x8, perl hints `mount`/`arch`, nano `groff -Thtml`, wget's empty $GPG_ERROR_CONFIG).
    if re.search(r": command not found$", line):
        return [("WARN", "L3-notfound", "a probe found no such tool on the store PATH (not used)")]
    return []

def _pinnable(msg, text):
    r = PINNED_ONLY_IF.get(msg)
    return r is None or bool(r.search(text))

# A bootstrap-exempt deriver (bootstrap_class: the drv gate's closed list + markers) builds on the host's tools by design (the seed,
# sv9gccseed: OI's /usr/gcc/13 compiles sparcv9's gcc 14), so its log names host tools and runs host probes: L1/L3/L4/L5 are WARN,
# with the class named; its proof is the host's --check SAME (pre-submit step 3). L2 (perl Configure) stays strict (sv9q3, 11-14).
LOG_BOOTSTRAP_WARN = ("L1-", "L3-", "L4-", "L5-")

# meson and cmake colour their output though it goes to a file ("found: ESC[1;32mYES ESC[0m (/usr/bin/x)"), and the codes sit between the
# words the rules match on, so a coloured line passed whatever it said.
_ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")

def check_log(text, cls=None):
    """cls: the deriver's bootstrap_class() reason, or None (strict)."""
    text = _ANSI.sub("", text)   # before any rule reads it
    r, seen, spliced, relaxed = [], {}, {}, {}
    for n, line in enumerate(text.splitlines(), 1):
        line = re.sub(r"^[\w.+-]+> ", "", line).rstrip()   # nix-build's "<name>> " prefix
        for lv, chk, why in _log_line(line):
            if chk == "L4-probe-ran":
                m = _PINNED.match(line)
                if m and not _pinnable(m.group(1), text): continue   # this configure has no cache variable for it
                if m and m.group(1) in PINNED_SPLICE_TOLERANT:
                    if _spliced(m, line): continue   # the "answer" is another prompt, config.status, a make command: spliced
                    if m.group(1) not in spliced:
                        spliced[m.group(1)] = any(_spliced(mm, l) for l in (re.sub(r"^[\w.+-]+> ", "", x).rstrip() for x in text.splitlines())
                                                  for mm in [_PINNED.match(l)] if mm and mm.group(1) == m.group(1) and not mm.group(2))
                    if spliced[m.group(1)]:
                        lv, chk, why = "WARN", "L4-spliced", why + " (this log splices the probe's output: not attributable)"
            if cls and lv == "FAIL" and chk.startswith(LOG_BOOTSTRAP_WARN):
                lv, why = "WARN", why + f" (bootstrap-exempt {cls.split(':')[0]})"; relaxed[chk] = relaxed.get(chk, 0) + 1
            k = (lv, chk); seen[k] = seen.get(k, 0) + 1
            if seen[k] <= 5: r.append((lv, chk, f"line {n}: {why}: {line.strip()[:160]}"))
    for (lv, chk), k in seen.items():
        if k > 5: r.append(("INFO", chk, f"... {k - 5} more {lv} lines"))
    if relaxed:
        r.append(("EXEMPT", "class", f"{cls}: {', '.join(f'{v} {k}' for k, v in sorted(relaxed.items()))} reported as WARN "
                                     "(a bootstrap build on the host's tools; its proof is the host's --check SAME)"))
    return r

def run_log(o, text, drv=None, out=print):
    """gate-checks.py log <out> <logfile|-> [<drv>]: <drv> must be a deriver of <out>; its bootstrap class (if any) relaxes check_log."""
    cls = None
    if drv is not None:
        try:
            if not (drv.startswith(STORE) and drv.endswith(".drv") and (drv in FAKE or os.path.exists(drv))): raise ValueError("not an existing .drv")
            d = read_drv(drv)
            if o not in {x["path"] for x in d["outputs"].values()}: raise ValueError(f"{o} is not one of its outputs")
            cls = bootstrap_class(d["env"].get("name", drv[44:-4]), d, drv_closure([drv]))
        except (OSError, ValueError) as e:
            return report(o, [("FAIL", "L0-deriver", f"{drv}: {e}")], out)
    return report(o, check_log(text, cls), out, f" (log: {len(text.splitlines())} lines{'; deriver bootstrap-exempt' if cls else ''})")

# ---- B15: configuration records that bake link/include dirs (LOOPHOLES class 2: perl Config_heavy.pl) -------------------
# A tool's recorded build config is what downstream builds read back (ExtUtils::MakeMaker uses perl's ldflags/libpth,
# pkg-config reads .pc, libtool .la, cmake *Config.cmake, python _sysconfigdata). A host dir there leaks into the next
# build on every host. nixpkgs perl (no-sys-dirs.patch) records store paths or /no-such-path (measured on floki).
PERL_LINK_VARS = ("libpth", "glibpth", "loclibpth", "locincpth", "xlibpth", "libspath", "ldflags", "lddlflags",
                  "ccflags", "cppflags", "ldflags_nolargefiles", "ccdlflags", "incpth")
HOST_DIR_TOKEN = re.compile(r"(?:^|[\s'\"=,:;])(?:-[LIR]|-Wl,-R)?(/(?:usr|opt|lib|bin|sbin)(?:/[\w.+-]+)*)(?=$|[\s'\":;,])")

def config_record_findings(rel, data):
    r = []
    if re.search(r"/Config(_heavy)?\.p[lm]$", rel) and b"perl" in data[:4096].lower() + data[-4096:].lower():
        for m in re.finditer(rb"^(\w+)='([^']*)'", data, re.M):
            var = m.group(1).decode()
            if var not in PERL_LINK_VARS: continue
            hosts = sorted({h for h in HOST_DIR_TOKEN.findall(m.group(2).decode(errors="replace")) if h not in ("/no-such-path",)})
            if hosts: r.append(("FAIL", "B15-config", f"{rel}: {var}='{m.group(2).decode(errors='replace')[:100]}' names host dirs {' '.join(hosts[:4])}"))
    elif rel.endswith((".pc", ".la")) or re.search(r"(Config|-config)\.cmake$|/_sysconfigdata[^/]*\.py$|/[\w.+-]+-config$", rel):
        txt = data.decode(errors="replace")
        for line in txt.splitlines():
            if line.lstrip().startswith("#"): continue
            for tok in re.findall(r"(?:-[LIR]|-Wl,-R|libdir=|includedir=|dependency_libs=')\s*'?(/(?:usr/(?:gnu|local|gcc|sfw|ccs)|opt)/[\w./+-]*)", line):
                r.append(("FAIL", "B15-config", f"{rel}: link/include dir {tok} in a config record: {line.strip()[:120]}")); break
            if len(r) >= 3: break
    return r

# ---- B5 / B11: the host's store copy is in Nix's canonical form ----------------------------------------------------------
def check_store(out, want_uid=None):
    """Nix canonicalises a registered path (canonicalisePathMetaData): mtime 1, owner root (or the daemon's user in a
    single-user store), no setuid/setgid/sticky/group- or world-writable bits, only dir/regular/symlink. A path that
    is not is not what Nix built, and its NAR would not show it (the NAR has no such fields: see the module docstring)."""
    r = []
    if not os.path.lexists(out): return [("FAIL", "B11-store", f"{out} is not in this store")]
    st0 = os.lstat(out); owner = st0.st_uid
    bad_owner = bad_mtime = 0
    for root, dirs, files in os.walk(out):
        for nm in [""] + dirs + files:
            p = os.path.join(root, nm) if nm else root
            if not nm and root != out: continue
            st = os.lstat(p); m = st.st_mode; rel = p[len(out) + 1:] or "."
            if not (stat.S_ISDIR(m) or stat.S_ISREG(m) or stat.S_ISLNK(m)):
                r.append(("FAIL", "B5-type", f"{rel}: {stat.filemode(m)} (device, FIFO, socket or door)")); continue
            if stat.S_ISLNK(m): continue
            if m & (stat.S_ISUID | stat.S_ISGID | stat.S_ISVTX):
                r.append(("FAIL", "B5-mode", f"{rel}: {stat.filemode(m)} (setuid/setgid/sticky)"))
            if m & 0o022:
                r.append(("FAIL", "B5-mode", f"{rel}: {stat.filemode(m)} (group/world-writable)"))
            if int(st.st_mtime) != 1: bad_mtime += 1; bad_mtime == 1 and r.append(("FAIL", "B11-mtime", f"{rel}: mtime {int(st.st_mtime)} (Nix normal form is 1)"))
            if st.st_uid != owner: bad_owner += 1; bad_owner == 1 and r.append(("FAIL", "B11-owner", f"{rel}: uid {st.st_uid} != the path's {owner}"))
    if want_uid is None: want_uid = 0 if os.lstat("/nix/store").st_uid == 0 else os.lstat("/nix/store").st_uid
    if owner != want_uid:
        r.append(("FAIL", "B11-owner", f"{out} is owned by uid {owner}, not {want_uid} (Nix canonicalises a registered path to the store's owner)"))
    if bad_mtime > 1: r.append(("INFO", "B11-mtime", f"{bad_mtime} entries in all"))
    if bad_owner > 1: r.append(("INFO", "B11-owner", f"{bad_owner} entries in all"))
    return r

# ---- B12: closure denylist ------------------------------------------------------------------------------------------------
def denylist():
    p = os.environ.get("GATE_DENYLIST") or os.path.join(os.path.dirname(os.path.abspath(__file__)), "not-for-cache.tsv")
    rules = []
    for line in open(p):
        if not line.strip() or line.startswith("#"): continue
        kind, pat, why = (line.rstrip("\n").split("\t") + ["", ""])[:3]
        rules.append((kind, re.compile(pat), why))
    return rules

# ---- build-time toolchain paths: where a gate proto or a compiler out may be named (B12, B20) ----------------------------
# The gate proto is gcc's sysroot: 440-660 MB of headers, crt objects and libraries that a build reads and nothing on a client
# runs. A file of an out that names one makes Nix record a runtime reference to it, so the whole proto ships to every client
# (the 2026-11 leaks: libudev-solnix/btintelfw/hcitest installed check.log, touchpad-driver's .touchpad-gate, aarch64
# cfitsio/heatshrink's cmake export). The gcc compiler out (gcc-<v>, not gcc-<v>-lib) is the same kind of path: it names its
# sysroot, so an out that names gcc-<v> ships the proto through it.
#
# TOOLCHAIN_FILES is the one reviewed list of where these paths may be named, measured on every served NAR (leak2,
# 2026-11-26: 10821 NARs, 892 entries naming a proto or a toolchain out; all but hcitest da411mm3's check.log are below).
# Key: (the naming out's exact store name, what it names). "proto" is any gate proto; anything else is an exact store name.
# Value: a regex the file's path in the out must fullmatch. Exact names, never patterns: a new compiler version (gcc-16.1.0,
# clang-wrapper-24.1.0) or a renamed wrapper FAILs until a reviewer adds its rows here. B20 reads it per file; B12 derives
# from it the outs that may reference a toolchain node directly.
_CC_LINKS = r"bin/(cc|c\+\+|cpp|gcc|g\+\+)"
_GCC_SYSROOT = (r"bin/[^/]+|libexec/gcc/[^/]+/[0-9.]+/[^/]+|lib/((amd64|sparcv9)/)?lib[a-z+_]+\.(a|so(\.[0-9]+)*)"
                r"|lib/gcc/[^/]+/[0-9.]+/(((32|amd64|sparcv9)/)?lib[a-z_]+\.a|include-fixed/.+|install-tools/mkheaders\.conf"
                r"|plugin/include/configargs\.h)")
_CLANG_WRAPPER = r"bin/clang(\+\+|-cpp)?"
TOOLCHAIN_FILES = {
    # gcc's driver, cc1, specs and target libraries name --with-sysroot (x86_64, aarch64 and sparcv9 builds alike)
    ("gcc-10.5.0", "proto"): _GCC_SYSROOT,   # the kernel's compiler (gcc10, kernel-nd)
    ("gcc-14.3.0", "proto"): _GCC_SYSROOT,
    ("gcc-15.3.0", "proto"): _GCC_SYSROOT,
    # the wrapper scripts exec clang --sysroot=<proto> --gcc-toolchain=<gcc-15.3.0>
    ("clang-wrapper-21.1.8", "proto"): _CLANG_WRAPPER, ("clang-wrapper-21.1.8", "gcc-15.3.0"): _CLANG_WRAPPER,
    ("clang-wrapper-23.1.4", "proto"): _CLANG_WRAPPER, ("clang-wrapper-23.1.4", "gcc-15.3.0"): _CLANG_WRAPPER,
    # the cc wrapper scripts exec $gcc/bin/<tool>
    ("gcc-wrapper-14.3.0", "gcc-14.3.0"): _CC_LINKS, ("gcc-wrapper-15.3.0", "gcc-15.3.0"): _CC_LINKS,
    ("cc-store-names", "gcc-14.3.0"): _CC_LINKS,
    # ghc calls the C compiler (settings) and records its C++ runtime (the system-cxx-std-lib package)
    ("ghc-9.10.3", "gcc-15.3.0"):
        r"lib/ghc-9\.10\.3/lib/package\.conf\.d/(package\.cache|system-cxx-std-lib-1\.0\.conf(\.copy)?)",
    ("ghc-9.10.3", "gcc-wrapper-15.3.0"): r"lib/ghc-9\.10\.3/lib/settings",
    # the developer profiles link the wrapper's tools
    ("solnix-dev", "gcc-wrapper-14.3.0"): _CC_LINKS, ("solnix-dev", "gcc-wrapper-15.3.0"): _CC_LINKS,
    ("solnix-dev-full", "gcc-wrapper-14.3.0"): _CC_LINKS, ("solnix-dev-full", "gcc-wrapper-15.3.0"): _CC_LINKS,
    ("solnix-a64-build-tools", "cc-store-names"): _CC_LINKS,
}
# Every name form a gate proto takes in the store: the x86 proto, the per-arch ones (illumos-aarch64-gate-proto,
# illumos-sparcv9-gate-proto, the sparcv9 link-editor's illumos-sparcv9-ld-proto), a future arch's, and the unpacked sources
# they are made from (-src, fetch-tarball.nix's -unpacked). A pattern, not a hash list: a rebuilt proto has a new hash.
GATE_PROTO_NAME = re.compile(r"^illumos-(?:[a-z0-9]+-)?(?:gate|ld)-proto(?:-src|-unpacked)?$")
# The toolchain nodes: a gate proto, and the outs that carry one (a compiler names its sysroot, a cc wrapper names the
# compiler). By pattern, so a NEW version is a node too and its referrers are judged. gcc-<v>-lib (the C++ runtime every
# program needs) and -debug are not nodes; ghc is not one either (it names gcc, and every Haskell library names ghc, as in
# NixOS), so it appears in TOOLCHAIN_FILES only as a referrer.
_NODE = (rb"illumos-(?:[a-z0-9]+-)?(?:gate|ld)-proto(?:-src|-unpacked)?"
         rb"|(?:gcc|gcc-wrapper|clang-wrapper)-[0-9]+(?:\.[0-9]+)*|cc-store-names")
TOOLCHAIN_NODE = re.compile(rb"^(?:" + _NODE + rb")$")
# A node named in a file: <32-char hash>-<node name>, ended by anything but a store-name character (so <proto>/usr/lib/libm.so
# is a hit and gcc-15.3.0-lib is not). Found by the name first (fast) and then the hash before it; the hash must be exactly
# 32 characters, as Nix's reference scan sees a store path.
_NODE_TEXT = re.compile(rb"-(" + _NODE + rb")(?![A-Za-z0-9+._?=-])")
_HASH32 = re.compile(rb"[0-9a-df-np-sv-z]{32}")
_HASH1 = re.compile(rb"[0-9a-df-np-sv-z]")

def toolchain_kind(name):
    """'proto' for a gate proto's store name, the name itself for any other toolchain node, else None."""
    if GATE_PROTO_NAME.match(name):
        return "proto"
    return name if TOOLCHAIN_NODE.match(name.encode()) else None

def toolchain_names(data):
    """[(hash, store name)] of every toolchain node named in data (bytes), in order, each (hash, name) once."""
    seen, r = set(), []
    for m in _NODE_TEXT.finditer(data):
        a = m.start()
        if a < 32 or not _HASH32.fullmatch(data, a - 32, a) or (a > 32 and _HASH1.match(data, a - 33)):
            continue
        k = (data[a - 32:a].decode(), m.group(1).decode())
        if k not in seen:
            seen.add(k)
            r.append(k)
    return r

def toolchain_ok(out_name, kind, rel):
    """True iff TOOLCHAIN_FILES lets the out named out_name name the toolchain node kind in its file rel."""
    rx = TOOLCHAIN_FILES.get((out_name, kind))
    return rx is not None and re.fullmatch(rx, rel) is not None

def toolchain_findings(out, rel, data=None, target=None):
    """B20/B21 for one NAR entry of out (a store path): a regular file (data) or a symlink (target).
    B20: a toolchain node named anywhere in the entry (ELF or text, any file name, documentation too), unless
    TOOLCHAIN_FILES allows it for this out and file.
    B21: a gate proto in a symlink target, or any toolchain node in an ELF's DT_NEEDED/DT_RPATH/DT_RUNPATH/PT_INTERP: never
    allowed, not even for a compiler (no served compiler has one).
    NB: these read the raw bytes, as Nix's reference scan does, and need <hash>-<name>. A bare hash is a reference too, which
    B12 judges from the out's references; B20 is what names the file."""
    own = out[len(STORE):len(STORE) + 32] if out.startswith(STORE) else ""
    name = out[len(STORE) + 33:] if out.startswith(STORE) else out
    r = []
    text = target.encode(errors="surrogateescape") if target is not None else data
    hits = [(h, n) for h, n in toolchain_names(text) if h != own]
    if target is not None:
        for h, n in hits:
            if toolchain_kind(n) == "proto":
                r.append(("FAIL", "B21-proto-link", f"{rel} -> {target}: a symlink into the build-time gate proto"))
            elif not toolchain_ok(name, n, rel):
                r.append(("FAIL", "B20-toolchain", f"{rel} -> {target}: a symlink to the build-time toolchain out {n}"
                          f" (not in TOOLCHAIN_FILES for {name})"))
        return r
    if not hits:
        return r
    if is_elf(data):
        dyn = elf_dynamic(data, tags=(1, 15, 29))
        for tag, v in (dyn[0] + ([("PT_INTERP", dyn[1])] if dyn[1] else [])) if dyn else []:
            for h, n in toolchain_names(v.encode(errors="surrogateescape")):
                if h != own:
                    r.append(("FAIL", "B21-proto-dynamic", f"{rel}: {tag} {v[:120]} names the build-time toolchain path {h[:8]}..-{n}"))
    for h, n in hits:
        kind = toolchain_kind(n)
        if not toolchain_ok(name, kind, rel):
            what = "gate proto" if kind == "proto" else "toolchain out"
            r.append(("FAIL", "B20-toolchain", f"{rel}{' (ELF)' if is_elf(data) else ''}: names the build-time {what}"
                      f" /nix/store/{h[:8]}..-{n} (a runtime reference: the whole {what} ships to every client;"
                      f" not in TOOLCHAIN_FILES for {name})"))
    return r

def proto_referrers(proto, closure, refs=None):
    """The closure members that reference <proto> directly (refs: path -> references, the selftest's; else the store's)."""
    if refs is not None: return {p for p in closure if p != proto and proto in refs.get(p, ())}
    q = subprocess.run(["nix-store", "-q", "--referrers", proto], capture_output=True, text=True)
    if q.returncode: return None
    return set(q.stdout.split()) & set(closure) - {proto}

def check_closure(out, closure=None, lane=None, refs=None):
    """closure: the runtime closure (nix-store -qR); lane: CA-lane paths that may appear even if a rule names them; refs: the
    selftest's reference graph (else the store's)."""
    if closure is None:
        q = subprocess.run(["nix-store", "-qR", out], capture_output=True, text=True)
        if q.returncode: return [("FAIL", "B12-closure", f"nix-store -qR failed: {q.stderr.strip()[:120]}")]
        closure = q.stdout.split()
    lane = ca_lane() if lane is None else lane
    r = []
    for kind, rx, why in denylist():
        for p in closure:
            name = p[44:] if p.startswith(STORE) else p
            hit = rx.search(p) if kind == "path" else rx.search(name)
            if hit and kind == "unfree" and os.environ.get("GATE_ALLOW_UNFREE") == "1":
                r.append(("INFO", "B12-closure", f"closure has {p}: {why} (allowed: GATE_ALLOW_UNFREE=1, the row says unfree)")); continue
            if hit and p in lane and kind != "path":
                continue   # a gate proto in the CA lane: judged by its referrers below
            if hit:
                r.append(("FAIL", "B12-closure", f"closure has {p}: {why}"))
    # A gate proto is in the CA lane because the compilers reference their sysroot, and a compiler out carries the proto with
    # it. So every closure member that directly references a toolchain node (a gate proto, a gcc/clang-wrapper compiler, a cc
    # wrapper) must be an out TOOLCHAIN_FILES lets name it. Any other referrer ships the whole proto to a client.
    for p in closure:
        tk = toolchain_kind(p[44:]) if p.startswith(STORE) else None
        if tk is None:
            continue
        rr = proto_referrers(p, closure, refs)
        if rr is None:
            r.append(("FAIL", "B12-closure", f"nix-store --referrers {p} failed"))
            continue
        bad = sorted(x[44:] for x in rr if (x[44:], tk) not in TOOLCHAIN_FILES)
        if bad:
            what = "the gate proto" if tk == "proto" else "the toolchain out"
            r.append(("FAIL", "B12-closure", f"closure has {what} {p} through {' '.join(bad[:3])}: only an out TOOLCHAIN_FILES "
                      f"names may reference it (a compiler, its wrappers)"))
    return r

def report(path, findings, out=print, extra=""):
    for lvl, chk, why in findings:
        out(f"{lvl} {chk} {path}: {why}")
    bad = any(f[0] == "FAIL" for f in findings)
    out(f"{'FAIL' if bad else 'PASS'} {path}{extra}")
    return 1 if bad else 0

def run_out(cmd, args, out=print):
    rc = 0
    if cmd == "nar":
        o = args[0]; src = args[1] if len(args) > 1 else None
        f, n = check_nar(o, src)
        return report(o, f, out, f" (nar: {n['files']} files, {n['links']} symlinks, {n['dirs']} dirs)")
    for o in args:
        f = check_store(o) if cmd == "store" else check_closure(o)
        rc |= report(o, f, out)
    return rc

def nar_bytes(tree):
    """tree: {'type':'dir','entries':{name: node}} | {'type':'reg','exec':bool,'data':bytes} | {'type':'link','target':str}"""
    b = io.BytesIO()
    def s(x):
        x = x.encode() if isinstance(x, str) else x
        b.write(len(x).to_bytes(8, "little")); b.write(x); b.write(b"\0" * ((8 - len(x) % 8) % 8))
    def node(t):
        s("("); s("type")
        if t["type"] == "reg":
            s("regular")
            if t.get("exec"): s("executable"); s("")
            s("contents"); s(t["data"])
        elif t["type"] == "link":
            s("symlink"); s("target"); s(t["target"])
        else:
            s("directory")
            for k in sorted(t["entries"]):
                s("entry"); s("("); s("name"); s(k); s("node"); node(t["entries"][k]); s(")")
        s(")")
    s("nix-archive-1"); node(tree)
    return b.getvalue()

# ---- selftest: every check must FAIL a crafted bad input and PASS a good one -------------------------------------------
def selftest_probe():
    """served_narinfo against a stubbed urlopen (no network): one 503, then 200 -> True (asked again); 404 -> False at once;
    503 every time -> None after `tries` asks. The stub counts the asks."""
    import urllib.request, urllib.error
    real, bad = urllib.request.urlopen, 0
    class R:
        status = 200
        def __enter__(self): return self
        def __exit__(self, *a): return False
    def stub(answers):
        n = []
        def f(req, timeout=None):
            n.append(1); c = answers[min(len(n), len(answers)) - 1]
            if c == 200: return R()
            raise urllib.error.HTTPError(req.full_url, c, "stub", {}, None)
        return f, n
    for label, answers, want, asks in (("one 503, then 200: asked again -> served", [503, 200], True, 2),
                                       ("404: not served, asked once", [404], False, 1),
                                       ("503 every time: unknown after 3 asks", [503], None, 3)):
        f, n = stub(answers); urllib.request.urlopen = f
        try: got = served_narinfo(STORE + "p" * 32 + "-probe-" + str(asks), {}, tries=3, wait=0)
        finally: urllib.request.urlopen = real
        ok = got is want and len(n) == asks; bad += not ok
        print(f"{'ok ' if ok else 'BAD'} drv  A0 probe {label}: {got} after {len(n)}")
    return bad
def aterm(outs, idrvs, srcs, builder, args, env, system="x86_64-solaris"):
    q = lambda x: '"' + x.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t") + '"'
    L = lambda xs: "[" + ",".join(xs) + "]"
    return ("Derive(" + L("(" + ",".join(q(x) for x in o) + ")" for o in outs) + "," +
            L("(" + q(d) + "," + L(q(o) for o in os_) + ")" for d, os_ in idrvs) + "," + L(q(x) for x in srcs) + "," +
            q(system) + "," + q(builder) + "," + L(q(a) for a in args) + "," +
            L("(" + q(k) + "," + q(v) + ")" for k, v in sorted(env.items())) + ")")

def fake_drv(tag, args=None, env=None, builder="/usr/bin/bash", srcs=(), idrvs=(), out=None, fod=None, name=None, system="x86_64-solaris"):
    h = (tag * 32)[:32].translate(str.maketrans("eotu", "abcd"))
    name = name or f"t-{tag}"
    dp = f"{STORE}{h}-{name}.drv"; op = out or f"{STORE}{h[::-1]}-{name}"
    e = {"name": name, "out": op, "builder": builder, "system": system}; e.update(env or {})
    o = [("out", op, "r:sha256" if fod is not None else "", fod or "")]
    FAKE[dp] = aterm(o, [(d, ["out"]) for d in idrvs], list(srcs), builder, args if args is not None else ["-c", "true"], e, system)
    return dp

def selftest():
    global _LANE
    _LANE = {STORE + "l" * 32 + "-ca-lane"}   # no network in the selftest; one CA-lane path for the leaf probe control
    T = STORE + "t" * 0 + "0" * 32 + "-tools"
    cu = STORE + "1" * 32 + "-coreutils"
    tools = fake_drv("tools", ["-c", 'export PATH="$coreutils/bin"; mkdir $out'], {"coreutils": cu}, srcs=[cu], out=T)
    FAKE_CA = {STORE + "2" * 32 + "-good.sh": True, STORE + "3" * 32 + "-smuggled": False}
    good_sh = STORE + "2" * 32 + "-good.sh"; FAKE[good_sh] = 'export PATH="$tools/bin:$W/w:$PATH"\nMAKE=$tools/bin/gmake\n'
    bad_sh = STORE + "4" * 32 + "-bad.sh"; FAKE[bad_sh] = '# PATH=/usr/bin in a comment is fine\nexport PATH=/opt/ooce/bin:$PATH\n'
    FAKE_CA[bad_sh] = True
    def D(tag, **kw):
        kw.setdefault("idrvs", [tools]); kw.setdefault("env", {}); kw["env"].setdefault("tools", T)
        return fake_drv(tag, **kw)
    sdz = D("sdz", name="gzip-1.13", env={"PATH": "/usr/bin", "btPath": ""})
    sdz_out = parse_drv(FAKE[sdz])["outputs"]["out"]["path"]
    GP = STORE + "c" * 32 + "-illumos-gate-proto"
    gpd = fake_drv("gpd", ["-c", "cp -r $tree $out"], {"PATH": "/usr/bin"}, name="illumos-gate-proto", out=GP, fod="1b" * 32)
    _LANE.add(GP)   # the real proto (601ihrx7) is exempt by its served CA-lane path; so is this one
    slc = D("slcin", name="libc", idrvs=[gpd], env={"PATH": "/usr/gnu/bin:/usr/bin:/usr/sbin", "gate": GP, "filesArg": "lib/libc.so.1"})
    slc_out = parse_drv(FAKE[slc])["outputs"]["out"]["path"]
    psz = D("psz", name="zlib-1.3.2", env={"PATH": T + "/bin", "btPath": T + "/bin"}); psz_out = parse_drv(FAKE[psz])["outputs"]["out"]["path"]
    def PS(tag, extra=None, path=PSLICE_PATH, more=(), deps=""):
        e = {k: "" for k in PSLICE_KEYS - {"name", "out", "builder", "system"}}
        e.update({"PATH": path, "gate": GP, "binsArg": "sbin/init sbin/sh", "depsArg": (slc_out + " " + deps).strip(),
                  "elfdump": "/usr/bin/elfdump", "elfedit": "/usr/bin/elfedit", "wantClosure": "1"}); e.update(extra or {})
        return fake_drv(tag, ["-c", "set -eu"], e, idrvs=[gpd, slc] + list(more), name="illumos-early")
    # the frozen aarch64 seed (a64seed, a64glibs): the measured shapes of cmake 7avb487w and illumos-gate-libs-home 8wdlmw06
    A = "aarch64-solaris"; GP64 = STORE + "g" * 32 + "-illumos-aarch64-gate-proto"; HP = "/usr/gnu/bin:/usr/bin:/usr/sbin"
    gp64 = fake_drv("gpa", ["-c", "cp -r $tree $out"], {"PATH": HP, "outputHashMode": "recursive", "outputHashAlgo": "sha256",
                    "outputHash": "1c" * 32}, name="illumos-aarch64-gate-proto", out=GP64, fod="1c" * 32, system=A)
    _LANE.add(GP64)   # the real one (4plaq66w) is a served CA-lane path
    slc64 = fake_drv("slca", ["-c", "true"], {"PATH": HP, "gate": GP64, "filesArg": "lib/libc.so.1"}, idrvs=[gp64], name="libc", system=A)
    po_ = lambda dp: parse_drv(FAKE[dp])["outputs"]["out"]["path"]
    def S64(tag, name, extra=None, system=A, idrvs=None, args=None):
        e = {k: "" for k in A64SEED_KEYS - {"name", "out", "builder", "system"}}
        e.update({"PATH": HP, "gate": GP64, "pname": name.rsplit("-", 1)[0], "stage0": "/usr/gcc/14", "SOURCE_DATE_EPOCH": "1"}); e.update(extra or {})
        return fake_drv(tag, args or ["-c", 'export PATH="${btPath:+$btPath:}/usr/gnu/bin:/usr/bin:/usr/sbin:/opt/ooce/bin:/opt/nixboot/bin"'], e,
                        idrvs=idrvs if idrvs is not None else [gp64, slc64], name=name, system=system)
    z64 = S64("zla", "zlib-1.3.2")
    zst = S64("zlb", "zlib-1.3.2", extra={"btPath": T + "/bin", "PATH": T + "/bin"}, idrvs=[gp64, slc64, tools], args=["-c", 'export PATH="$btPath"'])
    def GL(tag, extra=None, system=A, more=(), zlib=None, libc=None, name="illumos-gate-libs-home"):
        zd = zlib or z64; ld_ = libc or slc64
        e = {"gate": GP64, "libc": po_(ld_), "zlib": po_(zd), "roots": "libsec.so.1 libgen.so.1"}; e.update(extra or {})
        return fake_drv(tag, ["-c", "set -eu; export PATH=/usr/gnu/bin:/usr/bin\ncp $gate/lib/libsec.so.1 $out/lib/"], e,
                        idrvs=[gp64, ld_, zd] + list(more), name=name, system=system)
    # sparcv9's gcc 14 (sv9gccseed): the measured shape of 0a3imb4l (20 env keys, host PATH, stage0 /usr/gcc/13)
    SV9 = "sparcv9-solaris"
    def SV(tag, extra=None, system=SV9, name="gcc-14.3.0", drop=None, builder="/usr/bin/bash"):
        e = {k: "x" for k in SV9GCC_KEYS - {"name", "out", "builder", "system"}}
        e.update({"PATH": "/usr/gnu/bin:/usr/bin:/usr/sbin", "stage0": "/usr/gcc/13", "outputs": "out lib"}); e.update(extra or {})
        if drop: del e[drop]
        return fake_drv(tag, ["-c", "export PATH=/usr/gnu/bin:/usr/bin:/usr/sbin"], e, name=name, system=system, builder=builder)
    STOCK_GREP = "/usr/bin/grep -v -e '^PATH=' -e '^SUPATH=' -e '^# PATH=' -e '^# sample with ' etc/default/login > \"$TMPDIR/l\""
    cases = [  # (label, drv, expect PASS?, check id that must appear)
        ("good: store-only PATH, store MAKE, CA .sh", D("good", args=[good_sh], srcs=[good_sh], env={"PATH": T + "/bin"}), True, None),
        ("A1 env PATH=/usr/bin", D("a1env", env={"PATH": T + "/bin:/usr/bin"}), False, "A1-path"),
        ("A1 export PATH with /usr/gnu/bin in -c", D("a1arg", args=["-c", 'export PATH="${btPath:+$btPath:}/usr/gnu/bin:/usr/bin"']), False, "A1-path"),
        ("A1 export PATH=/opt/ooce in the builder .sh", D("a1sh", args=[bad_sh], srcs=[bad_sh]), False, "A1-path"),
        ("A1 PATH via an env var holding /usr/sbin", D("a1var", args=["-c", "export PATH=$tp:$tools/bin"], env={"tp": "/usr/sbin"}), False, "A1-path"),
        ("A1 PATH with a relative entry", D("a1rel", args=["-c", "PATH=bin:$tools/bin make"]), False, "A1-path"),
        ("A1 PATH with $HOME/.cargo/bin as the host's home", D("a1home", env={"PATH": "/home/gburd/.cargo/bin"}), False, "A1-path"),
        # illumos-stock-etc-var ay2x7b3x: a grep pattern ending in PATH= is not an assignment (its quote is not a value's)
        ("good: grep -e '^PATH=' -e '^SUPATH=' (stock's etc/default/login filter)", D("a1grep", args=["-c", STOCK_GREP]), True, None),
        ("A1 stock's grep line, then export PATH=/usr/bin", D("a1grep2", args=["-c", STOCK_GREP + "; export PATH=/usr/bin"]), False, "A1-path"),
        ("A1 PATH=/usr/bin inside a quoted sh -c", D("a1q", args=["-c", "sh -c 'PATH=/usr/bin:$PATH make'"]), False, "A1-path"),
        ("A1 grep '^PATH='/usr/bin (the word goes on after the quote)", D("a1q2", args=["-c", "grep '^PATH='/usr/bin f"]), False, "A1-path"),
        # nixpkgs' generic setup.sh and cc-wrapper.sh (the stdenv-solnix and solnix-cc drvs, nixpkgs1 2026-12-05)
        ("good: setup.sh PATH=$PATH${PATH:+:}$i/bin", D("a1nx1", args=["-c", "PATH=$PATH${PATH:+:}$i/bin"]), True, None),
        ("good: setup.sh PATH=\"${_PATH-}${_PATH:+${PATH:+:}}$PATH\"", D("a1nx2", args=["-c", 'PATH="${_PATH-}${_PATH:+${PATH:+:}}$PATH"']),
         True, None),
        ("good: cc-wrapper.sh PATH=\"@coreutils_bin@/bin:@gnugrep_bin@/bin\", env store paths",
         D("a1nx3", args=["-c", 'PATH="@coreutils_bin@/bin:@gnugrep_bin@/bin"'], env={"coreutils_bin": T, "gnugrep_bin": T}), True, None),
        ("A1 PATH=$PATH${PATH:+:/usr/bin} (the :+ word is checked)", D("a1nx4", args=["-c", "PATH=$PATH${PATH:+:/usr/bin}"]), False, "A1-path"),
        ("A1 nested ${a:+${b:+/usr/bin}}", D("a1nx5", args=["-c", 'PATH="${a:+${b:+/usr/bin}}$PATH"']), False, "A1-path"),
        ("A1 PATH=@tp@/bin, env tp=/usr", D("a1nx6", args=["-c", "PATH=@tp@/bin"], env={"tp": "/usr"}), False, "A1-path"),
        ("A1 PATH=@nope@/bin, no env nope (relative)", D("a1nx7", args=["-c", "PATH=@nope@/bin"]), False, "A1-path"),
        ("A1-tool MAKE=/usr/gnu/bin/make (jq 1.8.2 class)", D("a1mk", args=["-c", "./configure MAKE=/usr/gnu/bin/make"]), False, "A1-tool"),
        ("A1-tool env CONFIG_SHELL=/usr/bin/bash", D("a1cs", env={"CONFIG_SHELL": "/usr/bin/bash"}), False, "A1-tool"),
        ("A2 env LD_LIBRARY_PATH", D("a2ld", env={"LD_LIBRARY_PATH": "/usr/lib"}), False, "A2-env"),
        ("A2 env NIX_PATH", D("a2np", env={"NIX_PATH": "nixpkgs=/home/x/nixpkgs"}), False, "A2-env"),
        ("A2 env HOME=/home/gburd", D("a2home", env={"HOME": "/home/gburd"}), False, "A2-env"),
        ("A2 builder export LD_PRELOAD", D("a2pre", args=["-c", "export LD_PRELOAD=/usr/lib/libumem.so; make"]), False, "A2-env"),
        ("A2 builder LD_LIBRARY_PATH_64=/usr/lib/64", D("a2l64", args=["-c", "LD_LIBRARY_PATH_64=/usr/lib/64 ./t"]), False, "A2-env"),
        ("A2 builder TMPDIR=/export/home/x", D("a2tmp", args=["-c", "export TMPDIR=/export/home/x"]), False, "A2-env"),
        ("A3 builder outside the store", D("a3b", builder="/usr/local/bin/bash"), False, "A3-builder"),
        ("A3 inputSrc that is not CA (builtins.storePath)", D("a3sp", srcs=[STORE + "3" * 32 + "-smuggled"]), False, "A3-input"),
        ("A3 undeclared store path in args", D("a3und", args=["-c", "cp " + STORE + "5" * 32 + "-elsewhere/bin/x $out"]), False, "A3-undeclared"),
        ("A4 FOD with /usr/bin on PATH", D("a4p", fod="1b" * 32, env={"PATH": "/usr/bin"}), False, "A4-fod"),
        ("A4 CA output without a pinned hash", D("a4h", fod="", env={"outputHashMode": "recursive"}), False, "A4-fod"),
        ("A4 FOD with the all-zero placeholder hash", D("a4z", fod="0" * 64, env={"outputHash": "0" * 64}), False, "A4-fod"),
        ("good FOD: pinned hash, store fetch tools only", D("a4ok", fod="1a" * 32, env={"PATH": T + "/bin"}), True, None),
        ("closure: a bad INPUT fails the root", D("clo", idrvs=[tools, D("cloin", env={"PATH": "/usr/bin"})]), False, "A1-path"),
        ("exempt: seed zlib (btPath empty, stage0 /usr/gcc/14)", D("seedz", name="zlib-1.3.2", env={"PATH": "/usr/gnu/bin:/usr/bin", "btPath": "", "stage0": "/usr/gcc/14"}), True, "EXEMPT"),
        ("NOT exempt: seed marker on a name outside the list", D("seedq", name="jq-1.8.2", env={"PATH": "/usr/gnu/bin:/usr/bin", "btPath": ""}), False, "A1-path"),
        ("exempt: slice libc (gate + filesArg)", D("slc", name="libc", env={"PATH": "/usr/gnu/bin:/usr/bin", "gate": STORE + "c" * 32 + "-illumos-gate-proto", "filesArg": "lib/libc.so.1"}), True, "EXEMPT"),
        ("NOT exempt: libc without the slice marker", D("slc2", name="libc", env={"PATH": "/usr/gnu/bin:/usr/bin"}), False, "A1-path"),
        ("exempt: libc-extra (libcx: exactly gate + libc)", fake_drv("lcx", ["-c", "set -eu; export PATH=/usr/gnu/bin:/usr/bin; cp $gate/lib/x $out"], {"gate": STORE + "c" * 32 + "-illumos-gate-proto", "libc": STORE + "d" * 32 + "-libc"}, name="illumos-libc-extra"), True, "EXEMPT"),
        ("NOT exempt: libc-extra with one more env key", fake_drv("lcx2", ["-c", "set -eu; export PATH=/usr/gnu/bin:/usr/bin"], {"gate": STORE + "c" * 32 + "-illumos-gate-proto", "libc": STORE + "d" * 32 + "-libc", "tool": "/usr/bin/x"}, name="illumos-libc-extra"), False, "A1-path"),
        ("exempt: libc-extra with pname = its name (0871ebc3)", fake_drv("lcx3", ["-c", "set -eu; export PATH=/usr/gnu/bin:/usr/bin"], {"gate": STORE + "c" * 32 + "-illumos-gate-proto", "libc": STORE + "d" * 32 + "-libc", "pname": "illumos-libc-extra"}, name="illumos-libc-extra"), True, "EXEMPT"),
        ("NOT exempt: libc-extra with a pname other than its name", fake_drv("lcx4", ["-c", "set -eu; export PATH=/usr/gnu/bin:/usr/bin"], {"gate": STORE + "c" * 32 + "-illumos-gate-proto", "libc": STORE + "d" * 32 + "-libc", "pname": "other"}, name="illumos-libc-extra"), False, "A1-path"),
        ("exempt: seed farm linking only a seed out (seedenv)", D("farm", name="solnix-seed-build-tools", idrvs=[tools, sdz], env={"PATH": "/usr/bin", "paths": sdz_out}), True, "EXEMPT"),
        ("NOT exempt: seed farm linking a non-seed out", D("farm2", name="solnix-seed-build-tools", env={"PATH": "/usr/bin", "paths": T}), False, "A1-path"),
        ("NOT exempt: same name with store build tools", D("sysz", name="zlib-1.3.2", env={"PATH": "/usr/gnu/bin:/usr/bin", "btPath": T + "/bin", "stage0": "/usr/gcc/14"}), False, "A1-path"),
        ("exempt: hostfix-tools g08y7agf by exact out", D("hf", name="solnix-hostfix-tools", out="/nix/store/g08y7agf6jn204kj1gqm6nhjmc81m046-solnix-hostfix-tools", env={"PATH": "/usr/gnu/bin:/usr/bin:/usr/sbin"}), True, "EXEMPT"),
        ("NOT exempt: hostfix-tools with another hash", D("hf2", name="solnix-hostfix-tools", env={"PATH": "/usr/gnu/bin:/usr/bin:/usr/sbin"}), False, "A1-path"),
        # pslice (mk-proto-slice): the env of the real illumos-early drv (shfz5jh1), inputs = the gate proto's drv + a slice (libc)
        ("exempt: pslice illumos-early (real env keys, gate proto + slice inputs)", PS("ps1"), True, "EXEMPT"),
        ("NOT exempt: pslice with one extra env key (CC)", PS("ps2", extra={"CC": "gcc"}), False, "A1-path"),
        ("exempt: pslice with pname = its name (0871ebc3)", PS("ps6", extra={"pname": "illumos-early"}), True, "EXEMPT"),
        ("NOT exempt: pslice name with a store-tools PATH but a host /usr/bin entry", PS("ps3", path=T + "/bin:/usr/bin"), False, "A1-path"),
        ("NOT exempt: pslice with a non-gate, non-slice, non-depsArg input drv", PS("ps4", more=[D("psx", env={"PATH": T + "/bin"})]), False, "A1-path"),
        ("exempt: pslice with a depsArg input (zlib, judged as itself: store-only)", PS("ps5", more=[psz], deps=psz_out), True, "EXEMPT"),
        ("exempt: mk-illumos-component slice still under 'slice'", D("slc3", name="base-tools", env={"PATH": "/usr/gnu/bin:/usr/bin:/usr/sbin", "gate": GP, "filesArg": "usr/bin/ls"}), True, "EXEMPT"),
        # a64seed: the frozen aarch64 seed's cmake/ncurses/readline (x86's seed has them in no closure, so x86's seed row stays as it is)
        ("exempt: a64seed cmake (aarch64, its 22 keys, btPath empty, stage0 /usr/gcc/14)", S64("cma", "cmake-4.1.2"), True, "EXEMPT"),
        ("exempt: a64seed readline", S64("rla", "readline-8.2"), True, "EXEMPT"),
        ("NOT exempt: a64seed shape on x86_64-solaris", S64("cmb", "cmake-4.1.2", system="x86_64-solaris"), False, "A1-path"),
        ("NOT exempt: a64seed shape with btPath set (the store-only set's cmake)", S64("cmc", "cmake-4.1.2", extra={"btPath": T + "/bin"}, idrvs=[gp64, slc64, tools]), False, "A1-path"),
        ("NOT exempt: a64seed shape with one more env key (x86 seed's debug)", S64("cmd", "cmake-4.1.2", extra={"debug": "1"}), False, "A1-path"),
        ("NOT exempt: a64seed shape with stage0 /opt/gcc-14", S64("cmf", "ncurses-6.5", extra={"stage0": "/opt/gcc-14"}), False, "A1-path"),
        ("NOT exempt: a64seed shape on a name outside its rule (jq)", S64("jqa", "jq-1.8.2"), False, "A1-path"),
        ("NOT exempt: host-PATH aarch64 readline with no marker", fake_drv("cmg", ["-c", "true"], {"PATH": HP}, name="readline-8.2", system=A), False, "A1-path"),
        # a64glibs: the frozen aarch64 seed's mkGateLibs
        ("exempt: a64glibs gate-libs-home (8 keys; inputs gate proto, libc slice, seed zlib)", GL("gla"), True, "EXEMPT"),
        ("NOT exempt: a64glibs with one more env key (PATH)", GL("glb", extra={"PATH": HP}), False, "A1-path"),
        ("NOT exempt: a64glibs on x86_64-solaris", GL("glc", system="x86_64-solaris"), False, "A1-path"),
        ("NOT exempt: a64glibs whose zlib is not the seed's (store-only zlib, itself PASS)", GL("gld", zlib=zst), False, "A1-path"),
        ("NOT exempt: a64glibs with a fourth (aarch64, store-only) input drv", GL("glf", more=[zst]), False, "A1-path"),
        ("NOT exempt: a64glibs whose libc input is an x86 libc slice", GL("glh", libc=slc), False, "A1-path"),
        ("NOT exempt: a64glibs whose env zlib is not its zlib input", GL("gli", extra={"zlib": po_(zst)}), False, "A1-path"),
        ("NOT exempt: a64glibs shape under another gate-libs name (-ssh)", GL("glg", name="illumos-gate-libs-ssh"), False, "A1-path"),
        ("exempt: x86 gccseed gcc 14 (stage0 /usr/gcc/14, gccSrc, no btPath)", fake_drv("gsx", ["-c", "export PATH=/usr/gnu/bin:/usr/bin:/usr/sbin"], {"PATH": "/usr/gnu/bin:/usr/bin:/usr/sbin", "stage0": "/usr/gcc/14", "gccSrc": "x"}, name="gcc-14.3.0"), True, "EXEMPT"),
        ("NOT exempt: x86 gccseed shape on aarch64-solaris", fake_drv("gsa", ["-c", "export PATH=/usr/gnu/bin:/usr/bin:/usr/sbin"], {"PATH": "/usr/gnu/bin:/usr/bin:/usr/sbin", "stage0": "/usr/gcc/14", "gccSrc": "x"}, name="gcc-14.3.0", system="aarch64-solaris"), False, "A1-path"),
        # sv9gccseed: sparcv9's gcc 14 from OI's /usr/gcc/13 (the measured shape of 0a3imb4l)
        ("exempt: sv9gccseed gcc 14 (sparcv9, its 20 keys, stage0 /usr/gcc/13)", SV("sva"), True, "EXEMPT"),
        ("NOT exempt: sv9gccseed shape on x86_64-solaris", SV("svb", system="x86_64-solaris"), False, "A1-path"),
        ("NOT exempt: sv9gccseed shape with stage0 /usr/gcc/14", SV("svc", extra={"stage0": "/usr/gcc/14"}), False, "A1-path"),
        ("NOT exempt: sv9gccseed shape with stage0 /usr/gcc/12", SV("svd", extra={"stage0": "/usr/gcc/12"}), False, "A1-path"),
        ("NOT exempt: sv9gccseed shape with one more env key (btPath)", SV("svf", extra={"btPath": ""}), False, "A1-path"),
        ("NOT exempt: sv9gccseed shape with one more env key (LDFLAGS)", SV("svg", extra={"LDFLAGS": "-L/x"}), False, "A1-path"),
        ("NOT exempt: sv9gccseed shape with one key missing (tsErrnoPatch)", SV("svh", drop="tsErrnoPatch"), False, "A1-path"),
        ("NOT exempt: sv9gccseed shape under another name (gcc-15.3.0)", SV("svi", name="gcc-15.3.0"), False, "A1-path"),
        ("NOT exempt: sv9gccseed shape with a store builder", SV("svj", builder=STORE + "5" * 32 + "-bash"), False, "A1-path"),
        # sv9seed: sparcv9's gawk seed (btPath "", host PATH)
        ("exempt: sv9seed gawk (sparcv9, btPath empty)", fake_drv("sws", ["-c", "export PATH=/usr/gnu/bin:/usr/bin"], {"PATH": "/usr/gnu/bin:/usr/bin", "btPath": "", "system": SV9}, name="gawk-5.4.1", system=SV9), True, "EXEMPT"),
        ("NOT exempt: sv9seed shape on x86_64-solaris", fake_drv("swx", ["-c", "export PATH=/usr/gnu/bin:/usr/bin"], {"PATH": "/usr/gnu/bin:/usr/bin", "btPath": "", "system": "x86_64-solaris"}, name="gawk-5.4.1"), False, "A1-path"),
        ("NOT exempt: sv9seed shape with btPath set (a store-only gawk)", fake_drv("swb", ["-c", "export PATH=/usr/gnu/bin:/usr/bin"], {"PATH": "/usr/gnu/bin:/usr/bin", "btPath": T + "/bin", "system": SV9}, name="gawk-5.4.1", system=SV9), False, "A1-path"),
        ("NOT exempt: sv9seed shape on a name outside its rule (jq)", fake_drv("swj", ["-c", "export PATH=/usr/gnu/bin:/usr/bin"], {"PATH": "/usr/gnu/bin:/usr/bin", "btPath": "", "system": SV9}, name="jq-1.8.2", system=SV9), False, "A1-path"),
        ("NOT exempt: x86 gccseed shape on sparcv9 (stage0 /usr/gcc/13, x86 keys)", fake_drv("svk", ["-c", "export PATH=/usr/gnu/bin:/usr/bin"], {"stage0": "/usr/gcc/13", "gccSrc": "x"}, name="gcc-14.3.0", system=SV9), False, "A1-path"),
    ]
    ca = lambda p: FAKE_CA.get(p, True)
    bad = selftest_out() + selftest_log() + selftest_b19() + selftest_b16()
    # leaf mode: a host-PATH input whose out IS served is not judged (counted as debt); one whose out is NOT served is
    hostin = fake_drv("hostin", ["-c", "true"], {"PATH": "/usr/bin"})
    hostout = parse_drv(FAKE[hostin])["outputs"]["out"]["path"]
    leafroot = fake_drv("leafr", ["-c", 'export PATH="$tools/bin"'], {"tools": T}, idrvs=[tools, hostin])
    for label, srv, want_pass in (("leaf: host-PATH input already served -> not judged", {hostout: True}, True),
                                  ("leaf: host-PATH input NOT served -> judged, FAIL", {hostout: False}, False)):
        lines = []
        rc = run_drv([leafroot], out=lines.append, ca_ok=ca, mode="leaf", served=lambda p, srv=srv: srv.get(p, True))
        ok = (rc == 0) == want_pass and any(l.startswith("INFO A0") and ("1 served drvs" in l) == want_pass for l in lines)
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} drv  {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
    lines = []; rc = run_drv([leafroot], out=lines.append, ca_ok=ca, mode="closure", served=lambda p: True)
    ok = rc != 0; bad += not ok
    print(f"{'ok ' if ok else 'BAD'} drv  closure mode judges the served host-PATH input too: {'PASS' if rc == 0 else 'FAIL'}")
    # A3 by path: a source imported without its CA field still proves itself (nvi's bitstring.h, its real narHash); a flipped
    # hash byte, another name, or a base64 that is not 32 bytes does not
    sp_cases = [("sha256-eqzHG8o/3ymVO5mawCGZvk8wZBY8PyjTHsk2bnlg+Q4=", "bitstring.h", True),
                ("sha256:03prc1wnwdn93v9jhgrw2rj30kxyk4hw16lr7fajkprzr8dwgb3s", "bitstring.h", True),
                ("sha256-fqzHG8o/3ymVO5mawCGZvk8wZBY8PyjTHsk2bnlg+Q4=", "bitstring.h", False),
                ("sha256-eqzHG8o/3ymVO5mawCGZvk8wZBY8PyjTHsk2bnlg+Q4=", "util.h", False),
                ("sha256-AAAA", "bitstring.h", False)]
    for nh, nm, want in sp_cases:
        ok = (source_path(nh, nm) == "/nix/store/r9m0bfxm4yf8hjg49wl3w1nqx4mi61h1-bitstring.h") == want; bad += not ok
        print(f"{'ok ' if ok else 'BAD'} drv  A3 source path from narHash {nh[:14]}.. {nm}: {'matches' if want else 'does not match'}")
    # leaf mode refuses to judge when the probe cannot see a served path, or any input's state is unknown
    for label, srv in (("leaf: probe blind (CA-lane path not seen served) -> hard FAIL", lambda p: False),
                       ("leaf: an input's served state unknown -> hard FAIL", lambda p: True if p in _LANE else None)):   # a CA-lane path is served
        lines = []; rc = run_drv([leafroot], out=lines.append, ca_ok=ca, mode="leaf", served=srv)
        ok = rc != 0 and any(l.startswith("FAIL A0") for l in lines); bad += not ok
        print(f"{'ok ' if ok else 'BAD'} drv  {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
    bad += selftest_probe()
    # build_inputs (eval-anchored deps rule): a non-FOD input's out counts, a FOD's and an unpack-channel-of-FOD's don't,
    # an input of an input counts too
    fod = fake_drv("bifod", fod="0" * 64); unp = fake_drv("biunp", builder="builtin:unpack-channel", idrvs=[fod])
    deep = fake_drv("bideep"); mid = fake_drv("bimid", idrvs=[deep, fod])
    bir = fake_drv("biroot", idrvs=[mid, unp, tools])
    po = lambda d: parse_drv(FAKE[d])["outputs"]["out"]["path"]
    none = lambda p: False   # nothing served: every non-FOD input is built, so its inputs count too (and no network here)
    got = build_inputs(bir, served=none); want = sorted({po(mid), po(deep), T})
    ok = got == want; bad += not ok
    print(f"{'ok ' if ok else 'BAD'} drv  build_inputs: non-FOD inputs at any depth, FOD + unpack-channel excluded" + ("" if ok else f": {got} != {want}"))
    # a served input is substituted, so its build inputs are not needed (python3 served -> sqlite -> its build-only test tcl, never
    # rowed: a64w); an unserved one is built, so its inputs are; an unknown served state walks in (fails closed)
    bitcl = fake_drv("bitcl"); bisq = fake_drv("bisq", idrvs=[bitcl]); bipy = fake_drv("bipy", idrvs=[bisq])
    bix = fake_drv("bix"); biu = fake_drv("biu", idrvs=[bix]); bir3 = fake_drv("biroot3", idrvs=[bipy, biu])
    for label, srv, want in (("a served input's inputs are not listed", {po(bipy): True}, {po(bipy), po(biu), po(bix)}),
                             ("an unserved input's inputs are listed", {}, {po(bipy), po(bisq), po(bitcl), po(biu), po(bix)}),
                             ("an input whose served state is unknown is walked into", {po(bipy): None}, {po(bipy), po(bisq), po(bitcl), po(biu), po(bix)})):
        got = build_inputs(bir3, served=lambda p, srv=srv: srv.get(p, False)); ok = got == sorted(want); bad += not ok
        print(f"{'ok ' if ok else 'BAD'} drv  build_inputs: {label}" + ("" if ok else f": {got} != {sorted(want)}"))
    unp2 = fake_drv("biunp2", builder="builtin:unpack-channel", idrvs=[deep]); got = build_inputs(fake_drv("biroot2", idrvs=[unp2]), served=none)
    ok = po(unp2) in got and po(deep) in got; bad += not ok
    print(f"{'ok ' if ok else 'BAD'} drv  build_inputs: unpack-channel of a NON-fixed input counts (and its input)" + ("" if ok else f": {got}"))
    # zlib 63big3dz: path-info narHash (SRI) and its narinfo NarHash name the same stamp
    k1 = stamp_key("sha256-aQCIZKWVcv6X8XFLJrazY5D6jm/QH5YUZd/iN3EJvB8=")
    ok = k1 == stamp_key("sha256:" + k1) and len(k1) == 52
    bad += not ok; print(f"{'ok ' if ok else 'BAD'} stamp key: SRI and nix32 forms agree ({k1[:12]}...)")
    for label, dp, want_pass, must in cases:
        lines = []
        rc = run_drv([dp], out=lines.append, ca_ok=ca)
        got_pass = rc == 0
        hit = must is None or any(l.startswith(must) or f" {must} " in l for l in lines)
        ok = got_pass == want_pass and hit
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} drv  {label}: {'PASS' if got_pass else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
    # log + deriver (sv9q3): a bootstrap-exempt deriver's host-tool/host-probe lines are WARN with the class named; the same log
    # FAILs for any other deriver and in the 2-arg form; L2 stays strict; the deriver must be the out's
    GL14 = ("gcc-14.3.0> checking for gcc... /usr/gcc/13/bin/gcc\nchecking for a BSD-compatible install... /usr/gnu/bin/install -c\n"
            "checking whether byte ordering is bigendian... yes\nchecking for working iconv... yes\n"
            "-- Found PkgConfig: /usr/bin/pkg-config (found version \"0.29.2\")")   # L1 x2, L4 x2, L5 (real lines: c33zj0d4's log, fortune-mod)
    L2L = "Checking compatibility between /usr/gnu/bin/echo and builtin echo (if any)..."
    svx = SV("svlog"); svb = SV("svlb", extra={"btPath": T + "/bin"}); x86 = D("x86log", env={"PATH": T + "/bin"})
    sdzl = D("sdzl", name="coreutils-9.7", env={"PATH": "/usr/bin", "btPath": "", "system": SV9}, system=SV9)   # a sparcv9 seed tool
    for label, drv, o, text, want_pass, musts in (
            ("exempt sv9gccseed gcc 14: L1 + L4 + L5 are WARN, class named", svx, po(svx), GL14, True,
             ["WARN L1-configure", "WARN L4-probe-ran", "WARN L5-cmake", "EXEMPT class", "sv9gccseed:", "2 L1-configure, 2 L4-probe-ran, 1 L5-cmake"]),
            ("exempt seed coreutils (sparcv9 seed tool): L1 WARN, class seed", sdzl, po(sdzl), GL14.split("\n")[1], True, ["WARN L1-configure", "EXEMPT class", " seed:"]),
            ("NEG the same log, plain gcc-14.3.0 on sparcv9 (btPath set): L1 + L4 FAIL", svb, po(svb), GL14, False, ["FAIL L1-configure", "FAIL L4-probe-ran", "!WARN L1-", "!EXEMPT"]),
            ("NEG the same log, an x86 store-only drv: L1 + L4 FAIL", x86, po(x86), GL14, False, ["FAIL L1-configure", "FAIL L4-probe-ran", "!WARN L1-", "!EXEMPT"]),
            ("NEG the same log, 2-arg form (no deriver): L1 + L4 FAIL", None, po(svx), GL14, False, ["FAIL L1-configure", "FAIL L4-probe-ran", "!WARN L1-", "!EXEMPT"]),
            ("NEG exempt sv9gccseed, L2 perl Configure host probe: still FAIL", svx, po(svx), GL14 + "\n" + L2L, False, ["FAIL L2-configure-host", "WARN L1-configure", "EXEMPT class"]),
            ("NEG exempt drv that is not the out's deriver: L0 FAIL", svx, po(x86), GL14, False, ["FAIL L0-deriver", "!WARN L1-"]),
            ("NEG a deriver path that does not exist: L0 FAIL", STORE + "9" * 32 + "-gcc-14.3.0.drv", po(svx), GL14, False, ["FAIL L0-deriver"])):
        lines = []; rc = run_log(o, text, drv, out=lines.append)
        ok = (rc == 0) == want_pass and all(not any(m[1:] in l for l in lines) if m[0] == "!" else any(m in l for l in lines) for m in musts)   # "!x": x absent
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} log+drv  {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
    return bad


def mkelf(stale, live, be=False, tag=29):
    """A minimal 64-bit ELF (LE x86-64, or BE sparcv9 with be=True): a .dynstr holding <stale><live> and a .dynamic whose entry
    tag (DT_RUNPATH; 15 DT_RPATH, 1 DT_NEEDED) points at <live>."""
    import struct
    e = ">" if be else "<"
    dynstr = b"\0" + stale + live
    dynamic = struct.pack(e + "qQ", tag, 1 + len(stale)) + struct.pack(e + "qQ", 0, 0)
    body = dynstr + b"\0" * ((8 - len(dynstr) % 8) % 8)
    stroff, dynoff = 64, 64 + len(body)
    shoff = dynoff + len(dynamic)
    hdr = b"\x7fELF" + bytes([2, 2 if be else 1, 1]) + b"\0" * 9 + struct.pack(e + "HHIQQQIHHHHHH", 3, 43 if be else 62, 1, 0, 0, shoff, 0, 64, 0, 0, 64, 3, 0)
    sh = lambda typ, off, size, link: struct.pack(e + "IIQQQQIIQQ", 0, typ, 0, 0, off, size, link, 0, 1, 0)
    return hdr + body + dynamic + sh(0, 0, 0, 0) + sh(3, stroff, len(dynstr), 0) + sh(6, dynoff, len(dynamic), 1)

def mkelf_interp(interp):
    """A minimal 64-bit LE ELF with one PT_INTERP program header and no sections."""
    import struct
    body = interp + b"\0"
    phoff = 64; off = phoff + 56
    hdr = b"\x7fELF" + bytes([2, 1, 1]) + b"\0" * 9 + struct.pack("<HHIQQQIHHHHHH", 2, 62, 1, 0, phoff, 0, 0, 64, 56, 1, 64, 0, 0)
    ph = struct.pack("<IIQQQQQQ", 3, 4, off, 0, 0, len(body), len(body), 1)
    return hdr + ph + body

def selftest_log():
    bad = 0
    good = "\n".join(["jq> checking for gcc... /var/tmp/srcpkg-d259544faa76e83d/cc64",
                      "checking for a BSD-compatible install... /nix/store/1dh4mvfqri4jqmgjk6vgi79d1gq2cbqp-coreutils-9.12/bin/install -c",
                      "checking for ld used by cc64... /nix/store/a5rnsv8dyxqmy11jy9p0v5nc0l65azvp-ld/usr/bin/ld",
                      "-- Found Perl: /nix/store/d6fjxi7wnf8blph569v7kzpl5q410z3k-perl-5.42.0/bin/perl (found version \"5.42.0\")"])
    cases = [("store-only wave6 jq log (real lines)", good, True, None),
             ("L1 jq 1.8.2 MAKE=/usr/gnu/bin/make (real line)", "checking whether /usr/gnu/bin/make sets $(MAKE)... yes", False, "L1-configure"),
             ("L1 configure found /usr/gnu/bin/install (real line)", "checking for a BSD-compatible install... /usr/gnu/bin/install -c", False, "L1-configure"),
             ("L2 perl Configure ignoring -D: WARN only (perl-5.42.2 prints it with a clean Config)", "perl> Configure: ignoring -D loclibpth=", True, "L2-configure-ignored"),
             ("L1 not hit: make output interleaved (gdb, real line)", "checking for localeconv... /bin/sh ./libtool  --tag=CC   --mode=link /var/tmp/srcpkg-059b7c750b714417/cc64 -W", True, None),
             ("L1 not hit: the system shell (autoconf, real line)", "checking for a shell whose -n mode is known to work... /bin/sh", True, None),
             ("L1 WARN: a configure runtime default (w3m, real line)", "checking which external browser is used by default... /usr/bin/firefox", True, "L1-configure"),
             ("L1 FAIL: automake sh=/usr/gnu/bin/sh (chef, real line)", "checking for sh... /usr/gnu/bin/sh", False, "L1-configure"),
             ("L2 perl probing /usr/gnu/bin/echo (real line)", "Checking compatibility between /usr/gnu/bin/echo and builtin echo (if any)...", False, "L2-configure-host"),
             ("L3 automake: no POSIX shell (real message)", "configure: error: no POSIX shell found that is good enough to be used in our testsuite", False, "L3-missing"),
             ("L3 WARN: autobuild AB_INIT hostname probe (libtool, real line)", "./configure: line 4348: hostname: command not found", True, "L3-notfound"),
             ("L3 WARN: perl hints mount probe (perl-5.42.2, real line)", "./hints/solaris_2.sh: line 141: mount: command not found", True, "L3-notfound"),
             ("L3 WARN: nano groff html probe (real line)", "checking for HTML support in groff... ./configure: line 53508: groff: command not found", True, "L3-notfound"),
             ("L5 cmake Found PkgConfig: /usr/bin/pkg-config (fortune-mod, real line)", '-- Found PkgConfig: /usr/bin/pkg-config (found version "0.29.2")', False, "L5-cmake"),
             ("L5 meson host program", "Program python3 found: YES (/usr/bin/python3)", False, "L5-meson"),
             ("L5 meson host program, coloured (glib 2.88.1's codes)", "Program \x1b[1mpython3\x1b[0m found: \x1b[1;32mYES\x1b[0m (/usr/bin/python3)", False, "L5-meson"),
             ("L5 not hit: a store program, coloured", "Program \x1b[1mbash\x1b[0m found: \x1b[1;32mYES\x1b[0m (/nix/store/dwxn6cwv6kh4v0lsd3yvs98gpnvmdkrr-bash-5.2.37/bin/bash)", True, None),
             ("L5 cmake host program, coloured", '-- \x1b[32mFound PkgConfig: /usr/bin/pkg-config\x1b[0m', False, "L5-cmake"),
             ("L4 a pinned probe that ran, coloured", "\x1b[1mchecking for working iconv... \x1b[0myes", False, "L4-probe-ran"),
             ("L4 a pinned probe that RAN (gcc15 libstdc++ on dixi, real line)", "checking for working iconv... no", False, "L4-probe-ran"),
             ("L4 a pinned probe that ran and said yes is still host state (chef, real line)", "checking for working iconv... yes", False, "L4-probe-ran"),
             ("L4 not hit: the pinned answer from config.site", "checking for working iconv... (cached) yes", True, None),
             ("L4 not hit: CPython's 'ipv6 stack type' (no cache variable; python3 3.13.9, real line)", "checking ipv6 stack type... solaris", True, None),
             ("L4 FAIL: lynx's 'ipv6 stack type' that ran (a cf_ configure)", "checking if you want to use the bundled libraries... no\nchecking ipv6 stack type... solaris", False, "L4-probe-ran"),
             ("L4 not hit: an unpinned iconv probe", "checking for iconv... yes", True, None),
             ("L4 AC_C_BIGENDIAN that ran (gcc 15.3.0 libiberty on chef, real line)", "checking whether byte ordering is bigendian... yes", False, "L4-probe-ran"),
             ("L4 AC_C_BIGENDIAN that ran and said no is host state too", "checking whether byte ordering is bigendian... no", False, "L4-probe-ran"),
             ("L4 not hit: AC_C_BIGENDIAN from config.site", "checking whether byte ordering is bigendian... (cached) no", True, None),
             ("L4 spliced: gcc 15.3.0's parallel libiberty configures (real lines 487-488, chef W1g): WARN, not FAIL",
              "checking whether byte ordering is bigendian... checking whether /nix/store/dhk16dca5vl301h1i7dr4jlfvr3bh60r-gcc-wrapper-14.3.0/bin/gcc supports -Wold-style-definition... inline\n"
              "checking whether byte ordering is bigendian... yes", True, "L4-spliced"),
             ("L4 spliced: the answer is another prompt (binutils 2.47, real line)", "checking whether byte ordering is bigendian... checking whether gcc supports -Wall... yes", True, None),
             ("L4 spliced: the answer is config.status output (gcc 15.3.0 line 899, real)", "checking whether byte ordering is bigendian... config.status: creating Makefile", True, None),
             ("L4 spliced log: binutils 2.47's dangling prompt (line 518) then its bare yes (line 919), real lines",
              "checking whether byte ordering is bigendian... checking whether gcc supports -Wall... yes\nchecking for _doprnt... Setting warning flags = -W -Wall\n"
              "checking whether byte ordering is bigendian... yes", True, "L4-spliced"),
             ("L4 gnupg 2.4.8 GNUPG_CHECK_ENDIAN that ran (W2 chef, real line 230)", "checking endianness... big", False, "L4-probe-ran"),
             ("L4 not hit: GNUPG_CHECK_ENDIAN from config.site (endian1, real line)", "checking endianness... (cached) little", True, None),
             ("L4 not hit: another configure's float-endianness line", "checking float word endianness... little", True, None),
             ("L4 iconv stays strict in an interleaved log", "checking whether byte ordering is bigendian... checking for x... yes\nchecking for working iconv... no", False, "L4-probe-ran")]
    for label, text, want_pass, must in cases:
        lines = []; rc = report("log", check_log(text), lines.append)
        ok = (rc == 0) == want_pass and (must is None or any(f" {must} " in l for l in lines))
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} log  {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
    # the per-check cap must never drop a FAIL (infra 20261103-content-gate-b6-b7-b13 s2 repro): 21 stale-.dynstr ELFs (INFO)
    # then one MAKE=/usr/gnu/bin/make text file (FAIL) -> FAIL
    stale = mkelf(b"/usr/gcc/10/lib/amd64\0", b"/nix/store/x/lib\0")
    e = {f"a{i:02d}.so": {"type": "reg", "exec": False, "data": stale} for i in range(21)}
    e["z.mk"] = {"type": "reg", "exec": False, "data": b"MAKE=/usr/gnu/bin/make\n"}
    import tempfile; cf = os.path.join(tempfile.mkdtemp(), "cap.nar")
    open(cf, "wb").write(nar_bytes({"type": "dir", "entries": {"lib": {"type": "dir", "entries": e}}}))
    lines = []; rc = run_out("nar", [STORE + "6" * 32 + "-cap", cf], out=lines.append)
    ok = rc != 0 and any(l.startswith("FAIL B13") for l in lines); bad += not ok
    print(f"{'ok ' if ok else 'BAD'} nar  cap: a FAIL after 20 INFO lines of the same check still FAILs: {'FAIL' if rc else 'PASS'}")
    return bad

def selftest_b19():
    """B19: every row of the shipped list matches its example and not its own answer; the real cosmic-settings string is
    found in an ELF (WARN, the out PASSes) and in a .ftl, INFO in share/doc, and not at all once rewritten to the solnix
    text; B19_LEVEL=FAIL fails the out (the switch works); an unreadable list is reported, never silently clean."""
    global B19_LEVEL
    import tempfile
    bad = 0
    rows, rx = linux_hints()
    if rows is None:
        print(f"BAD nar  B19 the shipped list: {rx}"); return 1
    for i, sol, ex in ((r[0], r[2], r[3]) for r in rows):
        one = re.compile(rows[[r[0] for r in rows].index(i)][1].encode())
        ok = bool(one.search(ex.encode())) and not one.search(sol.encode()); bad += not ok
        print(f"{'ok ' if ok else 'BAD'} nar  B19 row {i}: matches its example, not its answer")
    O = STORE + "6" * 32 + "-cosmic-settings-1.11.0"
    R = lambda data: {"type": "reg", "exec": False, "data": data}
    Dd = lambda **e: {"type": "dir", "entries": e}
    MSG = b"    .no-backend = Backend not found. Install system76-power or power-profiles-daemon.\n"   # cosmic_settings.ftl:695
    FIX = b"    .no-backend = Power profiles are not available on solnix yet.\n"
    elf = lambda m: b"\x7fELF\x02\x01\x01\0power-mode = Power mode\n" + m + b"\0usage\0"
    cases = [("B19 the power-backend hint inside an ELF (i18n-embed bundle): WARN, out PASSes", Dd(libexec=Dd(**{"cosmic-settings": R(elf(MSG))})), "WARN", True),
             ("B19 the same line in a .ftl catalogue: WARN", Dd(share=Dd(i18n=Dd(**{"cosmic_settings.ftl": R(MSG)}))), "WARN", True),
             ("B19 'sudo apt install network-manager' in a dialog string: WARN", Dd(lib=Dd(x=R(b"\x7fELF\0Run: sudo apt install network-manager\0"))), "WARN", True),
             ("B19 the hint in share/doc (text about Linux): INFO", Dd(share=Dd(doc=Dd(**{"README": R(MSG)}))), "INFO", True),
             ("B19 not hit: the message rewritten to the solnix text", Dd(libexec=Dd(**{"cosmic-settings": R(elf(FIX))})), None, True),
             ("B19 not hit: a package name alone (no install hint)", Dd(share=Dd(x=R(b"power-profiles-daemon compatible D-Bus API\n"))), None, True),
             ("B19 not hit: 'snapshot install' is no package manager", Dd(share=Dd(x=R(b"take a snapshot install image\n"))), None, True)]
    with tempfile.TemporaryDirectory() as td:
        f = os.path.join(td, "b19.nar")
        def run(tree):
            open(f, "wb").write(nar_bytes(tree)); lines = []
            return run_out("nar", [O, f], out=lines.append), [l for l in lines if " B19-linux-hint " in l]
        for label, tree, lvl, want_pass in cases:
            rc, hl = run(tree)
            ok = (rc == 0) == want_pass and (hl == [] if lvl is None else (len(hl) == 1 and hl[0].startswith(lvl + " ")))
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} nar  {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(hl)))
        try:
            B19_LEVEL = "FAIL"; rc, hl = run(cases[0][1])
            ok = rc != 0 and any(l.startswith("FAIL B19-linux-hint") for l in hl); bad += not ok
            print(f"{'ok ' if ok else 'BAD'} nar  B19 at level FAIL fails the out: {'PASS' if rc == 0 else 'FAIL'}")
            old = os.environ.get("GATE_LINUX_HINTS"); os.environ["GATE_LINUX_HINTS"] = os.path.join(td, "absent.tsv")
            rc, hl = run(cases[4][1])
            ok = rc != 0 and any("no B19 scan" in l for l in hl); bad += not ok
            print(f"{'ok ' if ok else 'BAD'} nar  B19 list unreadable: reported (fails closed at level FAIL): {'PASS' if rc == 0 else 'FAIL'}")
        finally:
            B19_LEVEL = "WARN"
            if old is None: os.environ.pop("GATE_LINUX_HINTS", None)
            else: os.environ["GATE_LINUX_HINTS"] = old
    return bad

def mk_elf_zsec(payload, chdr_align=8, zdebug=False, z=None, ch_size=None):
    """A minimal ELF64 LE with one compressed debug section holding zlib(payload): SHF_COMPRESSED + Elf64_Chdr (gobjcopy
    --compress-debug-sections=zlib), or a GNU .zdebug_str ('ZLIB' + 8-byte BE size). chdr_align: the raw ch_addralign
    field (8 bytes), so a control can plant bytes in the compressed section that are not part of its text. A list of
    payloads: one section each (.debug_str0, 1, ...). z, ch_size: the zlib bytes and the size field as given (a lie, a
    stream built in pieces), for one section."""
    import struct
    names, secs, flags = [], [], 0 if zdebug else 0x800
    for i, p in enumerate(payload if isinstance(payload, list) else [payload]):
        zz = zlib.compress(p) if z is None else z; n = len(p) if ch_size is None else ch_size
        if zdebug: names.append(b".zdebug_str"); secs.append(b"ZLIB" + struct.pack(">Q", n) + zz)
        else:
            al = chdr_align if isinstance(chdr_align, bytes) else struct.pack("<Q", chdr_align)
            names.append(b".debug_str" + (str(i).encode() if isinstance(payload, list) else b""))
            secs.append(struct.pack("<II", 1, 0) + struct.pack("<Q", n) + al + zz)
    shstr = b"\0.shstrtab\0" + b"".join(nm + b"\0" for nm in names)
    body, offs = b"\x7fELF" + bytes(60) + shstr, []
    for sec in secs: offs.append(len(body)); body += sec
    off_sh = (len(body) + 7) & ~7
    eh = b"\x7fELF" + bytes([2, 1, 1]) + bytes(9) + struct.pack("<HHIQQQIHHHHHH", 1, 62, 1, 0, 0, off_sh, 0, 64, 0, 0, 64, 2 + len(secs), 1)
    sh = bytes(64) + struct.pack("<IIQQQQIIQQ", 1, 3, 0, 0, 64, len(shstr), 0, 0, 1, 0)
    no = 11
    for nm, o, sec in zip(names, offs, secs):
        sh += struct.pack("<IIQQQQIIQQ", no, 1, flags, 0, o, len(sec), 0, 0, 1, 0); no += len(nm) + 1
    return (eh + body[64:]).ljust(off_sh, b"\0") + sh

def _zrep(block, n, tail=b""):
    """A zlib stream of block * n + tail, built from one deflate fragment repeated (a GiB of text in a few MiB, in seconds)."""
    co = zlib.compressobj(9, zlib.DEFLATED, -15)
    f1 = co.compress(block) + co.flush(zlib.Z_FULL_FLUSH); f2 = co.compress(block) + co.flush(zlib.Z_FULL_FLUSH)
    a = 1
    for _ in range(n): a = zlib.adler32(block, a)
    return b"\x78\xda" + f1 + f2 * (n - 1) + co.compress(tail) + co.flush() + zlib.adler32(tail, a).to_bytes(4, "big")

def _ref_scan(rel, data):
    """The old in-memory gate's text (the file masked, a NUL, the sections inflated whole and NUL-joined) fed as ONE window:
    what the streaming scan must equal."""
    rng, zs = elf_compressed_sections(data)[:2]
    ts = TextScan(rel, data)
    if not rng: ts.feed(data, 0, len(data), 0); return ts
    out = []
    for z in zs:
        try: out.append(zlib.decompressobj().decompress(z))
        except zlib.error: out.append(UNREADABLE)
    b = bytearray(data)
    for lo, hi in rng: b[lo:hi] = bytes(hi - lo)
    t = bytes(b) + b"\0" + b"\0".join(out); ts.feed(t, 0, len(t), 0)
    return ts

def _zsec_short(elf):
    """elf from mk_elf_zsec with 2 sections: the second cut to 3 bytes (its section header's size field)."""
    import struct
    shoff = struct.unpack_from("<Q", elf, 0x28)[0]; o = shoff + 3 * 64 + 32
    return elf[:o] + struct.pack("<Q", 3) + elf[o + 8:]

def selftest_b16(big=False):
    """B16 streamed: the scans read decompressed sections in windows cut at NULs, and give what one in-memory pass over the whole
    text gives (seeded random texts, windows of 16-600 bytes); planted strings across the 4 MiB chunk boundary FAIL (S3 S4 B8 B13,
    and inside a 10 MiB NUL-free run); a NUL-free run past DZ_RUN, a bomb past DZ_BYTES and the time budget each FAIL B16 with
    their own text. big: the real sizes (a section over the old 1 GiB cap PASSes; a NUL-free run over 1 GiB FAILs): minutes."""
    global DZ_CHUNK, DZ_RUN, DZ_BYTES, DZ_SECONDS
    import random, tempfile
    bad = 0
    keep = (DZ_CHUNK, DZ_RUN, DZ_BYTES, DZ_SECONDS)
    O = STORE + "6" * 32 + "-t-debug"
    R = lambda data: {"type": "reg", "exec": False, "data": data}
    Dd = lambda **e: {"type": "dir", "entries": e}
    def nar(data, dbg=True):
        tree = Dd(lib=Dd(debug=Dd(**{"x.debug": R(data)}))) if dbg else Dd(lib=Dd(**{"libx.so": R(data)}))
        with tempfile.TemporaryDirectory() as td:
            f = os.path.join(td, "b16.nar"); open(f, "wb").write(nar_bytes(tree)); lines = []
            t0 = time.monotonic(); rc = run_out("nar", [O, f], out=lines.append)
            return rc, lines, time.monotonic() - t0
    def check(label, ok, lines=()):
        nonlocal bad
        bad += not ok
        print(f"{'ok ' if ok else 'BAD'} b16  {label}" + ("" if ok else "\n    " + "\n    ".join(lines)))
    try:
        # 1. equivalence: random texts of the strings each scan looks for, NULs, newlines; many tiny windows vs one pass
        FR = [b"main.c", b"/build/src/x.c", b"-I/build/", b"/usr/gnu/bin/make", b"/usr/local/lib", b"ip-10-0-1-2.ec2.internal",
              b"built on dixi by", b"xdixi", b"lixi_", b"/var/tmp/srcpkg-0123456789abcdef/x.c", b"/var/tmp/cargo-0123456789abcdef/t",
              b"/var/tmp/gccsrc-ab.c/x", b"/tmp/nix-build-foo-1/b", b"/home/gburd/x", b"/root/.cargo/registry/x",
              b"Install system76-power or power-profiles-daemon.", b"sudo apt install network-manager", b"/var/tmp/big/x",
              b"/nix/store/" + b"a" * 32 + b"-w/usr/gnu/", b"-L/opt/ooce/lib", b"x" * 150, b"\xff\xfe", b"FLOKI", b"solnix-builder-build",
              # unbounded matches longer than DZ_CARRY: a 400-byte build dir (BUILD_STR), a 300-byte token before /usr/gnu/ (host_hits)
              b"/var/tmp/gate-build-" + b"a" * 400, b"/nix/store/" + b"b" * 300 + b"/usr/gnu/", b"x" * 300 + b"/usr/gnu/x"]
        rnd, diffs = random.Random(16), []
        for k in range(300):
            secs = [b"".join(rnd.choice(FR) + rnd.choice([b"\0", b"\0", b"", b" ", b"\n", b"/"]) for _ in range(rnd.randrange(1, 40)))
                    for _ in range(rnd.randrange(1, 4))]
            if k % 7 == 0: secs[0] = secs[0] + UNREADABLE[1:-1]   # the marker as text, across windows too
            data = mk_elf_zsec(secs)
            if k % 17 == 0: data = mk_elf_zsec(secs[0], z=zlib.compress(secs[0])[:-9])   # truncated: the old gate read what it holds
            if k % 19 == 0: data = mk_elf_zsec(secs[0], z=zlib.compress(secs[0]) + b"/usr/gnu/ junk")   # bytes after the stream: ignored
            if k % 11 == 0: data = data.replace(zlib.compress(secs[-1]), b"\x78\x9c" + b"\xff" * 7)   # a corrupt section: UNREADABLE
            if k % 13 == 0:   # a section whose text inflates and then fails the adler32 check: UNREADABLE, its text not scanned
                zz = zlib.compress(secs[0]); data = data.replace(zz, zz[:-4] + bytes(4))
            DZ_CHUNK = rnd.randrange(16, 600)
            a, b_ = text_scan("lib/debug/x.debug", data, DzBudget()), _ref_scan("lib/debug/x.debug", data)
            va = [getattr(a, f) for f in ("marker", "s3", "s4", "b8", "mapped", "run_dir", "b13c", "b19", "over")]
            vb = [getattr(b_, f) for f in ("marker", "s3", "s4", "b8", "mapped", "run_dir", "b13c", "b19", "over")]
            if va != vb: diffs.append(f"case {k} chunk {DZ_CHUNK}: stream {va} != whole {vb}")
        DZ_CHUNK = keep[0]
        check(f"300 random texts, windows of 16-600 bytes: every scan as one in-memory pass ({len(diffs)} differ)", not diffs, diffs[:3])
        # 2. planted strings across the 4 MiB inflate-chunk boundary (8 and 12 MiB too), in mostly-NUL text
        C = DZ_CHUNK
        def at(buf, off, s):   # s placed so that buf[off] is in its middle
            o = off - len(s) // 2; buf[o - 1:o + len(s) + 1] = b"\0" + s + b"\0"
        t = bytearray(b"int\0main.c\0" * (13 * C // 11 + 1))[:13 * C]
        at(t, C, b"/usr/gnu/include/x.h"); at(t, 2 * C, b"/var/tmp/srcpkg-0123abcd/s64/x.c"); at(t, 3 * C, b"ip-10-0-1-23.ec2.internal")
        at(t, 3 * C + 4096, b"built on floki today")
        data = mk_elf_zsec(bytes(t))
        rc, lines, dt = nar(data)
        hs = [b"/usr/gnu/", b"/var/tmp/srcpkg-0123abcd", b"ec2.internal", b"floki"]
        want = ["FAIL B13-hostpath", "FAIL B8-builddir", "FAIL S3-buildhost", "FAIL S4-hostname"]
        for w, h in zip(want, hs):
            i = bytes(t).find(h) + len(data) + 1
            ok = rc == 1 and any(l.startswith(w + " ") for l in lines)
            if w == "FAIL S3-buildhost": ok = ok and any(f"(@{i}, decompressed)" in l for l in lines)
            check(f"{w} for a string across a {C >> 20} MiB chunk boundary of a 13 MiB section ({dt:.1f} s)", ok, lines)
        ctx = bytes(t)[bytes(t).find(b"floki") - 20:bytes(t).find(b"floki") + 25].decode(errors="replace")
        check("... the S4 text quotes the 20 bytes around it, as the in-memory scan did", any(f"...{ctx}..." in l for l in lines), lines)
        # 3. a NUL-free run: a string across the chunk boundary inside 10 MiB without a NUL FAILs; past DZ_RUN the scan stops
        run = bytearray(b"A" * (10 << 20)); run[C - 4:C + 6] = b"/usr/gnu/x"
        data = mk_elf_zsec(b"x\0" + bytes(run) + b"\0end\0")
        rc, lines, dt = nar(data)
        check(f"B13 /usr/gnu/ across the chunk boundary inside a 10 MiB NUL-free run: FAIL ({dt:.1f} s)",
              rc == 1 and any(l.startswith("FAIL B13-hostpath ") and "/usr/gnu/" in l for l in lines), lines)
        DZ_RUN = 6 << 20
        rc, lines, dt = nar(data)
        check("B16 a NUL-free run over DZ_RUN (6 MiB here): FAIL with the run's own text",
              rc == 1 and any(l.startswith("FAIL B16-compressed ") and "NUL-free run over 6 MiB" in l for l in lines), lines)
        DZ_RUN = keep[1]
        # 4. a bomb: 256 MiB of NULs from 260 KiB, against a 64 MiB budget, FAILs in pass 1 (nothing scanned)
        DZ_BYTES = 64 << 20
        rc, lines, dt = nar(mk_elf_zsec(b"x", z=_zrep(bytes(1 << 20), 256), ch_size=256 << 20))
        check(f"B16 a bomb (256 MiB from {len(_zrep(bytes(1 << 20), 256)) >> 10} KiB) past the 64 MiB budget: FAIL in {dt:.1f} s",
              rc == 1 and dt < 30 and any(l.startswith("FAIL B16-compressed ") and "budget (64 MiB of text" in l for l in lines), lines)
        rc, lines, dt = nar(mk_elf_zsec(b"x", z=_zrep(bytes(1 << 20), 256), ch_size=1 << 20))
        check(f"B16 a bomb whose header claims 1 MiB (256 MiB inside): FAIL on the budget in {dt:.1f} s",
              rc == 1 and dt < 30 and any(l.startswith("FAIL B16-compressed ") and "budget (64 MiB of text" in l for l in lines), lines)
        rc, lines, _ = nar(mk_elf_zsec([b"/build/a.c\0" * 1000] * 3))
        check("the same budget passes a debug file well under it", rc == 0, lines)
        DZ_BYTES = keep[2]; DZ_SECONDS = 0
        rc, lines, _ = nar(mk_elf_zsec(b"main.c\0" * 1000))
        check("B16 the time budget (0 s here): FAIL", rc == 1 and any(l.startswith("FAIL B16-compressed ") and "budget" in l for l in lines), lines)
        DZ_SECONDS = keep[3]
        # 5. a section is one whole zlib stream of its header's size: a lie, a truncated stream, trailing bytes each FAIL; a
        # header claiming 1 TiB FAILs before any inflate
        P = b"src/main.c\0int\0" * 100; Z = zlib.compress(P)
        for label, data, want in (
                ("its header claims more than it inflates to (ch_size + 1)", mk_elf_zsec(P, ch_size=len(P) + 1), f"inflates to {len(P)} bytes, its header claims {len(P) + 1}"),
                ("its header claims less (ch_size - 1)", mk_elf_zsec(P, ch_size=len(P) - 1), "its header claims"),
                ("a .zdebug_str whose size field lies", mk_elf_zsec(P, zdebug=True, ch_size=7), "its header claims 7"),
                ("a truncated zlib stream (the old gate scanned its part)", mk_elf_zsec(P, z=Z[:-9], ch_size=len(P)), "is truncated"),
                ("an empty zlib stream", mk_elf_zsec(P, z=b"", ch_size=0), "is truncated"),
                ("5 bytes after the zlib stream", mk_elf_zsec(P, z=Z + b"/usr/", ch_size=len(P)), "has 5 bytes after its zlib stream"),
                ("a header claiming 1 TiB (tiny stream)", mk_elf_zsec(P, ch_size=1 << 40), "claims 1048576 MiB"),
                ("ch_type 2 (zstd), which the gate can't read", mk_elf_zsec(P).replace(b"\x01\0\0\0\0\0\0\0" + len(P).to_bytes(8, "little"), b"\x02\0\0\0\0\0\0\0" + len(P).to_bytes(8, "little")), "of type 2 (zstd)"),
                ("an SHF_COMPRESSED section of 3 bytes beside a real one with /usr/gnu/ (the old gate read neither)",
                 _zsec_short(mk_elf_zsec([b"/usr/gnu/bin/x\0", b"x"])), "shorter than its 24-byte header")):
            rc, lines, dt = nar(data)
            check(f"B16 {label}: FAIL ({dt:.1f} s)", rc == 1 and dt < 10 and any(l.startswith("FAIL B16-compressed ") and want in l for l in lines), lines)
        rc, lines, _ = nar(mk_elf_zsec(P, ch_size=len(P)))
        check("... and the same section, true to its header: PASS", rc == 0, lines)
        if big:
            # 5. the real sizes: a 1.1 GiB section (over the old 1 GiB cap) PASSes, read to its end (B8 counts every /build/ in it);
            # a 1.1 GiB NUL-free run FAILs
            blk = (b"int\0main.c\0/build/src/lib/x.cpp\0unsigned long\0" * 30000)[:1 << 20]; blk = blk[:blk.rfind(b"\0") + 1]
            rc, lines, dt = nar(mk_elf_zsec(b"x", z=_zrep(blk, 1100), ch_size=len(blk) * 1100), dbg=False)
            check(f"a {len(blk) * 1100 >> 20} MiB section: PASS, every /build/ in it counted ({dt:.0f} s)",
                  rc == 0 and any(l.startswith(f"INFO B8-builddir {O}: {blk.count(b'/build/') * 1100} ") for l in lines), lines)
            rc, lines, dt = nar(mk_elf_zsec(b"x", z=_zrep(b"A" * (1 << 20), 1100), ch_size=1100 << 20))
            check(f"B16 a 1100 MiB NUL-free run: FAIL with the run's own text ({dt:.0f} s)",
                  rc == 1 and any("NUL-free run over 1024 MiB" in l for l in lines), lines)
    finally:
        DZ_CHUNK, DZ_RUN, DZ_BYTES, DZ_SECONDS = keep
    return bad

STUB_SED1 = b'.TH "sed" 1 "GNU sed" "User Commands"\n.SH NAME\nsed \\- stream editor for filtering and transforming text\n.SH DESCRIPTION\n.B OOPS!\nWe were unable to create a proper manual page for\n.B sed.\nFor concise option descriptions, run\n.IP\n.B env sed --help\n.PP\nThe full documentation for\n.B sed\nis maintained as a Texinfo manual, which should be accessible\non your system via the command\n.IP\n.B info sed invoking\n'
REAL_SED1_HEAD = b'.\\" DO NOT MODIFY THIS FILE!  It was generated by help2man 1.48.5.\n.TH SED "1" "January 1980" "GNU sed 4.9" "User Commands"\n.SH NAME\nsed \\- stream editor for filtering and transforming text\n.SH SYNOPSIS\n.nf\nsed [-V] [--version] [--help] [-n] [--quiet] [--silent]\n    [-l N] [--line-length=N] [-u] [--unbuffered]\n    [-E] [-r] [--regexp-extended]\n    [-e script] [--expression=script]\n    [-f script-file] [--file=script-file]\n    [script-if-no-other-script]\n    [file...]\n.fi\n.SH DESCRIPTION\n.ds sd \\fIsed\\fP\n.ds Sd \\fISed\\fP\n\\*(Sd is a stream editor.\nA stream editor is used to perform basic text\ntransformations on an input stream\n(a file or input from a pipeline).\nWhile in some ways similar to an editor which\npermits scripted edits (such as \\fIed\\fP),\n\\*(sd works by making only one pass over the\ninput(s), and is consequently more efficient.\nBut it is \\*(sd\'s ability to filter text in a pipeline\nwhich particularly distinguishes it from other types of\neditors.\n.HP\n\\fB\\-n\\fR, \\fB\\-\\-quiet\\fR, \\fB\\-\\-silent\\fR\n.IP\nsup'

def selftest_out():
    import tempfile
    O = STORE + "6" * 32 + "-t-out"
    R = lambda data, ex=False: {"type": "reg", "exec": ex, "data": data}
    L = lambda t: {"type": "link", "target": t}
    Dd = lambda **e: {"type": "dir", "entries": e}
    good = Dd(bin=Dd(tool=R(b"#!" + (STORE + "7" * 32 + "-bash/bin/bash").encode() + b"\necho hi\n", True),
                     sh=R(b"#!/bin/sh\necho\n", True), envy=R(b"#!/usr/bin/env python3\n", True), t2=L("tool"),
                     up=L("../lib/libx"), self_=L(O + "/lib/libx"), viadir=L("../lib/l2/libx")),
              lib=Dd(libx=R(b"\x7fELF....." + b"/nix/store/" + b"8" * 32 + b"-libc/lib\0"), l=L("libx"),
                     s=L(STORE + "8" * 32 + "-libc/lib/libc.so.1"), py=Dd(__pycache__=Dd(**{"m.cpython-313.pyc": R(b"\xf3\r\r\n\x03\0\0\0" + b"h" * 8 + b"data")})),
                     debug=Dd(x=R(b"DW /build/src/main.c"))),
              share=Dd(man=Dd(man1=Dd(**{"t.1": R(b".TH T 1\\nedit /usr/local/etc/t.conf\n")}))),
              )
    good["entries"]["lib"]["entries"]["l2"] = L(".")
    PGPH, PGPE = b"-----BEGIN PGP " + b"PRIVATE KEY BLOCK-----", b"-----END PGP " + b"PRIVATE KEY BLOCK-----"
    # a PuTTY v3 key in puttygen 0.84's layout (an ed25519 key's line counts), the key lines synthetic, not a real key; the
    # header is split so this file does not match B18 itself
    PPK3 = b"\r\n".join([b"PuTTY-User-" + b"Key-File-3: ssh-ed25519", b"Encryption: none", b"Comment: ed25519-key-20261128",
                         b"Public-Lines: 2", b"AAAAC3NzaC1lZDI1NTE5" + b"Q" * 44, b"Rk" * 4, b"Private-Lines: 1",
                         b"AAAAI" + b"Z" * 43, b"Private-MAC: " + b"0f" * 32, b""])
    GPX = b"/nix/store/4plaq66w3bg0i983s8jsx3dx61irpw4l-illumos-aarch64-gate-proto"   # B15 cases: the real aarch64 proto's path
    def mut(path, node):
        import copy
        t = copy.deepcopy(good); cur = t
        parts = path.split("/")
        for x in parts[:-1]: cur = cur["entries"].setdefault(x, Dd())
        cur["entries"][parts[-1]] = node
        return t
    cases = [
        ("good out", good, True, None),
        ("B6 symlink to /usr/lib", mut("lib/h", L("/usr/lib/libz.so.1")), False, "B6-symlink"),
        ("B6 dangling relative symlink", mut("lib/d", L("nothere")), False, "B6-symlink"),
        ("B6 symlink climbing out of the out", mut("lib/e", L("../../../etc/passwd")), False, "B6-symlink"),
        ("B6 symlink through a symlinked dir to a missing file", mut("bin/f", L("../lib/l2/missing")), False, "B6-symlink"),
        ("B6 top-level symlink with ..", mut("up", L("../lib/libx")), False, "B6-symlink"),
        ("B6 symlink loop", mut("lib/a", L("a")), False, "B6-symlink"),
        ("B7 bin/ file without x (libtool 0444)", mut("bin/libtool", R(b"#!/bin/sh\n")), False, "B7-exec"),
        ("B18 a real OpenSSH private key body: FAIL", mut("etc/ssh/k", R(b"-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXkt" + b"A"*40 + b"\n-----END OPENSSH PRIVATE KEY-----\n")), False, "FAIL B18-secret"),
        ("B18 an age secret key: FAIL", mut("home/.config/sops/age/keys.txt", R(b"AGE-SECRET-KEY-1" + b"QZ"*20 + b"\n")), False, "FAIL B18-secret"),
        # PGP: armour material FAILs; the bare header (crate file-format 0.29.0's magic-signature table, linked into qsv 20.1.0: the header
        # strings back to back, no body) does not. Built at run time so this file holds no armour literal.
        ("B18 an armoured PGP secret key (header, Version line, blank, body): FAIL", mut("etc/k.asc", R(PGPH + b"\nVersion: GnuPG v2\n\n" + b"lQOYBF" + b"A" * 60 + b"\n=AbCd\n" + PGPE + b"\n")), False, "FAIL B18-secret"),
        ("B18 an armoured PGP secret key, no headers, CRLF: FAIL", mut("etc/k2.asc", R(PGPH + b"\r\n\r\n" + b"lQOYBF" + b"B" * 60 + b"\r\n")), False, "FAIL B18-secret"),
        ("B18 a truncated armoured PGP secret key (header, blank, body, no END): FAIL", mut("etc/k3.asc", R(PGPH + b"\n\n" + b"lQOYBF" + b"C" * 60 + b"\n")), False, "FAIL B18-secret"),
        ("B18 not hit: an armoured PGP PUBLIC key block with a body (public)", mut("share/keys/k.asc", R(b"-----BEGIN PGP PUBLIC KEY BLOCK-----\n\n" + b"mQINBF" + b"D" * 60 + b"\n=XyZw\n-----END PGP PUBLIC KEY BLOCK-----\n")), True, None),
        ("B18 not hit: the bare PGP header in a magic table (qsv / file-format, real bytes)", mut("bin/qsv", R(b"\x7fELF\0" + b"-----BEGIN PRIVATE KEY-----" + PGPH + b"-----BEGIN PGP PUBLIC KEY BLOCK-----" + b"-----BEGIN CERTIFICATE REQUEST-----", True)), True, None),
        ("B18 a PuTTY key (v3 layout, CRLF): FAIL", mut("home/k.ppk", R(PPK3)), False, "FAIL B18-secret"),
        ("B18 a PuTTY key indented in a YAML value: FAIL", mut("etc/k.yaml", R(b"key: |\n" + b"".join(b"  " + l + b"\n" for l in PPK3.splitlines()))), False, "FAIL B18-secret"),
        ("B18 a PuTTY key compiled into a program (after a zero byte): FAIL", mut("bin/k", R(b"\x7fELF\0" + PPK3 + b"\0", True)), False, "FAIL B18-secret"),
        ("B18 a PuTTY key pasted after a quote: FAIL", mut("lib/k.py", R(b'KEY = """' + PPK3 + b'"""\n')), False, "FAIL B18-secret"),
        ("B18 a PuTTY key as one source line, CRLF written out: FAIL", mut("lib/k.js", R(b'var k = "' + PPK3.replace(b"\r\n", b"\\r\\n") + b'";\n')), False, "FAIL B18-secret"),
        ("B18 a PuTTY key as one source line, LF written out: FAIL", mut("lib/k2.js", R(b'var k = "' + PPK3.replace(b"\r\n", b"\\n") + b'";\n')), False, "FAIL B18-secret"),
        ("B18 not hit: node-forge ssh.js, which writes a PuTTY key (its real lines)", mut("lib/node_modules/node-forge/lib/ssh.js", R(b"  var ppk = 'PuTTY-User-Key-File-2: ' + algorithm + '\\r\\n';\n  ppk += 'Encryption: ' + encryptionAlgorithm + '\\r\\n';\n  ppk += '\\r\\nPrivate-Lines: ' + length + '\\r\\n';\n")), True, None),
        ("B18 not hit: ssh2-streams keyParser.js, which parses one (its real regex line)", mut("lib/node_modules/ssh2-streams/lib/keyParser.js", R(b"  var regexp = /^PuTTY-User-Key-File-2: (ssh-(?:rsa|dss))\\r?\\nEncryption: (aes256-cbc|none)\\r?\\nComment: ([^\\r\\n]*)\\r?\\nPublic-Lines: \\d+\\r?\\n([\\s\\S]+?)\\r?\\nPrivate-Lines: \\d+\\r?\\n([\\s\\S]+?)\\r?\\nPrivate-MAC: ([^\\r\\n]+)/;\n")), True, None),
        ("B18 not hit: a PuTTY header with no private lines (a public-only excerpt)", mut("share/x/k.txt", R(PPK3.split(b"Private-Lines")[0])), True, None),
        ("B18 an inline sops ciphertext: FAIL", mut("etc/x.yaml", R(b"pw: ENC[AES256_GCM,data:abcd,iv:ef]\n")), False, "FAIL B18-secret"),
        ("B18 a non-root crypt hash in a shadow file: FAIL", mut("etc/shadow", R(b"bob:$6$abc$0123456789./ABCdef:19000:::::\nroot:*LK*:1:::::\n")), False, "FAIL B18-secret"),
        ("B18 not hit: a man page that SHOWS the header as example text", mut("share/man/man1/ssh.1", R(b".TH SSH 1\nexample: -----BEGIN OPENSSH PRIVATE KEY-----\n")), True, None),
        ("B18 not hit: the ssh binary's template header string (no key body)", mut("bin/ssh", R(b"\x7fELF\0-----BEGIN OPENSSH PRIVATE KEY-----\0usage: ssh\0", True)), True, None),
        ("B18 not hit: root-only hash in shadow (locked others)", mut("etc/shadow", R(b"root:$6$salt$0123456789./ABChash:1:::::\ndaemon:NP:1:::::\n")), True, None),
        ("B8 a non-drv-keyed /var/tmp/srcpkg- dir (8 hex) in a .pc", mut("lib/z.pc", R(b"prefix=/var/tmp/srcpkg-0123abcd/out")), False, "B8-builddir"),
        ("B8 drv-keyed /var/tmp/srcpkg-<16 hex> (jq CC= class): FAIL (wave6 records CC=gcc)", mut("bin/jq2", R(b"\x7fELF\0CC=/var/tmp/srcpkg-4424febabee4a39c/cc64\0", True)), False, "FAIL B8-builddir"),
        ("B8 drv-keyed /var/tmp/cargo-<16 hex> (rg target dir): WARN, not FAIL", mut("bin/rg2", R(b"\x7fELF\0/var/tmp/cargo-9bfaa4b8b8af3683/src/s/target\0", True)), True, "WARN B8-builddir"),
        ("B8 Nix's /tmp/nix-build-<name>-<n> dir: FAIL", mut("lib/x.la", R(b"libdir='/tmp/nix-build-xyz-1.0.drv-0/src/.libs'")), False, "FAIL B8-builddir"),
        ("B8 a mktemp-suffixed dir /var/tmp/cargo-Ab3xQz: FAIL", mut("bin/c", R(b"\x7fELF\0/var/tmp/cargo-Ab3xQz/target\0", True)), False, "FAIL B8-builddir"),
        ("B8 a build user's home /home/gburd/: FAIL", mut("lib/y.pc", R(b"prefix=/home/gburd/src/y")), False, "FAIL B8-builddir"),
        ("B8 root's cargo registry /root/.cargo/registry/: FAIL", mut("bin/rc", R(b"\x7fELF\0/root/.cargo/registry/src/x.rs\0", True)), False, "FAIL B8-builddir"),
        ("B8 not hit: upstream help text 'rm /root/.cache/nix/' (nix globals.hh, flyctl)", mut("include/g.hh", R(b"# rm /root/.cache/nix/binary-cache-v*.sqlite*\n")), True, None),
        ("B8 not hit: upstream example text /home/user/hello.c (gdb)", mut("bin/gdb2", R(b"\x7fELF\0The base name of \"/home/user/hello.c\" is\0", True)), True, None),
        ("B8 /var/tmp/big scratch: FAIL", mut("lib/w.cmake", R(b"set(X /var/tmp/big/build)")), False, "FAIL B8-builddir"),
        ("B8 /build/ outside lib/debug: counted INFO, not failed (NixOS ships it)", mut("lib/libz.la", R(b"libdir='/build/src/.libs'")), True, "INFO B8-builddir"),
        ("B13 stale .dynstr string in an ELF: INFO", mut("lib/libs.so", R(mkelf(b"/usr/gcc/10/lib/amd64\0", b"/nix/store/x/lib\0"))), True, "INFO B13-hostpath"),
        ("B13 live RUNPATH /usr/gcc/10 in an ELF: FAIL", mut("lib/libt.so", R(mkelf(b"", b"/usr/gcc/10/lib/amd64\0"))), False, "FAIL B13-hostpath"),
        ("B13 stale .dynstr string in a big-endian (sparcv9) ELF: INFO", mut("lib/libsb.so", R(mkelf(b"/usr/gcc/13/lib/sparcv9\0", b"/nix/store/x/lib\0", be=True))), True, "INFO B13-hostpath"),
        ("B13 live RUNPATH /usr/gcc/13 in a big-endian (sparcv9) ELF: FAIL", mut("lib/libtb.so", R(mkelf(b"", b"/usr/gcc/13/lib/sparcv9\0", be=True))), False, "FAIL B13-hostpath"),
        ("B8 /var/tmp/cargo- (not 16 hex) in an ELF", mut("bin/r", R(b"\x7fELF\0/var/tmp/cargo-1234/target", True)), False, "B8-builddir"),
        ("B9 #!/usr/bin/perl", mut("bin/p", R(b"#!/usr/bin/perl -w\n", True)), False, "B9-shebang"),
        ("B9 not hit: a non-executable .pm with #!/bin/false", mut("share/x/M.pm", R(b"#!/bin/false\n")), True, None),
        ("B9 not hit: a relative #!perl", mut("bin/rel", R(b"#!perl -w\n", True)), True, None),
        ("B13 WARN: libtool.m4's sysv5 search-path template line", mut("share/aclocal/libtool.m4", R(b"  sys_lib_search_path_spec='/usr/local/lib /usr/gnu/lib /usr/ccs/lib /usr/lib /lib'\n")), True, "WARN B13-hostpath"),
        ("B13 FAIL: the same line in another file", mut("share/foo/configure", R(b"sys_lib_search_path_spec='/usr/local/lib /usr/gnu/lib /usr/ccs/lib /usr/lib /lib'\n")), False, "FAIL B13-hostpath"),
        ("B13 FAIL: a different /usr/gnu value in libtool.m4", mut("share/aclocal/libtool.m4", R(b"NM=/usr/gnu/bin/nm\n")), False, "FAIL B13-hostpath"),
        ("B13 WARN: GNU make's default include dir as its own C string", mut("bin/make", R(b"\x7fELF\0/usr/gnu/include\0/usr/local/include\0/usr/include\0", True)), True, "WARN B13-hostpath"),
        ("B13 FAIL: -I/usr/gnu/include is not the upstream default", mut("bin/cc1", R(b"\x7fELF\0-I/usr/gnu/include\0", True)), False, "FAIL B13-hostpath"),
        ("B13 WARN: a compiled-in search list (texinfo INFOPATH)", mut("bin/info", R(b"\x7fELF\0PATH:/usr/local/info:/usr/info:/usr/gnu/info:/opt/gnu/info:/usr/share/info\0", True)), True, "WARN B13-hostpath"),
        ("B9 #!/usr/gnu/bin/bash", mut("bin/q", R(b"#! /usr/gnu/bin/bash\n", True)), False, "B9-shebang"),
        ("B9 #!/usr/bin/bash still FAILs", mut("bin/b", R(b"#!/usr/bin/bash\n", True)), False, "B9-shebang"),
        ("B9 #!/usr/bin/python3 still FAILs", mut("bin/py3", R(b"#!/usr/bin/python3\n", True)), False, "B9-shebang"),
        ("B9 #!/usr/bin/sh is allowed (= /bin/sh on illumos; quilt)", mut("share/q/obs", R(b"#!/usr/bin/sh\n", True)), True, None),
        ("B10 timestamp pyc", mut("lib/py/__pycache__/n.cpython-313.pyc", R(b"\xf3\r\r\n\0\0\0\0" + b"\x01" * 8 + b"x")), False, "B10-pyc"),
        ("B13 MAKE=/usr/gnu/bin/make in a Makefile (jq class)", mut("share/jq/Makefile", R(b"MAKE = /usr/gnu/bin/make\n")), False, "B13-hostpath"),
        ("B13 /usr/gnu/bin/pr baked in an ELF (diffutils class)", mut("bin/diff", R(b"\x7fELF\0/usr/gnu/bin/pr\0", True)), False, "B13-hostpath"),
        ("B13 /opt/ooce in a .pc", mut("lib/pkgconfig/a.pc", R(b"Libs: -L/opt/ooce/lib")), False, "B13-hostpath"),
        ("B13 not hit: a store subpath .../usr/gnu/", mut("lib/w.txt", R(b"x=" + STORE.encode() + b"7" * 32 + b"-world/usr/gnu/bin/x")), True, None),
        ("B0 corrupt NAR", None, False, "B0-nar"),
        # S: the server content gate (infra's 3 findings are the positive controls on real NARs; these are synthetic)
        ("S1 DT_RUNPATH /usr/gcc/10/lib (ppp/minconn.so class)", mut("lib/minconn.so", R(mkelf(b"", b"/usr/gcc/10/lib\0"))), False, "FAIL S1-runpath"),
        ("S1 DT_RUNPATH $ORIGIN:<store> passes", mut("lib/ok.so", R(mkelf(b"", b"$ORIGIN/../lib:/nix/store/x/lib\0"))), True, None),
        ("S2 PT_INTERP /usr/local/lib/ld.so.1", mut("bin/i1", R(mkelf_interp(b"/usr/local/lib/ld.so.1"), True)), False, "FAIL S2-interp"),
        ("S2 PT_INTERP /usr/lib/amd64/ld.so.1 passes", mut("bin/i2", R(mkelf_interp(b"/usr/lib/amd64/ld.so.1"), True)), True, None),
        ("S3 solnix-builder-build in a DOF record", mut("lib/libz2.so", R(b"\x7fELF\0SunOS\0solnix-builder-build\0")), False, "FAIL S3-buildhost"),
        ("S3 ip-10-0-1-23.EC2.Internal (case-insensitive)", mut("BUILDINFO", R(b"host=ip-10-0-1-23.EC2.Internal")), False, "FAIL S3-buildhost"),
        ("S3 a symlink target naming compute.internal", mut("lib/hl", L("/nix/store/" + "8" * 32 + "-x/ip-1.compute.internal")), False, "FAIL S3-buildhost"),
        ("S3 ip-10-0-0-1.ec2.internal in a text file", mut("etc/hostinfo", R(b"built on ip-10-0-0-1.ec2.internal\n")), False, "FAIL S3-buildhost"),
        ("S3 us-west-2.compute.internal as a resolv.conf search domain", mut("etc/r", R(b"search us-west-2.compute.internal\n")), False, "FAIL S3-buildhost"),
        ("S3 not hit: V8's tick processor JS rec2.internalFuncName (node bin/node)", mut("lib/node/tickprocessor.mjs", R(b"      (rec2.internalFuncName < rec1.internalFuncName ? -1 : 1));\n")), True, None),
        ("S3 not hit: a word that ends in ec2.internals", mut("share/doc/t", R(b"see spec2.internals.md\n")), True, None),
        ("S3 not hit: rec2.internal as a JS property at the end of an expression", mut("share/x.js", R(b"return rec2.internal;\n")), True, None),
        # B13 upstream text (pubgate1 2026-12-30): golang.org/x/sys's mkerrors.sh, vendored as source in typescript-7.0.2-tsc
        # (5n4ydclv, its one FAIL): the generator's solaris branch, text no build of ours runs. That file, those two lines.
        ("B13 x/sys's vendored mkerrors.sh, its solaris PATH line: WARN, out PASSes", mut("tree/vendor/golang.org/x/sys/unix/mkerrors.sh", R(b"#!/usr/bin/env bash\nif [[ \"$GOOS\" = \"solaris\" ]]; then\n\t# Assumes GNU versions of utilities in PATH.\n\texport PATH=/usr/gnu/bin:$PATH\nfi\n", True)), True, "WARN B13-hostpath"),
        ("NEG B13 the same two lines in another script", mut("tree/build.sh", R(b"#!/usr/bin/env bash\nif [[ \"$GOOS\" = \"solaris\" ]]; then\n\t# Assumes GNU versions of utilities in PATH.\n\texport PATH=/usr/gnu/bin:$PATH\nfi\n", True)), False, "FAIL B13-hostpath"),
        ("NEG B13 mkerrors.sh: the PATH line without its comment", mut("tree/vendor/golang.org/x/sys/unix/mkerrors.sh", R(b"#!/usr/bin/env bash\n\texport PATH=/usr/gnu/bin:$PATH\n", True)), False, "FAIL B13-hostpath"),
        ("NEG B13 mkerrors.sh: the upstream lines, then a tool path", mut("tree/vendor/golang.org/x/sys/unix/mkerrors.sh", R(b"#!/usr/bin/env bash\nif [[ \"$GOOS\" = \"solaris\" ]]; then\n\t# Assumes GNU versions of utilities in PATH.\n\texport PATH=/usr/gnu/bin:$PATH\nfi\n" + b"CC=/usr/gnu/bin/gcc\n", True)), False, "FAIL B13-hostpath"),
        ("NEG B13 mkerrors.sh's lines inside an ELF", mut("bin/mk", R(b"\x7fELF\0" + b"#!/usr/bin/env bash\nif [[ \"$GOOS\" = \"solaris\" ]]; then\n\t# Assumes GNU versions of utilities in PATH.\n\texport PATH=/usr/gnu/bin:$PATH\nfi\n" + b"\0", True)), False, "FAIL B13-hostpath"),
        ("NEG B13 an ELF at mkerrors.sh's path with its lines", mut("tree/vendor/golang.org/x/sys/unix/mkerrors.sh", R(b"\x7fELF\0" + b"#!/usr/bin/env bash\nif [[ \"$GOOS\" = \"solaris\" ]]; then\n\t# Assumes GNU versions of utilities in PATH.\n\texport PATH=/usr/gnu/bin:$PATH\nfi\n" + b"\0")), False, "FAIL B13-hostpath"),
        ("NEG B13 the script on PATH (bin/mkerrors.sh)", mut("bin/mkerrors.sh", R(b"#!/usr/bin/env bash\nif [[ \"$GOOS\" = \"solaris\" ]]; then\n\t# Assumes GNU versions of utilities in PATH.\n\texport PATH=/usr/gnu/bin:$PATH\nfi\n", True)), False, "FAIL B13-hostpath"),
        ("S4 host name dixi as a word", mut("etc/conf", R(b"built on dixi by gburd")), False, "FAIL S4-hostname"),
        # compressed debug sections are scanned DECOMPRESSED, and their zlib bytes are not (wave6t: 'lixi' in a seed binutils .debug)
        ("S4 a host name inside a zlib-compressed .debug_str (SHF_COMPRESSED)", mut("lib/debug/a.debug", R(mk_elf_zsec(b"src\0/home/x on dixi build\0"))), False, "FAIL S4-hostname"),
        ("S4 a host name inside a GNU .zdebug_str", mut("lib/debug/b.debug", R(mk_elf_zsec(b"floki\0", zdebug=True))), False, "FAIL S4-hostname"),
        ("S4 not hit: ' lixi ' in a compressed section's raw bytes, not its text", mut("lib/debug/c.debug", R(mk_elf_zsec(b"main.c\0", chdr_align=b" lixi \0\0"))), True, None),
        ("S3 solnix-builder-build inside a compressed section", mut("lib/debug/d.debug", R(mk_elf_zsec(b"x\0solnix-builder-build\0"))), False, "FAIL S3-buildhost"),
        ("B8 a non-drv-keyed build dir inside a compressed section", mut("lib/debug/e.debug", R(mk_elf_zsec(b"/var/tmp/srcpkg-0123abcd/s64/x.c\0"))), False, "FAIL B8-builddir"),
        ("B13 /usr/gnu/ inside a compressed section", mut("lib/debug/f.debug", R(mk_elf_zsec(b"/usr/gnu/include/x.h\0"))), False, "FAIL B13-hostpath"),
        ("compressed section with clean text: PASS", mut("lib/debug/g.debug", R(mk_elf_zsec(b"/build/src/main.c\0int\0"))), True, None),
        ("B16 a compressed section that is not valid zlib: FAIL (never skipped)", mut("lib/debug/c.debug", R(mk_elf_zsec(b"x").replace(__import__("zlib").compress(b"x"), b"\x78\x9c" + b"\xff" * 7))), False, "FAIL B16-compressed"),
        ("S4 not hit: dixi inside a longer word (dixie)", mut("etc/conf2", R(b"dixieland floki_x lixir")), True, None),
        ("S4 case-sensitive: DIXI is not a host name", mut("etc/conf3", R(b"DIXI FLOKI")), True, None),
        ("S4 lixu in a DTrace provider's build-host string", mut("lib/s4dof", R(b"\0lixu\0")), False, "FAIL S4-hostname"),
        ("S4 lixr as a host", mut("etc/s4lixr", R(b"built on lixr at 2026-12-03")), False, "FAIL S4-hostname"),
        # S4 host contexts (gl1 2026-11-13): a host name where a build bakes one in FAILs; the same word in running text does not
        *[(f"S4 host context: {b!r}", mut(f"etc/s4h{i}", R(b)), False, "FAIL S4-hostname") for i, b in enumerate((
            b"\0dixi\0", b"floki\0", b"dixi.ts.example.net", b"/home/gburd@dixi", b"HOSTNAME=dixi", b"Host: dixi\n", b"node = lixi\n",
            b'{"host": "dixi"}', b"built on dixi at 2026-11-13", b"10.0.0.12 dixi", b"/var/tmp/dixi/x", b"ssh://lixi:22/", b"dixi-builder-1",
            b"dixi\n", b"SunOS dixi 5.11 illumos-1 i86pc", b"cc -DHOST='dixa' x.c"))],
        *[(f"S4 not a host context: {b!r}", mut(f"etc/s4w{i}", R(b)), True, None) for i, b in enumerate((
            b"a\nab\ndixerit\ndixi\ndixit\ndoce\n", b"...iae dixeris dixerit dixi dixit doce docebat ...", b"Lorem ipsum dixi, inquit.",
            b"x\ndixi\ny", b"(dixi)", b"user gburd dixi 2026", b"un dixi\xc3\xa8me", b"\xc3\xa9dixi\0", b"xon dixi"))],
        ("S4 goLorem's word list inside an ELF (gotemplate 3.12.1 bin/gotemplate)", mut("bin/gotemplate", R(b"\x7fELF\0" + b"\n".join(
            [b"dixeris", b"dixerit", b"dixi", b"dixit", b"doce"] * 3) + b"\0", True)), True, None),
        # S4 upstream data (pubgate1 2026-12-30): emacs 30.2's ZIRANMA.elc, a Chinese input table, has the keys "lixr", "lixi" and
        # "dixi" as quoted strings (emacs-nox y5qlvs4s, its only three S4 hits). Those strings pass in that file and nowhere else.
        ("S4 not hit: ZIRANMA.elc's own keys (emacs-nox 30.2)", mut("share/emacs/30.2/lisp/leim/quail/ZIRANMA.elc", R(b'(#27156# . "lixr") (#27167# . #27168="lixi") (#43589# . #43590="dixi")')), True, None),
        ("NEG S4 the same keys in another quail table", mut("share/emacs/30.2/lisp/leim/quail/PY.elc", R(b'(#27167# . #27168="lixi")')), False, "FAIL S4-hostname"),
        ("NEG S4 ZIRANMA.elc outside share/emacs/<version>/lisp", mut("lib/leim/quail/ZIRANMA.elc", R(b'(#27167# . #27168="lixi")')), False, "FAIL S4-hostname"),
        ("NEG S4 ZIRANMA.elc: a host name that is not one of its keys", mut("share/emacs/30.2/lisp/leim/quail/ZIRANMA.elc", R(b'(#1# . "lixi") (#2# . "floki")')), False, "FAIL S4-hostname"),
        ("NEG S4 ZIRANMA.elc: a key, then the host in a build banner", mut("share/emacs/30.2/lisp/leim/quail/ZIRANMA.elc", R(b'(#1# . "lixi") ;; built on lixi at 2026-12-30')), False, "FAIL S4-hostname"),
        ("NEG S4 ZIRANMA.elc: the quoted name as a value, not a key", mut("share/emacs/30.2/lisp/leim/quail/ZIRANMA.elc", R(b'(setq system-name "lixi" x 1)')), False, "FAIL S4-hostname"),
        ("NEG S4 ZIRANMA.elc: an ELF at that path with a key's cell", mut("share/emacs/30.2/lisp/leim/quail/ZIRANMA.elc", R(b'\x7fELF\0(#27167# . #27168="lixi")\0')), False, "FAIL S4-hostname"),
        # B15: config records (LOOPHOLES class 2: perl Configure recorded -L/usr/gnu/lib; served perl-5.42.0 fwpxqmsj)
        ("B15 perl Config_heavy.pl lddlflags -L/usr/gnu/lib", mut("lib/perl5/5.42.0/i86pc/Config_heavy.pl", R(b"# perl config\nlddlflags='-shared -m64 -L/usr/gnu/lib'\nperl5='/usr/bin/perl'\n")), False, "FAIL B15-config"),
        ("B15 perl glibpth with host dirs", mut("lib/perl5/5.42.0/i86pc/Config_heavy.pl", R(b"# perl\nglibpth='/usr/shlib /usr/lib /usr/ccs/lib'\n")), False, "FAIL B15-config"),
        ("B15 not hit: nixpkgs-style perl Config (store + /no-such-path, pager=/usr/ucb/more)", mut("lib/perl5/5.42.0/i86pc/Config_heavy.pl", R(b"# perl\nlibpth='/nix/store/x/lib /no-such-path/lib'\nglibpth=''\npager='/usr/ucb/more'\n")), True, None),
        ("B15 a .pc with -L/opt/ooce/lib", mut("lib/pkgconfig/b.pc", R(b"Libs: -L/opt/ooce/lib -lb\n")), False, "FAIL B15-config"),
        # B20: a gate proto or a compiler out named in ANY file (served aarch64 cfitsio cnbjjf6w: cfitsioTargets.cmake line 64;
        # x86 libudev-solnix/btintelfw/hcitest: an installed check.log; touchpad-driver: its .touchpad-gate record)
        ("B20 cfitsioTargets.cmake names the aarch64 gate proto's libm", mut("lib/cmake/cfitsio/cfitsioTargets.cmake", R(b'  INTERFACE_LINK_LIBRARIES "' + GPX + b'/usr/lib/libm.so;/nix/store/' + b"7" * 32 + b'-zlib-1.3.2/lib/libz.so"\n')), False, "FAIL B20-toolchain"),
        ("B20 a .pc with -I<x86 gate proto>/usr/include", mut("lib/pkgconfig/g.pc", R(b"Cflags: -I/nix/store/" + b"5" * 32 + b"-illumos-gate-proto/usr/include\n")), False, "FAIL B20-toolchain"),
        ("B20 an installed check.log naming the proto (served hcitest da411mm3)", mut("share/x/check.log", R(b"gcc -idirafter " + GPX + b"/usr/include -c t.c\n")), False, "FAIL B20-toolchain"),
        ("B20 a driver's gate record naming the proto (touchpad-driver nm84083m)", mut(".touchpad-gate", R(b"kernels=/nix/store/" + b"5" * 32 + b"-illumos-gate-proto /nix/store/" + b"7" * 32 + b"-illumos-kernel-nd\n")), False, "FAIL B20-toolchain"),
        ("B20 the sparcv9 proto in a man page (no doc exemption)", mut("share/man/man1/t.1", R(b".TH T 1\nbuilt with /nix/store/" + b"5" * 32 + b"-illumos-sparcv9-gate-proto\n")), False, "FAIL B20-toolchain"),
        ("B20 a future arch's proto (riscv64)", mut("share/x/cfg", R(b"sysroot=/nix/store/" + b"5" * 32 + b"-illumos-riscv64-gate-proto\n")), False, "FAIL B20-toolchain"),
        ("B20 the proto's unpacked source (-src)", mut("share/x/cfg", R(b"src=/nix/store/" + b"5" * 32 + b"-illumos-aarch64-gate-proto-src/usr\n")), False, "FAIL B20-toolchain"),
        ("B20 the sparcv9 link-editor proto", mut("share/x/cfg", R(b"ld=/nix/store/" + b"5" * 32 + b"-illumos-sparcv9-ld-proto/usr/bin/ld\n")), False, "FAIL B20-toolchain"),
        ("B20 the proto in an ELF's .rodata (an -I baked into a string)", mut("bin/tool2", R(b"\x7fELF\0-I/nix/store/" + b"5" * 32 + b"-illumos-gate-proto/usr/include\0", True)), False, "FAIL B20-toolchain"),
        ("B20 the gcc COMPILER out in a non-compiler file (the sysroot through gcc)", mut("lib/pkgconfig/c.pc", R(b"CC=/nix/store/" + b"5" * 32 + b"-gcc-15.3.0/bin/gcc\n")), False, "FAIL B20-toolchain"),
        ("B20 a gcc-wrapper out named by a library", mut("lib/x/Makefile.inc", R(b"CC = /nix/store/" + b"5" * 32 + b"-gcc-wrapper-15.3.0/bin/cc\n")), False, "FAIL B20-toolchain"),
        ("B20 not hit: gcc-15.3.0-lib (the C++ runtime) in a .pc", mut("lib/pkgconfig/l.pc", R(b"Libs: -L/nix/store/" + b"5" * 32 + b"-gcc-15.3.0-lib/lib\n")), True, None),
        ("B20 not hit: an elided proto hash (eeee.., the cli/default.nix scrub: e is no nix32 digit)", mut("share/x/check.log", R(b"gcc -I/nix/store/" + b"e" * 32 + b"-illumos-gate-proto/usr/include\n")), True, None),
        ("B20 not hit: a proto name without a store hash (a basename record)", mut(".touchpad-gate", R(b"reference-kernels=illumos-gate-proto illumos-kernel-nd\n")), True, None),
        ("B20 not hit: a 31-char hash is no store path", mut("share/x/n", R(b"/nix/store/" + b"6" * 31 + b"-illumos-gate-proto\n")), True, None),
        ("B20 not hit: a cmake export naming store libs only", mut("lib/cmake/z/zTargets.cmake", R(b'INTERFACE_LINK_LIBRARIES "/nix/store/' + b"7" * 32 + b'-zlib-1.3.2/lib/libz.so;m"\n')), True, None),
        # B21: a gate proto in a symlink target or an ELF dynamic entry, never allowed
        ("B21 a symlink into the gate proto", mut("lib/libm.so", L("/nix/store/" + "5" * 32 + "-illumos-gate-proto/usr/lib/amd64/libm.so")), False, "FAIL B21-proto-link"),
        ("B21 a DT_RUNPATH into the gate proto", mut("lib/libr.so", R(mkelf(b"", b"/nix/store/" + b"5" * 32 + b"-illumos-gate-proto/usr/lib/amd64\0"))), False, "FAIL B21-proto-dynamic"),
        ("B21 a DT_NEEDED naming the aarch64 proto's libm", mut("lib/libn.so", R(mkelf(b"", GPX + b"/usr/lib/libm.so.2\0", tag=1))), False, "FAIL B21-proto-dynamic"),
        ("B21 a big-endian (sparcv9) DT_RPATH into the sparcv9 proto", mut("lib/libsv.so", R(mkelf(b"", b"/nix/store/" + b"5" * 32 + b"-illumos-sparcv9-gate-proto/lib/sparcv9\0", be=True, tag=15))), False, "FAIL B21-proto-dynamic"),
        ("B21 a PT_INTERP in the gate proto", mut("bin/i3", R(mkelf_interp(b"/nix/store/" + b"5" * 32 + b"-illumos-gate-proto/lib/amd64/ld.so.1"), True)), False, "FAIL B21-proto-dynamic"),
        ("B21 not hit: a DT_RUNPATH of store libs", mut("lib/libok.so", R(mkelf(b"", b"/nix/store/" + b"8" * 32 + b"-libc/lib/amd64\0"))), True, None),
        ("B15 a .la dependency_libs with /usr/gnu/lib", mut("lib/libb.la", R(b"dependency_libs=' -L/usr/gnu/lib -lintl'\n")), False, "FAIL B15-config"),
        # B17: served gnused 4g8qn63n's sed.1 (= wave6 mcfr18qx's, 402 bytes verbatim), plain and gzip'd; the real page (main
        # cl170lml's sed.1, its first 1 KiB: the check is a substring match) and the phrase in share/doc pass
        ("B17 help2man stub sed.1 (4g8qn63n verbatim)", mut("share/man/man1/sed.1", R(STUB_SED1)), False, "FAIL B17-man-stub"),
        ("B17 help2man stub, gzip'd", mut("share/man/man1/sed.1.gz", R(__import__("gzip").compress(STUB_SED1, mtime=0))), False, "FAIL B17-man-stub"),
        ("B17 not hit: the real help2man sed.1", mut("share/man/man1/sed.1", R(REAL_SED1_HEAD)), True, None),
        ("B17 not hit: the phrase in share/doc (only man pages count)", mut("share/doc/sed/NOTES", R(STUB_SED1)), True, None),
    ]
    bad = 0
    with tempfile.TemporaryDirectory() as td:
        # B18 key review: blocks built at run time (no key literal in this file), an allowlist file, and outs named for their pname
        def blk(tag, typ=b"RSA"):
            body = base64.b64encode(hashlib.sha256(b"solnix-b18-selftest-" + tag).digest() * 3)
            return b"-----BEGIN " + typ + b" PRIVATE" + b" KEY-----\n" + body + b"\n-----END " + typ + b" PRIVATE" + b" KEY-----"
        dig = lambda b: hashlib.sha256(b).hexdigest()
        K1, K2, K3, K4, K5 = (blk(t) for t in (b"approved", b"fresh", b"proposed", b"revoked", b"glob"))
        al = os.path.join(td, "b18-allowlist.tsv"); empty = os.path.join(td, "b18-empty.tsv"); open(empty, "w").close()
        open(al, "w").write("\t".join(B18_COLS) + "\n" + "".join("\t".join(r) + "\n" for r in (
            (dig(K1), "pem-rsa", "go", "go1.26.8 src/crypto/tls", "test fixture", "approved", "x", "2026-11-09T00:00Z", "r1"),
            (dig(K3), "pem-rsa", "go", "u", "w", "proposed", "", "", "r2"),
            (dig(K4), "pem-rsa", "go", "u", "w", "approved", "x", "2026-11-09T00:00Z", "r3"),
            (dig(K4), "pem-rsa", "go", "u", "w", "revoked", "x", "2026-11-09T01:00Z", "r3"),
            (dig(K5), "pem-rsa", "cosmic-*", "u", "w", "approved", "x", "2026-11-09T00:00Z", "r4"))))
        kt = lambda *ks: Dd(share=Dd(go=Dd(**{f"k{i}.pem": R(k + b"\n") for i, k in enumerate(ks)})))
        b18c = [("B18 key review: an approved digest in its pname passes", "go-1.26.8", kt(K1), al, True, "INFO B18-allowlisted"),
                ("B18 key review: ... and in its -debug out (pname go)", "go-1.26.8-debug", kt(K1), al, True, "INFO B18-allowlisted"),
                ("B18 key review: the same block in another pname FAILs", "age-1.2.1", kt(K1), al, False, "FAIL B18-secret"),
                ("B18 key review: a fresh key beside the approved one FAILs", "go-1.26.8", kt(K1, K2), al, False, "FAIL B18-secret"),
                ("B18 key review: a proposed (not approved) row FAILs", "go-1.26.8", kt(K3), al, False, "FAIL B18-secret"),
                ("B18 key review: an approved row revoked by a later row FAILs", "go-1.26.8", kt(K4), al, False, "FAIL B18-secret"),
                ("B18 key review: a pname glob (cosmic-*) passes its pname", "cosmic-comp-1.0", kt(K5), al, True, "INFO B18-allowlisted"),
                ("B18 key review: ... and not another", "go-1.26.8", kt(K5), al, False, "FAIL B18-secret"),
                ("B18 key review: allowlist unreadable -> FAIL (fail closed)", "go-1.26.8", kt(K1), os.path.join(td, "absent.tsv"), False, "FAIL B18-secret"),
                ("B18 key review: an approved block gzip'd passes", "go-1.26.8", Dd(share=Dd(**{"k.pem.gz": R(__import__("gzip").compress(K1 + b"\n", mtime=0))})), al, True, "INFO B18-allowlisted")]
        for label, name, tree, src, want_pass, must in b18c:
            os.environ["GATE_B18_ALLOWLIST"] = src
            f = os.path.join(td, "b.nar"); open(f, "wb").write(nar_bytes(tree)); lines = []
            rc = run_out("nar", [STORE + "6" * 32 + "-" + name, f], out=lines.append)
            ok = (rc == 0) == want_pass and any(l.startswith(must + " ") for l in lines)
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} nar  {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
        os.environ["GATE_B18_ALLOWLIST"] = empty   # the cases below: no network, nothing exempt
        # B20 per out name: TOOLCHAIN_FILES allows a compiler's own files (the served gcc/clang-wrapper NARs' shapes) and nothing else
        PX = b"/nix/store/" + b"5" * 32 + b"-illumos-gate-proto"; G15 = b"/nix/store/" + b"5" * 32 + b"-gcc-15.3.0"
        wrap = lambda: b"#!/bin/sh\nexec /nix/store/" + b"4" * 32 + b"-clang-21.1.8/bin/clang --sysroot=" + PX + b" --gcc-toolchain=" + G15 + b" \"$@\"\n"
        tcases = [("B20 gcc-15.3.0: specs in its driver and the sysroot in include-fixed pass", "gcc-15.3.0",
                   Dd(bin=Dd(gcc=R(b"\x7fELF\0" + PX + b"/usr/include\0", True)), lib=Dd(gcc=Dd(**{"x86_64-pc-solaris2.11": Dd(**{"15.3.0": Dd(**{"include-fixed": Dd(**{"stdio.h": R(b"/* " + PX + b"/usr/include/stdio.h */\n")})})})}))), True),
                  ("NEG B20 gcc-15.3.0: the proto in a file outside its reviewed set (share/doc)", "gcc-15.3.0",
                   Dd(share=Dd(doc=Dd(build=R(b"configured --with-sysroot=" + PX + b"\n")))), False),
                  ("B20 gcc-10.5.0 (the kernel's gcc10): its driver names the sysroot", "gcc-10.5.0",
                   Dd(bin=Dd(gcc=R(b"\x7fELF\0" + PX + b"/usr/include\0", True))), True),
                  ("NEG B20 gcc-16.1.0: the same driver bytes, a compiler not on the list", "gcc-16.1.0",
                   Dd(bin=Dd(gcc=R(b"\x7fELF\0" + PX + b"/usr/include\0", True))), False),
                  ("B20 clang-wrapper-21.1.8: bin/clang names the proto and gcc (6v5dfsrp)", "clang-wrapper-21.1.8", Dd(bin=Dd(clang=R(wrap(), True))), True),
                  ("NEG B20 clang-wrapper-24.1.0: the same wrapper, a version not on the list", "clang-wrapper-24.1.0", Dd(bin=Dd(clang=R(wrap(), True))), False),
                  ("NEG B21 gcc-15.3.0: even a compiler may not RUNPATH into its sysroot", "gcc-15.3.0",
                   Dd(bin=Dd(gcc=R(mkelf(b"", PX + b"/usr/lib/amd64\0"), True))), False)]
        for label, name, tree, want_pass in tcases:
            f = os.path.join(td, "tc.nar"); open(f, "wb").write(nar_bytes(tree)); lines = []
            rc = run_out("nar", [STORE + "5" * 31 + "6-" + name, f], out=lines.append)
            ok = (rc == 0) == want_pass and (want_pass or any(l.startswith(("FAIL B20-", "FAIL B21-")) for l in lines))
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} nar  {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
        # S2's lx exception: /native/nix/store/<libc>/lib{,/64}/ld.so.1 passes in the lx output's two lx_brand.so.1 only
        NI = lambda sub: (b"/native/nix/store/" + b"8" * 32 + b"-illumos-libc/lib/" + sub + b"ld.so.1")
        at = lambda rel, data: functools.reduce(lambda node, x: Dd(**{x: node}), reversed(rel.split("/")), R(data))
        lxc = [("S2 lx: usr/lib/lx_brand.so.1 -> /native/nix/store/.../lib/ld.so.1 passes", LX_OUT, "usr/lib/lx_brand.so.1", NI(b""), True),
               ("S2 lx: usr/lib/amd64/lx_brand.so.1 -> .../lib/64/ld.so.1 passes", LX_OUT, "usr/lib/amd64/lx_brand.so.1", NI(b"64/"), True),
               ("S2 lx: the amd64 file naming the 32-bit loader FAILs", LX_OUT, "usr/lib/amd64/lx_brand.so.1", NI(b""), False),
               ("S2 lx: the old /native/lib/ld.so.1 FAILs", LX_OUT, "usr/lib/lx_brand.so.1", b"/native/lib/ld.so.1", False),
               ("S2 lx: the same string in another file of lx FAILs", LX_OUT, "usr/lib/amd64/lx_other.so.1", NI(b"64/"), False),
               ("S2 lx: ... and in usr/lib/lx_brand.so.1 of the world's out FAILs", "illumos-userland", "usr/lib/lx_brand.so.1", NI(b""), False),
               ("S2 lx: ... and in another out with the same file FAILs", "lx-brand-libs", "usr/lib/amd64/lx_brand.so.1", NI(b"64/"), False)]
        for label, name, rel, interp, want_pass in lxc:
            f = os.path.join(td, "lx.nar"); open(f, "wb").write(nar_bytes(at(rel, mkelf_interp(interp)))); lines = []
            rc = run_out("nar", [STORE + "6" * 32 + "-" + name, f], out=lines.append)
            ok = (rc == 0) == want_pass and (want_pass or any(l.startswith("FAIL S2-interp ") for l in lines))
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} nar  {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
        for label, tree, want_pass, must in cases:
            f = os.path.join(td, "x.nar")
            open(f, "wb").write(nar_bytes(good)[:100] if tree is None else nar_bytes(tree))   # None: a truncated NAR
            lines = []
            rc = run_out("nar", [O, f], out=lines.append)
            ok = (rc == 0) == want_pass and (must is None or any(f" {must} " in l or l.startswith(must + " ") for l in lines))
            if label == "good out":   # the exception counts and the doc WARN must be reported, not silently passed
                ok = ok and any("B9-shebang" in l and "#!/bin/sh x1" in l and "#!/usr/bin/env x1" in l for l in lines) \
                        and any(l.startswith("WARN B13-hostpath") for l in lines)
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} nar  {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
        # B5 / B11 on a real directory (the store copy): canonical, then one defect at a time
        def mk(tag):
            o = os.path.join(td, tag); os.makedirs(o + "/bin")
            with open(o + "/bin/t", "w") as fh: fh.write("x")
            for p_ in (o + "/bin/t", o + "/bin", o):
                os.chmod(p_, 0o555 if p_ != o + "/bin/t" else 0o555); os.utime(p_, (1, 1))
            return o
        scases = [("canonical store copy", lambda o: None, True, None),
                  ("B5 setuid file", lambda o: os.chmod(o + "/bin/t", 0o4555), False, "B5-mode"),
                  ("B5 world-writable file", lambda o: os.chmod(o + "/bin/t", 0o557), False, "B5-mode"),
                  ("B5 FIFO", lambda o: (os.chmod(o + "/bin", 0o755), os.mkfifo(o + "/bin/p"), os.utime(o + "/bin/p", (1, 1)), os.utime(o + "/bin", (1, 1)), os.chmod(o + "/bin", 0o555)), False, "B5-type"),
                  ("B11 mtime not 1", lambda o: os.utime(o + "/bin/t", (5, 5)), False, "B11-mtime")]
        for label, f, want_pass, must in scases:
            o = mk(label.split()[0] + str(abs(hash(label)))); f(o)
            lines = []; rc = report(o, check_store(o, want_uid=os.getuid()), lines.append)
            ok = (rc == 0) == want_pass and (must is None or any(f" {must} " in l for l in lines))
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} store {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
            for r_, ds, fs in os.walk(o):
                for x in ds + [""]: os.chmod(os.path.join(r_, x), 0o755)
        # B12 closure denylist
        C = lambda *names: [STORE + "9" * 32 + "-" + n for n in names]
        ccases = [("closure of plain libs", C("zlib-1.3.2", "libc"), True, None),
                  ("B12 a system toplevel in the closure", C("zlib-1.3.2", "solnix-system-dixi-26.11"), False, "B12-closure"),
                  ("B12 a home-manager generation", C("home-manager-generation"), False, "B12-closure"),
                  ("B12 the gate proto as a built path", C("illumos-gate-proto"), False, "B12-closure"),
                  ("B12 unfree firmware without the row flag", C("iwm-firmware-20250410"), False, "B12-closure"),
                  ("B12 the host gcc14 slice", C("gcc14"), False, "B12-closure"),
                  ("B12 NVIDIA's Linux userspace (never served)", C("zlib-1.3.2", "nvidia-linux-userspace-615.71.09"), False, "B12-closure")]
        for label, clo, want_pass, must in ccases:
            lines = []; rc = report(clo[0], check_closure(clo[0], clo, lane=set()), lines.append)
            ok = (rc == 0) == want_pass and (must is None or any(f" {must} " in l for l in lines))
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} clos {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
        # the CA-lane exemption for a gate proto is the compilers' only (TOOLCHAIN_FILES): served gcc-14.3.0 0g3r9xbx references
        # the aarch64 proto 4plaq66w and PASSes; served cfitsio-4.7.0 cnbjjf6w (aarch64) named it from a cmake export and must FAIL
        X = lambda n: STORE + "8" * 32 + "-" + n; GPa = STORE + "9" * 32 + "-illumos-aarch64-gate-proto"; GPx = STORE + "9" * 32 + "-illumos-gate-proto"
        GPs = STORE + "9" * 32 + "-illumos-sparcv9-gate-proto"
        # (label, root, closure, refs, want PASS)
        lcases = [("gcc-14.3.0 referencing its sysroot proto (CA lane)", X("gcc-14.3.0"), [X("gcc-14.3.0"), GPa], {X("gcc-14.3.0"): [GPa]}, True),
                  ("a library on gcc-15.3.0-lib, gcc's runtime (no proto in the closure)", X("foo-1.0"), [X("foo-1.0"), X("gcc-15.3.0-lib")],
                   {X("foo-1.0"): [X("gcc-15.3.0-lib")]}, True),
                  ("NEG cfitsio-4.7.0 referencing the aarch64 proto directly (cnbjjf6w)", X("cfitsio-4.7.0"), [X("cfitsio-4.7.0"), X("gcc-15.3.0-lib"), GPa],
                   {X("cfitsio-4.7.0"): [GPa, X("gcc-15.3.0-lib")]}, False),
                  ("clang-wrapper-21.1.8: gcc AND the proto directly (6v5dfsrp)", X("clang-wrapper-21.1.8"), [X("clang-wrapper-21.1.8"), X("gcc-15.3.0"), GPx],
                   {X("clang-wrapper-21.1.8"): [X("gcc-15.3.0"), GPx], X("gcc-15.3.0"): [GPx]}, True),
                  ("NEG clang-wrapper-22.1.0: a compiler version not on the list", X("clang-wrapper-22.1.0"), [X("clang-wrapper-22.1.0"), GPx],
                   {X("clang-wrapper-22.1.0"): [GPx]}, False),
                  ("NEG an app on a leaked library (the proto through cfitsio)", X("app-1"), [X("app-1"), X("cfitsio-4.7.0"), GPa],
                   {X("app-1"): [X("cfitsio-4.7.0")], X("cfitsio-4.7.0"): [GPa]}, False),
                  ("NEG gcc-15.3.0-lib referencing the proto (only gcc's default out may)", X("gcc-15.3.0-lib"), [X("gcc-15.3.0-lib"), GPx],
                   {X("gcc-15.3.0-lib"): [GPx]}, False),
                  ("sparcv9 gcc-14.3.0 referencing the sparcv9 proto (3srcyw7x)", X("gcc-14.3.0"), [X("gcc-14.3.0"), GPs], {X("gcc-14.3.0"): [GPs]}, True),
                  ("NEG a sparcv9 library referencing the sparcv9 proto", X("foo-1.0"), [X("foo-1.0"), GPs], {X("foo-1.0"): [GPs]}, False),
                  ("a CA-lane source tree is not a proto: any root PASSes", X("cfitsio-4.7.0"), [X("cfitsio-4.7.0"), STORE + "9" * 32 + "-source"],
                   {X("cfitsio-4.7.0"): [STORE + "9" * 32 + "-source"]}, True),
                  # a NEW compiler version is not on the list until a reviewer adds it: gcc 16, clang-wrapper 24, and near-miss names
                  ("NEG gcc-16.1.0: a compiler version not on the list", X("gcc-16.1.0"), [X("gcc-16.1.0"), GPx], {X("gcc-16.1.0"): [GPx]}, False),
                  ("NEG clang-wrapper-24.1.0: a compiler version not on the list", X("clang-wrapper-24.1.0"), [X("clang-wrapper-24.1.0"), X("gcc-15.3.0"), GPx],
                   {X("clang-wrapper-24.1.0"): [GPx, X("gcc-15.3.0")], X("gcc-15.3.0"): [GPx]}, False),
                  ("NEG gcc-14.3.1 (a point release is a new name)", X("gcc-14.3.1"), [X("gcc-14.3.1"), GPx], {X("gcc-14.3.1"): [GPx]}, False),
                  ("NEG gcc-14.3.0-extra (a longer name is not gcc-14.3.0)", X("gcc-14.3.0-extra"), [X("gcc-14.3.0-extra"), GPx], {X("gcc-14.3.0-extra"): [GPx]}, False),
                  ("NEG a library on gcc-16.1.0 (the new compiler's proto edge FAILs the library's closure)", X("foo-1.0"), [X("foo-1.0"), X("gcc-16.1.0"), GPx],
                   {X("foo-1.0"): [X("gcc-16.1.0")], X("gcc-16.1.0"): [GPx]}, False),
                  # every proto name form is a proto, hash-free: x86, aarch64, sparcv9, the sparcv9 ld proto, a future arch, -src, -unpacked
                  ("NEG a library referencing the sparcv9 ld proto", X("foo-1.0"), [X("foo-1.0"), STORE + "9" * 32 + "-illumos-sparcv9-ld-proto"],
                   {X("foo-1.0"): [STORE + "9" * 32 + "-illumos-sparcv9-ld-proto"]}, False),
                  ("NEG a library referencing a future riscv64 proto (not in the CA lane: the denylist)", X("foo-1.0"), [X("foo-1.0"), STORE + "9" * 32 + "-illumos-riscv64-gate-proto"],
                   {X("foo-1.0"): [STORE + "9" * 32 + "-illumos-riscv64-gate-proto"]}, False),
                  ("NEG a library referencing the proto's -src tree", X("foo-1.0"), [X("foo-1.0"), STORE + "9" * 32 + "-illumos-aarch64-gate-proto-src"],
                   {X("foo-1.0"): [STORE + "9" * 32 + "-illumos-aarch64-gate-proto-src"]}, False),
                  ("NEG a library referencing a -unpacked proto tree", X("foo-1.0"), [X("foo-1.0"), STORE + "9" * 32 + "-illumos-gate-proto-unpacked"],
                   {X("foo-1.0"): [STORE + "9" * 32 + "-illumos-gate-proto-unpacked"]}, False),
                  # (e) the proto through the gcc COMPILER out: only its wrappers (and ghc) may reference gcc-<v> directly
                  ("NEG a library referencing gcc-15.3.0 (the compiler, not -lib): the sysroot through gcc", X("foo-1.0"), [X("foo-1.0"), X("gcc-15.3.0"), GPx],
                   {X("foo-1.0"): [X("gcc-15.3.0")], X("gcc-15.3.0"): [GPx]}, False),
                  ("gcc-wrapper-15.3.0 referencing gcc-15.3.0 (served)", X("gcc-wrapper-15.3.0"), [X("gcc-wrapper-15.3.0"), X("gcc-15.3.0"), GPx],
                   {X("gcc-wrapper-15.3.0"): [X("gcc-15.3.0")], X("gcc-15.3.0"): [GPx]}, True),
                  ("NEG gcc-wrapper-14.3.0 referencing gcc-15.3.0 (pairs are exact)", X("gcc-wrapper-14.3.0"), [X("gcc-wrapper-14.3.0"), X("gcc-15.3.0"), GPx],
                   {X("gcc-wrapper-14.3.0"): [X("gcc-15.3.0")], X("gcc-15.3.0"): [GPx]}, False),
                  ("solnix-dev on gcc-wrapper-15.3.0 (served)", X("solnix-dev"), [X("solnix-dev"), X("gcc-wrapper-15.3.0"), X("gcc-15.3.0"), GPx],
                   {X("solnix-dev"): [X("gcc-wrapper-15.3.0")], X("gcc-wrapper-15.3.0"): [X("gcc-15.3.0")], X("gcc-15.3.0"): [GPx]}, True),
                  ("NEG a library referencing gcc-wrapper-15.3.0", X("foo-1.0"), [X("foo-1.0"), X("gcc-wrapper-15.3.0"), X("gcc-15.3.0"), GPx],
                   {X("foo-1.0"): [X("gcc-wrapper-15.3.0")], X("gcc-wrapper-15.3.0"): [X("gcc-15.3.0")], X("gcc-15.3.0"): [GPx]}, False),
                  ("a Haskell library on ghc-9.10.3 on gcc-15.3.0 (served hscolour)", X("hscolour-1.25"), [X("hscolour-1.25"), X("ghc-9.10.3"), X("gcc-15.3.0"), GPx],
                   {X("hscolour-1.25"): [X("ghc-9.10.3")], X("ghc-9.10.3"): [X("gcc-15.3.0")], X("gcc-15.3.0"): [GPx]}, True),
                  ("NEG ghc-9.12.1 referencing gcc-15.3.0 (a new ghc is not on the list)", X("ghc-9.12.1"), [X("ghc-9.12.1"), X("gcc-15.3.0"), GPx],
                   {X("ghc-9.12.1"): [X("gcc-15.3.0")], X("gcc-15.3.0"): [GPx]}, False)]
        lane = {GPa, GPx, GPs, STORE + "9" * 32 + "-source", STORE + "9" * 32 + "-illumos-sparcv9-ld-proto",
                STORE + "9" * 32 + "-illumos-aarch64-gate-proto-src", STORE + "9" * 32 + "-illumos-gate-proto-unpacked"}
        for label, root, clo, refs, want_pass in lcases:
            lines = []; rc = report(root, check_closure(root, clo, lane=lane, refs=refs), lines.append)
            ok = (rc == 0) == want_pass and (want_pass or any(" B12-closure " in l for l in lines))
            bad += not ok
            print(f"{'ok ' if ok else 'BAD'} clos {label}: {'PASS' if rc == 0 else 'FAIL'}" + ("" if ok else "\n    " + "\n    ".join(lines)))
    return bad

# ---- stamps: pre-submit-check.sh writes <key>.ok on PASS; cache-submit.py --submit requires it ---------------------------
NIX32 = "0123456789abcdfghijklmnpqrsvwxyz"
def nix32(digest):
    n, out = len(digest) * 8, []
    for i in range((n + 4) // 5 - 1, -1, -1):
        b, j = i * 5 // 8, i * 5 % 8
        c = digest[b] >> j
        if b + 1 < len(digest): c |= digest[b + 1] << (8 - j)
        out.append(NIX32[c & 0x1f])
    return "".join(out)

def nix32_decode(s):
    n = len(s) * 5 // 8; out = bytearray(n)
    for i, ch in enumerate(reversed(s)):
        d = NIX32.index(ch); b, j = i * 5 // 8, i * 5 % 8
        out[b] |= (d << j) & 0xff
        if b + 1 < n: out[b + 1] |= d >> (8 - j)
    return bytes(out)

def source_path(narhash, name):
    """The store path Nix gives a source added by path (a `./file` literal: recursive sha256, no references) whose NAR hash
    is narhash ("sha256-<base64>" or "sha256:<nix32>"), or None. A3 uses it when a store has the path with no CA field:
    nix-store --import drops that field (wave6u/wave6v, chef2 and lixi), but the path itself still proves it is
    content-addressed. A built output's path is a function of its drv, never of its content, so it can't match.
    shortcut: only `source:` paths without references; a builtins.toFile `text:` path with references still needs the
    store's CA field. Upgrade if one of those ever arrives by import."""
    try:
        if narhash.startswith("sha256-"): h = base64.b64decode(narhash[7:])
        elif narhash.startswith("sha256:"): h = nix32_decode(narhash[7:])
        else: return None
    except (ValueError, IndexError): return None
    if len(h) != 32: return None
    d = hashlib.sha256(f"source:sha256:{h.hex()}:/nix/store:{name}".encode()).digest(); c = bytearray(20)
    for i, x in enumerate(d): c[i % 20] ^= x
    return f"/nix/store/{nix32(bytes(c))}-{name}"

def build_inputs(root, served=None):
    """The non-fixed-output outs a build of root takes from its closure (each input drv's outputs some dependent names),
    for the eval-anchored rule: every one must be published, or in the same batch (deps first on the drv graph). Fixed:
    a pinned-hash output, or builtin:unpack-channel of fixed inputs only (it unpacks them, as the builder's cand() counts it).
    The walk stops at a non-fixed input whose needed outputs are all served: Nix substitutes it, so its own build inputs are never
    needed (a64w: aarch64 python3 is served, its sqlite's build-only test tcl is not and never will be). An input whose
    served state is unknown (None: cache unreachable) is walked into, so the list only grows (fails closed)."""
    served = served or served_narinfo
    clo = {}
    def drv(dp):
        if dp not in clo: clo[dp] = read_drv(dp)
        return clo[dp]
    def fixed(dp):
        d = drv(dp)
        return all(o["hash"] for o in d["outputs"].values()) or (
            d["builder"] == "builtin:unpack-channel" and len(d["inputDrvs"]) <= 1 and all(fixed(x) for x in d["inputDrvs"]))
    need, built, todo = {}, set(), [root]
    while todo:
        p = todo.pop()
        if p in built: continue
        built.add(p)
        for idp, onames in drv(p)["inputDrvs"].items():
            need.setdefault(idp, set()).update(onames)
            if idp in built: continue
            outs = drv(idp)["outputs"]   # a fixed-output input is walked as before (its fetch tools); a served non-fixed one is not
            if fixed(idp) or any(served(outs[o]["path"]) is not True for o in need[idp] if o in outs): todo.append(idp)
    return sorted({drv(dp)["outputs"][o]["path"] for dp, ons in need.items() if not fixed(dp) for o in ons if o in drv(dp)["outputs"]})

def stamp_key(nar_hash):
    """sha256-<base64> (path-info) or sha256:<nix32> (narinfo) -> the nix32 digest, the stamp file's name."""
    import base64
    if nar_hash.startswith("sha256-"): return nix32(base64.b64decode(nar_hash[7:]))
    if nar_hash.startswith("sha256:") and re.fullmatch(r"[0-9a-df-np-sv-z]{52}", nar_hash[7:]): return nar_hash[7:]
    raise ValueError(f"unrecognised NarHash {nar_hash!r}")

# ---- main ------------------------------------------------------------------------------------------------------------
def main(argv):
    if len(argv) < 2: print(__doc__); return 2
    cmd, rest = argv[1], argv[2:]
    if cmd == "drv":
        mode = "closure"
        if rest and rest[0] in ("--closure", "--leaf"): mode = rest[0][2:]; rest = rest[1:]
        return run_drv(rest, mode=mode)
    if cmd == "stampkey": print(stamp_key(rest[0])); return 0
    if cmd == "inputs" and len(rest) == 1:
        for o in build_inputs(rest[0]): print(o)
        return 0
    if cmd == "selftest-b16-big":   # B16 at the real sizes (a 1.1 GiB section, a 1.1 GiB NUL-free run): ~15 min, so not in selftest
        bad = selftest_b16(big=True); print(f"SELFTEST {'PASS' if bad == 0 else 'FAIL'} ({bad} bad)"); return 1 if bad else 0
    if cmd == "selftest":
        bad = selftest(); print(f"SELFTEST {'PASS' if bad == 0 else 'FAIL'} ({bad} bad)"); return 1 if bad else 0
    if cmd in ("nar", "store", "closure") and rest: return run_out(cmd, rest)
    if cmd == "log" and len(rest) in (2, 3):
        # gate-checks.py log <out> <logfile|-> [<drv>]: the build log of the out's deriver <drv> (nix log <drv>)
        text = sys.stdin.read() if rest[1] == "-" else open(rest[1], errors="replace").read()
        return run_log(rest[0], text, rest[2] if len(rest) == 3 else None)
    print(__doc__); return 2

if __name__ == "__main__":
    sys.exit(main(sys.argv))
