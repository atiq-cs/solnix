#!/usr/bin/env bash
# test-one-world.sh -- self-check for make-installer-image.sh's one-world assertion: a closure with one illumos-userland
# out passes, one with two (the seed instance's, reached through a baked build tool) is FATAL. The block is extracted
# VERBATIM. Runs anywhere. Live negative control (an illumos build host): ONE_WORLD_TOPLEVEL=<toplevel> runs the same
# block on `nix-store -qR` of a real toplevel (main e5550c00's installer-live: FATAL, 2 outs).
set -u
SCRIPT="${1:-$(dirname "$0")/make-installer-image.sh}"
W=$(mktemp -d /tmp/oneworld.XXXXXX)
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=
awk '/^NWORLD=\$\(grep -c/,/^\[ "\$NWORLD" -le 1 \]/' "$SCRIPT" > "$W/block.sh"
grep -q NWORLD "$W/block.sh" && bash -n "$W/block.sh" || { echo "FAIL  extract: anchors moved"; exit 1; }
run() { # run <label> <expect ok|die> <closure-file>
  ( OUT="$W/$1"; cp "$3" "$OUT.closure"; die() { echo "DIE: $*"; exit 1; }; . "$W/block.sh"; echo REACHED-END ) > "$W/$1.out" 2>&1
  local got=die; grep -q '^REACHED-END' "$W/$1.out" && got=ok
  if [ "$got" = "$2" ]; then echo "PASS  $1 -> $got $(grep '^DIE:' "$W/$1.out" | cut -c1-80)"; else echo "FAIL  $1: expected $2, got $got"; FAILED=1; fi
}
S=/nix/store
printf '%s\n' "$S/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-illumos-userland" "$S/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-coreutils-9.12" \
  "$S/cccccccccccccccccccccccccccccccc-illumos-userland-dev" > "$W/one"
cp "$W/one" "$W/two"; echo "$S/dddddddddddddddddddddddddddddddd-illumos-userland" >> "$W/two"
grep -v userland "$W/one" > "$W/none"
run one-world ok "$W/one"
run no-world ok "$W/none"
run two-worlds die "$W/two"
grep -q 'aaaaaaaa dddddddd' "$W/two-worlds.out" && echo "PASS  the FATAL names both outs" || { echo "FAIL  the FATAL does not name both outs"; FAILED=1; }
if [ -n "${ONE_WORLD_TOPLEVEL:-}" ]; then
  nix-store -qR "$ONE_WORLD_TOPLEVEL" > "$W/real" || { echo "FAIL  nix-store -qR $ONE_WORLD_TOPLEVEL"; exit 1; }
  run "real-${ONE_WORLD_TOPLEVEL:11:8}" "${ONE_WORLD_EXPECT:-ok}" "$W/real"
fi
[ -z "$FAILED" ] && echo "ALL ONE-WORLD CHECKS PASS" || { echo "ONE-WORLD CHECKS FAILED"; exit 1; }
