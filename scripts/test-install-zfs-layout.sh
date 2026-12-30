#!/usr/bin/env bash
# test-install-zfs-layout.sh -- self-check for solnix-install's ZFS layout step: single (default) / mirror (two whole
# disks, each labelled, given an ESP, a UEFI loader and BIOS boot blocks), compression on/off, and the refusals (raidz,
# the target as its own mirror, an ineligible second disk). The step and the three per-disk blocks (label, ESP mkfs,
# loader) are extracted VERBATIM, then run with stub zpool/fdisk/mkfs/fstyp/mount/installboot that log every call.
# Every guard has a negative control. Runs anywhere (no illumos, no zfs).
set -u
SCRIPT="${1:-$(dirname "$0")/solnix-install}"
W=$(mktemp -d /tmp/zltest.XXXXXX)
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=
awk '/^POOL_LAYOUT=single; MIRROR_DISK=/,/^pool_vdevs\(\)/' "$SCRIPT" > "$W/layout.sh"
awk '/^for _ldisk in \$BOOT_DISKS; do/{p=1} p{print} p && /^done$/ && prev ~ /zpool destroy solnixtmp/{exit} {prev=$0}' "$SCRIPT" > "$W/label.sh"
awk '/^run_to 60 zpool create -f -d -B/,/^TARGET=\$_target0$/' "$SCRIPT" > "$W/create.sh"
awk '/^mkdir -p "\$ALTROOT\/esp"$/,/^zpool set bootfs=/' "$SCRIPT" > "$W/loader.sh"
awk '/^disk_menu\(\) \{/,/^\}/; /^pick_one\(\) \{/,/^\}/' "$SCRIPT" > "$W/menu.sh"
for f in layout label create loader menu; do bash -n "$W/$f.sh" && [ -s "$W/$f.sh" ] || { echo "FAIL  extract $f: anchors moved"; exit 1; }; done
grep -q 'installboot' "$W/loader.sh" && grep -q 'mkfs_esp' "$W/create.sh" && grep -q 'solnixtmp' "$W/label.sh" || { echo "FAIL  extract: wrong blocks"; exit 1; }

# run <label> <expect ok|die> <die-regex|-> [env...]   ELIGIBLE (default "c1d0 c2d0"), TARGET c1d0
run() {
  local label=$1 expect=$2 want=$3; shift 3
  local R="$W/r.$label"; mkdir -p "$R"; : > "$R.calls"
  ( set -u; for e in "$@"; do export "$e"; done
    C="$R.calls"; TARGET=c1d0; ELIGIBLE_DISKS="${ELIGIBLE:-c1d0 c2d0}"; POOL=rpool; ALTROOT="$R/a"; BEDS=rpool/ROOT/solnix-1; _encfeat=""
    mkdir -p "$ALTROOT/boot"; : > "$ALTROOT/boot/loader64.efi"
    die() { echo "DIE: $*"; exit 1; }; log() { :; }; run_to() { shift; "$@"; }; sleep() { :; }; sync() { :; }; devfsadm() { :; }
    zpool() { echo "zpool $*" >> "$C"; }; fdisk() { echo "fdisk $*" >> "$C"; }; prtvtoc() { echo "prtvtoc $*" >> "$C"; }
    mkfs_esp() { echo "mkfs_esp $TARGET" >> "$C"; }; fstyp() { echo pcfs; }
    mount() { echo "mount $*" >> "$C"; mkdir -p "$ALTROOT/esp"; }; umount() { echo "umount $*" >> "$C"; }
    installboot() { echo "installboot $*" >> "$C"; }
    cp() { [ "$2" != "${2#$ALTROOT/esp/}" ] && echo "loadercopy $TARGET" >> "$C"; command cp "$@"; }
    . "$W/menu.sh"; . "$W/layout.sh"
    zfs_layout_step; . "$W/label.sh"; . "$W/create.sh"; . "$W/loader.sh"; echo "REACHED-END TARGET=$TARGET"
  ) < /dev/null > "$R.out" 2>&1
  local got=die; grep -q '^REACHED-END' "$R.out" && got=ok
  [ "$got" = die ] && [ "$want" != - ] && ! grep '^DIE:' "$R.out" | head -1 | grep -qE "$want" && got=die-for-the-wrong-reason
  if [ "$got" = "$expect" ]; then echo "PASS  $label -> $got $(grep '^DIE:' "$R.out" | head -1 | cut -c1-90)"; else
    echo "FAIL  $label: expected $expect, got $got"; sed 's/^/      | /' "$R.out" | tail -6; FAILED=1; fi
}
chk() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; FAILED=1; fi; }
n() { grep -c -- "$2" "$W/r.$1.calls"; }   # n <label> <regex>: how many calls match

