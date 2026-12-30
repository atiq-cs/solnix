#!/bin/sh
# solnix-nvidia-guard: the dGPU thermal guard for a BE where nvidia drives the GPU
# (hardware.graphics.nvidia.attachAtBoot, modules/config/wireless-iwx.nix).
#
# In that BE tzmon skips its boot-time dGPU power-off (solnix-dgpu-off=0), so the GPU
# sits in D0 from the start of boot. Unmanaged it went 53 -> 94 C in ten minutes and
# the EC cut power (scripts/patches/0005). This samples the EC's own dGPU sensor
# (GPUT, via the dgputemp module's kstat; it needs no nvidia driver) every INTERVAL
# seconds and reboots at MAXT C or above, or when the sensor stays unreadable while the
# GPU may be hot (below). The BE is boot-once, so the reboot lands in
# one where tzmon powers the GPU off again.
# env: MAXT (C), INTERVAL (s), LOG; SENSOR (kstat statistic, default gput_C);
#      DRYRUN=1 logs "would reboot" instead of rebooting and exits (the test mode);
#      SAMPLES=n stops after n samples (0 = run until stopped); OKFILE is touched after every good
#      sample (tmpfs, so gone at boot): site/solnix-nvidia waits for it before it powers RM up.
# A GPU that is powered OFF (runtime D3cold, hardware.graphics.nvidia.rtd3) makes no heat and has no
# reading (GPUT 0x80). That is accepted only when the hardware says off: the root port's power resource
# (pr3_sta) AND the GPU's power GPIO/reset (psta, PEG1.PSTA) both 0. While it is powered, up to GRACE samples
# (default 30 = 30 s) in a row may be unreadable, after an off -> on edge and after every reading: through
# the cold attach and RM init the EC's reading flaps (2026-11-26: off, on, 62 C, -1 with the GPU powered).
# When only the off -> on edge granted GRACE, that -1 rebooted the X1 Extreme Gen 5 four times.
# Past GRACE an unreadable sensor counts as too hot when the GPU may be hot: there was no reading since it
# came on, or the last reading plus 1 C per RISE samples since (15, at INTERVAL 1: unmanaged it heated about
# 4 C a minute, 53 -> 94 C in ten) has reached MAXT. A GPU last read cooler than that is logged once and
# sampled on, so a sensor that never comes back still reboots, later the cooler the GPU was.
# Two sets of limits, by who manages a powered GPU (kstat nvidia:0:rtd3:rm_up, nvidia-oss patches/0005):
# - NO RM (rm_up not 1: before the attach, during RM init, after an RM failure, or a kernel without rm_up):
#   reboot at MAXT, but only when the reading is not falling (the previous reading since the GPU was last off,
#   managed or not, was at or under it). A powered GPU with no RM heats, 1.0-1.6 C/s after an RM shutdown (nvidia-oss
#   patches/0004), so a reading at MAXT is followed by a higher one, about 85 C at worst, still 8-10 C under the
#   EC cut. A warm GPU with no RM is not by itself a reason to reboot: the cold attach brings RM up seconds later,
#   and RTD3 cuts the power as soon as RM shuts down (patches/0004), so the guard only logs the first reading of
#   each unmanaged stretch and lets that sequence cool it. With EXPECT_OFF, MAXT applies only after RMWAIT
#   (default 5, 5 s) unmanaged samples in a row, so RM init (3-4 s, GSP boot) is not judged as unmanaged.
# DRIVER=nouveau (Linux nouveau, pkgs.solnix.nouveau-driver) changes only who counts as managing the GPU and who
# its clients are.  "RM" below then means GSP-RM under nouveau: kstat nouveau:0:gsp:managed reads 1 while it runs
# and answers (src/drm-port/nouveau/port/nouveau_glue.c), 0 before the first open, after a runtime power-off and
# after a GSP RPC timeout.  GA103 under nouveau has no therm or clk subdev: the GSP firmware throttles by itself,
# as it does under nvidia's RM, so the same limits apply.  The clients are the processes with nouveau's card or
# renderD node open; nouveau clones a minor per open too, hence fuser -d.  The kill leads to the power-off the
# same way: once no file or mapping holds the GPU for 5 s, nouveau detaches (GSP-RM shuts down) and puts it in
# PCI D3hot (N5, nouveau_illumos.c nouveau_il_power_off).  D3hot keeps the slot powered: only nvidia's RTD3 cuts
# it (pr3_sta 0), so under nouveau an idle GPU still has a reading, and the no-RM limits keep judging it.
# - RM manages it (rm_up 1): RM throttles the GPU to its target, as on Linux, so no 80 C rule. Only the
#   last-resort RMMAXT (default 90). The EC cut the power after GPUT readings up to 94 C (2026-10-21,
#   scripts/patches/0005) and once let it read 95 C (2026-11-03): it cuts at about 95 C. A GPU that RM stops
#   managing heats up to 1.6 C/s, 5 C per 3 s sample, so 90 is the highest limit whose next sample still lands
#   under 95. RM's own target on Linux is 87 C (X1E Gen 5, RTX 3070 Ti Laptop GPU, nvidia-smi 2026-11-17). If RM
#   holds the test laptop at 90 or above, sample faster (INTERVAL 1, RMMAXT 93) rather than raise the limit at 3 s.
#   RMMAXT and the unreadable rule above apply in every powered state.
# - While RM manages the GPU, two steps act before RMMAXT, on the GPU's clients (the processes that hold an
#   nvidia device open, see clients()): at HOLDT (default 88, just over RM's 87 C target) they are SIGSTOPped,
#   so no new GPU work is submitted while the fds stay open and RM, still up, idles the GPU and cools it (a held,
#   idle GPU went 59 -> 52 C in 20 s, patches/0004); they are SIGCONTed at RESUMET (82) or below.  At KILLT (91)
#   they are killed (TERM, CONT, KILL): the last close shuts RM down and RTD3 cuts the power at once
#   (patches/0004), which removes the heat altogether.  RMMAXT stays the reboot, below the EC's ~95 C cut.
#   NB: the steps make sense only if the guard samples every second (INTERVAL 1): at up to 1.6 C/s a 3 s
#   interval can jump 5 C, past KILLT and RMMAXT in one sample.
# A warm first reading used to reboot (MAXT - 10): on 2026-11-20 that rebooted the X1 Extreme Gen 5 twice, at 75 and 70 C GPUT
# read as the probe released RM and RTD3 cut the power. scripts/test-nvidia-guard.sh replays it.
# The guard has not written OKFILE yet on a bad start, so site/solnix-nvidia never starts RM then.
# EXPECT_OFF=1 (hardware.graphics.nvidia.rtd3): tzmon keeps its boot-time power-off, ~2 s after the kernel banner,
# so the FIRST sample must see the GPU off (no reading, psta 0 and pr3_sta 0). A GPU that is powered then, readable
# or not, means tzmon did not cut it: the guard reboots into the fallback. Later samples may see it on (the cold
# attach, nvidia-oss patches/0003), with the off -> on grace and the limits above. Without EXPECT_OFF, RMWAIT is 1
# and rm_up does not exist (no rtd3).
# That first-sample rule holds at boot and at no other time.  SMF starts the guard again when a live switch changes
# its manifest, or enables it for the first time, and by then the cold attach has long since powered the GPU: on
# 2026-12-28 a switch that changed the guard's environment restarted it with the GPU on at 68 C under nouveau, and
# the rule rebooted the laptop under its user.  So the rule applies only within BOOTWIN seconds of boot (default
# 120; the guard starts about 10 s after the kernel banner).  A start later than that is not a boot: the rule is
# skipped, and every limit below applies from the first sample.  Uptime that cannot be read counts as a boot.
# Such a start may fall inside a power-on (powered, no reading yet), so it gets the off -> on grace.
set -u
PATH=/usr/sbin:/usr/bin:/sbin
: "${SENSOR:=gput_C}" "${INTERVAL:=1}" "${DRYRUN:=0}" "${SAMPLES:=0}" "${OKFILE:=/var/run/solnix-nvidia-guard.ok}" "${GRACE:=30}" "${EXPECT_OFF:=0}" "${BOOTWIN:=120}" "${RMMAXT:=93}" "${HOLDT:=88}" "${RESUMET:=82}" "${KILLT:=91}" \
  "${DRIVER:=nvidia}" "${DRMNODES:=/dev/dri/card0 /dev/dri/renderD128}"
