#!/bin/sh
# solnix-nouveau-up: bring the dGPU up with the deliberate _PR3 cold attach for a
# BE where nouveau drives it with the cold-attach park (hardware.graphics.nvidia.pr3,
# modules/config/wireless-iwx.nix).  The nouveau analog of the RTD3 path in
# modules/config/nvidia-up.sh.
#
# With nvidia.pr3 the BE keeps tzmon's boot cut (no solnix-dgpu-off=0): tzmon cuts the
# dGPU's slot and offlines the GPU node about 2 s after the kernel banner, so nouveau's
# own GPU attach cannot run at boot and there is no powered-unmanaged window.  nouveau's
# pseudo node attaches even with the GPU node offline and gives a root-only minor
# /devices/pseudo/nouveau@0:nouveau-poweron (nouveau.conf name="nouveau" parent="pseudo").
# Opening that minor runs the cold attach (src/drm-port/dgpu-pr3): power the slot on,
# restore and verify the BARs/ReBAR/MPS, and online the GPU node so nouveau binds.  With
# nouveau.conf pr3=1 nouveau then parks the GPU back to D3cold until the first card/renderD
# open.
#
# NON-BLOCKING BY DESIGN: the open of the poweron minor runs the cold attach inside the
# open() syscall, and that includes ndi_devi_online (src/drm-port/dgpu-pr3/dgpu_pr3.c),
# which synchronously drives nouveau's GPU attach.  With nouveauDisplay (nouveau.conf
# modeset=1) that attach also brings up the display engine (dispnv50: connectors, HPD,
# EDID), which is slow and, on an unwired or mis-probed output, can take a long time
# (docs/lixi-dgpu-hdmi-probe.md).  An SMF start method must return promptly, so the slow
# work runs in a backgrounded worker (cold_attach_bg) and the method exits 0 at once.  The
# service is transient, so svc.startd marks it online on that exit and leaves the worker
# running (the worker reparents to init); the greeter comes up on the iGPU regardless of
# whether or when the dGPU attach finishes.  A dGPU that fails to attach must never fail the
# boot: on any failure the worker logs it and leaves the GPU cold (the kernel fail-safe
# already parked it), and never reboots, so the state can be read over ssh.
#
# Runs after site/solnix-nvidia-guard is sampling (the guard covers the whole time the GPU
# is powered) and system/dumpadm, so a panic in the cold attach leaves a dump.  The open is
# root-only (drv_priv) and idempotent (a second open after a successful attach is a no-op).
# The cold attach is fail-safe: it returns the GPU to the cold state on any failure (never
# half-powered), so a failed open never cooks the card.
# env: LOG; OKFILE (the guard's per-sample file), POWERON (the pseudo minor, overridable for a test).
set -u
PATH=/usr/sbin:/usr/bin:/sbin
: "${OKFILE:=/var/run/solnix-nvidia-guard.ok}"
: "${POWERON:=/devices/pseudo/nouveau@0:nouveau-poweron}"
log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) solnix-nouveau-up: $*" | tee -a "$LOG"; }
# The backgrounded worker's log: append to LOG only.  The start method has already exited by
# the time the worker runs, so its stdout (the method's fd) is gone; writing only the file is
# correct and avoids a broken-pipe write.
blog() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) solnix-nouveau-up: $*" >> "$LOG"; }
kread() { kstat -p "dgputemp:0:ec:$1" 2>/dev/null | awk '{print $2}'; }

# cold_attach_bg: the slow part, run in the background so the start method returns promptly.
# Does the guard-sampling check, opens the poweron minor (which runs the cold attach and the
# synchronous GPU attach / display bring-up), then makes the card/renderD links.  On any
# failure it logs, leaves the GPU cold, and returns without rebooting (the exact fail-safe the
# method had before it was backgrounded).
cold_attach_bg() {
  # The guard must be sampling right now: its file has to come back within 10 s of being
  # removed, as site/solnix-nvidia checks before it powers RM up.  A cold attach with no
  # thermal guard running could leave a powered GPU unmanaged.
  rm -f "$OKFILE"; sleep 10
  if [ ! -e "$OKFILE" ]; then
    blog "FAILED: the thermal guard is not sampling ($OKFILE not renewed in 10 s); not cold-attaching"
    return 0
  fi

  # The deliberate cold attach: open the poweron minor once.  The subshell's fd closes as it
  # exits; the attach the open triggered stays (the GPU node is online and nouveau bound).
  if [ ! -e "$POWERON" ]; then
    blog "FAILED: no $POWERON (the nouveau pseudo node did not attach)"
    return 0
  fi
  if ( exec 3< "$POWERON" ) 2>> "$LOG"; then
    blog "cold attach: ok (psta $(kread psta), pr3_sta $(kread pr3_sta), GPUT $(kread gput_C))"
  else
    blog "FAILED: cold attach (open $POWERON) failed"
    dmesg 2>/dev/null | grep -i -E 'nouveau|cold attach' | tail -40 >> "$LOG"
    return 0   # leave the GPU cold (the kernel fail-safe parked it); no reboot, so the state is readable
  fi

  # Make the card/renderD links for the now-attached GPU node.
  devfsadm -i nouveau >> "$LOG" 2>&1 || blog "devfsadm -i nouveau rc=$?"
  dri=$(for n in /dev/dri/*; do [ -e "$n" ] && printf '%s ' "${n##*/}"; done)
  blog "nouveau cold attach done: /dev/dri: ${dri}"
}

log "start: $(uname -v); dump device: $(dumpadm 2>/dev/null | sed -n 's/.*Dump device: //p')"

# Run the slow cold attach in the background and return at once, so SMF's start-method timeout
# never fires on a legitimately-slow (or hung) display bring-up and the boot never blocks on
# the dGPU.  The worker reparents to init when this method exits; the transient service is
# online as soon as the method exits 0.
cold_attach_bg &
log "cold attach launched in the background (pid $!); the boot does not wait on it"
exit 0
