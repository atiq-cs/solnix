#!/bin/sh
# lixi-dpalt-route-probe.sh -- decide whether lixi's USB-C DP-alt routes to the
# iGPU (i915) or needs the TB4 DP tunnel.  Read-only.  Run WITH the maintainer.
#
# This is step 0 of docs/design-hybrid-graphics.md section 0.5: the one cheap
# probe that decides whether the X1E Gen5 external monitor is a near-term in-tree
# i915 fix (option C viable) or a multi-week TB4 port (option C collapses to the
# TB4 track).  It automates docs/lixi-usbc-dpalt-i915-diagnosis.md steps 0b and 1.
#
# SAFETY: every operation here is a connector PROBE or a register READ against
# the already-running i915.  It never powers the dGPU on, never writes a GPU
# register, never touches nouveau.  eDP-1 (the internal panel) stays up.  It is
# safe to run on the daily driver.  It does NOT read the dGPU/nouveau side at
# all (a nouveau card-node open would wake the dGPU; this script avoids that).
#
# HOW TO USE: run it THREE times and compare the "DP-alt sink summary" blocks:
#   1. with NOTHING on any USB-C port       (baseline)
#   2. with the monitor on USB-C port A     (note which physical port)
#   3. with the monitor on USB-C port B ...  (repeat per USB-C port)
# A port whose run shows a DP-N connector flip to "connected", OR a DP-alt HPD
# live bit set that was clear in the baseline, is DP-alt-wired to the iGPU:
# OPTION C IS VIABLE on that port.  If no port ever shows a DP-alt bit and the
# monitor only ever appears as TBT-alt (TBT HPD bit) or not at all, DP-alt is
# NOT iGPU-routed and the external monitor needs the TB4 DP tunnel.
#
# env: REGS=1 also attempts the i915 MMIO register reads (needs pfexec mdb and
#      the physical BAR0; off by default because the connector diff alone is
#      usually decisive and needs no privileged MMIO poke).

set -u
PATH=/usr/sbin:/usr/bin:/sbin
: "${REGS:=0}"

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }
echo "=== lixi DP-alt route probe $(ts) ==="

# --- Part 1: the decisive, zero-privilege signal -- i915 connector status ---
# modetest -c triggers a detect on every connector and prints connected/
# disconnected + the mode list (from EDID) for each.  No GPU power change.
echo
echo "--- i915 connectors (eDP-1 = internal panel; DP-1..DP-4 = the four ADL-P"
echo "    Type-C DDI ports; HDMI-A-1 = the VBT phantom, dGPU-wired in reality) ---"
if ! command -v modetest >/dev/null 2>&1; then
	echo "ERROR: modetest not on PATH (needs pkgs.solnix.libdrm-tests in the BE)"
	exit 2
fi
# Print one line per connector: id, status, name, #modes.  The status flip from
# disconnected to connected on a DP-N when a monitor is plugged is the answer.
# NB: -c on a connected connector dumps the EDID blob and the property list, and
# those lines also start with digits; restrict to rows whose status field is
# literally connected/disconnected so the EDID hex and property rows are skipped.
modetest -M i915 -c 2>/dev/null | awk '
	/^Connectors:/ { inconn = 1; next }
	/^Encoders:/   { inconn = 0 }
	inconn && $1 ~ /^[0-9]+$/ && ($3 == "connected" || $3 == "disconnected") \
		{ printf "  conn %-5s %-13s %-12s modes=%s\n", $1, $3, $4, $6 }
'

echo
echo "--- DP-alt sink summary (compare this block across baseline vs plugged) ---"
connected_tc=$(modetest -M i915 -c 2>/dev/null | awk '
	/^Connectors:/ { inconn = 1; next }
	/^Encoders:/   { inconn = 0 }
	inconn && $1 ~ /^[0-9]+$/ && $3 == "connected" && $4 ~ /^DP-/ { print $4 }
')
if [ -n "$connected_tc" ]; then
	echo "  CONNECTED Type-C DP connector(s): $connected_tc"
	echo "  => a DP-alt sink IS presented to the iGPU on a USB-C port."
	echo "  => OPTION C VIABLE: the external monitor can run on the iGPU, no dGPU."
else
	echo "  No Type-C DP connector is connected in this run."
	echo "  (In the PLUGGED runs, if this stays empty for every USB-C port, the"
	echo "   DP-alt lanes are not iGPU-routed; the external monitor needs the TB4"
	echo "   DP tunnel -- docs/design-usb4-thunderbolt-port.md phase (e).)"
fi

# --- Part 2 (optional, REGS=1): the i915 HPD/TCSS live-status registers ---
# These distinguish "DP-alt sink seen but connect sequence failed" (an in-tree
# i915 fix) from "no DP-alt sink on this port" (wiring).  They need the physical
# BAR0 and pfexec mdb.  Off by default: the connector diff above is the headline.
if [ "$REGS" = 1 ]; then
	echo
	echo "--- i915 HPD live-status registers (REGS=1) ---"
	echo "  See docs/lixi-usbc-dpalt-i915-diagnosis.md steps 1-2 for the full bit"
	echo "  map.  GEN11_DE_HPD_ISR (BAR0+0x44470): bits 16-19 = TC1-TC4 DP-alt HPD"
	echo "  live; bits 0-3 = TC1-TC4 TBT HPD live.  TCSS_DDI_STATUS (BAR0+0x161500"
	echo "  +tc*4): bit0 ALT, bit1 TBT, bit2 READY; 0xffffffff = TCCOLD."
	bar0=$(prtconf -v 2>/dev/null | \
		sed -n '/pciex8086,46a6\.17aa/,/driver name/p' | \
		awk -F'[=.]' '/assigned-addresses.*value=83..2010/ { print $3 $4; exit }')
	if [ -z "$bar0" ]; then
		echo "  (could not derive BAR0 from prtconf; read it by hand per the doc"
		echo "   step 0a and run the mdb reads there.  Skipping register reads.)"
	else
		echo "  BAR0 (GTTMMADR) physical base candidate: 0x$bar0"
		echo "  NB: confirm this is the 16 MB BAR before trusting a physical read;"
		echo "  prefer the mdb uncore.regs VA path in the doc if i915 CTF is present."
	fi
fi

echo
echo "=== probe done $(ts).  Save this output; diff the baseline vs each port. ==="