[ "$EXPECT_OFF" = 1 ] && : "${RMWAIT:=5}"; : "${RMWAIT:=1}"; [ "$RMMAXT" -ge "$MAXT" ] || RMMAXT=$MAXT
log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) solnix-nvidia-guard: $*" | tee -a "$LOG"; }
bail() {
  if [ "$DRYRUN" = 1 ]; then log "would reboot: $*"; exit 0; fi
  log "REBOOTING: $*"
  dmesg 2>/dev/null | grep -i -E 'NVRM|nvidia|tzmon' | tail -40 >> "$LOG"
  sync; reboot
  exit 1
}
read_k() { kstat -p "dgputemp:0:ec:$1" 2>/dev/null | awk '{print $2}'; }
# Whole seconds since boot: a kstat's snaptime counts from boot and does not follow the wall clock.
up() { kstat -p unix:0:system_misc:snaptime 2>/dev/null | awk '{print int($2)}'; }
# NB: under nouveau the "rm_up" values in the log are gsp:managed's.
case $DRIVER in
  nouveau) read_rm() { kstat -p nouveau:0:gsp:managed 2>/dev/null | awk '{print $2}'; } ;;
  *) read_rm() { kstat -p nvidia:0:rtd3:rm_up 2>/dev/null | awk '{print $2}'; } ;;
