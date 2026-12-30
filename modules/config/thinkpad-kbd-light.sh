#!/usr/bin/bash
# thinkpad-kbd-light [<level>] -- the keyboard light, as Linux's /sys/class/leds/tpacpi::kbd_backlight
# (tphkey's nodes, src/ports/tphkey/tphkey_attr.h): with no argument it prints "<level>/<max>", with a level
# (0 off, 1 low, 2 high on the X1 Extreme Gen 5) it sets it and prints the level read back. The console user
# may set it (logindevperm hands brightness over for the session, as UPower sets it on Linux). TPHKEY_LED_DIR
# points it elsewhere (tests).
set -u
dir=${TPHKEY_LED_DIR:-/dev/leds/tpacpi::kbd_backlight}

die() { echo >&2 "thinkpad-kbd-light: $*"; exit 1; }
rd() { read -r v < "$1" || die "cannot read $1"; printf '%s\n' "$v"; }

[ -e "$dir/brightness" ] && [ -e "$dir/max_brightness" ] \
  || die "no keyboard light at $dir (not a ThinkPad, tphkey not loaded, or the firmware lacks MLCG)"
max=$(rd "$dir/max_brightness")
case $# in
0) echo "$(rd "$dir/brightness")/$max"; exit 0 ;;
1) ;;
*) die "usage: thinkpad-kbd-light [<level 0-$max>]" ;;
esac
if ! [[ $1 =~ ^[0-9]{1,3}$ ]] || (( $1 > max )); then die "the level is 0 to $max, not '$1'"; fi
level=$((10#$1))
printf '%s\n' "$level" > "$dir/brightness" || die "cannot set the level (console user or root only)"
got=$(rd "$dir/brightness")
[ "$got" = "$level" ] || die "the firmware kept level $got (asked for $level)"
echo "$got/$max"
