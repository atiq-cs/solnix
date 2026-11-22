#!/usr/bin/env bash
# test-afunix-pollout.sh: regression check for scripts/patches/0022-tl-lowat-equals-hiwat-pollout.patch.  A writer
# waiting for POLLOUT on a full AF_UNIX stream socket must wake when another thread drains the peer once, by poll(2),
# /dev/poll and event ports, and a blocking write(2) must complete; pipes and TCP loopback are checked the same way as
# controls.  Runs ON illumos, against the RUNNING kernel.  Builds scripts/test-afunix-pollout.c (or uses
# $AFPOLLOUT_BIN) and runs it 3 times.  Exit 0 iff every case of every run PASSes; a kernel without 0022 FAILs the
# four AF_UNIX cases of every run.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -s)" = SunOS ] || { echo "SKIP: needs illumos"; exit 0; }
T=$(mktemp -d /tmp/test-afpollout.XXXXXX); trap 'find "$T" -depth -delete' EXIT
B=${AFPOLLOUT_BIN:-}
if [ -z "$B" ]; then
  cc=${CC:-$(command -v gcc || command -v cc)} || { echo "FAIL: no C compiler (set CC or AFPOLLOUT_BIN)"; exit 1; }
  B=$T/afpollout
  "$cc" -O2 -o "$B" "$here/test-afunix-pollout.c" -lsocket -lnsl || { echo "FAIL: cannot build the test"; exit 1; }
fi
echo "kernel $(uname -v)"
fails=0
for i in 1 2 3; do  # no seq(1) on a solnix host
  rc=0; "$B" || rc=$?
  [ $rc -le 1 ] || { echo "FAIL: run $i: setup error rc=$rc"; exit 1; }
  fails=$((fails + rc))
done
[ $fails = 0 ] || { echo "FAIL: $fails/3 runs had a case without its POLLOUT wakeup"; exit 1; }
echo "PASS: 3/3"
