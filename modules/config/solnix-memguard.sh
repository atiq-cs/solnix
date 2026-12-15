#!/bin/sh
# solnix-memguard -- pause the nix builds while the machine runs short of memory (modules/config/solnix-memguard.nix).
# An SMF contract loop, root (only root can signal the build users' processes). Every MG_INTERVAL s: if free memory is
# under FLOOR_KB, or cosmic-comp's RSS is over LEAK_KB (the i915 flip_done leak), it SIGSTOPs every build process, and
# SIGCONTs them once both recover. Free = vmstat free + the ZFS ARC above c_min. While free stays low, step() resumes
# the smallest build alone -- but only if that build FITS this host (its RSS is under RESUME_FRAC% of physical RAM):
# resuming a build bigger than the host cannot help, it only runs the box back to OOM (the lixi pageout_deadman panic,
# 2026-12-15: memguard resumed a 22 GiB build on a 32 GiB host and it grew to OOM). step() kills the largest build when
# resuming cannot help (the stopped builds hold the memory), and -- the last line of defence -- SIGKILLs the largest the
# moment RAW vmstat free (NOT the ARC-inflated figure, which stays high as the ARC shrinks while real free crashes) drops
# under DANGER_KB, the pageout_deadman danger zone, before the kernel panics pushing a swap page to the ZFS zvol.
# A build process = real uid one of the build group's users (MG_GROUP, nix.conf's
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
DANGER_KB=${DANGER_KB:-524288}     # RAW vmstat free under 512 MiB: SIGKILL the largest build NOW, before pageout_deadman
RESUME_FRAC=${RESUME_FRAC:-50}     # resume a stopped build only if its RSS is under this % of physical RAM (else it won't fit)
TOTAL_KB=${TOTAL_KB:-}             # physical RAM in KiB; empty = read it from prtconf -m once at start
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
# RAW free: vmstat free ALONE, no ARC. The danger-floor kill watches this, not memfree(): as a runaway build grows the
# ARC shrinks toward c_min, so memfree() stays high (the reclaimable ARC) while real free crashes to the pageout_deadman
# zone (lixi 2026-12-15: freemem ~39 MB at panic). Only raw free tells us the swap-to-zvol write is about to deadlock.
rawfree() { vmstat 1 2 2>/dev/null | tail -1 | awk '{print $5+0}'; }
# Physical RAM in KiB, read once from prtconf -m (MiB), as solnix-builder.sh does. TOTAL_KB overrides it (the tests set
# it). Empty when prtconf fails -> the resume-fits check falls open (resume as before): a missing total must not wedge.
totalmem() { [ -n "$TOTAL_KB" ] && { echo "$TOTAL_KB"; return; }
  m=$(/usr/sbin/prtconf -m 2>/dev/null); case "$m" in ''|*[!0-9]*) echo 0;; *) echo $(( m * 1024 ));; esac; }
# Killing a build: TERM, then CONT (a stopped process acts on TERM only once it runs), then KILL what is left.
killsid() {
  sigsid TERM "$1"; sigsid CONT "$1"; sleep "$KILL_WAIT"; sigsid KILL "$1"; }
# One paused round. The stopped builds may be what holds the memory, so waiting for free to rise can wait forever
# (the test laptop 2026-11-19: two llvm links, 23 GB, stopped 2 h at 4.1 GB free). Progress = free rose by 256 MiB or a build
# ended. The checks run in strict danger-first order:
#   1. DANGER kill: RAW vmstat free under DANGER_KB -> SIGKILL the largest build at once, whatever else is true. This is
#      the last line of defence before the kernel's pageout_deadman panic (lixi 2026-12-15); it does not wait for a build
#      to be marked "run", because a single resumed build can crash raw free between two rounds.
#   2. HARD / GIVEUP kill: the one resumed build pushes memfree under HARD_KB, or GIVEUP rounds pass without progress.
#   3. RESUME-ONE: after STUCK rounds, CONT the smallest build alone -- BUT only if it fits (its RSS is under RESUME_FRAC%
#      of physical RAM). A build bigger than the host cannot be helped by resuming; resuming it only runs the box to OOM
#      (the lixi panic: the "smallest" was 22 GiB on 32 GiB). When nothing fits, kill the largest so the rest might.
# Killing a build fails only that build; the queue builder holds the job. A paused-forever or killed build beats a panic.
step() {
  g=$(groups); cnt=$(echo "$g" | grep -c .)
  rfree=$(rawfree)
  if [ "$free" -gt $((base + 262144)) ] || [ "$cnt" -lt "$ngrp" ]; then stuck=0 idle=0 base=$free
  else stuck=$((stuck+1)) idle=$((idle+1)); fi
  ngrp=$cnt
  if [ -n "$run" ] && ! echo "$g" | awk -v s="$run" '$2 == s {f=1} END {exit !f}'; then
    say "ENDED build session $run: free=${free}KB, $cnt builds left stopped"; run=
  fi
  [ "$cnt" -gt 0 ] || return 0
  big=$(echo "$g" | tail -1); bsid=${big#* }; big=${big% *}
  if [ "${rfree:-0}" -lt "$DANGER_KB" ]; then
    say "KILL build session $bsid (largest, ${big}KB RSS): RAW free=${rfree}KB under the ${DANGER_KB}KB danger floor -- pageout_deadman imminent"
    killsid "$bsid"; [ "$run" = "$bsid" ] && run=; stuck=0 idle=0 base=$free
  elif { [ -n "$run" ] && [ "$free" -lt "$HARD_KB" ]; } || [ "$idle" -ge "$GIVEUP" ]; then
    say "KILL build session $bsid (largest, ${big}KB RSS): free=${free}KB, hard floor ${HARD_KB}KB, $idle rounds without progress"
    killsid "$bsid"; [ "$run" = "$bsid" ] && run=; stuck=0 idle=0 base=$free
  elif [ -z "$run" ] && [ "$stuck" -ge "$STUCK" ]; then
    small=$(echo "$g" | head -1); ssid=${small#* }; small=${small% *}
    tot=$(totalmem); fit=$(( tot * RESUME_FRAC / 100 ))
    if [ "$tot" -gt 0 ] && [ "$small" -gt "$fit" ]; then
      say "KILL build session $bsid (largest, ${big}KB RSS): the smallest build is ${small}KB, over the ${fit}KB resume ceiling (${RESUME_FRAC}% of ${tot}KB RAM) -- none fit this host"
      killsid "$bsid"; stuck=0 idle=0 base=$free
    else
      run=$ssid; sigsid CONT "$run"; stuck=0 base=$free
      say "RESUME-ONE build session $run (smallest, ${small}KB RSS): free=${free}KB stuck $STUCK rounds, $((cnt-1)) stay stopped"
    fi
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
