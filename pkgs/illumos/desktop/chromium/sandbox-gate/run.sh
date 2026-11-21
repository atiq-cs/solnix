#!/bin/bash
# run.sh <c++ compiler>: build the illumos sandbox gate and run it both ways.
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

# The engine is the same file Chromium builds (solaris/new/ mirrors the tree).
"$CXX" -std=c++20 -O2 -Wall -Wextra -Werror -D__EXTENSIONS__ \
  -I "$here/../solaris/new" -static-libstdc++ -static-libgcc \
  "$here/../solaris/new/sandbox/policy/solaris/solaris_sandbox.cc" \
  "$here/gate.cc" -lsocket -lnsl -o "$out"

status=0
"$out" || status=1
"$out" --no-drop || status=1
rm -f "$out"
exit $status
