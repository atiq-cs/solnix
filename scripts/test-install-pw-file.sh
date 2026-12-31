#!/usr/bin/env bash
# test-install-pw-file.sh -- self-check for solnix-install's SOLNIX_PW_FILE reader
# (read_pw_file) and --list-disks (eligible_disks + list_disks), the two pieces
# the graphical installer drives. The functions are extracted VERBATIM (awk
# anchors) and run against stub diskinfo/zpool/dd and a fake /dev/rdsk. Every
# refusal has a negative control. Runs anywhere (no illumos).
# SC2163: export "$e" exports NAME=VALUE pairs on purpose. SC2034: ROOTPOOL and T
# are read by the sourced functions and by eval'd checks, which shellcheck can't see.
# shellcheck disable=SC2163,SC2034
set -u
SCRIPT="${1:-$(dirname "$0")/solnix-install}"
W=$(mktemp -d /tmp/pwtest.XXXXXX)
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=
awk '/^read_pw_file\(\) \{/,/^\}/' "$SCRIPT" > "$W/pw.sh"
awk '/^eligible_disks\(\) \{/,/^\}/' "$SCRIPT" > "$W/disks.sh"
awk '/^list_disks\(\) \{/,/^\}/' "$SCRIPT" >> "$W/disks.sh"
grep -q 'SOLNIX_ENCRYPT_PASSPHRASE' "$W/pw.sh" && grep -q '^list_disks()' "$W/disks.sh" \
  && bash -n "$W/pw.sh" && bash -n "$W/disks.sh" || { echo "FAIL  extract: anchors moved"; exit 1; }
chk() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; FAILED=1; fi; }

# pw <label> <mode> <content> [env...]: run read_pw_file on a file with that mode
# and content, then print what the shell holds and what a child would inherit.
pw() {
  local label=$1 mode=$2 content=$3; shift 3
  local F="$W/pw.$label"
  printf '%s' "$content" > "$F"; chmod "$mode" "$F"
  ( for e in "$@"; do export "$e"; done
    die() { echo "DIE: $*"; exit 1; }
    . "$W/pw.sh"; read_pw_file "$F"
    echo "ROOT=${SOLNIX_ROOT_PW:-}"; echo "ADMIN=${SOLNIX_ADMIN_PW:-}"; echo "ENC=${SOLNIX_ENCRYPT_PASSPHRASE:-}"
    env | grep -c '^SOLNIX_.*PW\|^SOLNIX_ENCRYPT_PASSPHRASE' | sed 's/^/EXPORTED=/'
  ) > "$W/out.$label" 2>&1
}
got() { grep -qx -- "$2" "$W/out.$1"; }

pw good 600 'root=r00t pw
admin=a=b c
encrypt=longpassphrase'
chk "0600 file: root read (spaces kept)" 'got good "ROOT=r00t pw"'
chk "admin value keeps a later =" 'got good "ADMIN=a=b c"'
chk "encrypt read without a trailing newline" 'got good "ENC=longpassphrase"'
chk "nothing exported to children" 'got good "EXPORTED=0"'
pw override 600 'admin=fromfile
' SOLNIX_ADMIN_PW=fromenv
chk "file wins over an exported env value, and un-exports it" 'got override "ADMIN=fromfile" && got override "EXPORTED=0"'
# negative controls: each must refuse, for the right reason
pw world 644 'root=x
'
chk "NEG world-readable file refused" 'grep -q "^DIE: .*must be mode 0600" "$W/out.world" && ! grep -q "^ROOT=" "$W/out.world"'
pw group 640 'root=x
'
chk "NEG group-readable file refused" 'grep -q "^DIE: .*must be mode 0600" "$W/out.group"'
pw junk 600 'rootpw=x
'
chk "NEG unknown key refused (value not echoed)" 'grep -q "^DIE: .*unknown line.*rootpw$" "$W/out.junk"'
# owner rule: a non-root caller needs its own file; root may take another user's
fakeid() { ( FAKE_UID=$1; id() { echo "$FAKE_UID"; }; die() { echo "DIE: $*"; exit 1; }; . "$W/pw.sh"; read_pw_file "$W/pw.good"; echo OK ); }
fakeid 4242 > "$W/out.other" 2>&1
chk "NEG another user's 0600 file refused for a non-root caller" 'grep -q "^DIE: .*must be owned by uid 4242" "$W/out.other"'
fakeid 0 > "$W/out.root" 2>&1
chk "root (pfexec uid=0) takes the daemon user's 0600 file" 'grep -qx OK "$W/out.root"'
ln -s "$W/pw.good" "$W/pw.link"
( die() { echo "DIE: $*"; exit 1; }; . "$W/pw.sh"; read_pw_file "$W/pw.link" ) > "$W/out.link" 2>&1
chk "NEG a symlink refused" 'grep -q "^DIE: .*not a regular file" "$W/out.link"'
( die() { echo "DIE: $*"; exit 1; }; . "$W/pw.sh"; read_pw_file "$W/nonexistent" ) > "$W/out.missing" 2>&1
chk "NEG a missing file refused" 'grep -q "^DIE: .*not a regular file" "$W/out.missing"'

