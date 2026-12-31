#!/usr/bin/env bash
# test-install-media-store.sh -- self-check for how solnix-install finds the stick's media store
# (setup_media_store) and the order --prepare-media and the install path call it in. The function is
# extracted VERBATIM (awk anchors) and run against stub mount/umount/lofiadm and a fake /dev/dsk with
# the USB stick c1t0d0 after the scratch grow relabelled it: its p0 cannot be mounted any more (EIO,
# measured in KVM), its s0 (the ISO's GPT partition) still can. Every check has a negative control
# (NEG). Runs anywhere (no illumos).
# SC2016: the checks are single-quoted on purpose, chk evals them. SC1091/SC2329: log() and the extracted
# function are sourced at run time, where shellcheck cannot follow. SC2015: A && B || C is the reporting idiom.
# shellcheck disable=SC2016,SC1091,SC2329,SC2015
set -u
SCRIPT="${1:-$(dirname "$0")/solnix-install}"
W=$(mktemp -d /tmp/mstest.XXXXXX)
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=
chk() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; FAILED=1; fi; }
awk '/^MEDIA_STORE_MNT=""$/,/^setup_media_store\(\) \{/ { if (!/^setup_media_store/) print }
  /^_readlink\(\)/ { print } /^setup_media_store\(\) \{/,/^\}/' "$SCRIPT" > "$W/ms.sh"
sed -i "s#^MEDIA_STORE_BOOT=.*#MEDIA_STORE_BOOT=$W/boot-marker#" "$W/ms.sh"
ln -s /nix/store/x-solnix-system-live "$W/current-system"; echo /nix/store/x-solnix-system-live > "$W/iso-toplevel"
grep -q 'solnix-store.iso' "$W/ms.sh" && bash -n "$W/ms.sh" || { echo "FAIL  extract: anchors moved"; exit 1; }

# The fake system: /dev/dsk and /var/tmp live under $W (paths rewritten), and the stubs log what was
# mounted. A device mounts as hsfs only if it is listed in $W/hsfs-ok; mounting the store's lofi
# device gives a tree with nix-cache-info.
mkdir -p "$W/dev/dsk" "$W/bin" "$W/var/tmp"
for n in c1t0d0p0 c1t0d0s0 c1t0d0s2 c2t2d0p0; do : > "$W/dev/dsk/$n"; done
sed -e "s#/dev/dsk/#$W/dev/dsk/#g" -e "s#/var/tmp/#$W/var/tmp/#g" -e "s#/tmp/solnix-mediastore.err#$W/err#g" \
  -e "s#/run/current-system#$W/current-system#g" \
  "$W/ms.sh" > "$W/ms.fake.sh"
cat > "$W/bin/mount" <<EOF
#!/usr/bin/env bash
dev=\${@: -2:1}; mp=\${@: -1}
case \$dev in
  /dev/lofi/1) mkdir -p "\$mp"; : > "\$mp/nix-cache-info"; : > "\$mp/a.narinfo"; echo "MOUNT-STORE" >> "$W/log" ;;
  *) grep -qx "\$dev" "$W/hsfs-ok" || exit 33
     mkdir -p "\$mp"; : > "\$mp/solnix-store.iso"; cp "$W/iso-toplevel" "\$mp/.solnix-toplevel"; echo "MOUNT-MEDIUM \$dev" >> "$W/log" ;;
esac
EOF
printf '#!/bin/sh\nexit 0\n' > "$W/bin/umount"
printf '#!/bin/sh\necho /dev/lofi/1\n' > "$W/bin/lofiadm"
chmod +x "$W/bin/"*
run() {  # run <label>: setup_media_store on the fake system, its log in $W/log.<label>
  : > "$W/log"
  ( PATH="$W/bin:$PATH"; MEDIA_STORE_MNT=""; log() { echo "LOG: $*" >> "$W/log"; }; . "$W/ms.fake.sh"; setup_media_store
    echo "MNT=${MEDIA_STORE_MNT}" >> "$W/log"; echo "URL=${MEDIA_STORE_URL}" >> "$W/log" )
  cp "$W/log" "$W/log.$1"
}

