#!/bin/ksh
# nvidia-thermal-ab.ksh ARM -- a bounded thermal test of the test laptop's nvidia dGPU (read-only: no driver,
# guard or BE change).
#
# ARM cold: tinygrad runs with nothing else holding the GPU, as on 2026-11-23: every run powers the GPU on,
#           boots RM/GSP (3-4 s with RM not yet managing it), runs, closes, and RTD3 cuts the power.
# ARM held: the same runs while nvmon holds /dev/nvidia0 open, so RM boots once and stays up (managing the
#           GPU) for the whole arm; nvmon logs RM's temperature, pstate and GPC/DRAM clocks at 1 Hz.
#
# The load is bounded: at most RUNS runs, one every GAP seconds.  A watcher samples the EC every second and,
# at STOP_C (85), kills the running tinygrad and ends the arm; no new run starts at or above START_C (75).
# The guard (site/solnix-nvidia-guard) stays online and unchanged throughout: it is the backstop.
# The EC's dGPU sensor GPUT reads only while the dGPU is powered: with RTD3 off it is 0x80 (kstat -1), so the
# log also records tmp0_C (THM0, the CPU/system sensor), psta, pr3_sta, fan_rpm and fan_mode every second.
#
# The watcher fails safe (2026-11-25 on the test laptop: a run hung in RM, the watcher blocked in wait at 85 C
# and never released nvmon, and one `date` exec failed under swap exhaustion):
# - the running child's pid is in $L/child.pid and nvmon's in $L/nvmon.pid; every kill goes by those files;
# - the arm ends, and nvmon is released first, at STOP_C, when a run outlives RUNMAX s, or when a
#   temperature read fails (kstat gives nothing or garbage: the watcher can no longer see the GPU);
# - a killed process gets KILLWAIT s to go; one that is still there is abandoned (logged, never waited for);
# - the clock is ksh93's own (SECONDS, printf %(%s)T): reading the time execs nothing, so it can't fail.
# usage: ksh scripts/nvidia-thermal-ab.ksh cold|held   (ksh93: illumos /bin/sh is ksh93 too)
#
# env (all required): T (tinygrad site-packages), NVRUN (a tinygrad script run as `$PY $NVRUN $T $TM`: one
#      bounded load that prints PASS), TM (tinymesa lib/amd64), NVMON (nvmon: with -m 0 it holds /dev/nvidia0
#      and logs RM's view at 1 Hz); optional PY (default tinygrad-python, the system's wrapper: it sets
#      PYTHONPATH, PATH to clang and LD_LIBRARY_PATH to llvm), RUNS (11), GAP (5), STOP_C (85), START_C (75),
#      RUNMAX (120), KILLWAIT (10), COOL (60), OUT (/var/tmp/nvidia-thermal).
set -u
ARM=${1:?"usage: nvidia-thermal-ab.ksh cold|held"}
for v in T NVRUN TM NVMON; do eval "[ -n \"\${$v:-}\" ]" || { echo "set $v" >&2; exit 2; }; done
: "${PY:=tinygrad-python}" "${RUNS:=11}" "${GAP:=5}" "${STOP_C:=85}" "${START_C:=75}"
: "${RUNMAX:=120}" "${KILLWAIT:=10}" "${COOL:=60}" "${OUT:=/var/tmp/nvidia-thermal}"
mkdir -p "$OUT"; L=$OUT/$ARM-$(TZ=UTC printf '%(%Y%m%dT%H%M%SZ)T' now); mkdir "$L" || exit 3
k() { kstat -p "dgputemp:0:ec:$1" 2>/dev/null | awk '{print $2}'; }
now() { echo "${SECONDS%.*}"; }
# gput: the EC's dGPU reading; -1 means powered off (no reading).  Prints nothing when the read itself fails.
gput() { t=$(k gput_C); case $t in -1|[0-9]|[0-9][0-9]|[0-9][0-9][0-9]) echo "$t";; esac; }
note() { echo "$*" | tee -a "$L/runs.log"; }
# stop_pid NAME: KILL the process named in $L/NAME.pid; wait for it at most KILLWAIT s, never longer.
stop_pid() {
  [ -s "$L/$1.pid" ] || return 0
  p=$(cat "$L/$1.pid"); kill -KILL "$p" 2>/dev/null; w=0
  while kill -0 "$p" 2>/dev/null && [ "$w" -lt "$KILLWAIT" ]; do sleep 1; ((w += 1)); done
  if kill -0 "$p" 2>/dev/null; then note "$1 pid $p still there ${KILLWAIT} s after KILL: abandoned"
  else note "$1 pid $p gone ${w} s after KILL"; fi
  : > "$L/$1.pid"
}
svcs -H site/solnix-nvidia-guard | grep -q online || { echo "guard not online: stop" >&2; exit 3; }
t=$(gput); [ -n "$t" ] || { echo "cannot read the EC's dGPU sensor: stop" >&2; exit 3; }
[ "$t" -lt "$START_C" ] || { echo "GPU at $t C, not under START_C $START_C: let it cool" >&2; exit 3; }

