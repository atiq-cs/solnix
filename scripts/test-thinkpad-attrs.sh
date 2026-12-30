#!/usr/bin/env bash
# test-thinkpad-attrs.sh -- hardware.thinkpad.chargeThresholds and the tphkey attribute CLIs
# (modules/config/thinkpad-hotkeys.nix), at EVAL time plus the scripts run against fake nodes (no illumos
# needed; run on floki or werk):
#  - chargeThresholds null (default): no service; hotkeys on: both CLIs in systemPackages;
#  - { start = 75; stop = 80; }: site/thinkpad-charge-thresholds, transient, after milestone/devices, the CLI
#    called with "75 80";
#  - NEG: start above stop, and thresholds without hotkeys.enable, fail the assertions; stop = 0 and
#    start = 100 fail the option type;
#  - the CLIs on a directory of plain files: set in an order that never crosses the pair (a fake driver that
#    refuses a crossing write, as tphkey does), the read-back check, and the range checks.
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}; bad=0
ev() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1; }
want() { # want <name> <expect-regex> <expr> <module>
  out=$(ev "$3" "$4" | tail -1)
  if echo "$out" | grep -qE "$2"; then echo "ok: $1"; else echo "FAIL: $1: got: $out"; bad=1; fi; }
want_err() { # want_err <name> <expect-regex> <expr> <module>: the regex anywhere in the error trace
  if ev "$3" "$4" | grep -qE "$2"; then echo "ok: $1"; else echo "FAIL: $1: no match for $2"; bad=1; fi; }
svcs='builtins.filter (n: builtins.match "thinkpad.*" n != null) (builtins.attrNames c.smf.services)'
d='c.smf.services.thinkpad-charge-thresholds'; chk='c.system.assertionsChecked'
hk='hardware.thinkpad.hotkeys.enable = true'
ct='hardware.thinkpad.chargeThresholds = { start = 75; stop = 80; }'
names='map (p: p.name) (builtins.filter (p: p ? name && builtins.match "thinkpad-.*" p.name != null) c.environment.systemPackages)'
want "default: no thinkpad services" '^\[\]$' "$svcs" '{ }'
want "hotkeys alone: no service" '^\[\]$' "$svcs" "{ $hk; }"
want "hotkeys: both CLIs in systemPackages" '"thinkpad-charge-thresholds".*"thinkpad-kbd-light"|"thinkpad-kbd-light".*"thinkpad-charge-thresholds"' \
  "$names" "{ $hk; }"
want "no hotkeys: no CLIs" '^\[\]$' "$names" '{ }'
want "thresholds: one transient site service after milestone/devices" \
  '^"site transient svc:/milestone/devices:default"$' "$d.category + \" \" + $d.model + \" \" + builtins.concatStringsSep \" \" $d.requires" "{ $hk; $ct; }"
want "thresholds: the CLI sets 75 80" '/bin/thinkpad-charge-thresholds 75 80"$' "$d.start.exec" "{ $hk; $ct; }"
want "thresholds: assertions pass" '^true$' "$chk" "{ $hk; $ct; }"
want "stop = 100 (the firmware default) accepted" '/bin/thinkpad-charge-thresholds 0 100"$' "$d.start.exec" \
  "{ $hk; hardware.thinkpad.chargeThresholds = { start = 0; stop = 100; }; }"
want "NEG start above stop rejected" 'must not be above stop' "$chk" "{ $hk; hardware.thinkpad.chargeThresholds = { start = 81; stop = 80; }; }"
want "NEG thresholds without hotkeys rejected" 'needs hardware.thinkpad.hotkeys.enable' "$chk" "{ $ct; }"
want_err "NEG stop = 0 rejected by the type" 'chargeThresholds.stop. is not of type .integer between 1 and 100' "$d.start.exec" "{ $hk; hardware.thinkpad.chargeThresholds = { start = 0; stop = 0; }; }"
want_err "NEG start = 100 rejected by the type" 'chargeThresholds.start. is not of type .integer between 0 and 99' "$d.start.exec" "{ $hk; hardware.thinkpad.chargeThresholds = { start = 100; stop = 100; }; }"

