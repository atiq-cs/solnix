#!/bin/sh
# test-cache-submit-args.sh: cache-submit.py's argument parsing of submission ids. Offline: no key, no network.
# A submission id is base64url, so it can start with '-'; argparse reads `--status -abc` as a missing value, so the
# builder must pass `--status=<id>` (main 517 before this fix: every '-'-leading id was polled forever, 2026-11-16).
set -u; cd "$(dirname "$0")/.."; P=${PYTHON:-python3}; bad=0
ok() { echo "ok   $1"; }; no() { echo "FAIL $1"; bad=1; }
o=$($P -B scripts/cache-submit.py --status=-g53Q9c1K-LEPhD4Utf --poll 0 2>&1); r=$?
[ $r -ne 0 ] && echo "$o" | grep -q -- "--status needs --key" && ok "--status=<id starting with ->: parsed (fails later only for the missing --key)" || no "--status=-id: rc $r: $(echo "$o" | tail -1)"
o=$($P -B scripts/cache-submit.py --status -g53Q9c1K-LEPhD4Utf --poll 0 2>&1); r=$?
[ $r -eq 2 ] && echo "$o" | grep -q "expected one argument" && ok "NEG --status <id starting with -> as two words: argparse refuses it (why the builder uses =)" || no "NEG two-word form: rc $r: $(echo "$o" | tail -1)"
grep -q -- '--status="$(cut -f1 "$fp")"' modules/config/community/solnix-builder.sh && ok "solnix-builder.sh polls with --status=<id>" || no "solnix-builder.sh still passes --status <id> as two words"
# A leaf whose references are all published plans READY without any flag (cache-promote.sh re-stages published refs):
# a one-leaf file:// cache, with the network (published) and the store (drv-gate) stubbed; its reference is published.
T=$(mktemp -d); trap 'find "$T" -depth -delete' EXIT
o=$($P -B - "$T" 2>&1 <<'PY'
import hashlib, importlib.util, lzma, os, sys
T = sys.argv[1]; sys.argv = ["cache-submit.py", "--cache-dir", T, "--recipes", T + "/r.tsv"]
spec = importlib.util.spec_from_file_location("cs", "scripts/cache-submit.py"); cs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cs)
leaf, ref = "/nix/store/" + "a" * 32 + "-leaf", "/nix/store/" + "b" * 32 + "-ref"
nar = b"fixture nar"; xz = lzma.compress(nar, format=lzma.FORMAT_XZ)
fh = cs.nix32(hashlib.sha256(xz).digest()); os.mkdir(T + "/nar"); open(f"{T}/nar/{fh}.nar.xz", "wb").write(xz)
open(T + "/" + "a" * 32 + ".narinfo", "w").write(
    f"StorePath: {leaf}\nURL: nar/{fh}.nar.xz\nCompression: xz\nFileHash: sha256:{fh}\nFileSize: {len(xz)}\n"
    f"NarHash: sha256:{cs.nix32(hashlib.sha256(nar).digest())}\nNarSize: {len(nar)}\nReferences: {os.path.basename(ref)}\n")
open(T + "/r.tsv", "w").write("pname\tversion\turl\tsha256\tbuildsys\tdeps\tflags\tsystem\tout\tdebug\n"
                              f"leaf\t1\t-\t-\tmake\t\t\tx86_64-solaris\t{leaf}\t\n")
cs.published = lambda p: p == ref
cs.drv_gate_leaf = lambda f, mode="--leaf": None
cs.main()
PY
)
echo "$o" | grep -q "^READY .*-leaf  1 refs, all published" && ok "a leaf with published references plans READY (no --with-refs)" || no "refs leaf: $(echo "$o" | grep -- -leaf)"
[ $bad = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"; exit $bad
