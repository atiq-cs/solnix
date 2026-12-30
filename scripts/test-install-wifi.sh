#!/usr/bin/env bash
# test-install-wifi.sh -- self-check for solnix-install's network step: wired default, Wi-Fi bind + join + DHCP on the
# Wi-Fi link, and wifi_save (solnix-nm's file shape). The blocks are extracted VERBATIM (awk anchors) and run with stub
# pcieadm/prtconf/dladm/update_drv/wpa-pmk/ipadm. Every guard has a negative control. Runs anywhere (no illumos).
set -u
SCRIPT="${1:-$(dirname "$0")/solnix-install}"
W=$(mktemp -d /tmp/wifitest.XXXXXX)
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=
awk '/^# NETWORK STEP \(wired \+ Wi-Fi\)/,/^# TIME ZONE STEP/' "$SCRIPT" | sed '$d' > "$W/net.sh"
awk '/^pick_one\(\) \{/,/^\}/' "$SCRIPT" > "$W/pick.sh"
grep -q '^network_step()' "$W/net.sh" && grep -q '^wifi_save()' "$W/net.sh" && bash -n "$W/net.sh" || { echo "FAIL  extract: anchors moved"; exit 1; }

# stubs: a fake system. CARD = the PCI id present ("" = none); BIND_OK=0: the driver does not attach;
# JOIN_OK=0: never associates. Every call is logged to $W/calls.
mkstubs() { # mkstubs <dir>
  local B=$1/bin; mkdir -p "$B" "$1/usr/lib/pci"
  cat > "$1/usr/lib/pci/pcieadm" <<'S'
#!/bin/bash
echo "pcieadm $*" >> "$CALLS"; echo "8086:7113"; [ -n "${CARD:-}" ] && echo "8086:${CARD^^}"; exit 0
S
  cat > "$B/prtconf" <<'S'
#!/bin/bash
exit 0
S
  cat > "$B/update_drv" <<'S'
#!/bin/bash
echo "update_drv $*" >> "$CALLS"; [ "${BIND_OK:-1}" = 1 ] && touch "$STATE/bound.$4"; exit 0
S
  cat > "$B/dladm" <<'S'
#!/bin/bash
echo "dladm $*" >> "$CALLS"
case "$1" in
  show-phys) case "$*" in *link,media*) echo "e1000g0:Ethernet"; for d in iwm iwx; do [ -e "$STATE/bound.$d" ] && echo "${d}0:WiFi"; done ;;
             *) echo e1000g0; for d in iwm iwx; do [ -e "$STATE/bound.$d" ] && echo "${d}0"; done ;; esac ;;
  scan-wifi) printf 'homenet\ncafe net\n' ;;
  show-wifi) [ -e "$STATE/joined" ] && echo connected || echo disconnected ;;
esac; exit 0
S
  cat > "$B/wpa-pmk" <<'S'
