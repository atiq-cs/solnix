#!/bin/sh
# selftest.sh BINDIR [NOOP-EXEC [PROBE]] -- the checks the build runs (and a host can rerun) on solnix-sandbox-exec.
#  1. sandboxed: the probe reads the brokered fd, an open() of another file fails with EACCES, and E and L are empty.
#  2. control: the same probe run directly opens the file (so EACCES in 1 comes from the drop, not the file).
#  3. fail closed: NOOP-EXEC (a launcher built against a drop object that doesn't drop) must refuse to run the child.
#  4. the environment: only --setenv names reach the child.
set -eu
B=$1; NOOP=${2:-}; P=${3:-$B/sandbox-probe}
T=${TMPDIR:-/var/tmp}/sbx-selftest.$$; mkdir -p "$T"
printf 'brokered data\n' > "$T/in"; printf 'secret\n' > "$T/other"
fail() { echo "selftest FAIL: $*" >&2; exit 1; }

out=$("$B/solnix-sandbox-exec" --fd 5 -- "$P" 5 "$T/other" 5<"$T/in") || fail "sandboxed run rc=$?"
echo "sandboxed: $out"
[ "$out" = "read 14 open EACCES E=none L=none" ] || fail "sandboxed: $out"

out=$("$P" 5 "$T/other" 5<"$T/in")
echo "control:   $out"
case $out in "read 14 open ok "*) ;; *) fail "control: $out" ;; esac

if [ -n "$NOOP" ]; then
  if out=$("$NOOP" --fd 5 -- "$P" 5 "$T/other" 5<"$T/in" 2>&1); then fail "no-op drop ran: $out"; fi
  echo "no-op drop refused: $out"
  case $out in *"did not drop"*) ;; *) fail "no-op drop: $out" ;; esac
fi

env=$(SECRET=1 "$B/solnix-sandbox-exec" --setenv A b -- "$P" env) || fail "env run"
echo "env: $env"
[ "$env" = "A=b" ] || fail "environment leaked: $env"
rm -f "$T/in" "$T/other"; rmdir "$T"
echo "selftest PASS"