run single ok -
chk "single (default): zpool create ... rpool /dev/dsk/c1d0, compression=on" 'grep -q "^zpool create -f -d -B .*-O compression=on .* rpool /dev/dsk/c1d0$" "$W/r.single.calls"'
chk "single: one label, one ESP, one loader copy, one installboot, all on c1d0" '[ $(n single "^fdisk -B /dev/rdsk/c1d0p0") -ge 1 ] && [ $(n single "^fdisk -B /dev/rdsk/c2d0") = 0 ] && [ $(n single "^mkfs_esp c1d0$") = 1 ] && [ $(n single "^loadercopy") = 1 ] && [ $(n single "^installboot .*c1d0s1$") = 1 ] && [ $(n single "^installboot") = 1 ]'
chk "TARGET is restored after the per-disk loops" 'grep -q "^REACHED-END TARGET=c1d0$" "$W/r.single.out"'
run mirror ok - SOLNIX_POOL_LAYOUT=mirror SOLNIX_MIRROR_DISK=c2d0
chk "mirror: zpool create ... rpool mirror /dev/dsk/c1d0 /dev/dsk/c2d0" 'grep -q " rpool mirror /dev/dsk/c1d0 /dev/dsk/c2d0$" "$W/r.mirror.calls"'
chk "mirror: BOTH disks labelled (fdisk + throwaway EFI pool each)" '[ $(n mirror "^fdisk -B /dev/rdsk/c1d0p0") -ge 1 ] && [ $(n mirror "^fdisk -B /dev/rdsk/c2d0p0") -ge 1 ] && [ $(n mirror "^zpool create -f -o autotrim=off solnixtmp /dev/dsk/c2d0$") = 1 ]'
chk "mirror: an ESP on each disk" '[ $(n mirror "^mkfs_esp c1d0$") = 1 ] && [ $(n mirror "^mkfs_esp c2d0$") = 1 ]'
chk "mirror: the UEFI loader on each ESP and BIOS boot blocks on each s1" '[ $(n mirror "^mount -F pcfs /dev/dsk/c2d0s0") = 1 ] && [ $(n mirror "^loadercopy c2d0$") = 1 ] && [ $(n mirror "^installboot .*/dev/rdsk/c2d0s1$") = 1 ] && [ $(n mirror "^installboot .*/dev/rdsk/c1d0s1$") = 1 ]'
chk "mirror: bootfs set once, after both disks" '[ $(n mirror "^zpool set bootfs=") = 1 ]'
run mirror-implied ok - SOLNIX_MIRROR_DISK=c2d0
chk "SOLNIX_MIRROR_DISK alone means a mirror" 'grep -q " mirror /dev/dsk/c1d0 /dev/dsk/c2d0$" "$W/r.mirror-implied.calls"'
run nocompress ok - SOLNIX_COMPRESSION=off
chk "compression=off reaches zpool create" 'grep -q "^zpool create -f -d -B .*-O compression=off " "$W/r.nocompress.calls"'
ELIGIBLE="c1d0" run one-disk-no-tty ok -
chk "one eligible disk: single, no prompt" 'grep -q " rpool /dev/dsk/c1d0$" "$W/r.one-disk-no-tty.calls"'
# negative controls: every refusal
run raidz die 'raidz cannot hold an illumos boot pool' SOLNIX_POOL_LAYOUT=raidz
run raidz2 die 'raidz cannot hold' SOLNIX_POOL_LAYOUT=raidz2
run mirror-self die 'second disk is the target itself' SOLNIX_POOL_LAYOUT=mirror SOLNIX_MIRROR_DISK=c1d0
run mirror-ineligible die 'not an eligible disk' SOLNIX_POOL_LAYOUT=mirror SOLNIX_MIRROR_DISK=c9d0
ELIGIBLE="c1d0" run mirror-no-second die 'no second eligible disk' SOLNIX_POOL_LAYOUT=mirror
run mirror-no-tty die 'SOLNIX_MIRROR_DISK is unset' SOLNIX_POOL_LAYOUT=mirror
run bad-layout die 'must be single or mirror' SOLNIX_POOL_LAYOUT=stripe
run bad-compression die 'must be on or off' SOLNIX_COMPRESSION=gzip-9
for r in raidz mirror-self mirror-ineligible bad-layout; do
  chk "$r: nothing written (no zpool create)" '! grep -q "^zpool create" "$W/r.'$r'.calls"'
done
[ -z "$FAILED" ] && echo "ALL ZFS-LAYOUT CHECKS PASS" || { echo "ZFS-LAYOUT CHECKS FAILED"; exit 1; }