# Step 1: the 1 Hz EC log (runs until the arm ends).
( echo "utc gput_C tmp0_C psta pr3_sta fan_rpm fan_mode rm_up"
  while [ ! -f "$L/done" ]; do
    echo "$(printf '%(%s)T' now) $(k gput_C) $(k tmp0_C) $(k psta) $(k pr3_sta) $(k fan_rpm) $(k fan_mode)" \
      "$(kstat -p nvidia:0:rtd3:rm_up 2>/dev/null | awk '{print $2}')"
    sleep 1
  done ) > "$L/ec.log" 2>&1 &

# Step 2 (held arm): nvmon holds the GPU open; RM comes up once here, before the first run.
if [ "$ARM" = held ]; then
  "$NVMON" -m 0 > "$L/rm.log" 2>&1 & echo $! > "$L/nvmon.pid"; sleep 8
fi

# Step 3: the bounded runs, each watched every second.  why is set to the reason the arm ends early.
export PYTHONDONTWRITEBYTECODE=1 DEV=NV:NAK
why=; i=0
while [ $i -lt "$RUNS" ] && [ -z "$why" ]; do
  ((i += 1)); t=$(gput)
  [ -n "$t" ] || { why="run $i not started: the sensor read failed"; break; }
  [ "$t" -lt "$START_C" ] || { why="run $i not started: $t C >= START_C $START_C"; break; }
  s=$(now); "$PY" "$NVRUN" "$T" "$TM" > "$L/run$i.out" 2>&1 & echo $! > "$L/child.pid"
  p=$(cat "$L/child.pid")
  while kill -0 "$p" 2>/dev/null; do
    t=$(gput)
    if [ -z "$t" ]; then why="run $i stopped: the sensor read failed"
    elif [ "$t" -ge "$STOP_C" ]; then why="run $i stopped at $t C >= STOP_C $STOP_C"
    elif [ $(($(now) - s)) -ge "$RUNMAX" ]; then why="run $i stopped: still running after RUNMAX $RUNMAX s"
    fi
    [ -n "$why" ] && break
    sleep 1
  done
  if [ -n "$why" ]; then
    # Release the GPU first: nvmon is ours and dies; the child may be stuck in the driver.
    note "$why"; stop_pid nvmon; stop_pid child
  else
    wait "$p"; rc=$?; : > "$L/child.pid"
    note "run $i secs $(($(now) - s)) rc $rc pass $(grep -c PASS "$L/run$i.out") gput_after $(gput)"
    sleep "$GAP"
  fi
done
[ -n "$why" ] || why="all $RUNS runs done"
note "end: $why"

# Step 4: release the GPU and log COOL s of cool-down (RTD3 cuts the power once nothing holds it).
stop_pid nvmon
sleep "$COOL"; touch "$L/done"; sleep 2
echo "logs in $L"
