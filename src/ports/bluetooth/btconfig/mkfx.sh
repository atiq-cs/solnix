#!/bin/sh
# mkfx.sh <transcript>: write btfx_fx.inc, the units btfx compiles in (solnix, new code).
#   btfx0  the transcript as it is: up, -v, inquiry with 2 results and their names, down
#   btfx1  NEG: the Intel gate reads image type 01 (bootloader): up must fail ENODEV and send no HCI_Reset
#   btfx2  NEG: the inquiry's Command Status is 0x0c: inquiry must fail EIO
#   btfx3  NEG: the first Remote Name Request never completes: btconfig's request must time out
# btfx2 and btfx3 drop the -v section, so `up` then `inquiry` is their whole script. Each variant
# must differ from the transcript it came from, or the generator fails (a sabotage that changed
# nothing would test nothing).
set -eu
src=$1
work=$(mktemp -d "${TMPDIR:-/tmp}/btfx.XXXXXX")
trap 'find "$work" -depth -delete' EXIT
nov() {	# the transcript without the -v section
	awk '/^# btconfig -v/ {skip = 1} /^# btconfig btfx0 inquiry/ {skip = 0} !skip' "$1"
}
sed -E '/^E [^ ]+ 0e....05fc00/s/1c0103/1c0101/' "$src" > "$work/btfx1.hcx"
nov "$src" | awk '/^C 010405/ {print; print "E +1 0f040c010104"; exit} {print}' > "$work/btfx2.hcx"
nov "$src" | awk '/^E [^ ]+ 07ff00/ && !done {done = 1; next} {print}' > "$work/btfx3.hcx"
for v in btfx1 btfx2 btfx3; do
	if cmp -s "$src" "$work/$v.hcx"; then echo "mkfx: $v is the same as $src" >&2; exit 1; fi
done
cp "$src" "$work/btfx0.hcx"
awk -f hcx2c.awk "$work/btfx0.hcx" "$work/btfx1.hcx" "$work/btfx2.hcx" "$work/btfx3.hcx"