#!/bin/bash
echo "wpa-pmk $*" >> "$CALLS"; [ "$1" = -f ] && [ -r "$2" ] || exit 1
[ "${JOIN_OK:-1}" = 1 ] && [ "$(head -1 "$2")" = "${GOODPSK:-correct horse}" ] && touch "$STATE/joined"; exit 0
S
  chmod +x "$B"/* "$1/usr/lib/pci/pcieadm"
}
# run <label> <expect ok|die> <die-regex|-> [env...]
run() {
  local label=$1 expect=$2 want=$3; shift 3
  local R="$W/r.$label"; mkdir -p "$R/state" "$R/be"; mkstubs "$R"; : > "$R/calls"
  ( set -u; for e in "$@"; do export "$e"; done
    export CALLS="$R/calls" STATE="$R/state"; PATH="$R/bin:$PATH"; ALTROOT="$R/be"
    die() { echo "DIE: $*"; exit 1; }; log() { echo "LOG: $*"; }; run_to() { shift; "$@"; }; sleep() { :; }
    bring_up_network() { echo "DHCP ${1:-<wired>}" >> "$CALLS"; }
    sed "s,/usr/lib/pci/pcieadm,$R/usr/lib/pci/pcieadm," "$W/net.sh" > "$R/net.sh"
    . "$W/pick.sh"; . "$R/net.sh"
    network_step; wifi_save || die "wifi_save failed"; echo "REACHED-END"
  ) < /dev/null > "$R.out" 2>&1
  local got=die; grep -q '^REACHED-END' "$R.out" && got=ok
  [ "$got" = die ] && [ "$want" != - ] && ! grep '^DIE:' "$R.out" | head -1 | grep -qE "$want" && got=die-for-the-wrong-reason
  if [ "$got" = "$expect" ]; then echo "PASS  $label -> $got $(grep '^DIE:' "$R.out" | head -1 | cut -c1-90)"; else
    echo "FAIL  $label: expected $expect, got $got"; sed 's/^/      | /' "$R.out" | tail -6; FAILED=1; fi
}
chk() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; FAILED=1; fi; }
printf 'correct horse\n' > "$W/psk"; chmod 600 "$W/psk"; printf 'wrong one\n' > "$W/badpsk"

run wired-default ok - CARD=51f0
chk "no answer, no tty: wired DHCP, the Wi-Fi card untouched" 'grep -qx "DHCP <wired>" "$W/r.wired-default/calls" && ! grep -q update_drv "$W/r.wired-default/calls"'
run skip ok - SOLNIX_NET=skip
chk "SOLNIX_NET=skip: no DHCP at all" '! grep -q "^DHCP" "$W/r.skip/calls"'
run wifi-iwx ok - CARD=51f0 SOLNIX_NET=wifi SOLNIX_WIFI_SSID=homenet SOLNIX_WIFI_PSK_FILE="$W/psk"
chk "AX211 (51f0): binds iwx with the quoted pciex id" 'grep -qx "update_drv -a -i \"pciex8086,51f0\" iwx" "$W/r.wifi-iwx/calls"'
chk "joins with wpa-pmk -f <file> <ssid> <link>, then DHCP on iwx0 (not the wired NIC)" 'grep -q "^wpa-pmk -f .*psk homenet iwx0$" "$W/r.wifi-iwx/calls" && grep -qx "DHCP iwx0" "$W/r.wifi-iwx/calls"'
P="$W/r.wifi-iwx/be"
chk "saved: /etc/wifi/homenet.psk mode 0600 holding the passphrase" '[ "$(ls -l "$P/etc/wifi/homenet.psk" | cut -c1-10)" = "-rw-------" ] && [ "$(cat "$P/etc/wifi/homenet.psk")" = "correct horse" ]'
chk "saved: networks line uuid<TAB>hex(ssid)<TAB>/etc/wifi/homenet.psk, mode 0600" 'grep -qE "^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}	686f6d656e6574	/etc/wifi/homenet.psk\$" "$P/var/lib/solnix-nm/networks" && [ "$(wc -l < "$P/var/lib/solnix-nm/networks" | tr -d " ")" = 1 ] && [ "$(ls -l "$P/var/lib/solnix-nm/networks" | cut -c1-10)" = "-rw-------" ]'
chk "the passphrase is in no log line" '! grep -q "correct horse" "$W/r.wifi-iwx.out"'
run wifi-iwm-space-ssid ok - CARD=a370 SOLNIX_NET=wifi "SOLNIX_WIFI_SSID=cafe net" SOLNIX_WIFI_PSK_FILE="$W/psk"
chk "AC 9560 (a370): binds iwm" 'grep -q "pciex8086,a370\" iwm$" "$W/r.wifi-iwm-space-ssid/calls"'
chk "an SSID with a space is saved under a hex name (no path from the SSID)" '[ -f "$W/r.wifi-iwm-space-ssid/be/etc/wifi/x63616665206e6574.psk" ]'
# negative controls
run no-card die 'no supported Intel card' SOLNIX_NET=wifi SOLNIX_WIFI_SSID=homenet SOLNIX_WIFI_PSK_FILE="$W/psk"
run unsupported-card die 'no supported Intel card' CARD=1234 SOLNIX_NET=wifi SOLNIX_WIFI_SSID=homenet SOLNIX_WIFI_PSK_FILE="$W/psk"
run bind-fails die 'did not attach' CARD=51f0 BIND_OK=0 SOLNIX_NET=wifi SOLNIX_WIFI_SSID=homenet SOLNIX_WIFI_PSK_FILE="$W/psk"
run wrong-passphrase die 'could not join' CARD=51f0 SOLNIX_NET=wifi SOLNIX_WIFI_SSID=homenet SOLNIX_WIFI_PSK_FILE="$W/badpsk"
chk "a failed join saves nothing" '[ ! -e "$W/r.wrong-passphrase/be/etc/wifi" ]'
run no-ssid-no-tty die 'SOLNIX_WIFI_SSID is unset' CARD=51f0 SOLNIX_NET=wifi SOLNIX_WIFI_PSK_FILE="$W/psk"
run bad-mode die 'must be wired, wifi or skip' SOLNIX_NET=bluetooth
run psk-unreadable die 'cannot read the passphrase' CARD=51f0 SOLNIX_NET=wifi SOLNIX_WIFI_SSID=homenet SOLNIX_WIFI_PSK_FILE="$W/nonexistent"
[ -z "$FAILED" ] && echo "ALL WIFI CHECKS PASS" || { echo "WIFI CHECKS FAILED"; exit 1; }
