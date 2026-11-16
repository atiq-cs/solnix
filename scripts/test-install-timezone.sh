#!/usr/bin/env bash
# test-install-timezone.sh -- self-check for solnix-install's time zone step (timezone_step + timezone_apply).
# The functions are extracted VERBATIM (awk anchors), then run against a fake BE with a fake zoneinfo tree.
# Every guard has a negative control. Runs anywhere (no illumos).
set -u
SCRIPT="${1:-$(dirname "$0")/solnix-install}"
W=$(mktemp -d /tmp/tztest.XXXXXX)
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=
awk '/^TIMEZONE=""$/,/^# ZFS LAYOUT STEP/' "$SCRIPT" | sed '$d' > "$W/tz.sh"
awk '/^pick_one\(\) \{/,/^\}/' "$SCRIPT" > "$W/pick.sh"
grep -q '^timezone_step()' "$W/tz.sh" && grep -q '^timezone_apply()' "$W/tz.sh" && bash -n "$W/tz.sh" && bash -n "$W/pick.sh" \
  || { echo "FAIL  extract: anchors moved"; exit 1; }

mkbe() { # mkbe <dir> [init-is-link]: a BE with zoneinfo + /etc/default/init (TZ=UTC, as first-boot-defaults renders it)
  mkdir -p "$1/usr/share/lib/zoneinfo/America" "$1/usr/share/lib/zoneinfo/Europe" "$1/usr/share/lib/zoneinfo/tab" "$1/etc/default"
  : > "$1/usr/share/lib/zoneinfo/America/New_York"; : > "$1/usr/share/lib/zoneinfo/Europe/Berlin"; : > "$1/usr/share/lib/zoneinfo/UTC"
  printf '# c\nUS\t+404251-0740023\tAmerica/New_York\tEastern\nDE\t+5230+01322\tEurope/Berlin\n' > "$1/usr/share/lib/zoneinfo/tab/zone_sun.tab"
  if [ -n "${2:-}" ]; then printf 'TZ=UTC\n' > "$1/store-init"; ln -s "$1/store-init" "$1/etc/default/init"
  else printf 'TZ=UTC\nLANG=en_US.UTF-8\nLC_ALL=en_US.UTF-8\nUMASK=022\n' > "$1/etc/default/init"; fi
}
# run <label> <expect: ok|die> <die-regex|-> <cmd-to-run-after> [env...]
run() {
  local label=$1 expect=$2 want=$3 after=$4; shift 4
  local R="$W/be.$label"; mkbe "$R" "${LINK:-}"
  [ -n "${CFG:-}" ] && { mkdir -p "$R/etc/nixos"; printf '%s' "$CFG" > "$R/etc/nixos/configuration.nix"; }
  ( set -u; for e in "$@"; do export "$e"; done
    ALTROOT="$R"; die() { echo "DIE: $*"; exit 1; }; log() { echo "LOG: $*"; }
    . "$W/pick.sh"; . "$W/tz.sh"
    timezone_step; timezone_apply; eval "$after"; echo "REACHED-END"
  ) < "${STDIN:-/dev/null}" > "$R.out" 2>&1
  local got=die; grep -q '^REACHED-END' "$R.out" && got=ok
  [ "$got" = die ] && [ "$want" != - ] && ! grep '^DIE:' "$R.out" | head -1 | grep -qE "$want" && got=die-for-the-wrong-reason
  if [ "$got" = "$expect" ]; then echo "PASS  $label -> $got"; else
    echo "FAIL  $label: expected $expect, got $got"; sed 's/^/      | /' "$R.out" | tail -6; FAILED=1; fi
}
chk() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; FAILED=1; fi; }

