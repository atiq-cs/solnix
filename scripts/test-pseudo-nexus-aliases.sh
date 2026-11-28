#!/usr/bin/env bash
# test-pseudo-nexus-aliases.sh -- every child nexus a solnix patch adds to pseudo.conf (0015's zfdnex) must be an
# alias of pseudo in the committed driver_aliases, as the gate's own zconsnex is.  devcfg.c binds a .conf node by its
# name, so a name with no major logs "init_spec_child: parent=pseudo, bad spec (<name>)" at boot and the node never
# exists: without zfdnex an lx zone gets no zfd devices.  No illumos, no nix: bash + grep.
set -u
H=$(cd "$(dirname "$0")/.." && pwd)
DB="${1:-$H/pkgs/illumos/data/drivers}"
FAILED=; ok() { echo "PASS  $1"; }; bad() { echo "FAIL  $1"; FAILED=1; }

names=$(grep -h '^+name="[^"]*" parent="/pseudo"' "$H"/scripts/patches/*.patch |
        sed 's/^+name="\([^"]*\)".*/\1/' | sort -u)
# Guards the scan itself: an empty list would pass every check below.
if echo "$names" | grep -qx zfdnex; then ok "the patches add zfdnex to pseudo.conf"; else bad "no patch names zfdnex"; fi
for n in zconsnex $names; do
  if grep -qx "pseudo \"$n\"" "$DB/driver_aliases"; then ok "$n is an alias of pseudo"
  else bad "$n has no pseudo alias in driver_aliases (bad spec at boot)"; fi
done
if [ -n "$FAILED" ]; then echo "SOME FAILED"; exit 1; fi
echo "ALL PASS"
