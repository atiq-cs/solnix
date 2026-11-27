#!/usr/bin/env bash
# test-segvn-reserve.sh: regression check for scripts/patches/0028-segvn-peek-anon-slots.patch and
# scripts/patches/0029-segvn-setprot-split-large-segment.patch.  A 1.28 TB PROT_NONE MAP_NORESERVE reservation (V8's
# pointer cage) must not cost kernel memory in proportion to its size when one page of it is opened up, when its
# protection changes as a whole, or when /proc reads its map (pmap), msync() covers it, or an mprotect() walks a
# segment with vpages; random mprotect()s that split a reservation must keep protections and data right, also in a
# forked child.  Runs ON illumos, against the RUNNING kernel.  Builds scripts/test-segvn-reserve.c (or uses
# $SEGVN_RESERVE_BIN) and runs it as an unprivileged user when run as root.  Exit 0 iff every case PASSes; a kernel
# without 0028 and 0029 FAILs the vpage, whole-range mprotect, map/xmap, msync and vpage-mprotect cases.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -s)" = SunOS ] || { echo "SKIP: needs illumos"; exit 0; }
T=$(mktemp -d /tmp/test-segvn-reserve.XXXXXX); trap 'find "$T" -depth -delete' EXIT
chmod 755 "$T"
B=${SEGVN_RESERVE_BIN:-}
if [ -z "$B" ]; then
  cc=${CC:-$(command -v gcc || command -v cc)} || { echo "FAIL: no C compiler (set CC or SEGVN_RESERVE_BIN)"; exit 1; }
  B=$T/segvn-reserve
  "$cc" -O2 -m64 -o "$B" "$here/test-segvn-reserve.c" -lkstat || { echo "FAIL: cannot build the test"; exit 1; }
fi
echo "kernel $(uname -v)"
run=("$B" "${1:-1311}")
# The kstats are system-wide; a second user's allocations are noise, so run alone on a quiet host.
[ "$(id -u)" = 0 ] && run=(su nobody -c "${run[*]}")
rc=0; "${run[@]}" || rc=$?
case $rc in
  0) echo "PASS: every case" ;;
  1) echo "FAIL: see the FAIL lines above"; exit 1 ;;
  *) echo "FAIL: setup error rc=$rc"; exit 1 ;;
esac
