#!/bin/sh
# solnix-memguard -- pause the nix builds while the machine runs short of memory (modules/config/solnix-memguard.nix).
# An SMF contract loop, root (only root can signal the build users' processes). Every MG_INTERVAL s: if free memory is
# under FLOOR_KB, or cosmic-comp's RSS is over LEAK_KB (the i915 flip_done leak), it SIGSTOPs every build process, and
# SIGCONTs them once both recover. Free = vmstat free + the ZFS ARC above c_min. While free stays low, step() resumes
# the smallest build alone, and kills the largest if that cannot help (the stopped builds may hold the memory). A build process = real uid one of the build group's users (MG_GROUP, nix.conf's
# build-users-group) AND real gid that group: `pgrep -U <uids> -G <gid>`, ids from /etc/passwd and /etc/group, each pid
# re-checked (numeric, real and effective uid a build user, never 0) before its signal. No argv patterns: nothing else
# is ever signalled. A `pkill -f 'nix build'` (the test laptop's hand-run memguard to 2026-11-15) stops only the client: the
# daemon's build ran on, measured 7 -> 17 ticks in 10 s. TERM (svcadm disable, :kill) CONTs what it paused; at start
# it adopts builds a killed instance left stopped (paused=1), so the next good round CONTs them. Log: stdout (the SMF log).
#   solnix-memguard [list]     no args: the SMF loop; list: print the build pids it would signal
FLOOR_KB=${FLOOR_KB:-4194304}      # pause builds if free RAM < 4 GiB
LEAK_KB=${LEAK_KB:-4194304}        # cosmic-comp RSS over 4 GiB = the leak is running -> pause + alert
INTERVAL=${MG_INTERVAL:-15}
HARD_KB=${HARD_KB:-1048576}        # a build resumed alone that pushes free under 1 GiB: kill the largest build
STUCK=${MG_STUCK_ROUNDS:-4}        # paused rounds without progress before one build is resumed alone
GIVEUP=${MG_GIVEUP_ROUNDS:-80}     # paused rounds without progress (20 min at 15 s) before the largest is killed
KILL_WAIT=${MG_KILL_WAIT:-10}      # seconds between a build's TERM and its KILL
GRP=${MG_GROUP:-nixbld}
say(){ printf '%s %s\n' "$(date -u +%FT%TZ)" "$*"; }
PASSWD=${MG_PASSWD:-/etc/passwd} GROUPS_FILE=${MG_GROUP_FILE:-/etc/group}   # test seams
gid=$(awk -F: -v n="$GRP" '$1==n {print $3}' "$GROUPS_FILE")
case "$gid" in ''|*[!0-9]*|0) say "memguard FATAL: group $GRP's gid '$gid' is not a non-zero number"; exit 1;; esac
# the build users: primary group $GRP, named <group>N (nix's convention), uid a non-zero number
uids=$(awk -F: -v g="$gid" -v n="$GRP" '$4==g && $1 ~ ("^" n "[0-9]+$") && $3 ~ /^[0-9]+$/ && $3 != 0 {printf "%s%s", s, $3; s=","}' "$PASSWD")
[ -n "$uids" ] || { say "memguard FATAL: no ${GRP}N users in group $gid"; exit 1; }
# this zone's only: the uids above are this zone's (a builder zone has its own users and its own guard)
zone=$(zonename 2>/dev/null); [ -n "$zone" ] || { say "memguard FATAL: zonename failed"; exit 1; }
isbuild() { case ",$uids," in *",$1,"*) [ "$1" != 0 ];; *) false;; esac; }
builds() {  # pids of build processes, each re-checked
  for p in $(pgrep -z "$zone" -U "$uids" -G "$gid" 2>/dev/null); do
    case "$p" in ''|*[!0-9]*) continue;; esac
    ru=$(ps -o ruid= -p "$p" 2>/dev/null | tr -d ' '); eu=$(ps -o uid= -p "$p" 2>/dev/null | tr -d ' ')
    isbuild "$ru" && isbuild "$eu" && echo "$p"
  done; }
sig() {  # sig STOP|CONT [sid]: signal every build pid, except session sid's; prints how many
  n=0; for p in $(builds); do
    [ -n "${2:-}" ] && [ "$(ps -o sid= -p "$p" 2>/dev/null | tr -d ' ')" = "$2" ] && continue
    kill -"$1" "$p" 2>/dev/null && n=$((n+1)); done; echo $n; }
sigsid() {  # sigsid SIG sid: signal the build pids of session sid only
  for p in $(builds); do
    [ "$(ps -o sid= -p "$p" 2>/dev/null | tr -d ' ')" = "$2" ] && kill -"$1" "$p" 2>/dev/null; done; }
# One build = one session: nix runs each builder under setsid(), so its whole process tree shares the builder's sid.
groups() {  # "rss_kb sid" per build session, smallest first
  for p in $(builds); do
    ps -o sid= -o rss= -p "$p" 2>/dev/null
  done | awk 'NF == 2 {r[$1]+=$2} END {for (s in r) print r[s], s}' | sort -n; }