run unattended-zone ok - '' SOLNIX_TIMEZONE=Europe/Berlin
chk "zone written once into /etc/default/init" '[ "$(grep -c "^TZ=" "$W/be.unattended-zone/etc/default/init")" = 1 ] && grep -qx "TZ=Europe/Berlin" "$W/be.unattended-zone/etc/default/init"'
chk "the other default/init lines kept" 'grep -qx "LANG=en_US.UTF-8" "$W/be.unattended-zone/etc/default/init" && grep -qx "UMASK=022" "$W/be.unattended-zone/etc/default/init"'
chk "no configuration.nix: the log says to set time.timeZone" 'grep -q "time.timeZone = \"Europe/Berlin\"" "$W/be.unattended-zone.out"'
run default-utc ok - ''
chk "no answer, no tty: TZ=UTC" 'grep -qx "TZ=UTC" "$W/be.default-utc/etc/default/init"'
# negative controls: each validation must refuse
run unknown-zone die 'not a zone' '' SOLNIX_TIMEZONE=Mars/Olympus
# ../ resolves to a REAL file here (the BE's /etc/default/init), so only the name check refuses it
run traversal-zone die 'not a zone' '' SOLNIX_TIMEZONE=../../../../etc/default/init
run absolute-zone die 'not a zone' '' SOLNIX_TIMEZONE=/etc/passwd
run directory-zone die 'not a zone' '' SOLNIX_TIMEZONE=America
LINK=1 run init-is-link ok - '' SOLNIX_TIMEZONE=Europe/Berlin
chk "a store-linked /etc/default/init is not written through" 'grep -qx "TZ=UTC" "$W/be.init-is-link/store-init" && grep -q "is a link into the configuration" "$W/be.init-is-link.out"'
CFG='{ config, ... }:
{
  networking.hostName = "h";
}
' run config-gets-zone ok - '' SOLNIX_TIMEZONE=America/New_York
chk "configuration.nix gains time.timeZone before its closing brace" 'grep -q "^  time.timeZone = \"America/New_York\";" "$W/be.config-gets-zone/etc/nixos/configuration.nix" && [ "$(tail -1 "$W/be.config-gets-zone/etc/nixos/configuration.nix")" = "}" ]'
CFG='{ ... }:
{
  time.timeZone = "Asia/Tokyo";
}
' run config-has-zone ok - '' SOLNIX_TIMEZONE=America/New_York
chk "an existing time.timeZone is left as it is" '[ "$(grep -c timeZone "$W/be.config-has-zone/etc/nixos/configuration.nix")" = 1 ] && grep -q Asia/Tokyo "$W/be.config-has-zone/etc/nixos/configuration.nix"'
# the interactive menu: region 3 (Europe in sorted order: UTC, America, Europe), then zone 1
# the step only prompts on a tty; drive the menu functions directly
mkbe "$W/be.menu"; ( ALTROOT="$W/be.menu"; die() { echo "DIE: $*"; exit 1; }; log() { :; }; . "$W/pick.sh"; . "$W/tz.sh"
  _zd="$ALTROOT/usr/share/lib/zoneinfo"; _tab="$_zd/tab/zone_sun.tab"
  _areas=$(awk '!/^#/ && NF>=3 {split($3,a,"/"); print a[1]}' "$_tab" | sort -u)
  _a=$(pick_one "region" "UTC
$_areas" < <(printf '3\n') 2>"$W/menu.err"); echo "AREA=$_a" ) > "$W/menu.out" 2>&1
chk "the region menu lists UTC, America, Europe and picks Europe for 3" 'grep -qx "AREA=Europe" "$W/menu.out" && grep -q "1) UTC" "$W/menu.err" && grep -q "3) Europe" "$W/menu.err" || { sed "s/^/      | /" "$W/menu.out"; false; }'
( . "$W/pick.sh"; pick_one t "a
b" < <(printf 'x\n9\n2\n') ) > "$W/pick.out" 2>"$W/pick.err"
chk "pick_one re-asks on a non-number and an out-of-range number" '[ "$(cat "$W/pick.out")" = b ] && grep -q "a number" "$W/pick.err" && grep -q "1 to 2" "$W/pick.err"'
( . "$W/pick.sh"; pick_one t "a
b" < /dev/null ) > "$W/pick2.out" 2>&1; _rc=$?
chk "pick_one fails on EOF (no silent default when input is gone)" '[ $_rc != 0 ]'
[ -z "$FAILED" ] && echo "ALL TIMEZONE CHECKS PASS" || { echo "TIMEZONE CHECKS FAILED"; exit 1; }
