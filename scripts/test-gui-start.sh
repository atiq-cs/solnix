#!/usr/bin/env bash
# test-gui-start.sh -- scripts/live/solnix-gui-start with stub illumos tools: every way it can fail to show a desktop
# (no DRM card, too little memory, no media store, a failed copy, someone at the console, a session that ends) must
# leave the text installer and say so, and the good path must start greetd with the installer in the session.  The
# session on a real GPU is not testable here.  No illumos, no nix.
set -u
SLEEP=$(command -v sleep)   # the stubs shadow it, and NixOS has no /bin/sleep
S="${1:-$(dirname "$0")/live/solnix-gui-start}"
W=$(mktemp -d /tmp/guistart.XXXXXX); trap 'find "$W" -mindepth 1 -delete; rmdir "$W"' EXIT
F=""; ok() { echo "PASS  $1"; }; bad() { echo "FAIL  $1: rc=$rc $(grep '\[gui\]' "$W/out" | tail -2 | tr '\n' ' ')"; F=1; }
mk() { printf '#!/bin/sh\n%s\n' "$2" > "$W/bin/$1"; chmod +x "$W/bin/$1"; }
setup() {   # setup <card yes|no> <free KB> <media yes|no> <copy ok|fail> <console user yes|no>
  find "$W" -mindepth 1 -delete; mkdir -p "$W/bin" "$W/dri" "$W/pkg/bin" "$W/pkg/share"; : > "$W/calls"; : > "$W/issue"
  [ "$1" = no ] || : > "$W/dri/card0"
  mk df "echo 'fs kb used avail cap mnt'; echo 'swap 9 9 $2 1% /nix/store'"
  mk solnix-install "$([ "$3" = no ] || echo "echo 'media-store file:///ms?trusted=true';") echo 'scratch solnixscratch'"
  mk nix-store "echo nix-store \"\$@\" >> $W/calls; $([ "$4" = ok ] && echo 'exit 0' || echo 'exit 1')"
  mk who "$([ "$5" = no ] || echo "echo 'root     console      Dec 31 18:00'")"
  mk pgrep "[ \"\$1\" != -P ] || { [ ! -f $W/child ] || { cat $W/child; rm $W/child; }; exit 0; }; [ \"\$2\" = cosmic-comp ] || exit 1; case $COMP in up) echo 77 ;; dies) echo \$\$ ;; none) exit 1 ;; esac"
  mk greetd "echo greetd \"\$@\" >> $W/calls; trap 'echo greetd-term >> $W/calls; exit 0' TERM; [ $COMP != up ] && while :; do $SLEEP 0.05; done; $SLEEP 0.5; exit 0"
  for c in mdb zfs dumpadm sync seatd svcadm chvt; do mk $c "echo $c \"\$@\" >> $W/calls; exit 0"; done
  mk id "echo 0"; mk sleep "exec $SLEEP 0.02"
  sed -e "s|@guiPaths@|$W/pkg|" -e "s|@fontsConf@|/nix/store/cccc/fonts.conf|" -e "s|@startCosmic@|/nix/store/dddd/bin/start-cosmic|" \
      -e "s|@seatd@|$W/bin/seatd|" -e "s|@greetd@|$W/bin/greetd|" -e "s|@chvt@|$W/bin/chvt|" -e "s|@installer@|/nix/store/bbbb-cosmonaut-installer|" \
      -e "s|/dev/dri/card0|$W/dri/card0|" -e "s|/dev/msglog|$W/msglog|" -e "s|/etc/issue|$W/issue|g" \
      -e "s|/var/run/solnix-gui|$W/run|" -e "s|/var/log/solnix-gui-start.log|$W/log|" -e "s|/var/tmp/solnix-scratch|$W/scr|g" -e "s|/tmp/.X11-unix|$W/x11|g; s|/tmp/.ICE-unix|$W/ice|g" "$S" > "$W/gs"
}
COMP=up   # the compositor the stub pgrep reports: up (one process), dies (a new pid each time), none
run() { : > "$W/msglog"; PATH="$W/bin:$PATH" timeout 20 bash "$W/gs" ${1:-} > "$W/out" 2>&1; rc=$?; cat "$W/msglog" >> "$W/out"; }
text() { [ "$rc" = 1 ] && grep -q 'run solnix-install' "$W/out" && ! grep -q '^greetd' "$W/calls" && grep -q "$1" "$W/out"; }