# Free memory as the fleet counts it: vmstat free plus the ZFS ARC above c_min, which the ARC gives back on demand.
memfree() {
  v=$(vmstat 1 2 2>/dev/null | tail -1 | awk '{print $5}')
  a=$(kstat -p zfs:0:arcstats:size zfs:0:arcstats:c_min 2>/dev/null |
    awk '$1 ~ /:size$/ {s=$2} $1 ~ /:c_min$/ {m=$2} END {if (s > m) printf "%d", (s - m) / 1024; else print 0}')
  echo $(( ${v:-0} + ${a:-0} )); }
# Killing a build: TERM, then CONT (a stopped process acts on TERM only once it runs), then KILL what is left.
killsid() {
  sigsid TERM "$1"; sigsid CONT "$1"; sleep "$KILL_WAIT"; sigsid KILL "$1"; }
# One paused round. The stopped builds may be what holds the memory, so waiting for free to rise can wait forever
# (the test laptop 2026-11-19: two llvm links, 23 GB, stopped 2 h at 4.1 GB free). Progress = free rose by 256 MiB or a build
# ended. After STUCK rounds without it, CONT the smallest build alone so it can finish; the rest stay stopped. If the
# one running pushes free under HARD_KB, or GIVEUP rounds pass without progress, kill the largest build (nix fails
# that build; the queue builder holds the job).
step() {
  g=$(groups); cnt=$(echo "$g" | grep -c .)
  if [ "$free" -gt $((base + 262144)) ] || [ "$cnt" -lt "$ngrp" ]; then stuck=0 idle=0 base=$free
  else stuck=$((stuck+1)) idle=$((idle+1)); fi
  ngrp=$cnt
  if [ -n "$run" ] && ! echo "$g" | awk -v s="$run" '$2 == s {f=1} END {exit !f}'; then
    say "ENDED build session $run: free=${free}KB, $cnt builds left stopped"; run=
  fi
  [ "$cnt" -gt 0 ] || return 0
  big=$(echo "$g" | tail -1); bsid=${big#* }; big=${big% *}
  if { [ -n "$run" ] && [ "$free" -lt "$HARD_KB" ]; } || [ "$idle" -ge "$GIVEUP" ]; then
    say "KILL build session $bsid (largest, ${big}KB RSS): free=${free}KB, hard floor ${HARD_KB}KB, $idle rounds without progress"
    killsid "$bsid"; [ "$run" = "$bsid" ] && run=; stuck=0 idle=0 base=$free
  elif [ -z "$run" ] && [ "$stuck" -ge "$STUCK" ]; then
    small=$(echo "$g" | head -1); run=${small#* }; small=${small% *}; sigsid CONT "$run"; stuck=0 base=$free
    say "RESUME-ONE build session $run (smallest, ${small}KB RSS): free=${free}KB stuck $STUCK rounds, $((cnt-1)) stay stopped"
  fi; }
# `solnix-memguard list`: print the build pids it would signal, and exit (the test and an operator's check)
[ "${1:-}" = list ] && { builds; exit 0; }
paused=0 run='' stuck=0 idle=0 base=0 ngrp=0
for p in $(builds); do [ "$(ps -o s= -p "$p" 2>/dev/null | tr -d ' ')" = T ] && paused=1; done
trap '[ "$paused" = 1 ] && say "memguard exit: CONT $(sig CONT) build processes"; exit 0' TERM INT HUP
say "memguard start (pid $$): FLOOR=${FLOOR_KB}KB free, LEAK=${LEAK_KB}KB cosmic-comp RSS; builds = the users of group $GRP ($gid), paused=$paused"
while :; do
  free=$(memfree)
  cc=$(pgrep -x cosmic-comp 2>/dev/null | head -1)
  ccrss=$( [ -n "$cc" ] && ps -o rss= -p "$cc" 2>/dev/null | tr -d ' ' || echo 0)
  nb=$(builds | head -1)
  if [ "${free:-0}" -lt "$FLOOR_KB" ] || [ "${ccrss:-0}" -gt "$LEAK_KB" ]; then
    if [ -n "$nb" ]; then
      [ "${free:-0}" -lt "$FLOOR_KB" ] || run=   # the leak alone: every build stops, none resumed or killed
      n=$(sig STOP "$run")   # every round while paused, so a build started since is stopped too
      [ "$paused" = 0 ] && base=$free ngrp=0 stuck=0 idle=0 && say "PAUSE builds ($n processes): free=${free}KB cosmic-comp RSS=${ccrss}KB (floor ${FLOOR_KB}/leak ${LEAK_KB})"
      paused=1
      [ "${free:-0}" -lt "$FLOOR_KB" ] && step
    fi
    [ "${ccrss:-0}" -gt "$LEAK_KB" ] && say "WARN cosmic-comp RSS ${ccrss}KB: the i915 flip_done leak may be active; a reboot may be needed"
  elif [ "$paused" = 1 ]; then
    say "RESUME builds ($(sig CONT) processes): free=${free}KB cosmic-comp RSS=${ccrss}KB"; paused=0 run=
  fi
  sleep "$INTERVAL" & wait $!   # wait, so a TERM runs the trap at once
done
