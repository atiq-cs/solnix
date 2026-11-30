#!/usr/bin/bash
# mk-pooltree-fixture.sh <dir> (illumos build host, root, nodename solnix + hostid 0): the real pool images
# test-image-identity-gate.sh POOLTREE=<dir> reads (the gate's pool tree scan).
#   pooltree-clean.raw   a whole-disk (EFI-labelled) pool with compression=on and a canmount=off parent, clean text   -> CLEAN
#   pooltree-host.raw    the same layout with compression=gzip, plus a file saying "built on lixi"     -> REJECT
# gzip because deflate Huffman-codes every byte, so the name is in no raw block and byte mode cannot see it (the test
# asserts that too); lz4 (compression=on, as the images use) keeps a text's first copy literal, so it hides by chance.
# Pools are made with syseventd stopped after the lofi attach, as the image build does: with it running, a pool on a
# lofi whole-disk vdev can suspend seconds after zpool create.
set -u; D=$1; mkdir -p "$D"; cd "$D" || exit 1
[ "$(uname -n)" = solnix ] && [ "$(hostid)" = 00000000 ] || { echo "needs nodename solnix and hostid 0"; exit 1; }
trap 'svcadm enable -s svc:/system/sysevent:default' EXIT
mk() { # mk <name> <with-host 0|1> <compression>
  local f=$D/$1.raw n t p=pt$$x$2
  rm -f "$f"; mkfile 256m "$f"; n=$(lofiadm -l -a "$f"); t=${n##*/}; t=${t%p0}; devfsadm -c disk >/dev/null 2>&1
  svcadm disable -st svc:/system/sysevent:default
  zpool create -f -o cachefile=none -O compression="$3" -O atime=off -m none "$p" "$t" || { lofiadm -d "$f"; return 1; }
  zfs create -o canmount=off -o mountpoint=/var "$p/var"
  zfs create -o mountpoint="$D/m$2" "$p/var/log"
  printf 'a clean note\n' > "$D/m$2/clean.txt"
  # ~10 KiB of text around the name: a block big enough to be stored compressed (ZFS keeps a block raw unless it shrinks)
  [ "$2" = 1 ] && nawk 'BEGIN { for (i = 0; i < 400; i++) print "a note, line " i; print "built on lixi"
                                for (i = 0; i < 400; i++) print "more notes " i }' > "$D/m$2/notes.txt"
  sync; zpool export "$p"; lofiadm -d "$f"; svcadm enable -s svc:/system/sysevent:default
  echo "made $f"
}
mk pooltree-clean 0 on && mk pooltree-host 1 gzip