setup no 9000000 yes ok no; run --service
text 'no graphics driver' && grep -q 'solnix-install' "$W/issue" && [ ! -s "$W/calls" ] \
  && ok "no DRM card (KVM, text menu item): text installer, reason above the login prompt, nothing touched" || bad "no card"
setup no 9000000 yes ok no; run
text 'no graphics driver' && [ ! -s "$W/issue" ] && ok "run by hand: says so, leaves /etc/issue alone" || bad "no card, by hand"
setup yes 1000000 yes ok no; run --service
text 'not enough memory' && [ ! -s "$W/calls" ] && ok "too little memory: stops before the copy" || bad "memory"
setup yes 9000000 no ok no; run --service; text 'media store was not found' && ok "no media store" || bad "no media store"
setup yes 9000000 yes fail no; run --service; text 'could not copy the desktop' && ok "the copy fails" || bad "copy fails"
setup yes 9000000 yes ok yes; run --service; text 'logged in on the console' && ok "a console login wins over the desktop at boot" || bad "console user"
setup yes 9000000 yes ok yes; run; grep -q '^greetd' "$W/calls" && ok "but not over a start by hand" || bad "by hand with a console user"
setup yes 9000000 yes ok no; run --check; [ "$rc" = 0 ] && [ ! -s "$W/calls" ] && ok "--check: touches nothing" || bad "--check"
setup yes 9000000 yes ok no; run --service
[ "$rc" = 1 ] && grep -q "^greetd --config $W/run/greetd.toml" "$W/calls" && grep -q 'desktop session ended' "$W/issue" \
  && ! grep -q '^greetd-term' "$W/calls" && [ "$(grep -n '^greetd \|^chvt 1$' "$W/calls" | sed 's/.*:\([a-z]*\).*/\1/' | tr '\n' ' ')" = "greetd chvt " ] \
  && ok "the session runs under greetd; when it ends, back on console 1 with the text installer offered" || bad "session"
grep -q '^nix-store --realise --option substituters file:///ms?trusted=true --option require-sigs true' "$W/calls" \
  && grep -q '^svcadm enable -s svc:/application/cosmonaut-installer:default' "$W/calls" \
  && grep -qx 'Exec=/nix/store/bbbb-cosmonaut-installer/bin/cosmonaut-installer' "$W/run/xdg/autostart/solnix-install.desktop" \
  && grep -q "^PATH=$W/pkg/bin:.*XDG_DATA_DIRS=$W/pkg/share:" "$W/run/session" && grep -qx 'exec /nix/store/dddd/bin/start-cosmic --in-login-shell' "$W/run/session" \
  && ok "installer daemon and autostart, programs and data on the session's paths" || bad "session files"
for COMP in dies none; do
  setup yes 9000000 yes ok no; "$SLEEP" 60 & child=$!; echo $child > "$W/child"; run --service
  kill -0 $child 2>/dev/null && { bad "watchdog, $COMP: the session outlived it"; kill $child; }
  [ "$rc" = 1 ] && grep -q '^greetd-term' "$W/calls" && grep -qx 'chvt 1' "$W/calls" && grep -q "could not use this machine's screen" "$W/issue" \
    && ok "compositor '$COMP': the watchdog ends greetd and its session, and gives console 1 back" || bad "watchdog, $COMP"
done
# BRE alternation is a GNU extension: illumos grep matches nothing with it (this script's GPU test once never matched).
! grep -v '^ *#' "$S" | grep -qF '\|' && ok 'no \| in a grep pattern' || bad 'BRE alternation'
[ -z "$F" ] && echo "ALL GUI-START CHECKS PASS" || { echo "GUI-START CHECKS FAILED"; exit 1; }
