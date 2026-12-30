#!/usr/bin/bash
# fvote <drv>: build one derivation at its real store path on this host and append one vote line per
# output to /var/lib/fvote/votes.tsv.  This host is the (f) builder-kernel-leak voter (stock
# OpenIndiana kernel): it votes, it never publishes.  It holds no signing or submit key and never
# uploads a NAR.
#
# Caller contract:
#   - <drv> is a /nix/store/*.drv already valid in this store (import it from a builder with
#     `nix-store --export $(nix-store -qR <drv>) | ssh voter nix-store --import`).
#   - The drv's inputs are realised first, from cache.solnix.io where it serves them.  A
#     fixed-output input it doesn't serve (a source tarball, a Go vendor dir) is built here: its
#     hash is pinned, so where it comes from doesn't matter.
#   - The drv itself is built with substitution OFF, at its real path (not --check, whose scratch
#     path makes the (a) self-path difference).  An output already valid here is deleted first; if
#     it can't be deleted (something references it), fvote stops without a vote.
#   - A failed build writes no vote line (a missing vote, never a wrong one), exits non-zero and
#     names its log.
#
# Vote line (tab-separated, one per output):
#   builder  drv  output  outpath  narhash  uname_v  nproc  ram_mb  utc
set -euo pipefail

STATE=/var/lib/fvote
VOTES=$STATE/votes.tsv
# The x86 builders' own Nix 2.24.15 (fvote-setup.sh roots it).
NIX=/nix/store/bi4q4526irbakyi26a7nj2g6zi5hkdrq-nix-2.24.15/bin

die() { echo "fvote: $*" >&2; exit 1; }

[ $# -eq 1 ] || die "usage: fvote /nix/store/<hash>-<name>.drv"
# fvote-setup.sh writes the host's builder id; a vote line without one would name no builder.
BUILDER_ID=$(cat "$STATE/builder-id" 2> /dev/null) || BUILDER_ID=
[ -n "$BUILDER_ID" ] || die "$STATE/builder-id is missing or empty: run fvote-setup.sh <builder-id>"
D=$1
case "$D" in /nix/store/*.drv) ;; *) die "not a store .drv path: $D" ;; esac
# The store nix links the solnix libc; LD_LIBRARY_PATH (the bootstrap profile's) makes it load OI
# libs and crash.
unset LD_LIBRARY_PATH NIX_CONF_DIR
export PATH=$NIX:/usr/bin:/usr/sbin
nix-store -q --hash "$D" > /dev/null 2>&1 || die "$D is not valid in this store: import it first"
# A build that ran while /dev/null was a regular file (lx7-oi-host, 2026-11-26 21:51Z) may have read
# or written it: no vote from such a build.  Checked before and after.
[ -c /dev/null ] || die "/dev/null is not a character device: restore it before voting"

base=${D##*/}; base=${base%.drv}
mkdir -p "$STATE/logs" "$STATE/roots" "$STATE/work"
log=$STATE/logs/$base.$(date -u +%Y%m%dT%H%M%SZ).log
# Per-drv work files, so votes on different drvs can run at once.  NB: run one fvote per drv at a
# time.
plan=$STATE/work/$base.plan
echo "fvote: $D (log $log)" >&2

# Step 1: the drv's outputs and its inputs, from the drv itself.
nix derivation show "$D" > "$STATE/work/$base.json"
python3 - "$STATE/work/$base.json" > "$plan" <<'PY'
import json, sys
v = list(json.load(open(sys.argv[1])).values())[0]
for name, o in sorted(v["outputs"].items()):
    print("out", name, o["path"])
for drv, i in sorted(v["inputDrvs"].items()):
    outs = i["outputs"] if isinstance(i, dict) else i
    print("in", drv + "^" + ",".join(outs))
PY

# Step 2: realise the inputs (substitutes allowed).
mapfile -t ins < <(awk '$1 == "in" {print $2}' "$plan")
if [ ${#ins[@]} -gt 0 ]; then
	nix build --no-link "${ins[@]}" >> "$log" 2>&1 || die "inputs of $D did not realise ($log)"
fi

# Step 3: no output may be valid already, or the build would be skipped and the vote would describe
# an old copy. A re-vote first drops this drv's own roots (step 4 names them <drv
# base>[-<output>]).  The valid outputs go in one --delete, which orders them by reference (a -debug
# output refers to out).  keep-outputs is off for the delete only: nix.conf keeps it on (as the
# builders do), and the drv's own root would otherwise keep its outputs.
rm -f "$STATE/roots/$base" "$STATE/roots/$base"-*
mapfile -t valid < <(awk '$1 == "out" {print $3}' "$plan" | while read -r p; do
	nix-store -q --hash "$p" > /dev/null 2>&1 && echo "$p"; done)
if [ ${#valid[@]} -gt 0 ]; then
	nix-store --delete --option keep-outputs false "${valid[@]}" >> "$log" 2>&1 ||
		die "${valid[*]} valid here and can't be deleted ($log)"
fi

# Step 4: build at the real path, substitution off.  The outputs are rooted under $STATE/roots so a
# GC keeps them.
nix-store --realise "$D" --option substitute false --add-root "$STATE/roots/$base" >> "$log" 2>&1 ||
	die "build of $D failed: no vote ($log)"
[ -c /dev/null ] || die "/dev/null is not a character device after building $D: no vote ($log)"

# Step 5: one vote line per output.
kern=$(uname -v)
ncpu=$(psrinfo | wc -l | tr -d ' ')
ram=$(prtconf 2> /dev/null | awk '/^Memory size:/ {print $3}')
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
awk '$1 == "out" {print $2, $3}' "$plan" | while read -r name p; do
	h=$(nix-store -q --hash "$p")
	printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
		"$BUILDER_ID" "$D" "$name" "$p" "$h" "$kern" "$ncpu" "$ram" "$now" |
		tee -a "$VOTES"
done
