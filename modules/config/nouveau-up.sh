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
# Runs after site/solnix-nvidia-guard is sampling (the guard covers the whole time the GPU
# is powered) and system/dumpadm, so a panic in the cold attach leaves a dump.  The open is
# root-only (drv_priv) and idempotent (a second open after a successful attach is a no-op).
# The cold attach is fail-safe: it returns the GPU to the cold state on any failure (never
# half-powered), so a failed open never cooks the card.  On failure this logs and leaves the
# GPU cold; it does NOT reboot (the kernel fail-safe already parked it cold, and a failed
# state can then be read over ssh).
# env: LOG; OKFILE (the guard's per-sample file), POWERON (the pseudo minor, overridable for a test).
set -u
PATH=/usr/sbin:/usr/bin:/sbin
: "${OKFILE:=/var/run/solnix-nvidia-guard.ok}"
: "${POWERON:=/devices/pseudo/nouveau@0:nouveau-poweron}"
log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) solnix-nouveau-up: $*" | tee -a "$LOG"; }
fail() {
  log "FAILED: $*"
  dmesg 2>/dev/null | grep -i -E 'nouveau|cold attach' | tail -40 >> "$LOG"
  exit 0   # leave the GPU cold (the kernel fail-safe parked it); no reboot, so the state is readable
}
kread() { kstat -p "dgputemp:0:ec:$1" 2>/dev/null | awk '{print $2}'; }
log "start: $(uname -v); dump device: $(dumpadm 2>/dev/null | sed -n 's/.*Dump device: //p')"

# The guard must be sampling right now: its file has to come back within 10 s of being removed,
# as site/solnix-nvidia checks before it powers RM up.  A cold attach with no thermal guard
# running could leave a powered GPU unmanaged.
rm -f "$OKFILE"; sleep 10
[ -e "$OKFILE" ] || fail "the thermal guard is not sampling ($OKFILE not renewed in 10 s); not cold-attaching"

# The deliberate cold attach: open the poweron minor once.  The subshell's fd closes as it exits;
# the attach the open triggered stays (the GPU node is online and nouveau bound).
[ -e "$POWERON" ] || fail "no $POWERON (the nouveau pseudo node did not attach)"
if ( exec 3< "$POWERON" ) 2>> "$LOG"; then
  log "cold attach: ok (psta $(kread psta), pr3_sta $(kread pr3_sta), GPUT $(kread gput_C))"
else
  fail "cold attach (open $POWERON) failed"
fi

# Make the card/renderD links for the now-attached GPU node.
devfsadm -i nouveau >> "$LOG" 2>&1 || log "devfsadm -i nouveau rc=$?"
dri=$(for n in /dev/dri/*; do [ -e "$n" ] && printf '%s ' "${n##*/}"; done)
log "nouveau cold attach done: /dev/dri: ${dri}"
