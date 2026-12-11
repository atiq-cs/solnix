#!/usr/bin/env bash
# test-axf-rx-bound.sh SRC [--expect-unpatched]: regression check for
# scripts/patches/0048-axf-rx-bound-packet-len.patch.  Extracts
# axf_rx_make_packet() from SRC's axf_usbgem.c, compiles it with
# scripts/axf-rx-test/{arx.c,shim.h} as a userland program, and runs it on
# synthetic AX88772 bulk-in frames (a runt, a short transfer, and a header
# that claims a length past the delivered bytes).  The frames sit against a
# PROT_NONE guard page, so a parse that walks b_rptr off the end faults the
# same way the kernel page-faults.
#
# Patched tree (default): every malformed frame is dropped (axf_rx_make_packet
# returns NULL and bumps errrcv) and the program exits 0.
# With --expect-unpatched (the negative control, run on the bare gate tree):
# the oversized-claim frame walks into the guard page and the program dies on
# SIGSEGV, so it exits non-zero; this script then confirms the crash.
#
# Runs on any host with a C compiler; exit 0 iff the expectation holds.
set -euo pipefail

here=${AXF_RX_DIR:-$(cd "$(dirname "$0")" && pwd)/axf-rx-test}
src=${1:?usage: $0 <illumos-gate tree> [--expect-unpatched]}
mode=${2:-patched}
axf=$src/usr/src/uts/common/io/axf/axf_usbgem.c
[ -f "$axf" ] || { echo "FAIL: no axf_usbgem.c under $src"; exit 1; }

T=$(mktemp -d "${TMPDIR:-/tmp}/axfrx.XXXXXX")
trap 'chmod -R u+w "$T" 2>/dev/null; find "$T" -mindepth 1 -delete 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT

# Extract axf_rx_make_packet() verbatim: from the definition line up to the
# first line that is a lone "}" in the first column (the function's close).
awk '
	/^axf_rx_make_packet\(struct usbgem_dev \*dp, mblk_t \*mp\)$/ { grab = 1 }
	grab && prev ~ /^static mblk_t \*$/ { print prev }
	grab { print }
	grab && /^}$/ { exit }
	{ prev = $0 }
' "$axf" > "$T/fn.c"

# The static qualifier would hide the symbol from arx.c; drop it for the test.
sed -i 's/^static mblk_t \*$/mblk_t */' "$T/fn.c"

lines=$(wc -l < "$T/fn.c")
[ "$lines" -ge 40 ] || { echo "FAIL: extracted only $lines lines, parse of axf_usbgem.c changed"; exit 1; }

cc=${CC:-gcc}
# -fno-strict-aliasing matches the kernel build; -g keeps the SEGV diagnosable.
"$cc" -std=gnu99 -O1 -g -fno-strict-aliasing -w \
	-include "$here/shim.h" -I"$here" \
	-o "$T/arx" "$here/arx.c" "$T/fn.c" \
	|| { echo "FAIL: cannot build arx"; exit 1; }

rc=0
"$T/arx" > "$T/out" 2>&1 || rc=$?
cat "$T/out"

if [ "$mode" = --expect-unpatched ]; then
	# The unpatched parse must crash (SIGSEGV = 139) or otherwise fail.
	if [ "$rc" -eq 0 ]; then
		echo "FAIL: the unpatched tree did not fault on the oversized frame"
		exit 1
	fi
	echo "PASS: unpatched tree faults on the oversized frame (rc=$rc), the bug"
	exit 0
fi

[ "$rc" -eq 0 ] || { echo "FAIL: patched parse did not handle every frame (rc=$rc)"; exit 1; }
grep -q '^PASS:' "$T/out" || { echo "FAIL: no PASS line"; exit 1; }
echo "PASS: patched axf drops every malformed frame without faulting"
