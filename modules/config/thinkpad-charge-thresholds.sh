#!/usr/bin/bash
# thinkpad-charge-thresholds [show | <start> <stop>] -- the battery's charge thresholds, as Linux's
# /sys/class/power_supply/BAT0/charge_control_{start,end}_threshold (tphkey's nodes, src/ports/tphkey/tphkey_attr.h).
# With two numbers it sets them, in the order that never crosses the pair (the driver refuses a start above the
# stop and a stop below the start, as thinkpad_acpi does), then reads both back and fails unless they match.
# Setting needs root (the nodes are 0644 root). TPHKEY_BAT_DIR points it elsewhere (tests).
set -u
dir=${TPHKEY_BAT_DIR:-/dev/power_supply/BAT0}
start_node=$dir/charge_control_start_threshold
stop_node=$dir/charge_control_end_threshold

die() { echo >&2 "thinkpad-charge-thresholds: $*"; exit 1; }
rd() { read -r v < "$1" || die "cannot read $1"; printf '%s\n' "$v"; }
wr() { printf '%s\n' "$2" > "$1" || die "cannot set ${1##*/} to $2"; }

[ -e "$start_node" ] && [ -e "$stop_node" ] \
  || die "no charge thresholds at $dir (not a ThinkPad, tphkey not loaded, or the firmware lacks BCTG/BCSG)"

case $# in
0) echo "start $(rd "$start_node") stop $(rd "$stop_node")"; exit 0 ;;
1) [ "$1" = show ] || die "usage: thinkpad-charge-thresholds [show | <start> <stop>]"
   echo "start $(rd "$start_node") stop $(rd "$stop_node")"; exit 0 ;;
2) ;;
*) die "usage: thinkpad-charge-thresholds [show | <start> <stop>]" ;;
esac

start=$1 stop=$2
[[ $start =~ ^[0-9]{1,3}$ && $stop =~ ^[0-9]{1,3}$ ]] || die "thresholds are whole percentages: '$start' '$stop'"
start=$((10#$start)) stop=$((10#$stop))   # "08" is decimal here, not bad octal
(( start <= 99 && stop >= 1 && stop <= 100 && start <= stop )) \
  || die "need 0 <= start <= 99, 1 <= stop <= 100 and start <= stop (got $start $stop)"

# Raising the stop first keeps start <= stop at every step when the new pair sits above the old one; lowering
# the start first does the same when it sits below.
if (( stop >= $(rd "$stop_node") )); then
  wr "$stop_node" "$stop"; wr "$start_node" "$start"
else
  wr "$start_node" "$start"; wr "$stop_node" "$stop"
fi
got_start=$(rd "$start_node") got_stop=$(rd "$stop_node")
[ "$got_start" = "$start" ] && [ "$got_stop" = "$stop" ] \
  || die "the firmware kept start $got_start stop $got_stop (asked for $start $stop)"
echo "start $got_start stop $got_stop"
