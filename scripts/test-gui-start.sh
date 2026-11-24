#!/usr/bin/env bash
# test-gui-start.sh -- the fall-back paths of scripts/live/solnix-gui-start with stub illumos tools (prtconf, update_drv,
# devfsadm, mdb, solnix-install, nix-store, zpool, zfs, dumpadm, digest): no Intel GPU, no "yes", no media store, a failed
# attach -> exit 1 + "back to the text installer" and, for the failed attach, the alias removed again. A real attach is
# not testable here (and has never been tried anywhere). No illumos, no nix.
set -u
S="${1:-$(dirname "$0")/live/solnix-gui-start}"
W=$(mktemp -d /tmp/guistart.XXXXXX); trap 'find "$W" -mindepth 1 -delete; rmdir "$W"' EXIT
F=""; ok() { echo "PASS  $1"; }; bad() { echo "FAIL  $1"; F=1; }
mk() { printf '#!/bin/sh\n%s\n' "$2" > "$W/bin/$1"; chmod +x "$W/bin/$1"; }
setup() {   # setup <gpu yes|no> <attach ok|fail> <media yes|no>
  find "$W" -mindepth 1 -delete 2>/dev/null; mkdir -p "$W/bin" "$W/kern" "$W/dri" "$W/ms"
  : > "$W/kern/i915"; echo "i915 300" > "$W/n2m"; : > "$W/calls"
  if [ "$1" = yes ]; then mk prtconf "echo \"                    value='pciex8086,46a6.17aa.22e5' + 'pciex8086,46a6' + 'pciexclass,030000'\""; else mk prtconf "echo \"    compatible: 'pciex1234,1111'\""; fi
  if [ "$2" = ok ]; then mk update_drv "echo update_drv \"\$@\" >> $W/calls; case \"\$1\" in -a) : > $W/dri/card0;; esac; exit 0"
  else mk update_drv "echo update_drv \"\$@\" >> $W/calls; case \"\$1\" in -a) exit 1;; esac; exit 0"; fi
  [ "$3" = yes ] && : > "$W/ms/nix-cache-info"
  mk solnix-install "[ -f $W/ms/nix-cache-info ] && echo 'media-store $W/ms'; echo 'scratch solnixscratch'"
  for c in devfsadm mdb zpool zfs dumpadm nix-store sync seatd svcadm; do mk $c "echo $c \"\$@\" >> $W/calls; exit 0"; done
  mk start-cosmic "echo start-cosmic XDG_CONFIG_DIRS=\$XDG_CONFIG_DIRS FONTCONFIG_FILE=\$FONTCONFIG_FILE >> $W/calls; exit 0"
  mk digest "echo 0123456789abcdef0123"; mk id "echo 0"
  sed -e "s|@guiPaths@|/nix/store/aaaa-cosmic-comp|" -e "s|@fontsConf@|/nix/store/cccc-fontconfig-conf/etc/fonts/fonts.conf|" -e "s|@startCosmic@|$W/bin/start-cosmic|" -e "s|@seatd@|$W/bin/seatd|" -e "s|@installer@|/nix/store/bbbb-cosmonaut-installer|" \
      -e "s|@aliases@|pciex8086,46a6 pciex8086,3e9b|" -e "s|/kernel/drv/amd64/i915|$W/kern/i915|g" -e "s|/etc/name_to_major|$W/n2m|" \
      -e "s|/var/log/solnix-gui-start.log|$W/log|" -e "s|/tmp/solnix-gui-run|$W/run|g" -e "s|/dev/dri/card\*|$W/dri/card*|; s|ls /dev/dri |ls $W/dri |" \
      -e "s|^#!/sbin/sh|#!/usr/bin/env bash|" "$S" > "$W/gs"
}
run() { ( PATH="$W/bin:$PATH"; printf '%s\n' "$1" | bash "$W/gs" ${2:-} ) > "$W/out" 2>&1; echo $?; }

setup no ok yes;  rc=$(run yes)
[ "$rc" = 1 ] && grep -q 'no Intel GPU' "$W/out" && grep -q 'back to the text installer' "$W/out" && ! grep -q '^update_drv' "$W/calls" \
  && ok "no Intel GPU (KVM): refuses, no update_drv, back to the TUI" || bad "no GPU: rc=$rc $(head -2 "$W/out" | tr '\n' ' ')"
setup yes ok yes; rc=$(run no)
[ "$rc" = 1 ] && grep -q 'not started' "$W/out" && ! grep -q 'update_drv\|mdb' "$W/calls" && ok "answer not yes: nothing done" || bad "no-yes: rc=$rc"
setup yes ok yes; rc=$(run x --check)
[ "$rc" = 0 ] && grep -q 'preflight only' "$W/out" && [ ! -s "$W/calls" ] && ok "--check: preflight only, touches nothing" || bad "--check: rc=$rc"
setup yes ok no;  rc=$(run yes)
[ "$rc" = 1 ] && grep -q 'media store is not mounted' "$W/out" && ! grep -q '^update_drv' "$W/calls" && ok "no media store: stops before the attach" || bad "no media: rc=$rc $(grep '\[gui\]' "$W/out" | tail -1)"
setup yes fail yes; rc=$(run yes)
[ "$rc" = 1 ] && grep -q 'did not attach' "$W/out" && grep -q '^update_drv -d -i "pciex8086,46a6" i915' "$W/calls" && ! grep -q '^start-cosmic' "$W/calls" \
  && ok "attach fails: alias removed again, no session, back to the TUI" || bad "failed attach: rc=$rc $(cat "$W/calls" | tr '\n' ';')"
grep -q '^mdb' "$W/calls" && grep -q '^dumpadm -d /dev/zvol/dsk/solnixscratch/dump' "$W/calls" && ok "deadman + stick dump device set before the attach" || bad "evidence setup: $(cat "$W/calls" | tr '\n' ';')"
setup yes ok yes; rc=$(run yes)
grep -q '^start-cosmic' "$W/calls" && grep -q 'i915 attached' "$W/out" && ok "attach ok (stubbed): the session starts" || bad "attach ok: rc=$rc $(grep '\[gui\]' "$W/out" | tail -2 | tr '\n' ' ')"
grep -q '^svcadm enable -s svc:/application/cosmonaut-installer:default' "$W/calls" && grep -q "^start-cosmic XDG_CONFIG_DIRS=$W/run/xdg:/etc/xdg FONTCONFIG_FILE=/nix/store/cccc-fontconfig-conf/etc/fonts/fonts.conf$" "$W/calls" \
  && grep -qx 'Exec=/nix/store/bbbb-cosmonaut-installer/bin/cosmonaut-installer' "$W/run/xdg/autostart/solnix-install.desktop" \
  && ok "the installer daemon is enabled and the installer autostarts in the session" || bad "installer start: $(cat "$W/calls" | tr '\n' ';')"
[ -z "$F" ] && echo "ALL GUI-START CHECKS PASS" || { echo "GUI-START CHECKS FAILED"; exit 1; }
