#!/usr/bin/env bash
# test-hidparser-push-pop.sh SRC [--expect-unpatched]: regression check for
# scripts/patches/0031-hidparser-push-pop.patch.  Builds SRC's hidparser.c (an
# illumos-gate tree's usr/src/uts/common/io/usb/clients/hidparser) as a
# userland program (hidparser-test/hph.c with hidparser-test/shim.h) and runs
# it on the captured Wacom report descriptors in hidparser-test/corpus (39
# distinct of 110 Lenovo captures, linuxwacom/wacom-hid-descriptors 3dd4a3d4).
#
# Patched tree (default): every descriptor parses, and the Pop-first and
# Push-only descriptors parse without a crash.  With --expect-unpatched (the
# negative control, run on the bare gate tree): exactly the 12 descriptors
# that push globals before a main item fail, and the other 27 parse.  Runs on
# any host with gcc; exit 0 iff the expectation holds.
set -euo pipefail
# HPH_DIR: the hidparser-test directory (a Nix build passes its store copy)
here=${HPH_DIR:-$(cd "$(dirname "$0")" && pwd)/hidparser-test}
src=${1:?usage: $0 <illumos-gate tree> [--expect-unpatched]}
mode=${2:-patched}
uts=$src/usr/src/uts/common
[ -f "$uts/io/usb/clients/hidparser/hidparser.c" ] || { echo "FAIL: no hidparser.c under $src"; exit 1; }
# the headers come from a (read-only) store tree: make the copies writable so the cleanup can remove them
T=$(mktemp -d "${TMPDIR:-/tmp}/hph.XXXXXX"); trap 'chmod -R u+w "$T"; find "$T" -depth -delete' EXIT

# The headers hidparser.c includes that the shim stands in for are empty; the
# hid and hidparser headers come from the tree under test.
mkdir -p "$T/inc/sys/usb/usba" "$T/inc/sys/usb/clients"
for h in sys/usb/usbai.h sys/usb/usba/usbai_private.h sys/usb/usba/usbai_version.h sys/usb/usba.h sys/note.h; do
  : > "$T/inc/$h"
done
cp -r "$uts/sys/usb/clients/hid" "$uts/sys/usb/clients/hidparser" "$T/inc/sys/usb/clients/"
cc=${CC:-gcc}
"$cc" -std=gnu99 -O1 -w -include "$here/shim.h" -I"$T/inc" -o "$T/hph" "$here/hph.c" \
  "$uts/io/usb/clients/hidparser/hidparser.c" || { echo "FAIL: cannot build hph"; exit 1; }

n=0; ok=0
for f in "$here"/corpus/*.bin; do
  n=$((n + 1))
  if "$T/hph" "$f" > /dev/null; then ok=$((ok + 1)); fi
done
[ "$n" = 39 ] || { echo "FAIL: corpus has $n descriptors, want 39"; exit 1; }
echo "corpus: $ok/$n parse"
if [ "$mode" = --expect-unpatched ]; then
  [ "$ok" = 27 ] || { echo "FAIL: the unpatched tree parsed $ok/39, want 27 (12 fail on Push)"; exit 1; }
  echo "PASS: unpatched tree rejects the 12 Push/Pop descriptors"
  exit 0
fi
[ "$ok" = 39 ] || { echo "FAIL: $((n - ok)) descriptors fail"; exit 1; }
for f in pop-first push-only; do
  rc=0; "$T/hph" "$here/$f.rdesc" > "$T/$f.out" 2>&1 || rc=$?
  [ "$rc" = 0 ] || { echo "FAIL: $f.rdesc rc=$rc"; cat "$T/$f.out"; exit 1; }
done
echo "PASS: 39/39, pop-first and push-only parse"