esac
# The GPU's clients: every process with a file open on the GPU or the control device (fuser prints the
# pids on stdout).  NB: nvidia clones a minor on every open, so a client's fd never names the minor of a
# /dev node, and plain fuser, which matches the exact minor, finds no one (2026-11-25: "0 stopped" at
# 88 C).  -d matches any minor of the same device instance.  The bring-up's processes (site/solnix-nvidia)
# are not clients: nvidia-up.sh keeps the cold-attach node open for the whole boot.
# Under nouveau: every process with a card or renderD node of nouveau's open (or mapped: fuser -d lists mappings
# too).  DRMNODES names them (default /dev/dri/card0 /dev/dri/renderD128, nouveau.conf drm-card-base 0; a hybrid
# laptop where i915 is card0 sets card1 and renderD129).
if [ "$DRIVER" = nouveau ]; then
  # shellcheck disable=SC2086 # DRMNODES is a list of nodes: split it
  clients() { fuser -d $DRMNODES 2>/dev/null | tr -cs '0-9' '\n' | sort -un; }
else
  clients() { fuser -d /dev/nvidia[0-9]* /dev/nvidiactl /dev/nvidia-uvm 2>/dev/null | tr -cs '0-9' '\n' | sort -un; }
fi
signal_clients() {  # signal_clients SIG: prints how many were signalled (DRYRUN: how many would be)
  ct=$(svcs -H -o ctid site/solnix-nvidia 2>/dev/null)
  skip=" $$ $( [ -n "$ct" ] && pgrep -c "$ct" | tr '\n' ' ') "
  c=0; for p in $(clients); do
    case $skip in *" $p "*) continue;; esac
    if [ "$DRYRUN" = 1 ]; then c=$((c + 1)); else kill -"$1" "$p" 2>/dev/null && c=$((c + 1)); fi
  done; echo $c; }
