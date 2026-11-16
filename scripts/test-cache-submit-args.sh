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
[ $bad = 0 ] && echo "RESULT: PASS" || echo "RESULT: FAIL"; exit $bad
