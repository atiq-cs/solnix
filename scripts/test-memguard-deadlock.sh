#!/usr/bin/env bash
# test-memguard-deadlock.sh -- solnix-memguard's paused-round logic (modules/config/solnix-memguard.sh), on any host.
# Each fake build is a real `setsid` shell loop (its own session, as nix's builders are) whose work advances only while
# it runs, so SIGSTOP really holds it. PATH shims stand in for the memory and process tables: pgrep lists the fake
# sessions' pids, ps reports each session leader's RSS from a table (the rest via the real ps), vmstat reports
# free = BASE - the RSS of the builds still alive, kstat reports the ARC, zonename says global.
#  (a) deadlock: two stopped builds hold the memory, free is stuck under the floor: the smaller is resumed alone, it
#      ends, free rises, the other resumes. NEG: the previous script (485e06eb) never resumes either.
#  (b) hopeless, no progress: after GIVEUP rounds the largest build is killed (TERM, then KILL).
#  (b2) hopeless, the one resumed build leaves free under HARD_KB: the largest is killed.
#  (c) normal: free drops, builds pause; free recovers, they resume; no RESUME-ONE or KILL.
#  (d) ARC above c_min counts as free: no pause. NEG: without it, a pause.
#  (e) too big to fit: a single 22 GiB build on a 32 GiB host is over the 50% resume ceiling, so it is KILLED, not
#      resumed (the lixi pageout_deadman panic, 2026-12-15, where the "smallest" build was itself too big). NEG: the
#      same build on a 64 GiB host fits and is resumed.
#  (f) the danger floor: paused builds leave RAW free under DANGER_KB -> the largest is SIGKILLed at once, with nothing
#      resumed, before pageout_deadman.
#   bash scripts/test-memguard-deadlock.sh [repo]   # exits 0 on pass, 1 on any FAIL
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}; S=$F/modules/config/solnix-memguard.sh; bad=0
ok() { echo "ok: $1"; }; no() { echo "FAIL: $1"; bad=1; }
T=$(mktemp -d); B=$T/bin; mkdir "$B"
u=$(id -u); g=$(id -g); [ "$u" != 0 ] || { echo "FAIL: run as a non-root user"; exit 1; }
printf 'mgt1:x:%s:%s::/:/bin/false\n' "$u" "$g" > "$T/passwd"; printf 'mgt::%s:\n' "$g" > "$T/group"
RPS=$(command -v ps)
cat > "$B/pgrep" <<SH
#!/bin/sh
case "\$*" in *cosmic-comp*) exit 1;; esac
for s in \$(cat "$T/sids" 2>/dev/null); do $RPS -e -o pid=,sid= | awk -v s=\$s '\$2 == s {print \$1}'; done
SH
cat > "$B/ps" <<SH
#!/bin/sh
case "\$*" in *rss=*) for p; do :; done; s=\$($RPS -o sid= -p "\$p" | tr -d ' ') || exit 1
  r=0; [ "\$p" = "\$s" ] && r=\$(cat "$T/rss.\$s" 2>/dev/null || echo 0); echo "\$s \$r"; exit;; esac
exec $RPS "\$@"
SH
cat > "$B/vmstat" <<SH
#!/bin/sh
f=\$(cat "$T/base"); for s in \$(cat "$T/sids" 2>/dev/null); do
  kill -0 "\$s" 2>/dev/null && f=\$((f - \$(cat "$T/rss.\$s"))); done
