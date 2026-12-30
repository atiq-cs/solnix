#!/usr/bin/env bash
# test-segvn-reserve.sh: regression check for scripts/patches/0028-segvn-peek-anon-slots.patch and
# scripts/patches/0029-segvn-setprot-split-large-segment.patch.  A 1.28 TB PROT_NONE MAP_NORESERVE reservation (V8's
# pointer cage) must not cost kernel memory in proportion to its size when one page of it is opened up, when its
# protection changes as a whole, or when /proc reads its map (pmap), msync() covers it, or an mprotect() walks a
# segment with vpages; random mprotect()s that split a reservation must keep protections and data right, also in a
# forked child.  Then scripts/test-segvn-split.c checks what the split and the anon walks must keep right: the swap
# reservation and locked memory across splits, the /proc/self/as and watchpoint callers, a MAP_PRIVATE file
# mapping, fork + COW, threads faulting during the walks, the segment count, and MAP_SHARED anon.  Runs ON illumos,
# against the RUNNING kernel.  Builds both programs (or uses $SEGVN_RESERVE_BIN and $SEGVN_SPLIT_BIN); when run
# as root, the reserve test runs as an unprivileged user and the split test as root (its mlock case needs
# proc_lock_memory).  Exit 0 iff every case PASSes; a kernel without 0028 and 0029 FAILs the vpage, whole-range
# mprotect, map/xmap, msync and vpage-mprotect cases, and the split test's file-mapping and MAP_SHARED chunk cases
# and its segment-count case.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -s)" = SunOS ] || { echo "SKIP: needs illumos"; exit 0; }
T=$(mktemp -d /tmp/test-segvn-reserve.XXXXXX); trap 'find "$T" -depth -delete' EXIT
chmod 755 "$T"
B=${SEGVN_RESERVE_BIN:-} S=${SEGVN_SPLIT_BIN:-}
if [ -z "$B" ] || [ -z "$S" ]; then
  cc=${CC:-$(command -v gcc || command -v cc)} || { echo "FAIL: no C compiler (set CC or SEGVN_*_BIN)"; exit 1; }
fi
if [ -z "$B" ]; then
  B=$T/segvn-reserve
  "$cc" -O2 -m64 -o "$B" "$here/test-segvn-reserve.c" -lkstat || { echo "FAIL: cannot build the test"; exit 1; }
fi
if [ -z "$S" ]; then
  S=$T/segvn-split
  "$cc" -O2 -m64 -o "$S" "$here/test-segvn-split.c" -lkstat -lpthread || { echo "FAIL: cannot build the test"; exit 1; }
fi
echo "kernel $(uname -v)"
run=("$B" "${1:-1311}")
# The kstats are system-wide; a second user's allocations are noise, so run alone on a quiet host.
[ "$(id -u)" = 0 ] && run=(su nobody -c "${run[*]}")
rc=0; "${run[@]}" || rc=$?
# The split test's file case maps a sparse 4 GB file (16 MB written, unlinked at once) on a disk filesystem,
# not tmpfs; its thread case runs for 60 s.
src=0; "$S" "${SEGVN_SPLIT_DIR:-/var/tmp}" 60 || src=$?
[ $rc -le 1 ] && [ $src -le 1 ] || { echo "FAIL: setup error rc=$rc/$src"; exit 1; }
[ $rc = 0 ] && [ $src = 0 ] || { echo "FAIL: see the FAIL lines above"; exit 1; }
echo "PASS: every case"