# The CLIs on a directory of plain files standing in for the nodes.
T=$(mktemp -d); trap 'find "$T" -depth -delete' EXIT
B=$T/bat; L=$T/led; mkdir -p "$B" "$L"
CT="$F/modules/config/thinkpad-charge-thresholds.sh"; KL="$F/modules/config/thinkpad-kbd-light.sh"
bat() { printf '%s\n' "$1" > "$B/charge_control_start_threshold"; printf '%s\n' "$2" > "$B/charge_control_end_threshold"; }
run_ct() { TPHKEY_BAT_DIR=$B bash "$CT" "$@"; }
cli() { # cli <name> <want rc> <want stdout regex> <cmd...>
  local n=$1 rc=$2 re=$3; shift 3; "$@" > "$T/out" 2>&1; local got=$?
  if [ "$got" = "$rc" ] && grep -qE "$re" "$T/out"; then echo "ok: cli: $n"; else echo "FAIL: cli: $n: rc=$got: $(head -2 "$T/out")"; bad=1; fi; }
bat 0 100
cli "show" 0 '^start 0 stop 100$' run_ct
cli "set 75 80 from 0 100" 0 '^start 75 stop 80$' run_ct 75 80
cli "set 40 50 from 75 80 (start first)" 0 '^start 40 stop 50$' run_ct 40 50
cli "set 85 90 from 40 50 (stop first)" 0 '^start 85 stop 90$' run_ct 85 90
cli "leading zero is decimal" 0 '^start 8 stop 9$' run_ct 08 09
cli "NEG start above stop" 1 'start <= stop' run_ct 81 80
cli "NEG stop 0" 1 'need 0 <= start' run_ct 0 0
cli "NEG start 100" 1 'need 0 <= start' run_ct 100 100
cli "NEG not a number" 1 'whole percentages' run_ct 7x 80
cli "NEG one argument" 1 'usage' run_ct 75
# a firmware that does not keep a value: start is a link to the stop file, so the read-back sees start = stop
bat 0 100; ln -sf charge_control_end_threshold "$B/charge_control_start_threshold"
cli "NEG read-back mismatch" 1 'firmware kept start 80 stop 80' run_ct 75 80
rm -f "$B/charge_control_start_threshold"
cli "NEG no nodes" 1 'no charge thresholds' env TPHKEY_BAT_DIR="$T/none" bash "$CT"
# The crossing rule: the two writes come in the order that keeps start <= stop between them (tphkey refuses
# a crossing write, as thinkpad_acpi does). order prints the node names in write order, from the xtrace.
order() { # order <from start> <from stop> <to start> <to stop>
  bat "$1" "$2"; TPHKEY_BAT_DIR=$B bash -x "$CT" "$3" "$4" 2>&1 >/dev/null \
    | sed -n 's,^+* wr [^ ]*/\(charge_control_[a-z]*_threshold\) .*,\1,p' | tr '\n' ' '; }
same() { if [ "$2" = "$3" ]; then echo "ok: cli: $1"; else echo "FAIL: cli: $1: $2"; bad=1; fi; }
same "lowering the stop writes start first" "$(order 0 100 75 80)" "charge_control_start_threshold charge_control_end_threshold "
same "raising both writes stop first" "$(order 40 50 85 90)" "charge_control_end_threshold charge_control_start_threshold "

printf '1\n' > "$L/brightness"; printf '2\n' > "$L/max_brightness"
run_kl() { TPHKEY_LED_DIR=$L bash "$KL" "$@"; }
cli "kbd show" 0 '^1/2$' run_kl
cli "kbd set 2" 0 '^2/2$' run_kl 2
cli "kbd set 0" 0 '^0/2$' run_kl 0
cli "NEG kbd 3 above max" 1 'level is 0 to 2' run_kl 3
cli "NEG kbd no nodes" 1 'no keyboard light' env TPHKEY_LED_DIR="$T/none" bash "$KL"

if [ "$bad" = 0 ]; then echo "ALL PASS"; else echo "SOME FAILED"; exit 1; fi
