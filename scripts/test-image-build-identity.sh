#!/usr/bin/env bash
# test-image-build-identity.sh -- self-check for solnix-install's SOLNIX_IMAGE_BUILD guard: an image's pool is created
# only on a host whose nodename is solnix and hostid 0 (the pool labels and zpool history record both, and history
# cannot be scrubbed later), and is reguid'ed after the create. The block is extracted VERBATIM from the script, then run
# with stub uname/hostid/zpool. Runs anywhere (no illumos, no zfs). Each guard has a negative control.
set -u
SCRIPT="${1:-$(dirname "$0")/solnix-install}"
W=$(mktemp -d /tmp/ibid.XXXXXX)
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=
awk '/^if \[ -n "\$\{SOLNIX_IMAGE_BUILD:-\}" \]; then$/,/^TARGET=\$_target0$/' "$SCRIPT" > "$W/block.sh"
grep -q 'zpool create' "$W/block.sh" && grep -q 'zpool reguid' "$W/block.sh" && bash -n "$W/block.sh" \
  || { echo "FAIL  extract: anchors moved (want the SOLNIX_IMAGE_BUILD guard through the per-disk ESP loop)"; exit 1; }

run() { # run <label> <expect: create|die> <image-build: 1|""> <nodename> <hostid> [reguid-rc]
  local label=$1 expect=$2 ib=$3 nn=$4 hid=$5 rrc=${6:-0}
  ( set -u
    SOLNIX_IMAGE_BUILD=$ib; POOL=rpool; TARGET=cXtYdZ; ALTROOT=/a; _encfeat=""; BOOT_DISKS=cXtYdZ; POOL_COMPRESSION=on
    die() { echo "DIE: $*"; exit 1; }; run_to() { shift; "$@"; }; prtvtoc() { :; }; log() { :; }
    pool_vdevs() { echo /dev/dsk/cXtYdZ; }; devfsadm() { :; }; mkfs_esp() { :; }; fstyp() { echo pcfs; }
    uname() { echo "$nn"; }; hostid() { echo "$hid"; }
    zpool() { echo "ZPOOL $1"; [ "$1" = reguid ] && return "$rrc"; return 0; }
    . "$W/block.sh"; echo "REACHED-END"
  ) > "$W/$label.out" 2>&1
  local got=die; grep -q '^REACHED-END' "$W/$label.out" && got=create
  # a create must also have run in the order create, then reguid (image builds) / no reguid (installs)
  local seq; seq=$(grep '^ZPOOL ' "$W/$label.out" | awk '{print $2}' | tr '\n' ' ')
  if [ "$got" = "$expect" ]; then echo "PASS  $label -> $got ($seq)"; else
    echo "FAIL  $label: expected $expect, got $got"; sed 's/^/      | /' "$W/$label.out" | tail -4; FAILED=1; fi
  echo "$seq"
}
r=$(run image-neutral-host create 1 solnix 00000000); echo "$r" | head -1; s=$(echo "$r" | tail -1)
[ "$s" = "create reguid " ] && echo "PASS  image build: create then reguid" || { echo "FAIL  image build zpool sequence: '$s'"; FAILED=1; }
run image-named-host die 1 lixi 00000000 | head -1                # negative control: the 11-10 images' defect
run image-hostid die 1 solnix 1b0b57ec | head -1                  # negative control: a non-zero hostid lands in every label
run image-reguid-fails die 1 solnix 00000000 1 | head -1          # negative control: a failed reguid is not ignored
r=$(run install-any-host create "" lixi 1b0b57ec); echo "$r" | head -1; s=$(echo "$r" | tail -1)   # a machine install: its own name, no reguid
[ "$s" = "create " ] && echo "PASS  machine install: create only, any host" || { echo "FAIL  machine install sequence: '$s'"; FAILED=1; }
[ -z "$FAILED" ] && echo "ALL IMAGE-BUILD IDENTITY CHECKS PASS" || { echo "IMAGE-BUILD IDENTITY CHECKS FAILED"; exit 1; }