# --list-disks: a fake /dev/rdsk with root disk c0t0d0, an install stick c9t0d0,
# a removable c2t0d0 and a disk diskinfo does not report (c3t0d0).
mkdir -p "$W/bin" "$W/dev/rdsk"
for d in c0t0d0 c1t0d0 c2t0d0 c3t0d0 c8t0d0 c9t0d0; do : > "$W/dev/rdsk/${d}p0"; done
printf '#!/bin/sh\nprintf "\\tc0t0d0s0 ONLINE\\n"\n' > "$W/bin/zpool"
printf '#!/bin/sh\ncase "$1" in *c9t0d0*) echo SOLNIX_INSTALL;; esac\n' > "$W/bin/dd"
printf '#!/bin/sh\nprintf "NVME\\tc0t0d0\\tAcme\\tRoot\\t100\\tno\\tyes\\n"
printf "NVME\\tc1t0d0\\tSamsung\\tSSD 980\\t1000204886016\\tno\\tyes\\n"
printf "UNKNOWN\\tc2t0d0\\tSanDisk\\tUltra\\t32017047552\\tyes\\tno\\n"
printf "UNKNOWN\\tc9t0d0\\tSOLNIX\\tStick\\t8000000000\\tyes\\tno\\n"\n' > "$W/bin/diskinfo"
chmod +x "$W/bin/"*
# c8t0d0 is the boot stick after the scratch grow relabelled it: its label cannot be read (the dd stub prints
# nothing), and only solnix-live's record of the boot medium names it.
echo c8t0d0 > "$W/media-disk"
# The real eligible_disks globs /dev/rdsk and reads /tmp/.solnix-media-disk: rewrite both to the fake tree.
sed -e "s#/dev/rdsk/#$W/dev/rdsk/#g" -e "s#/tmp/.solnix-media-disk#$W/media-disk#g" "$W/disks.sh" > "$W/disks-fake.sh"
( PATH="$W/bin:$PATH"; ROOTPOOL=rpool; . "$W/disks-fake.sh"; eligible_disks ) > "$W/elig.out" 2>&1
( PATH="$W/bin:$PATH"; ROOTPOOL=rpool; . "$W/disks-fake.sh"; list_disks ) > "$W/list.out" 2>&1
chk "eligible: root disk and install medium excluded" '[ "$(tr "\n" " " < "$W/elig.out")" = "c1t0d0 c2t0d0 c3t0d0 " ]'
# An optical drive's p0 is a link to a cdrom@ node; as a plain disk node (NEG) the same name is listed.
ln -s ../../devices/pci@0,0/cdrom@2,0:q,raw "$W/dev/rdsk/c7t0d0p0" 2>/dev/null; mkdir -p "$W/devices/pci@0,0"; : > "$W/devices/pci@0,0/cdrom@2,0:q,raw"; : > "$W/devices/pci@0,0/disk@2,0:q,raw"
( PATH="$W/bin:$PATH"; ROOTPOOL=rpool; . "$W/disks-fake.sh"; eligible_disks ) > "$W/eligcd.out" 2>&1
chk "an optical drive is not offered" '! grep -qx c7t0d0 "$W/eligcd.out" && grep -qx c1t0d0 "$W/eligcd.out"'
ln -sf ../../devices/pci@0,0/disk@2,0:q,raw "$W/dev/rdsk/c7t0d0p0"
( PATH="$W/bin:$PATH"; ROOTPOOL=rpool; . "$W/disks-fake.sh"; eligible_disks ) > "$W/eligcd2.out" 2>&1
chk "NEG the same name as a disk is offered" 'grep -qx c7t0d0 "$W/eligcd2.out"'
rm -f "$W/dev/rdsk/c7t0d0p0"
# NEG: without solnix-live's record the relabelled stick is offered as a target.
: > "$W/media-disk"
( PATH="$W/bin:$PATH"; ROOTPOOL=rpool; . "$W/disks-fake.sh"; eligible_disks ) > "$W/elig2.out" 2>&1
chk "NEG relabelled stick listed without the boot-medium record" 'grep -qx c8t0d0 "$W/elig2.out"'
echo c8t0d0 > "$W/media-disk"
T=$(printf '\t')
chk "list: name, bytes, model, removable" 'grep -qx "c1t0d0${T}1000204886016${T}Samsung SSD 980${T}no" "$W/list.out"'
chk "list: removable reported" 'grep -qx "c2t0d0${T}32017047552${T}SanDisk Ultra${T}yes" "$W/list.out"'
chk "list: a disk diskinfo misses still lists, size 0" 'grep -qx "c3t0d0${T}0${T}${T}no" "$W/list.out"'
chk "list: exactly 4 fields per line" '[ "$(awk -F"\t" "NF!=4" "$W/list.out" | wc -l)" -eq 0 ] && [ "$(wc -l < "$W/list.out")" -eq 3 ]'

[ -z "$FAILED" ] && echo "ALL PASS" || { echo "SOME FAILED"; exit 1; }
