#!/usr/bin/env bash
# test-early-pam.sh -- the early slice must carry the PAM modules init opens.  init (32-bit) closes a dead utmpx session
# with pam_start("init") + pam_close_session (cmd/init/init.c notify_pam_dead), and patch 0019 has a libpam open its
# modules under the root it was itself installed under, with no fallback to the booted system's.  Wants: init binds the
# slice's own libpam, and every module of pam.conf's "init" or "other" session stack exists under that libpam's root,
# is 32-bit, and binds the same libpam and libc as init (one libc per process).  Runs ON illumos, against a built
# slice:  test-early-pam.sh <illumos-early store path> [pam.conf]
set -u
H=$(cd "$(dirname "$0")/.." && pwd)
E="${1:?usage: test-early-pam.sh <illumos-early store path> [pam.conf]}"; CONF="${2:-$H/modules/config/pam.conf.stock}"
[ "$(uname -s)" = SunOS ] || { echo "SKIP: needs illumos"; exit 0; }
FAILED=; ok() { echo "PASS  $1"; }; bad() { echo "FAIL  $1"; FAILED=1; }
bound() { ldd "$1" 2>/dev/null | awk -v l="$2" '$1 == l { print $3 }'; }   # the path ld.so.1 binds soname $2 to
# shellcheck disable=SC2012  # illumos has no readlink(1); install-be.sh's rl() reads ls -l the same way
target() { local t; t=$(ls -ld "$1" | sed -n 's/.* -> //p'); case $t in /*) echo "$t";; *) echo "$(dirname "$1")/$t";; esac; }

pam=$(bound "$E/sbin/init" libpam.so.1); libc=$(bound "$E/sbin/init" libc.so.1)
case $pam in "$E"/*) ok "init binds the slice's libpam ($pam)";; *) bad "init's libpam is not the slice's: '$pam'";; esac
# 0019's root: the resolved libpam, less its file name and its install dir (/lib for the 32-bit one).
real=$pam; [ -h "$real" ] && real=$(target "$real")
root=${real%/lib/libpam.so.1}
[ "$root" != "$real" ] || bad "init's libpam does not resolve to <root>/lib/libpam.so.1: $real"

mods=$(awk '($1 == "init" || $1 == "other") && $2 == "session" { print $4 }' "$CONF" | sort -u)
[ -n "$mods" ] || bad "no init or other session module in $CONF"
for m in $mods; do
  f="$root/usr/lib/security/$m"
  if [ ! -f "$f" ]; then bad "$m is not in the slice ($f)"; continue; fi
  if file "$f" | grep -q 'ELF 32-bit'; then ok "$m is in the slice, 32-bit"; else bad "$m is not 32-bit: $(file "$f")"; fi
  if [ "$(bound "$f" libpam.so.1)" = "$pam" ] && [ "$(bound "$f" libc.so.1)" = "$libc" ]; then
    ok "$m binds init's libpam and libc"
  else
    bad "$m binds libpam '$(bound "$f" libpam.so.1)' libc '$(bound "$f" libc.so.1)', init binds '$pam' '$libc'"
  fi
done
if [ -n "$FAILED" ]; then echo "SOME FAILED"; exit 1; fi
echo "ALL PASS"
