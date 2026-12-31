#!/usr/bin/env bash
# test-image-acceptance-contract.sh -- per-defect negative controls for closure_contract_checks: start from a GOOD closure root, break ONE thing, require
# exactly the matching check to FAIL. Sources the real functions out of the acceptance script.
set -u
S=${1:-$(dirname "$0")/image-acceptance-test.sh}
W=$(mktemp -d /tmp/acc.XXXXXX); trap 'find "$W" -mindepth 1 -delete; rmdir "$W"' EXIT
eval "$(awk '/^_rl\(\) \{/,/^\}/' "$S")"; eval "$(awk '/^closure_contract_checks\(\) \{/,/^\}$/' "$S")"
# the fixture is built unprivileged, so its "root-owned" files belong to this user
ACCEPT_ROOT_UID=$(id -u); PASS=0 FAIL=0 SKIP=0; _ok() { echo "ok: $*"; }; _fail() { echo "FAIL: $*"; }; _skip() { echo "skip: $*"; }
good() { local G=$1 TL=/nix/store/00000000000000000000000000000000-solnix-system-x
  mkdir -p "$G$TL/bin" "$G/nix/store/11111111111111111111111111111111-w/bin" "$G/run" "$G/nix/var/nix/profiles" "$G/usr" "$G/etc/nix" "$G/nix/var/nix/db" "$G/lib"
  echo 'install-be' > "$G$TL/bin/solnix-install"; : > "$G$TL/bin/install-be"; : > "$G/nix/var/nix/db/db.sqlite"
  ln -s "$TL" "$G/run/current-system"; ln -s "$TL" "$G/nix/var/nix/profiles/system-1-link"; ln -s system-1-link "$G/nix/var/nix/profiles/system"
  ln -s /nix/store/11111111111111111111111111111111-w/bin "$G/usr/bin"; ln -s /nix/store/11111111111111111111111111111111-w/bin "$G/usr/sbin"
  printf 'build-users-group = nixbld\nsubstituters = https://cache.solnix.io https://cache.nixos.org\ntrusted-public-keys = cache.solnix.io-1:8UNrVAOSOrI9PGHc8/pD2Yqp265ZeYb3OId+gv4+wm8= cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=\n' > "$G/etc/nix/nix.conf"
  echo 'root:x:0:0::/root:/bin/sh' > "$G/etc/passwd"
  # pkg(5) ownership + the early /dev/sad link (checks 9 and 10): owners are this
  # user's uid, so the test runs unprivileged.
  me=$(id -u); printf 'dladm:x:%s:65::/:\nnetadm:x:%s:65::/:\nnixbld1:x:30001:30000::/var/empty:/bin/false\n' "$me" "$me" >> "$G/etc/passwd"
  # solnix's fixed system accounts (30000 and up) are not personal: the D-Bus bus and the graphical installer's daemon
  printf 'messagebus:x:30081:30081::/var/run/dbus:/usr/bin/false\ncosmonaut:x:30082:30082::/var/lib/cosmonaut:/usr/bin/false\n' >> "$G/etc/passwd"
  echo 'nixbld::30000:nixbld1' > "$G/etc/group"
  mkdir -p "$G/etc/dladm" "$G/etc/ipadm" "$G/dev/sad"; : > "$G/etc/dladm/datalink.conf"
  ln -s ../../devices/pseudo/sad@0:admin "$G/dev/sad/admin"
  mkdir -p "$G/run/wrappers/bin"
  for w in passwd su ping w crontab login; do : > "$G/run/wrappers/bin/$w"; chmod 4555 "$G/run/wrappers/bin/$w"; done
  ln -s /var/run/dbus "$G/run/dbus"
  mkdir -p "$G/etc/svc/profile/site"
  echo '<service name="system/update-man-index" version="1" type="service"><instance name="default" enabled="false"/></service>' > "$G/etc/svc/profile/site/solnix.xml"
  mkdir -p "$G/etc/ssl/certs" "$G/nix/store/22222222222222222222222222222222-cacert/etc/ssl/certs"
  echo '-----BEGIN CERTIFICATE-----' > "$G/nix/store/22222222222222222222222222222222-cacert/etc/ssl/certs/ca-bundle.crt"
  ln -s /nix/store/22222222222222222222222222222222-cacert/etc/ssl/certs/ca-bundle.crt "$G/etc/ssl/certs/ca-certificates.crt"
  printf 'ap::sysinit:/sbin/autopush -f /etc/iu.ap\nvol::sysinit:/sbin/mount -F tmpfs swap /system/volatile </dev/null\nls::sysinit:/sbin/sh /nix/store/33333333333333333333333333333333-solnix-live-store >/dev/msglog 2>&1 </dev/null\n' > "$G/etc/inittab"
  : > "$G/nix/store/33333333333333333333333333333333-solnix-live-store"; mkdir -p "$G/nix/.rw-store"; }