echo hdr; echo "0 0 0 1 \$f 0"
SH
printf '#!/bin/sh\ncat "%s/arc"\n' "$T" > "$B/kstat"; printf '#!/bin/sh\necho global\n' > "$B/zonename"
chmod +x "$B"/*
GL=()
# build <rss_kb> <ticks>: a session that ends after <ticks> x 0.1 s of running time (0 = never); sets BP
build() { setsid sh -c 'i=0; while [ "$1" = 0 ] || [ $i -lt "$1" ]; do sleep 0.1; i=$((i+1)); done' x "$2" &
  BP=$!; sleep 0.2; echo "$1" > "$T/rss.$BP"; echo "$BP" >> "$T/sids"; GL+=("$BP"); }
# start <script> <log>: the guard on the shims, 0.2 s rounds. TOTAL_KB / RESUME_FRAC / DANGER_KB pass through so a case
# can exercise the resume-fits ceiling and the raw-free danger kill; unset TOTAL_KB leaves the fits check fail-open.
start() { PATH=$B:$PATH MG_PASSWD=$T/passwd MG_GROUP_FILE=$T/group MG_GROUP=mgt FLOOR_KB=4194304 \
    TOTAL_KB=${TOTAL_KB:-} RESUME_FRAC=${RESUME_FRAC:-50} DANGER_KB=${DANGER_KB:-524288} \
    MG_INTERVAL=0.2 MG_STUCK_ROUNDS=4 MG_GIVEUP_ROUNDS=${GIVEUP:-1000} MG_KILL_WAIT=0.5 /bin/sh "$1" > "$2" 2>&1 &
  GP=$!; }
stop() { kill "$GP" 2>/dev/null; wait "$GP" 2>/dev/null
  for p in "${GL[@]}"; do kill -CONT "$p" 2>/dev/null; kill -KILL -- -"$p" 2>/dev/null; wait "$p" 2>/dev/null; done; GL=()
  : > "$T/sids"; }
waitlog() { local i=0; while [ $i -lt "${3:-600}" ]; do grep -q "$2" "$1" && return 0; sleep 0.1; i=$((i+1)); done
  return 1; }
alive() { kill -0 "$1" 2>/dev/null; }
st() { "$RPS" -o s= -p "$1" | tr -d ' '; }
trap 'stop; find "$T" -mindepth 1 -delete; rmdir "$T"' EXIT
noarc() { printf 'zfs:0:arcstats:size\t0\nzfs:0:arcstats:c_min\t0\n' > "$T/arc"; }
noarc

# (a) the lixi case: 15.7 + 7.1 GiB stopped, 4.0 GB free
build 16462643 0; A=$BP; build 7444889 15; Bb=$BP; echo $((16462643 + 7444889 + 4000000)) > "$T/base"
start "$S" "$T/a.log"
waitlog "$T/a.log" PAUSE && sleep 0.3 && [ "$(st "$A")" = T ] && ok "(a) both builds paused at 4.0 GB free" \
  || no "(a) no PAUSE: $(tail -2 "$T/a.log")"
if waitlog "$T/a.log" "RESUME-ONE build session $Bb" 600; then
  ok "(a) the smaller build resumed alone"
  [ "$(st "$A")" = T ] && ok "(a) the larger stays stopped meanwhile" || no "(a) larger in state $(st "$A")"
  # the round that sees it end may already see free over the floor: RESUME (no ENDED line) is then the right answer
  waitlog "$T/a.log" "RESUME builds" 600 && sleep 0.3 && [ "$(st "$A")" != T ] \
    && ok "(a) free rose: the larger resumed" || no "(a) no RESUME: $(tail -2 "$T/a.log")"
  alive "$Bb" && no "(a) the smaller one is still running" || ok "(a) the smaller one finished first"
else no "(a) never resumed one: $(tail -2 "$T/a.log")"; fi
stop

# NEG (a) with the previous script: free never rises, nothing resumes
O=$T/old.sh; git -C "$F" show 485e06eb:modules/config/solnix-memguard.sh > "$O"
build 16462643 0; A=$BP; build 7444889 15; Bb=$BP; echo $((16462643 + 7444889 + 4000000)) > "$T/base"
start "$O" "$T/n.log"; waitlog "$T/n.log" PAUSE; sleep 8
! grep -q RESUME "$T/n.log" && [ "$(st "$Bb")" = T ] && ok "NEG (a) the previous script stays deadlocked (8 s)" \
  || no "NEG (a) the previous script resumed: $(tail -2 "$T/n.log")"
stop

# (b) hopeless, no progress: neither ends, the resumed one leaves free over HARD: after GIVEUP rounds kill the largest
build 16462643 0; A=$BP; build 7444889 0; Bb=$BP; echo $((16462643 + 7444889 + 3000000)) > "$T/base"
GIVEUP=12 start "$S" "$T/b.log"
waitlog "$T/b.log" "KILL build session $A (largest" 600 && ok "(b) no progress: the largest killed" \
  || no "(b) no KILL: $(tail -2 "$T/b.log")"
sleep 1; ! alive "$A" && alive "$Bb" && ok "(b) the largest is gone, the smaller lives" \
  || no "(b) A alive=$(alive "$A" && echo y) B alive=$(alive "$Bb" && echo y)"
stop

# (b2) with one build resumed, free sits under the 1 GiB hard floor: kill the largest
build 16462643 0; A=$BP; build 7444889 0; Bb=$BP; echo $((16462643 + 7444889 + 900000)) > "$T/base"
start "$S" "$T/b2.log"
waitlog "$T/b2.log" "KILL build session $A" 600 && ok "(b2) under the hard floor with one resumed: the largest killed" \
  || no "(b2) no KILL: $(tail -2 "$T/b2.log")"
n=$(grep -c RESUME-ONE "$T/b2.log"); [ "$n" = 1 ] && ok "(b2) one build was resumed before the kill" \
  || no "(b2) RESUME-ONE x$n"
stop

# (c) normal: plenty, then short (pause), then plenty again (resume all)
build 2000000 0; A=$BP; build 1000000 0; Bb=$BP; echo 20000000 > "$T/base"
start "$S" "$T/c.log"; sleep 1
grep -q PAUSE "$T/c.log" && no "(c) paused at 17 GB free" || ok "(c) no pause with 17 GB free"
echo 6000000 > "$T/base"
waitlog "$T/c.log" PAUSE && sleep 0.5 && [ "$(st "$A")$(st "$Bb")" = TT ] && ok "(c) 3 GB free: both paused" \
  || no "(c) no PAUSE"
echo 20000000 > "$T/base"
waitlog "$T/c.log" "RESUME builds" && sleep 0.3 && [ "$(st "$A")" != T ] && [ "$(st "$Bb")" != T ] \
  && ok "(c) free recovered: both resumed" || no "(c) no RESUME"
grep -qE 'RESUME-ONE|KILL' "$T/c.log" && no "(c) a RESUME-ONE or KILL in the normal case" || ok "(c) no RESUME-ONE or KILL"
stop

# (d) 3 GB vmstat free + 2 GiB of ARC above c_min: no pause; NEG with no ARC: a pause
build 1000000 0; A=$BP; echo 4000000 > "$T/base"
printf 'zfs:0:arcstats:size\t%s\nzfs:0:arcstats:c_min\t%s\n' $((3 * 1073741824)) 1073741824 > "$T/arc"
start "$S" "$T/d.log"; sleep 1.5
! grep -q PAUSE "$T/d.log" && [ "$(st "$A")" != T ] && ok "(d) ARC above c_min counts as free: no pause" \
  || no "(d) paused: $(tail -1 "$T/d.log")"
noarc
waitlog "$T/d.log" PAUSE && ok "(d) NEG without the ARC: paused" || no "(d) NEG no PAUSE"
stop

# (e) the lixi panic, fixed: a single 22 GiB build on a 32 GiB host (TOTAL_KB), free under the floor but above the
# danger floor. The smallest (== the only) build is over the 50% resume ceiling (16 GiB), so resuming it cannot help:
# memguard KILLS it instead of resuming it back to OOM. NEG: the SAME build on a 64 GiB host fits, so it is resumed.
build 23000000 0; A=$BP; echo $((23000000 + 2000000)) > "$T/base"   # 22 GiB RSS, ~2 GiB free (under 4 GiB floor, over 512 MiB danger)
TOTAL_KB=$((32 * 1024 * 1024)) start "$S" "$T/e.log"
if waitlog "$T/e.log" "KILL build session $A" 600; then
  grep -q 'resume ceiling' "$T/e.log" && ok "(e) too-big build killed for exceeding the resume ceiling, not resumed" \
    || no "(e) killed but not for the ceiling: $(tail -2 "$T/e.log")"
  ! grep -q RESUME-ONE "$T/e.log" && ok "(e) the too-big build was never resumed" || no "(e) a RESUME-ONE slipped through"
  sleep 1; ! alive "$A" && ok "(e) the too-big build is gone" || no "(e) the too-big build still alive"
else no "(e) never killed the too-big build: $(tail -2 "$T/e.log")"; fi
stop

# NEG (e): the same 22 GiB build on a 64 GiB host is under the 32 GiB ceiling -> it fits and is resumed, not killed.
build 23000000 0; A=$BP; echo $((23000000 + 2000000)) > "$T/base"
TOTAL_KB=$((64 * 1024 * 1024)) start "$S" "$T/en.log"
waitlog "$T/en.log" "RESUME-ONE build session $A" 600 && ! grep -q 'resume ceiling' "$T/en.log" \
  && ok "NEG (e) the build fits a 64 GiB host: resumed, not killed" || no "NEG (e): $(tail -2 "$T/en.log")"
stop

# (f) the danger floor: two builds paused, RAW free under DANGER_KB (512 MiB). Even with nothing resumed, the largest is
# SIGKILLed at once -- the last line of defence before pageout_deadman, which no RESUME-ONE wait (STUCK rounds) would beat.
build 16000000 0; A=$BP; build 7000000 0; Bb=$BP; echo $((16000000 + 7000000 + 300000)) > "$T/base"   # ~300 MiB raw free
DANGER_KB=524288 start "$S" "$T/f.log"
if waitlog "$T/f.log" "KILL build session $A" 600; then
  grep -q 'danger floor' "$T/f.log" && ok "(f) raw free under the danger floor: the largest killed at once" \
    || no "(f) killed but not for the danger floor: $(tail -2 "$T/f.log")"
  ! grep -q RESUME-ONE "$T/f.log" && ok "(f) no build was resumed before the danger kill" || no "(f) a RESUME-ONE preceded it"
  sleep 1; ! alive "$A" && alive "$Bb" && ok "(f) the largest is gone, the smaller lives" \
    || no "(f) A alive=$(alive "$A" && echo y) B alive=$(alive "$Bb" && echo y)"
else no "(f) never killed under the danger floor: $(tail -2 "$T/f.log")"; fi
stop
[ $bad = 0 ] && echo "PASS" || echo "FAILED"; exit $bad
