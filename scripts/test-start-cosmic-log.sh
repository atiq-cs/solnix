#!/bin/sh
# scripts/test-start-cosmic-log.sh [snippet]: pkgs/illumos/graphics/start-cosmic-log.sh (spliced into start-cosmic) sends the
# session's output to $XDG_STATE_HOME/cosmic-session/session-<time>.log, keeps the newest 5 and caps each one, and pins the
# GNOME-keyring default collection to `login`. Any POSIX sh (illumos /sbin/sh
# too); no session needed. Negative control: the same steps without the snippet leave no log and write no keyring pointer.
set -u
S=${1:-$(dirname "$0")/../pkgs/illumos/graphics/start-cosmic-log.sh}
T=$(mktemp -d) || exit 1; fails=0
trap 'rm -f "$T"/state*/cosmic-session/* "$T"/empty.sh "$T"/nocap.sh "$T"/pin-neg.sh; rm -rf "$T"/.local "$T"/pinneg; rmdir "$T"/state*/cosmic-session "$T"/state* "$T" 2>/dev/null' EXIT
ok() { echo "ok   $*"; }; no() { echo "FAIL $*"; fails=$((fails + 1)); }
run() { XDG_STATE_HOME=$2 HOME=$T sh -c ". \"$1\"; echo marker-out; echo marker-err >&2; echo bt=\$RUST_BACKTRACE"; }
o=$(run "$S" "$T/state"); D=$T/state/cosmic-session
[ -z "$o" ] && ok "stdout is not the terminal" || no "stdout still on the terminal: $o"
l=$(ls "$D"/session-*.log 2>/dev/null | head -1)
[ -n "$l" ] && grep -q '^start-cosmic: ' "$l" && grep -q marker-out "$l" && grep -q marker-err "$l" &&
    ok "stdout+stderr in ${l#$T/}" || no "no log with both streams"
grep -q '^bt=1$' "$l" 2>/dev/null && ok "RUST_BACKTRACE=1" || no "RUST_BACKTRACE not set"
# keyring default-collection pin: the first run (HOME=$T) must leave the pointer naming `login`.
kd=$T/.local/share/keyrings
[ "$(cat "$kd/default" 2>/dev/null)" = login ] && ok "keyring default pinned to login" || no "keyring default not pinned ($(cat "$kd/default" 2>/dev/null))"
# a stale pointer (a migration's flip) is rewritten to login and the old value is kept as a backup.
printf Default_keyring > "$kd/default"
run "$S" "$T/state" > /dev/null
[ "$(cat "$kd/default" 2>/dev/null)" = login ] && ok "stale default rewritten to login" || no "stale default not rewritten"
ls "$kd"/default.start-cosmic-bak-* >/dev/null 2>&1 &&
    grep -q '^Default_keyring$' "$kd"/default.start-cosmic-bak-* 2>/dev/null &&
    ok "old default backed up" || no "old default not backed up"
# idempotent: a run with the pointer already `login` writes no new backup.
rm -f "$kd"/default.start-cosmic-bak-*
run "$S" "$T/state" > /dev/null
ls "$kd"/default.start-cosmic-bak-* >/dev/null 2>&1 && no "re-pinned an already-login default" || ok "idempotent: no backup when already login"
# NEG: without the snippet nothing writes the pointer (the check can fail).
: > "$T/pin-neg.sh"
HOME=$T/pinneg XDG_STATE_HOME=$T/state sh -c ". \"$T/pin-neg.sh\"" 2>/dev/null
[ ! -e "$T/pinneg/.local/share/keyrings/default" ] && ok "NEG: no snippet, no pin" || no "NEG: pin happened without the snippet"
# rotation: 7 old logs + this login -> 5 left, the newest ones
i=1; while [ $i -le 7 ]; do : > "$D/session-2026010${i}T000000.log"; touch -t 20260101000$i "$D/session-2026010${i}T000000.log"; i=$((i + 1)); done
sleep 1; run "$S" "$T/state" > /dev/null
n=$(ls "$D"/session-*.log | wc -l | tr -d ' ')
[ "$n" = 5 ] && ok "5 logs kept" || no "$n logs kept, want 5"
[ -e "$D/session-20260107T000000.log" ] && [ ! -e "$D/session-20260101T000000.log" ] && ok "oldest removed first" ||
    no "rotation removed the wrong logs"
# state dir not writable: the session still starts, on the old stdout
o=$(XDG_STATE_HOME=/nonexistent/x HOME=/nonexistent sh -c ". \"$S\"; echo still-here" 2>/dev/null)
[ "$o" = still-here ] && ok "unwritable state dir: session starts, output unchanged" || no "unwritable state dir broke the start ($o)"
# negative control: without the snippet nothing is logged
: > "$T/empty.sh"; o=$(run "$T/empty.sh" "$T/state2" 2>&1)
[ ! -d "$T/state2" ] && echo "$o" | grep -q marker-out && ok "NEG: no snippet, no log (the check can fail)" || no "NEG control did not behave"
# size cap (BE 55: 14.9 GB in 25 min). A chatty client writes 8 MiB/s through the session's stdout for 6 s against a 2 MiB
# cap checked every 1 s. NEG: the same snippet with its watcher cut out must let the same flood grow the log past 40 MiB.
chatty() { # chatty <snippet> <state dir>: a session whose client floods its stdout, then a last line
    XDG_STATE_HOME=$2 HOME=$T SOLNIX_LOG_CAP_MB=2 SOLNIX_LOG_CHECK_S=1 sh -c ". \"$1\"
        i=0; while [ \$i -lt 6 ]; do dd if=/dev/zero bs=1048576 count=8 2>/dev/null | tr '\\0' x; sleep 1; i=\$((i + 1)); done
        echo; echo chatty-done"
}
chatty "$S" "$T/state3"; sleep 3; c=$(ls "$T"/state3/cosmic-session/session-*.log | head -1)
sz=$(wc -c < "$c" | tr -d ' ')
[ "$sz" -lt 20971520 ] && ok "cap: log is $sz bytes after a 48 MiB flood (cap 2 MiB + up to 1 s of output)" || no "cap: log is $sz bytes"
grep -q '^start-cosmic: ' "$c" && ok "cap keeps the start" || no "cap lost the start"
grep -q 'output dropped up to the last 1 MiB' "$c" && ok "cap leaves its marker" || no "no cap marker"
tail -c 20 "$c" | grep -q '^chatty-done$' && ok "the writer was not killed and wrote on after the cut" || no "the writer died or its last line is gone"
# the watcher is a fork of the session shell, so it has its argv: none may be left once the session has ended
ps -eo args | grep -q '[c]hatty-done' && no "the watcher outlived the session" || ok "the watcher ended with the session"
sed '/( set +e; trap/,/done ) </d' "$S" > "$T/nocap.sh"
grep -q 'kill -0' "$T/nocap.sh" && no "NEG snippet still has the watcher" || {
    chatty "$T/nocap.sh" "$T/state4"; c4=$(ls "$T"/state4/cosmic-session/session-*.log | head -1); sz4=$(wc -c < "$c4" | tr -d ' ')
    [ "$sz4" -gt 41943040 ] && ok "NEG: without the watcher the same flood grows the log to $sz4 bytes" || no "NEG did not grow ($sz4)"; }
[ $fails = 0 ] && { echo "RESULT PASS"; exit 0; } || { echo "RESULT FAIL ($fails)"; exit 1; }
