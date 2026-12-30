#!/bin/bash
# run.sh <c++ compiler>: build the illumos sandbox gate and run it both ways.
# Use the clang and lld Chromium builds with (illumos ld can't link a PIE), for
# example: run.sh "<clang-wrapper>/bin/clang++ -fuse-ld=lld".
#
# The sandboxed run must deny every forbidden operation its profile doesn't
# keep a privilege for, and the negative control (--no-drop) must allow them
# all; either failing fails the gate.  Run as an ordinary user: root holds
# privileges beyond the basic set, so it would pass the control and prove
# nothing about the drop.
set -euo pipefail

CXX=${1:?usage: run.sh <c++ compiler>}
here=$(cd "$(dirname "$0")" && pwd)
out=${TMPDIR:-/var/tmp}/sandbox-gate.$$

if [ "$(id -u)" = 0 ]; then
  echo "run.sh: run the gate as an ordinary user, not root" >&2
  exit 2
fi

# The engine is the same file Chromium builds (solaris/new/ mirrors the tree),
# with the defines Chromium builds it with (XPG4v2 gives msghdr its
# msg_control).
# PIE, as Chromium's binaries are: the kernel lays out a PIE differently (its
# brk heap starts at PAGESIZE), and a secflag can break one and not the other.
# shellcheck disable=SC2086 # CXX may carry flags
$CXX -std=c++20 -O2 -Wall -Wextra -Werror -D_XOPEN_SOURCE=700 -D__EXTENSIONS__ -fPIE -pie \
  -I "$here/../solaris/new" \
  "$here/../solaris/new/sandbox/policy/solaris/solaris_sandbox.cc" \
  "$here/gate.cc" -lsocket -lnsl -o "$out"

status=0
"$out" || status=1
"$out" --no-drop || status=1
rm -f "$out"
exit $status
