#!/usr/bin/env bash
# test-mmap-hint-brk.sh: regression check for scripts/patches/0021-mmap-hint-stock-choose-addr.patch.  A hinted mmap
# below the brk heap must not land at the brk end (it did with 0015 alone, so node died with std::bad_alloc).  Runs ON
# illumos, against the RUNNING kernel.  Builds scripts/test-mmap-hint-brk.c as a non-PIE executable (or uses
# $HINTBRK_BIN) and runs it 6 times.  Exit 0 iff every run PASSes; a kernel without 0021 FAILs every run.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -s)" = SunOS ] || { echo "SKIP: needs illumos"; exit 0; }
T=$(mktemp -d /tmp/test-hintbrk.XXXXXX); trap 'find "$T" -depth -delete' EXIT
B=${HINTBRK_BIN:-}
if [ -z "$B" ]; then
  cc=${CC:-$(command -v gcc || command -v cc)} || { echo "FAIL: no C compiler (set CC or HINTBRK_BIN)"; exit 1; }
  B=$T/hintbrk
  "$cc" -O2 -no-pie -o "$B" "$here/test-mmap-hint-brk.c" || { echo "FAIL: cannot build the test"; exit 1; }
fi
echo "kernel $(uname -v)"
fails=0
for i in 1 2 3 4 5 6; do  # no seq(1) on a solnix host
  rc=0; "$B" || rc=$?
  [ $rc -le 1 ] || { echo "FAIL: run $i: setup error rc=$rc"; exit 1; }
  fails=$((fails + rc))
done
[ $fails = 0 ] || { echo "FAIL: $fails/6 runs could not grow brk"; exit 1; }
echo "PASS: 6/6"
