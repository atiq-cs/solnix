#!/bin/sh
# test-switch-inhibitors.sh -- modules/system/activation/switch-inhibitors.sh against two fake toplevels.
# Pure POSIX sh; runs anywhere.
# PASS when a changed value refuses, an unchanged or one-sided name does not, and SOLNIX_NO_CHECK=1 lets a change
# through.  The negative control deletes the script's guard line and expects the refusal case to fail.
# usage: sh scripts/test-switch-inhibitors.sh   (CHECK=<file> tests another copy)
# shellcheck disable=SC2015 # every `test && echo PASS || { echo FAIL; fail=1; }` here: the echo cannot fail
# shellcheck disable=SC2016 # the sed and grep patterns name Nix's ${...}; they must not expand
set -u
C=${CHECK:-$(cd "$(dirname "$0")/.." && pwd)/modules/system/activation/switch-inhibitors.sh}
T=$(mktemp -d "${TMPDIR:-/tmp}/swinh.XXXXXX"); trap 'rm -f "$T"/*/* "$T"/*.sh "$T"/*.txt 2>/dev/null; rmdir "$T"/* "$T" 2>/dev/null' EXIT
mkdir -p "$T/old" "$T/new"
fail=0
# inh <dir> <name> <value>...: write <dir>/switch-inhibitors ("name<TAB>value" per line); no pairs = no file
inh() { d=$1; shift; rm -f "$T/$d/switch-inhibitors"; while [ $# -ge 2 ]; do printf '%s\t%s\n' "$1" "$2" >> "$T/$d/switch-inhibitors"; shift 2; done; }
# run <name> <want: ok|refuse> [VAR=value...]
run() {
  name=$1 want=$2; shift 2
  env "$@" sh "${SCRIPT:-$C}" "$T/old" "$T/new" > "$T/out.txt" 2> "$T/err.txt"; rc=$?
  got=ok; [ $rc = 0 ] || got=refuse
  if [ "$got" = "$want" ]; then echo "PASS $name ($got)"; else echo "FAIL $name: want $want, got $got (rc $rc): $(head -2 "$T/err.txt" | tr '\n' ' ')"; fail=1; fi
}
# the 2026-12-28 switch: nouveau held the dGPU, the new generation wanted nvidia
inh old dgpu-driver nouveau; inh new dgpu-driver nvidia;  run driver-changed        refuse
grep -q 'dgpu-driver: nouveau -> nvidia' "$T/err.txt" || { echo "FAIL driver-changed: the message does not name the change"; fail=1; }
grep -q "solnix-rebuild boot" "$T/err.txt" || { echo "FAIL driver-changed: the message does not say what to do"; fail=1; }
inh old dgpu-driver nouveau; inh new dgpu-driver nouveau; run driver-same           ok
inh old dgpu-driver none;    inh new dgpu-driver nvidia;  run none-to-nvidia        refuse
# a name only one side has is not a change (a generation from before the file, or a new inhibitor)
inh old;                     inh new dgpu-driver nvidia;  run old-has-no-file       ok
inh old dgpu-driver nouveau; inh new;                     run new-has-no-file       ok
inh old dgpu-driver nouveau; inh new other-thing x;       run name-only-in-old      ok
inh old a 1 dgpu-driver nouveau; inh new a 1 dgpu-driver nouveau b 2; run added-name-same-rest ok
# two names, one changed: refused, and only the changed one is named
inh old a 1 dgpu-driver nouveau; inh new a 1 dgpu-driver nvidia; run one-of-two-changed refuse
grep -q '^  a:' "$T/err.txt" && { echo "FAIL one-of-two-changed: names the unchanged value"; fail=1; }
# the override, as NixOS's NIXOS_NO_CHECK
inh old dgpu-driver nouveau; inh new dgpu-driver nvidia;  run forced                ok SOLNIX_NO_CHECK=1
# usage
sh "$C" "$T/old" > /dev/null 2>&1; [ $? = 64 ] && echo "PASS usage (64)" || { echo "FAIL usage"; fail=1; }
# negative control: without the guard line the changed driver must get through, so the case above can fail
grep -v 'guard:inhibit' "$C" > "$T/noguard.sh"
[ "$(wc -l < "$C")" -gt "$(wc -l < "$T/noguard.sh")" ] || { echo "FAIL neg: no guard:inhibit line to remove"; fail=1; }
inh old dgpu-driver nouveau; inh new dgpu-driver nouveau; SCRIPT="$T/noguard.sh" run NEG-noguard-refuses-unchanged refuse
# The refusal must come before anything changes: solnix-rebuild asks before it registers the generation, and
# switch-to-configuration before it activates.  order <default.nix> prints "ok ok" when both hold.
D=$(cd "$(dirname "$0")/.." && pwd)/modules/system/activation/default.nix
order() {
  awk '/switchInhibitorsCheck\} .* "\$out" \|\| exit 1/ { r = NR } /nix-env -p "\$PROFILES\/system" --set "\$out"/ { s = NR }
       /switchInhibitorsCheck\} .* "\$target" \|\| exit 1/ { c = NR } /^        do_activate "\$target"$/ && !a { a = NR }
       END { print (r && s && r < s ? "ok" : "late"), (c && a && c < a ? "ok" : "late") }' "$1"
}
[ "$(order "$D")" = "ok ok" ] && echo "PASS asked-before-register-and-activate" || { echo "FAIL order: $(order "$D") (solnix-rebuild, switch-to-configuration)"; fail=1; }
grep -v 'switchInhibitorsCheck} .* "\$out"' "$D" > "$T/unasked.sh"
[ "$(order "$T/unasked.sh")" = "late ok" ] && echo "PASS NEG-rebuild-unasked (late)" || { echo "FAIL NEG: solnix-rebuild without the check is not caught"; fail=1; }
awk '/switchInhibitorsCheck\} .* "\$target"/ { held = $0; next } { print } held != "" && /^        do_activate "\$target"$/ { print held; held = "" }' "$D" > "$T/after.sh"
[ "$(order "$T/after.sh")" = "ok late" ] && echo "PASS NEG-checked-after-activate (late)" || { echo "FAIL NEG: a check after do_activate is not caught"; fail=1; }
[ $fail = 0 ] && echo "PASS test-switch-inhibitors" || echo "FAILED test-switch-inhibitors"
exit $fail