TL=/nix/store/00000000000000000000000000000000-solnix-system-x
tot=0; bad=0
while IFS='|' read -r name break want; do
  G="$W/$name"; good "$G"; ( cd "$G" && eval "$break" )
  out=$(closure_contract_checks "$G" 2>&1 | grep '^FAIL:' | grep -v 'store DB')
  tot=$((tot+1))
  # the guard for THIS defect must be the FIRST failure (later ones may be its cascade)
  if echo "$out" | head -1 | grep -qE "$want"; then echo "PASS  $name -> $(echo "$out" | head -1 | cut -c1-100) [+$(($(echo "$out" | grep -c .)-1)) cascade]"
  else echo "MISS  $name: want /$want/ alone, got: $(echo "$out" | tr '\n' ';' | cut -c1-200)"; bad=$((bad+1)); fi
done <<'CASES'
no-current-system|rm run/current-system|not a solnix toplevel
current-not-in-store|find nix/store/00000000000000000000000000000000-solnix-system-x -delete|not in the media's store
profile-wrong|rm nix/var/nix/profiles/system-1-link; ln -s /nix/store/x nix/var/nix/profiles/system-1-link|system profile
usr-bin-real|rm usr/bin; mkdir usr/bin|/usr/bin is a real directory
host-elf|mkdir -p lib; printf '\177ELF\002' > lib/libc.so.1|ELF files outside the store
installer-copies-root|echo 'SELF_INSTALL=1' >> nix/store/00000000000000000000000000000000-solnix-system-x/bin/solnix-install|live-root copy step
retired-key|sed -i 's/8UNrVAOSOrI9PGHc8\/pD2Yqp265ZeYb3OId+gv4+wm8=/5HAVNxgJW1VK0O6lHSq45MSUwddLO6EM2Rz4NEjRUVk=/' etc/nix/nix.conf|does not trust cache.solnix.io-1:8UNr
extra-key|sed -i 's/^trusted-public-keys = /trusted-public-keys = evil-1:AAAA= /' etc/nix/nix.conf|trusts keys other than
trusted-media-subst|sed -i 's,^substituters = ,&file:///var/tmp/solnix-media-store?trusted=true ,' etc/nix/nix.conf|accepts packages from somewhere other
unsigned-ok|echo 'require-sigs = false' >> etc/nix/nix.conf|accepts packages from somewhere other
no-solnix-subst|sed -i 's,https://cache.solnix.io ,,' etc/nix/nix.conf|no https://cache.solnix.io substituter
personal-user|echo 'jdoe:x:1000:10::/home/jdoe:/bin/sh' >> etc/passwd|personal account
personal-user-top|echo 'jdoe:x:29999:10::/home/jdoe:/bin/sh' >> etc/passwd|personal account
no-build-users|sed -i '/^nixbld1:/d' etc/passwd|nix build users missing
baked-key|mkdir -p root/.ssh; echo ssh-ed25519 AAAA > root/.ssh/authorized_keys|authorized_keys file is baked
dladm-root-owned|sed -i 's/^dladm:x:[0-9]*:/dladm:x:0:/' etc/passwd|datalink.conf is owned by uid
ipadm-wrong-owner|sed -i 's/^netadm:x:[0-9]*:/netadm:x:4242:/' etc/passwd|/etc/ipadm is owned by uid
no-sad-admin|rm dev/sad/admin|no /dev/sad/admin
no-ca-link|rm etc/ssl/certs/ca-certificates.crt|no /etc/ssl/certs/ca-certificates.crt resolving
usr-lib-libc|mkdir -p usr/lib; ln -s /nix/store/x/usr/lib/libc usr/lib/libc|/usr/lib/libc exists
man-index-on|: > etc/svc/profile/site/solnix.xml|update-man-index is not preset off
etc-hardlink|: > etc/a; ln etc/a etc/b|hard-linked files in /etc or /var
no-wrapper|rm run/wrappers/bin/ping|setuid programs missing from /run/wrappers/bin
verbose-boot|mkdir -p boot; echo 'boot-args="-v"' > boot/loader.conf|loader.conf boots verbose
wrapper-not-setuid|chmod 0555 run/wrappers/bin/su|setuid programs missing from /run/wrappers/bin
no-run-dbus|rm run/dbus|/run/dbus is not a link to /var/run/dbus
run-dbus-dir|rm run/dbus; mkdir run/dbus|/run/dbus is not a link to /var/run/dbus
no-ls-line|sed -i '/^ls::/d' etc/inittab|no RAM store for nix
no-rw-store|rmdir nix/.rw-store|no RAM store for nix
ls-not-in-store|rm nix/store/33333333333333333333333333333333-solnix-live-store|no RAM store for nix
CASES
g="$W/good"; good "$g"; gout=$(closure_contract_checks "$g" 2>&1 | grep '^FAIL:' | grep -v 'store DB')
[ -z "$gout" ] && echo "PASS  good root: no FAIL" || { echo "MISS  good root fails: $gout"; bad=$((bad+1)); }
echo "== $((tot-bad+1))/$((tot+1)) controls behave"; [ "$bad" = 0 ]
