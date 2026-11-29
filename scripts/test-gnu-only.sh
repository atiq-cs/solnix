#!/usr/bin/bash
# test-gnu-only.sh [<system-path> ...] -- the GNU coreutils names base.nix adds to every system (timeout, stat,
# readlink, sha256sum, ...), and xz and perl, are on the system PATH and run, and the world's own ls/cp/dd/df are not
# replaced by GNU's.
# Run ON an illumos host; the default is the running system's /run/current-system/sw.  Negative control: a system path
# from before base.nix carried them (main 6c06714f's cloud-ec2 aly91nmj) FAILs, `timeout` with rc 127.  Exit 1 on any FAIL.
set -u
names="shred stat readlink realpath timeout truncate nproc seq tac sha1sum sha256sum sha512sum md5sum b2sum
  base64 numfmt stdbuf whoami"
rc=0
# ck <y-or-empty> <what> <got>: PASS when the first argument is y, else FAIL with what was seen.
ck() { if [ "$1" = y ]; then echo "PASS $2"; else echo "FAIL $2: $3"; fail=1; fi; }
for sp in "${@:-/run/current-system/sw}"; do
  echo "== $sp"
  fail=0
  for t in $names; do
    [ -e "$sp/bin/$t" ] || { echo "FAIL missing $t"; fail=1; }
  done
  # Only the system path on PATH, as /usr/bin (a link to sw/bin) gives every shell, cron job and `ssh host cmd`.
  out=$(PATH=$sp/bin timeout 5 sh -c 'echo ok' 2>&1)
  ck "$([ "$out" = ok ] && echo y)" "timeout 5 sh -c 'echo ok'" "$out"
  PATH=$sp/bin timeout 1 sleep 5; r=$?
  ck "$([ $r -eq 124 ] && echo y)" "timeout 1 sleep 5: rc 124" "rc $r"
  h=$(printf abc | PATH=$sp/bin sha256sum 2>&1 | cut -d' ' -f1)
  ck "$([ "$h" = ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad ] && echo y)" "sha256sum abc" "$h"
  # xz and perl, as NixOS has on every system (requiredPackages, defaultPackages).
  out=$(printf abc | PATH=$sp/bin xz | PATH=$sp/bin xzcat 2>&1)
  ck "$([ "$out" = abc ] && echo y)" "xz | xzcat round trip" "$out"
  out=$(PATH=$sp/bin perl -e 'print 6 * 7' 2>&1)
  ck "$([ "$out" = 42 ] && echo y)" "perl -e 'print 6 * 7'" "$out"
  # The names GNU shares with the world stay the world's (no readlink(1) on an older system: ls -l).
  for t in ls cp dd df; do
    case "$(ls -l "$sp/bin/$t")" in *coreutils*) echo "FAIL $t is GNU's"; fail=1 ;; esac
  done
  if [ $fail -eq 0 ]; then echo "PASS $sp"; else echo "FAIL $sp"; rc=1; fi
done
exit $rc
