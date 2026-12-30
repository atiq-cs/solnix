#!/usr/bin/env bash
# test-forbidnullmap-pie.sh: regression check for scripts/patches/0030-elfexec-pie-brk-above-forbidnullmap.patch.  A
# position-independent executable's malloc must work under security-flags forbidnullmap (and aslr,forbidnullmap): the
# kernel used to start a PIE's brk heap at PAGESIZE, inside the 64 KB the flag refuses, so every brk() failed ENOMEM.
# Runs ON illumos, against the RUNNING kernel.  Builds scripts/test-forbidnullmap-pie.c as a PIE with clang + lld
# (illumos ld makes no PIE), or uses $FNMPIE_BIN.  Exit 0 iff all three modes PASS; a kernel without 0030 FAILs the
# two forbidnullmap modes (sbrk(0)=0x1000, malloc NULL); the mode with no flags is the control and passes on both.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -s)" = SunOS ] || { echo "SKIP: needs illumos"; exit 0; }
T=$(mktemp -d /tmp/test-fnmpie.XXXXXX); trap 'find "$T" -depth -delete' EXIT
B=${FNMPIE_BIN:-}
if [ -z "$B" ]; then
  cc=${CC:-$(command -v clang)} || { echo "FAIL: no clang (set CC to a clang with lld, or FNMPIE_BIN)"; exit 1; }
  B=$T/fnmpie
  "$cc" -O2 -fPIE -pie -fuse-ld=lld -o "$B" "$here/test-forbidnullmap-pie.c" || { echo "FAIL: cannot build the test"; exit 1; }
fi
elfdump -e "$B" | grep -q 'e_type:.*ET_DYN' || { echo "FAIL: $B is not a PIE (ET_DYN)"; exit 1; }
echo "kernel $(uname -v)"
fails=0
for flags in "" forbidnullmap aslr,forbidnullmap; do
  rc=0
  if [ -z "$flags" ]; then out=$("$B") || rc=$?; else out=$(psecflags -s "$flags" -e "$B") || rc=$?; fi
  if [ $rc = 0 ]; then echo "PASS ${flags:-none}: $out"; else echo "FAIL ${flags:-none}: $out"; fails=$((fails + 1)); fi
done
[ $fails = 0 ] || { echo "FAIL: $fails/3 modes could not grow the heap"; exit 1; }
echo "PASS: 3/3"
