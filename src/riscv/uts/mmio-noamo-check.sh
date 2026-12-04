#!/usr/bin/env bash
# mmio-noamo-check.sh OBJDUMP IMAGE -- fail if any device-register accessor in
# IMAGE (mmio.c's mmio_read*/mmio_write*) contains an AMO or an LR/SC.
#
# RISC-V lets a platform refuse AMOs to I/O regions (the PMA "AMO class"), and
# at least one shipping PCIe host (the UR-DP1000) faults on them. A register
# accessor that a compiler or an edit turned into amoswap would boot fine
# under QEMU and fault on hardware, so this runs on every build-unix.sh link.
#
# It also fails when no accessor is found at all, so a rename can't turn the
# check into a silent pass. Exits 0 on success, 1 on a violation or no
# accessors.
set -euo pipefail
OBJDUMP="$1"
IMAGE="$2"

DIS="$("$OBJDUMP" -d --no-show-raw-insn "$IMAGE")"
# Keep only the bodies of mmio_read*/mmio_write*: a new symbol header ends one.
BODIES="$(printf '%s\n' "$DIS" | awk '
	/^[0-9a-f]+ <mmio_(read|write)[0-9]+>:$/ { f = 1; print; next }
	/^[0-9a-f]+ <[^.]/ { f = 0 }
	f')"
NFUNC="$(printf '%s\n' "$BODIES" | grep -c '^[0-9a-f]* <mmio_' || true)"
if [ "$NFUNC" -eq 0 ]; then
	echo "mmio-noamo-check: FAIL: no mmio_read*/mmio_write* in $IMAGE" >&2
	exit 1
fi
BAD="$(printf '%s\n' "$BODIES" | grep -E '[[:space:]](amo[a-z]+|lr|sc)\.[wd]' || true)"
if [ -n "$BAD" ]; then
	echo "mmio-noamo-check: FAIL: AMO or LR/SC in a device accessor:" >&2
	printf '%s\n' "$BAD" >&2
	exit 1
fi
echo "mmio-noamo-check: OK: $NFUNC accessors, no AMO or LR/SC"
