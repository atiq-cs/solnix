#!/usr/bin/env bash
# test-driver-db.sh -- self-check for pkgs/illumos/data/drivers (the /etc driver database gen.py renders from
# gate-drivers.txt).  Wants: gen.py reproduces the committed files byte for byte, no alias is bound twice (the kernel
# logs "Driver alias ... conflicts" for each one at boot), and an action behind a pkg(5) variant gen.py has no
# default for fails the render instead of landing silently.  No illumos, no nix: bash + python3.
set -u
H=$(cd "$(dirname "$0")/.." && pwd)
DATA="${1:-$H/pkgs/illumos/data}"
W=$(mktemp -d "${TMPDIR:-/tmp}/drvdb.XXXXXX"); trap 'find "$W" -mindepth 1 -delete; rmdir "$W"' EXIT
FAILED=; ok() { echo "PASS  $1"; }; bad() { echo "FAIL  $1"; FAILED=1; }

# A copy of the data dir, so gen.py's output never touches the checkout.
cp -R "$DATA" "$W/data"
( cd "$W/data/drivers" && python3 gen.py > /dev/null ) || bad "gen.py runs"
if diff -r "$DATA/drivers" "$W/data/drivers" > /dev/null; then ok "gen.py reproduces the committed files"
else bad "gen.py output differs from the committed files (rerun it and commit)"; fi

dups=$(awk '{print $2}' "$DATA/drivers/driver_aliases" | sort | uniq -d)
if [ -z "$dups" ]; then ok "no alias bound twice in driver_aliases"
else bad "aliases bound twice: $(echo "$dups" | wc -l | tr -d ' '), e.g. $(echo "$dups" | head -1)"; fi
cdups=$(sort "$DATA/drivers/driver_classes" | uniq -d)
if [ -z "$cdups" ]; then ok "no repeated driver_classes line"; else bad "repeated driver_classes lines: $cdups"; fi

# An unknown variant must stop the render.
printf 'driver name=fakedrv alias=pci1234,5678 variant.fake.thing=true\n' >> "$W/data/gate-drivers.txt"
if ( cd "$W/data/drivers" && python3 gen.py > "$W/unk.out" 2>&1 ); then
  bad "an action behind an unknown variant rendered"
else
  if grep -q 'variant.fake.thing' "$W/unk.out"; then ok "an unknown variant fails gen.py, naming it"
  else bad "gen.py failed without naming the variant: $(head -1 "$W/unk.out")"; fi
fi
if [ -n "$FAILED" ]; then echo "SOME FAILED"; exit 1; fi
echo "ALL PASS"
