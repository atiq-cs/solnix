#!/bin/sh
# test-activate-norestart.sh -- step 4 of the activate script (modules/system/activation/default.nix): a changed
# service that is running is restarted, except one the generation lists as restartIfChanged = false (greetd, seatd:
# a restart ends the user's session), which gets one line saying so.  The loop is cut out of default.nix and run
# with stub svcs and svcadm.  Pure POSIX sh; runs anywhere.  usage: sh scripts/test-activate-norestart.sh
# shellcheck disable=SC2015 # every `test && ok ... || no ...` here: ok only echoes and cannot fail
# shellcheck disable=SC2016 # the grep pattern names Nix's ${...}; it must not expand
# shellcheck disable=SC2329 # the stubs in run() are called by the loop it sources from default.nix
# shellcheck disable=SC1091 # run() sources a file it has just written
set -u
F=$(cd "$(dirname "$0")/.." && pwd); D=${CHECK:-$F/modules/system/activation/default.nix}
T=$(mktemp -d "${TMPDIR:-/tmp}/norst.XXXXXX"); trap 'rm -f "$T"/* 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
bad=0; ok() { echo "ok   $1"; }; no() { echo "FAIL $1"; bad=1; }
# loop <default.nix>: the step 4 loop, with the two SMF commands turned into the stubs below
loop() { awk '/^    for f in \$changed; do$/ { on = 1 } on { print } on && /^    done$/ { exit }' "$1" \
	| sed -e 's,/usr/bin/svcs ,svcs_stub ,' -e 's,/usr/sbin/svcadm ,svcadm_stub ,'; }
# run <default.nix> <norestart> <changed>: prints the loop's lines; $T/did lists what svcadm was asked
run() {
	loop "$1" > "$T/loop.sh"; : > "$T/did"
	[ -s "$T/loop.sh" ] || { echo "no step 4 loop in $1"; return; }
	# shellcheck disable=SC2034 # the loop read below uses both
	( norestart=$2 changed=$3
	  svcs_stub() { echo online; }; svcadm_stub() { echo "$*" >> "$T/did"; }; needs_absent_project() { return 1; }
	  . "$T/loop.sh" ) 2>&1
}
K=svc:/application/keep:default; G=svc:/site/go:default
out=$(run "$D" "$K" "$K $G")
[ "$(cat "$T/did")" = "restart $G" ] && ok "only the service without the option is restarted" || no "restarted: $(tr '\n' ' ' < "$T/did")"
echo "$out" | grep "not restarting $K (restartIfChanged = false" > /dev/null && ok "the skip is announced in one line" || no "no line for the skipped service: $out"
# a name that only begins like a listed one is not listed; an empty list skips nothing
run "$D" "${K}2 x$K" "$K" > /dev/null
[ "$(cat "$T/did")" = "restart $K" ] && ok "a longer or prefixed name in the list does not match" || no "prefix: $(tr '\n' ' ' < "$T/did")"
run "$D" "" "$K $G" > /dev/null
[ "$(tr '\n' ' ' < "$T/did")" = "restart $K restart $G " ] && ok "an empty list restarts every changed service" || no "empty list: $(tr '\n' ' ' < "$T/did")"
# NEG: without the guard line the listed service is restarted, so the first check can fail
grep -v 'guard:norestart' "$D" > "$T/noguard.nix"
[ "$(wc -l < "$D")" -gt "$(wc -l < "$T/noguard.nix")" ] || no "NEG no guard:norestart line to remove"
run "$T/noguard.nix" "$K" "$K $G" > /dev/null
[ "$(tr '\n' ' ' < "$T/did")" = "restart $K restart $G " ] && ok "NEG without the guard line the listed service is restarted" || no "NEG: $(tr '\n' ' ' < "$T/did")"
# the list is built from the option, and greetd and seatd set it (as NixOS)
grep 'norestart="\${.*restartIfChanged.*config.smf.services' "$D" > /dev/null && ok "the list comes from smf.services.<name>.restartIfChanged" || no "norestart is not built from the option"
C=$F/modules/config/desktop-cosmic-config.nix
for s in seatd greetd; do
	awk -v s="$s" '$0 ~ "^    " s " = \\{$" { on = 1 } on && /restartIfChanged = false;/ { f = 1 } on && /^    };$/ { exit } END { exit !f }' "$C" \
		&& ok "$s sets restartIfChanged = false" || no "$s does not set restartIfChanged = false"
done
[ $bad -eq 0 ] && echo "PASS test-activate-norestart" || echo "FAILED test-activate-norestart"
exit $bad
