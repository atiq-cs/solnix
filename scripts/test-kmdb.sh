#!/usr/bin/env bash
# test-kmdb.sh -- kmdb ships and loads only on demand.  Runs ON illumos, as root.
#   test-kmdb.sh files <kernel slice>   the slice carries misc/kmdbmod, the kmdb driver, and its dmods
#   test-kmdb.sh idle                   a normal boot: kmdb is not loaded, and `modload` of the kmdb driver pulls
#                                       misc/kmdbmod in (on a kernel without it: "misc/kmdbmod not found")
#   test-kmdb.sh booted                 a boot with -k (boot_kmdb=YES): kmdbmod is loaded and the system runs
# Never runs `mdb -K`: that enters the debugger on the console and stops the machine until someone types :c.
set -u
[ "$(uname -s)" = SunOS ] || { echo "SKIP: needs illumos"; exit 0; }
FAILED=; ok() { echo "PASS  $1"; }; bad() { echo "FAIL  $1"; FAILED=1; }
loaded() { modinfo | awk '{print $6}' | grep -qx "$1"; }

case "${1:-}" in
files)
  K="${2:?usage: test-kmdb.sh files <kernel slice>}"
  for f in kernel/misc/amd64/kmdbmod kernel/drv/amd64/kmdb kernel/kmdb/amd64/genunix kernel/kmdb/amd64/krtld \
           platform/i86pc/kernel/kmdb/amd64/unix; do
    if [ -f "$K/$f" ]; then ok "$f ships"; else bad "$f is missing"; fi
  done ;;
idle)
  if loaded kmdbmod; then bad "kmdbmod is loaded on a boot without -k"; else ok "kmdbmod is not loaded at boot"; fi
  if modload /kernel/drv/amd64/kmdb > /tmp/test-kmdb.$$ 2>&1 && loaded kmdbmod; then
    ok "modload of the kmdb driver loads misc/kmdbmod"
  else bad "modload kmdb: $(head -1 /tmp/test-kmdb.$$)"; fi
  rm -f /tmp/test-kmdb.$$ ;;
booted)
  if loaded kmdbmod; then ok "kmdbmod is loaded on a -k boot"; else bad "kmdbmod not loaded on a -k boot"; fi
  if svcs -H -o state milestone/multi-user | grep -qx online; then ok "the system reached multi-user"
  else bad "multi-user is not online"; fi ;;
*) echo "usage: test-kmdb.sh files <slice> | idle | booted"; exit 2 ;;
esac
if [ -n "$FAILED" ]; then echo "SOME FAILED"; exit 1; fi
echo "ALL PASS"