# A guard that stops (svcadm disable, a crash of this loop) must not leave the GPU's clients stopped.
held=0
trap '[ "$held" = 1 ] && signal_clients CONT > /dev/null; exit 0' TERM INT HUP
[ -n "$(kstat -p dgputemp:0:ec:reads 2>/dev/null)" ] || modload -p misc/dgputemp >/dev/null 2>&1
log "start: sensor dgputemp:0:ec:$SENSOR, limit ${MAXT} C and not falling with no RM (after ${RMWAIT} samples), ${RMMAXT} C while RM manages it, every ${INTERVAL} s$( [ "$EXPECT_OFF" = 1 ] && echo ', expects the dGPU off at start (tzmon)')$( [ "$DRYRUN" = 1 ] && echo ', DRY RUN')"
# b counts the unreadable samples in a row while powered, since the last reading or off.
RISE=15 n=0 off=0 grace=0 first=1 prev='' u=0 rm=0 b=0
while :; do
  t=$(read_k "$SENSOR"); n=$((n + 1))
  if [ "$n" = 1 ] && [ "$EXPECT_OFF" = 1 ]; then up=$(up); fi
  if [ "$n" = 1 ] && [ "$EXPECT_OFF" = 1 ] && [ "${up:-0}" -gt "$BOOTWIN" ]; then	# guard:notboot
    log "started ${up} s after boot (a live switch, not a boot): not expecting the dGPU off at this start"
    grace=$GRACE	# guard:lategrace
  elif [ "$n" = 1 ] && [ "$EXPECT_OFF" = 1 ]; then	# guard:firstboot
    p=$(read_k psta); s=$(read_k pr3_sta)
    { [ "$p" = 0 ] && [ "$s" = 0 ] && case $t in ''|*[!0-9]*) true;; *) false;; esac; } \
      || bail "the dGPU is powered at the guard's start (GPUT '$t', psta '$p', pr3_sta '$s'), but tzmon should have powered it off at boot (EXPECT_OFF): check tzmon's solnix-dgpu-off line in /var/adm/messages"
  fi
  m=$(read_rm)
  if [ "$m" = 1 ]; then
    [ "$rm" = 1 ] || log "sample $n: RM manages the dGPU (rtd3 rm_up 1): only the ${RMMAXT} C limit applies"
    rm=1 u=0 first=1
  else
    [ "$rm" = 1 ] && log "sample $n: RM no longer manages the dGPU (rtd3 rm_up '$m')"
    rm=0
  fi
  case $t in
    ''|*[!0-9]*)
      p=$(read_k psta); s=$(read_k pr3_sta)
      if [ "$p" = 0 ] && [ "$s" = 0 ]; then
        [ "$off" = 1 ] || log "sample $n: dGPU powered off (psta 0, pr3_sta 0); no reading needed"
        off=1 grace=$GRACE u=0 first=1 prev='' b=0
      elif [ "$grace" -gt 0 ]; then
        [ "$off" = 1 ] && log "sample $n: dGPU powered on (psta '$p', pr3_sta '$s'), waiting for a reading"
        off=0 grace=$((grace - 1)) b=$((b + 1))
        [ "$rm" = 1 ] || u=$((u + 1))
      elif [ -n "$prev" ] && [ $((prev + b / RISE)) -lt "$MAXT" ]; then
        [ "$b" = "$GRACE" ] && log "sample $n: unreadable for $b samples with the dGPU powered (psta '$p', pr3_sta '$s', rm_up '$m'), last reading ${prev} C: not rebooting until 1 C per ${RISE} samples would bring it to ${MAXT} C"
        b=$((b + 1))
        [ "$rm" = 1 ] || u=$((u + 1))
      else
        bail "dgputemp:0:ec:$SENSOR unreadable ('$t') with the dGPU powered (psta '$p', pr3_sta '$s', rm_up '$m')$( [ -n "$prev" ] && echo "; last reading ${prev} C, $b samples ago")"
      fi
      [ "$DRYRUN" = 1 ] || touch "$OKFILE"
      [ "$SAMPLES" -gt 0 ] && [ "$n" -ge "$SAMPLES" ] && { log "quiet after $n samples (dGPU off)"; exit 0; }
      sleep "$INTERVAL"; continue;;
  esac
  [ "$t" -ge "$RMMAXT" ] && bail "dGPU at ${t} C >= ${RMMAXT} C, the last-resort limit (dgputemp:0:ec:$SENSOR, rm_up '$m')"
  [ "$b" -gt "$GRACE" ] && log "sample $n: a reading again after $b unreadable samples: ${t} C"
  grace=$GRACE b=0
  if [ "$rm" = 1 ]; then
    prev=$t
    if [ "$t" -ge "$KILLT" ]; then
      log "sample $n: dGPU at ${t} C >= ${KILLT} C: killing its clients ($(signal_clients TERM) TERMed)"
      signal_clients CONT > /dev/null; [ "$DRYRUN" = 1 ] || sleep 2; signal_clients KILL > /dev/null
      held=0
    elif [ "$t" -ge "$HOLDT" ] && [ "$held" = 0 ]; then
      log "sample $n: dGPU at ${t} C >= ${HOLDT} C: stopping its clients ($(signal_clients STOP) stopped)"
      held=1
    elif [ "$t" -le "$RESUMET" ] && [ "$held" = 1 ]; then
      log "sample $n: dGPU at ${t} C <= ${RESUMET} C: resuming its clients ($(signal_clients CONT) resumed)"
      held=0
    fi
  else
    u=$((u + 1))
    [ "$first" = 1 ] && log "sample $n: first reading with no RM managing the dGPU: ${t} C (rm_up '$m')"
    if [ "$u" -ge "$RMWAIT" ] && [ "$t" -ge "$MAXT" ] && [ -n "$prev" ] && [ "$t" -ge "$prev" ]; then
      bail "dGPU at ${t} C >= ${MAXT} C and not falling (previous ${prev} C) with no RM managing it (dgputemp:0:ec:$SENSOR, rm_up '$m')"
    fi
    first=0 prev=$t
  fi
  [ "$off" = 1 ] && log "sample $n: dGPU powered on: ${t} C"
  off=0
  [ "$DRYRUN" = 1 ] || touch "$OKFILE"
  [ $((n % 20)) -eq 1 ] && log "sample $n: ${t} C"
  [ "$SAMPLES" -gt 0 ] && [ "$n" -ge "$SAMPLES" ] && { log "quiet after $n samples (last ${t} C)"; exit 0; }
  sleep "$INTERVAL"
done
