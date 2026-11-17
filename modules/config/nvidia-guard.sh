#!/bin/sh
# solnix-nvidia-guard: the dGPU thermal guard for a BE where nvidia drives the GPU
# (hardware.graphics.nvidia.attachAtBoot, modules/config/wireless-iwx.nix).
#
# In that BE tzmon skips its boot-time dGPU power-off (solnix-dgpu-off=0), so the GPU
# sits in D0 from the start of boot. Unmanaged it went 53 -> 94 C in ten minutes and
# the EC cut power (scripts/patches/0005). This samples the EC's own dGPU sensor
# (GPUT, via the dgputemp module's kstat; it needs no nvidia driver) every INTERVAL
# seconds and reboots at MAXT C or above, or when the sensor cannot be read: an
# unreadable sensor counts as too hot. The BE is boot-once, so the reboot lands in
# one where tzmon powers the GPU off again.
# env: MAXT (C), INTERVAL (s), LOG; SENSOR (kstat statistic, default gput_C);
#      DRYRUN=1 logs "would reboot" instead of rebooting and exits (the test mode);
#      SAMPLES=n stops after n samples (0 = run until stopped); OKFILE is touched after every good
#      sample (tmpfs, so gone at boot): site/solnix-nvidia waits for it before it powers RM up.
# A GPU that is powered OFF (runtime D3cold, hardware.graphics.nvidia.rtd3) makes no heat and has no
# reading (GPUT 0x80). That is accepted only when the hardware says off: the root port's power resource
# (pr3_sta) AND the GPU's power GPIO/reset (psta, PEG1.PSTA) both 0. After an off -> on edge the EC needs
# a moment for a first reading (RM init takes seconds): up to GRACE samples (default 10 = 30 s) may be
# unreadable while powered. The GPU was off, so it starts cool, and unmanaged it heated about 4 C a minute
# (53 -> 94 C in ten). Anything else that cannot be read still counts as too hot.
# Two sets of limits, by who manages a powered GPU (kstat nvidia:0:rtd3:rm_up, nvidia-oss patches/0005):
# - NO RM (rm_up not 1: before the attach, during RM init, after an RM failure, or a kernel without rm_up):
#   reboot at MAXT, and on the first reading of an unmanaged stretch at COLDT (default MAXT - 10) or above: a GPU
#   this warm with no RM reaches MAXT before RM can manage it. Measured 2026-11-03 on the X1 Extreme Gen 5:
#   54 -> 80 C in 88 s, powered with no RM; 1.0-1.6 C/s after an RM shutdown (nvidia-oss patches/0004). With EXPECT_OFF
#   these apply only after RMWAIT (default 3) unmanaged samples in a row, so RM init (3-4 s, GSP boot) is not judged as
#   unmanaged. That is 6-9 s with no RM before the first judged reading, +10-14 C at the worst rate, and RMMAXT
#   applies throughout. On 2026-11-17 the reading came 2 s after the power-on, while RM was still starting.
# - RM manages it (rm_up 1): RM throttles the GPU to its target, as on Linux, so no 80 C rule. Only the
#   last-resort RMMAXT (default 90). The EC cut the power after GPUT readings up to 94 C (2026-10-21,
#   scripts/patches/0005) and once let it read 95 C (2026-11-03): it cuts at about 95 C. A GPU that RM stops
#   managing heats up to 1.6 C/s, 5 C per 3 s sample, so 90 is the highest limit whose next sample still lands
#   under 95. RM's own target on Linux is 87 C (X1E Gen 5, RTX 3070 Ti Laptop GPU, nvidia-smi 2026-11-17). If RM
#   holds lixi at 90 or above, sample faster (INTERVAL 1, RMMAXT 93) rather than raise the limit at 3 s.
#   RMMAXT applies in every powered state. A sensor that stops reading while RM manages the GPU gets GRACE
#   samples, then counts as too hot.
# The first-reading rule used to apply to the boot's first reading whoever managed the GPU: on 2026-11-17 it
# rebooted the X1 Extreme Gen 5 at 70 C (RM itself read 72 C) 2 s after the probe had brought RM up on a GPU tzmon had cut.
# The guard has not written OKFILE yet on a bad start, so site/solnix-nvidia never starts RM then.
# EXPECT_OFF=1 (hardware.graphics.nvidia.rtd3): tzmon keeps its boot-time power-off, ~2 s after the kernel banner,
# so the FIRST sample must see the GPU off (no reading, psta 0 and pr3_sta 0). A GPU that is powered then, readable
# or not, means tzmon did not cut it: the guard reboots into the fallback. Later samples may see it on (the cold
# attach, nvidia-oss patches/0003), with the off -> on grace and the limits above. Without EXPECT_OFF, RMWAIT is 1
# and rm_up does not exist (no rtd3), which is the old behaviour: the first reading of the boot at COLDT reboots.
set -u
PATH=/usr/sbin:/usr/bin:/sbin
: "${SENSOR:=gput_C}" "${INTERVAL:=3}" "${DRYRUN:=0}" "${SAMPLES:=0}" "${OKFILE:=/var/run/solnix-nvidia-guard.ok}" "${GRACE:=10}" "${COLDT:=$((MAXT - 10))}" "${EXPECT_OFF:=0}" "${RMMAXT:=90}"
[ "$EXPECT_OFF" = 1 ] && : "${RMWAIT:=3}"; : "${RMWAIT:=1}"; [ "$RMMAXT" -ge "$MAXT" ] || RMMAXT=$MAXT
log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) solnix-nvidia-guard: $*" | tee -a "$LOG"; }
bail() {
  if [ "$DRYRUN" = 1 ]; then log "would reboot: $*"; exit 0; fi
  log "REBOOTING: $*"
  dmesg 2>/dev/null | grep -i -E 'NVRM|nvidia|tzmon' | tail -40 >> "$LOG"
  sync; reboot
  exit 1
}
read_k() { kstat -p "dgputemp:0:ec:$1" 2>/dev/null | awk '{print $2}'; }
read_rm() { kstat -p nvidia:0:rtd3:rm_up 2>/dev/null | awk '{print $2}'; }
[ -n "$(kstat -p dgputemp:0:ec:reads 2>/dev/null)" ] || modload -p misc/dgputemp >/dev/null 2>&1
log "start: sensor dgputemp:0:ec:$SENSOR, limit ${MAXT} C, cold start below ${COLDT} C with no RM (after ${RMWAIT} samples), ${RMMAXT} C while RM manages it, every ${INTERVAL} s$( [ "$EXPECT_OFF" = 1 ] && echo ', expects the dGPU off at start (tzmon)')$( [ "$DRYRUN" = 1 ] && echo ', DRY RUN')"
n=0 off=0 grace=0 cold=1 u=0 rm=0
while :; do
  t=$(read_k "$SENSOR"); n=$((n + 1))
  if [ "$n" = 1 ] && [ "$EXPECT_OFF" = 1 ]; then
    p=$(read_k psta); s=$(read_k pr3_sta)
    { [ "$p" = 0 ] && [ "$s" = 0 ] && case $t in ''|*[!0-9]*) true;; *) false;; esac; } \
      || bail "the dGPU is powered at the guard's start (GPUT '$t', psta '$p', pr3_sta '$s'), but tzmon should have powered it off at boot (EXPECT_OFF): check tzmon's solnix-dgpu-off line in /var/adm/messages"
  fi
  m=$(read_rm)
  if [ "$m" = 1 ]; then
    [ "$rm" = 1 ] || log "sample $n: RM manages the dGPU (rtd3 rm_up 1): only the ${RMMAXT} C limit applies"
    rm=1 u=0 cold=1
  else
    [ "$rm" = 1 ] && log "sample $n: RM no longer manages the dGPU (rtd3 rm_up '$m')"
    rm=0
  fi
  case $t in
    ''|*[!0-9]*)
      p=$(read_k psta); s=$(read_k pr3_sta)
      if [ "$p" = 0 ] && [ "$s" = 0 ]; then
        [ "$off" = 1 ] || log "sample $n: dGPU powered off (psta 0, pr3_sta 0); no reading needed"
        off=1 grace=$GRACE u=0 cold=1
      elif [ "$grace" -gt 0 ]; then
        [ "$off" = 1 ] && log "sample $n: dGPU powered on (psta '$p', pr3_sta '$s'), waiting for a reading"
        off=0 grace=$((grace - 1))
        [ "$rm" = 1 ] || u=$((u + 1))
      else
        bail "dgputemp:0:ec:$SENSOR unreadable ('$t') with the dGPU powered (psta '$p', pr3_sta '$s', rm_up '$m')"
      fi
      [ "$DRYRUN" = 1 ] || touch "$OKFILE"
      [ "$SAMPLES" -gt 0 ] && [ "$n" -ge "$SAMPLES" ] && { log "quiet after $n samples (dGPU off)"; exit 0; }
      sleep "$INTERVAL"; continue;;
  esac
  [ "$t" -ge "$RMMAXT" ] && bail "dGPU at ${t} C >= ${RMMAXT} C, the last-resort limit (dgputemp:0:ec:$SENSOR, rm_up '$m')"
  if [ "$rm" = 1 ]; then
    grace=$GRACE
  else
    u=$((u + 1)) grace=0
    if [ "$u" -ge "$RMWAIT" ]; then
      [ "$t" -ge "$MAXT" ] && bail "dGPU at ${t} C >= ${MAXT} C with no RM managing it (dgputemp:0:ec:$SENSOR, rm_up '$m')"
      [ "$cold" = 1 ] && [ "$t" -ge "$COLDT" ] && bail "warm start: the first reading with no RM managing the dGPU is ${t} C >= ${COLDT} C (maxTempC - 10); unmanaged, it reaches the limit before RM manages it, so the fallback BE (tzmon powers it off) boots instead. Boot this BE from a cold dGPU."
      cold=0
    fi
  fi
  [ "$off" = 1 ] && log "sample $n: dGPU powered on: ${t} C"
  off=0
  [ "$DRYRUN" = 1 ] || touch "$OKFILE"
  [ $((n % 20)) -eq 1 ] && log "sample $n: ${t} C"
  [ "$SAMPLES" -gt 0 ] && [ "$n" -ge "$SAMPLES" ] && { log "quiet after $n samples (last ${t} C)"; exit 0; }
  sleep "$INTERVAL"
done
