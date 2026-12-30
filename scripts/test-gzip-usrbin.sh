#!/usr/bin/bash
# test-gzip-usrbin.sh [<system-path> ...] -- the gzip family base.nix puts in every system's /usr/bin (gzip, gunzip,
# zcat, gzcat): each is the solnix-gzip-usrbin farm's, its scripts run the store gzip whatever PATH says, and illumos
# tar's z modes work through it.  tar runs /usr/bin/gzcat (x, t) and /usr/bin/gzip (c) by absolute path, so the tar
# round trip runs in a chroot whose /usr/bin is the system path's bin (lofs, as install-be makes /usr/bin a link to
# sw/bin): it needs root.  Run ON an illumos host; the default is the running system's /run/current-system/sw.
# Built-in control: gzip's own zcat (the unpatched script, run from PATH) runs the decoy gzip, so the decoy check can
# see a PATH lookup.  Negative control: a system path from before base.nix carried the farm (main 08d8d5a8's
# cloud-ec2) FAILs, tar with "Could not stat /usr/bin/gzip".  Exit 1 on any FAIL.
set -u
rc=0
W=$(mktemp -d "${TMPDIR:-/var/tmp}/gzipchk.XXXXXX")
R=$W/root
umnt() { for m in usr/bin usr/lib lib etc dev nix/store; do umount "$R/$m" 2>/dev/null; done; }
trap 'umnt; find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
# ck <y-or-empty> <what> <got>: PASS when the first argument is y, else FAIL with what was seen.
ck() { if [ "$1" = y ]; then echo "PASS $2"; else echo "FAIL $2: $3"; fail=1; fi; }
printf 'alpha\n' > "$W/a"
mkdir -p "$W/decoy" && printf '#!/bin/sh\necho DECOY-gzip-ran\n' > "$W/decoy/gzip" && chmod 755 "$W/decoy/gzip"
for sp in "${@:-/run/current-system/sw}"; do
  echo "== $sp"
  fail=0
  for t in gzip gunzip zcat gzcat; do
    case "$(ls -l "$sp/bin/$t" 2>&1)" in *-solnix-gzip-usrbin/bin/$t) : ;; *) echo "FAIL $t is not the farm's: $(ls -l "$sp/bin/$t" 2>&1)"; fail=1 ;; esac
  done
  if [ $fail -eq 0 ]; then
    "$sp/bin/gzip" -c "$W/a" > "$W/a.gz"
    # A decoy gzip first on PATH, as a caller's PATH may hold anything: the farm's scripts must not run it.
    for c in zcat gzcat "gunzip -c"; do
      # shellcheck disable=SC2086 # $c is a command and its option
      out=$(PATH=$W/decoy:/usr/bin "$sp/bin/"$c "$W/a.gz" 2>&1)
      ck "$([ "$out" = alpha ] && echo y)" "$c a.gz with a decoy gzip on PATH" "$out"
    done
    out=$(PATH=$W/decoy "$sp/bin/gzcat" < "$W/a.gz" 2>&1)
    ck "$([ "$out" = alpha ] && echo y)" "gzcat < a.gz (tar's pipe) with only the decoy on PATH" "$out"
    # gzip's own package: sw/bin/gzip -> the farm's gzip -> <gzip>/bin/gzip.
    # shellcheck disable=SC2012 # no readlink(1) on an older system: ls -l, as test-gnu-only.sh
    g=$(ls -l "$(ls -l "$sp/bin/gzip" | sed 's/.* -> //')" | sed 's/.* -> //; s,/bin/gzip$,,')
    out=$(PATH=$W/decoy:/usr/bin "$g/bin/zcat" "$W/a.gz" 2>&1)
    ck "$([ "$out" = DECOY-gzip-ran ] && echo y)" "control: gzip's own zcat runs the decoy" "$out"
  fi
  # tar's z modes, with this system path as /usr/bin.
  if [ "$(id -u)" = 0 ]; then
    umnt; mkdir -p "$R/usr/bin" "$R/usr/lib" "$R/lib" "$R/etc" "$R/dev" "$R/nix/store" "$R/w/d" "$R/w/x"
    if ! { mount -F lofs -o ro /nix/store "$R/nix/store" && mount -F lofs -o ro "$sp/bin" "$R/usr/bin" &&
      mount -F lofs -o ro /lib "$R/lib" && mount -F lofs -o ro /usr/lib "$R/usr/lib" &&
      mount -F lofs -o ro /etc "$R/etc" && mount -F lofs /dev "$R/dev"; }; then echo "FAIL lofs mounts"; fail=1; fi
    echo hello > "$R/w/d/f"
    out=$(chroot "$R" /usr/bin/sh -c 'cd /w && /usr/bin/tar czf t.tgz d && cd x && /usr/bin/tar xzf ../t.tgz && cat d/f' 2>&1)
    ck "$([ "$out" = hello ] && echo y)" "tar czf, then tar xzf" "$out"
    out=$(chroot "$R" /usr/bin/sh -c 'cd /w && /usr/bin/tar tzf t.tgz' 2>&1 | tr '\n' ' ')
    ck "$([ "$out" = "d/ d/f " ] && echo y)" "tar tzf" "$out"
    umnt
  else
    echo "FAIL tar round trip: needs root (lofs and chroot)"; fail=1
  fi
  if [ $fail -eq 0 ]; then echo "PASS $sp"; else echo "FAIL $sp"; rc=1; fi
done
exit $rc