# 1. After the relabel only s0 mounts: the store must still be found, through s0.
echo "$W/dev/dsk/c1t0d0s0" > "$W/hsfs-ok"
run relabelled
chk "relabelled stick: the store is found through s0" \
  'grep -q "^MOUNT-MEDIUM $W/dev/dsk/c1t0d0s0$" "$W/log.relabelled" && grep -q "^MNT=$W/var/tmp/solnix-media-store$" "$W/log.relabelled"'
M="$W/var/tmp/solnix-media-store"
chk "the store on the booted medium is trusted, in the substituter URL" 'grep -q "^URL=file://$M?trusted=true$" "$W/log.relabelled"'
run again
chk "a later run that reuses it still trusts it" 'grep -q "reusing" "$W/log.again" && grep -q "^URL=file://$M?trusted=true$" "$W/log.again"'
# NEG: the same store on a medium this system did not boot from must be signed.
find "$W/var/tmp" -mindepth 1 -delete; echo /nix/store/y-solnix-system-other > "$W/iso-toplevel"
run othermedium
chk "NEG another medium's store is found but not trusted" 'grep -q "^URL=file://$M$" "$W/log.othermedium"'
# NEG: a store directory the operator names must be signed.
mkdir -p "$W/op"; : > "$W/op/nix-cache-info"; find "$W/var/tmp" -mindepth 1 -delete
SOLNIX_MEDIA_STORE="$W/op" run operator
chk "NEG an operator's store is not trusted" 'grep -q "^URL=file://$W/op$" "$W/log.operator"'
# NEG: the same stick with s0 not mountable either: no store, and it says so.
: > "$W/hsfs-ok"; find "$W/var/tmp" -mindepth 1 -delete
run nomedium
chk "NEG nothing mountable: no store, logged" \
  'grep -q "^MNT=$" "$W/log.nomedium" && grep -q "no /solnix-store.iso on the boot medium" "$W/log.nomedium"'
# A disk with no s0 (an optical drive mounts as p0) is still found through p0.
echo "$W/dev/dsk/c2t2d0p0" > "$W/hsfs-ok"; find "$W/var/tmp" -mindepth 1 -delete
run optical
chk "p0 still tried when no s0 mounts" 'grep -q "^MOUNT-MEDIUM $W/dev/dsk/c2t2d0p0$" "$W/log.optical"'

# 2. A store an earlier run mounted is reused, with no second lofiadm -a of the same image.
: > "$W/hsfs-ok"; mkdir -p "$W/var/tmp/solnix-media-store"; : > "$W/var/tmp/solnix-media-store/nix-cache-info"
run reuse
chk "an already-mounted store is reused, nothing mounted again" \
  'grep -q "reusing the mounted" "$W/log.reuse" && ! grep -q "^MOUNT-" "$W/log.reuse" && grep -q "^MNT=$W/var/tmp/solnix-media-store$" "$W/log.reuse"'

# 3. --prepare-media and the install path look for the store before setup_scratch relabels the stick.
order() { awk -v a="$1" 'index($0, a) { f = 1 } f && /^ *setup_(scratch|media_store)$/ { gsub(/ /, ""); printf "%s ", $0; n++ }
  n == 2 { exit }' "$SCRIPT"; }
chk "--prepare-media: media store before scratch" '[ "$(order "DO_PREPARE_MEDIA:-0}\" = 1")" = "setup_media_store setup_scratch " ]'
chk "install path: media store before scratch" '[ "$(order "step \"preparing scratch")" = "setup_media_store setup_scratch " ]'
# NEG for the order check: a copy with the --prepare-media calls swapped back is caught.
awk '/DO_PREPARE_MEDIA:-0\}" = 1/ { f = 1 } f && /^  setup_media_store$/ { getline n; print n; print; f = 0; next } { print }' \
  "$SCRIPT" > "$W/swapped"
chk "NEG swapped order is detected" \
  '[ "$(SCRIPT=$W/swapped; order "DO_PREPARE_MEDIA:-0}\" = 1")" = "setup_scratch setup_media_store " ]'

[ -z "$FAILED" ] && echo "ALL PASS" || { echo "SOME FAILED"; exit 1; }
