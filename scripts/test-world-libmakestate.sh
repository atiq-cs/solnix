#!/usr/bin/bash
# test-world-libmakestate.sh <world> ... -- a world's libmakestate.so.1 (both ABIs) needs no library and names no search
# path: no NEEDED, no SYMINFO, no RUNPATH, no RPATH.  dmake hands it to every ld it runs (SGS_SUPPORT), and with its own
# NEEDED libc.so.1 it mapped a second libc into an ld built on another libc, which SIGSEGVed at exit (kstore2, OI's
# /usr/bin/ld, rc 139).  mk-proto-world.nix strips those entries; this keeps a later world from bringing them back.
# Reads ELF headers only: elfdump on illumos, readelf elsewhere.  Negative control: the served world
# /nix/store/7nwwdl3swa9q6hf2y2wpx4qry5wn8wkf-illumos-userland FAILs (NEEDED libc.so.1, RUNPATH, RPATH, SYMINFO).
# Exit 1 on any FAIL, 2 on usage.
set -u
[ $# -ge 1 ] || { echo "usage: $0 <world store path> ..." >&2; exit 2; }

# tags <file>: the file's dynamic-section tag names, one per line.
tags() {
  if command -v elfdump > /dev/null; then
    elfdump -d "$1" | awk '$1 ~ /^\[[0-9]+\]$/ { print $2 }'
  else
    readelf -d "$1" | sed -n 's/^ *0x[0-9a-f]* (\([A-Z0-9_]*\)).*/\1/p'
  fi
}

rc=0
for w in "$@"; do
  for f in "$w/usr/lib/libmakestate.so.1" "$w/usr/lib/amd64/libmakestate.so.1"; do
    if [ "$(od -An -tx1 -N4 "$f" 2>/dev/null | tr -d ' \n')" != 7f454c46 ]; then
      echo "FAIL $f: not an ELF file"; rc=1; continue
    fi
    t=$(tags "$f")
    # SONAME proves the dynamic section was read, so an empty list below is not a parse failure.
    if ! echo "$t" | grep -qx SONAME; then
      echo "FAIL $f: no SONAME in the dynamic section (unreadable?)"; rc=1; continue
    fi
    bad=$(echo "$t" | grep -xE 'NEEDED|SYMINFO|RUNPATH|RPATH' | sort -u | tr '\n' ' ')
    if [ -n "$bad" ]; then
      echo "FAIL $f: has $bad"; rc=1
    else
      echo "PASS $f: no NEEDED, SYMINFO, RUNPATH or RPATH"
    fi
  done
done
exit $rc
