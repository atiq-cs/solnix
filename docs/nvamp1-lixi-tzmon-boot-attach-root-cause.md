# The real cause of the lixi nouveau crash: the boot-attach / tzmon-cut race, not the display engine

The 2026-12-11 lixi NVK/nouveau crash was diagnosed twice, wrongly, before this.  The first
nouveau BE (solnix-75) flashed the panel, went black and boot-cycled; nvpower1 attributed that
to the GA10x display engine coming up on a muxless laptop, landed a headless (modeset=2) plus
park-on-failed-attach fix (main db6177c7), and called it root-caused.  The second BE
(solnix-76), carrying that fix, failed the same way.  So the fix did not address the cause.
This document gives the cause that holds for both attempts, grounded in the solnix source, and
states plainly what nvpower1's fix does and does not do.

Note: this is a source analysis.  The failure is specific to lixi's hardware (a muxless
ThinkPad X1 Extreme Gen 5 with an NVIDIA GA103 behind an ACPI `_PR3` power resource) and cannot
be reproduced on an EC2 A10G, for the reasons in the last section.  Where it rests on a log
line, that is lixi's own `/var/adm/messages` from the solnix-76 boot.

## The one log line that settles it

lixi's solnix-76 boot log carries, at 13:04:01:

    tzmon: solnix-dgpu-off: _SB.PC00.PEG1: 2 function(s) ...

That string is the format of exactly one `cmn_err` in the tree:
`scripts/patches/0005-tzmon-thinkpad-dgpu-off.patch` emits

    "!tzmon: solnix-dgpu-off: %s: %d function(s) at bus %d dev %d offlined
     (%d driver(s) detached), PM state %d...; _PR3 _OFF evaluated, _STA %d -> %d"

only on the path that cuts the dGPU.  The opt-out path logs a different line,
`"!tzmon: solnix-dgpu-off=0: %s: discrete GPU left powered"`.  So on solnix-76 tzmon did not
leave the GPU powered: it offlined both of the GPU's PCI functions and evaluated
`PEG1.PXP._OFF`, cutting the slot.  That is the event at the center of the crash, and it has
nothing to do with the display engine.

## What tzmon does at boot, and why it fired here

tzmon force-attaches early (`tzmon.conf ddi-forceattach=1`), before devfsadm configures the
rest of the device tree, and `tzmon_attach` calls `tzmon_dgpu_off` right after the ThinkPad
HKEY init (0005).  `tzmon_dgpu_off` cuts the dGPU slot when all of these hold (0005, "WHEN IT
ACTS"):

1. `solnix-dgpu-off` is not "0" (looked up from tzmon's node upward; unset means on);
2. the ThinkPad HKEY is present and `\_SB.PC00.PEG1` exists (true on lixi, false on EC2);
3. the port's `_PR3` names a PowerResource (true on lixi: `PXP`);
4. a child function is NVIDIA (0x10de) and display-class (true: the GA103);
5. no function is the console framebuffer (true: lixi's console is the iGPU);
6. every function is unbound or bound only to a generic driver, `vgatext` or `audiohd`;
7. the power resource's `_STA` is not 0.

Condition 6 is the one that matters.  consconfig attaches `vgatext` to a display-class function
while it hunts for the console, so `vgatext` sits on the dGPU's `01:00.0` and `audiohd` on its
HDMI-audio `01:00.1` before tzmon runs.  nouveau, by contrast, binds through
`nouveau.conf ddi-forceattach=1`, and the DDI forceattach sweep runs under devfsadm, which is
*after* tzmon.  So at the instant `tzmon_dgpu_off` samples the children, the dGPU is bound only
to generic drivers, condition 6 passes, and nouveau has not bound yet.

The only thing that should have stopped the cut is condition 1: the nouveau BE writes
`solnix-dgpu-off=0;` into `kernel/drv/tzmon.conf` (mkNouveauBootKernel, pkgs/illumos/default.nix)
precisely so tzmon leaves the GPU for nouveau.  On solnix-76 that did not take:
`tzmon_dgpu_wanted()` returned 1 and tzmon cut the slot.  Two mechanisms can produce that, both
lixi-only (see "Why the opt-out did not take").

## Why the cut is fatal under nouveau, and not under nvidia

Once tzmon offlines the GPU's functions, no driver attaches to them again: devfsadm and a later
bus_config both skip an offline node (`i_ddi_attachchild` checks `DEVI_IS_DEVICE_OFFLINE`).  So
after the cut, nouveau's forceattach cannot bind: the node is offline and the slot is powered
off.  nouveau never ran its attach path at all.

nvidia survives the identical cut because it has a deliberate recovery the nouveau port does
not.  Under `hardware.graphics.nvidia.rtd3` the nvidia BE *keeps* tzmon's cut (no
`solnix-dgpu-off=0`), and `site/solnix-nvidia` then opens `nvidia@0:nvidia-poweron`, whose cold
attach (nvidia-oss patches 0003) evaluates `PXP._ON`, waits for Data Link Layer Link Active and
the vendor id, restores the Resizable BAR sizes, the BAR bases and Max_Payload_Size that the
fundamental reset zeroed, verifies them, and only then onlines the node so nvidia binds
(docs/x1e-gpu-runtime-bind.md).  The nouveau port has no equivalent.  `nouveau_illumos.c`'s
`nouveau_il_power_up` can call `dgpu_pr3_on` (`_ON` + BAR restore), but only from within
nouveau's own attach, and only when nouveau itself cut the slot (`pr3=1`, `il_cold` set).  It is
unreachable from a tzmon boot-time cut, because that cut offlines the node before nouveau binds.
And lixi's nouveau.conf ships `pr3=0`, so nouveau never evaluates `_PR3` at all.

So the design the nouveau BE relies on (tzmon opts out, nouveau owns the GPU from D0) has a
single point of failure with no recovery: if the opt-out fails for any reason, tzmon cuts the
slot, and nouveau can never bind.  gpu7 named this gap in November (its PLAN: "nouveau has no
`_ON` path yet"); it was not closed before the lixi attempts.

## Why the opt-out did not take (two candidates, both lixi-only)

Both need lixi to confirm; neither is reproducible on EC2 (no HKEY, no `_PR3`).

1. **A `.conf` property-visibility or timing gap.**  `tzmon_dgpu_wanted()` reads
   `solnix-dgpu-off` with `ddi_prop_lookup_string` on tzmon's own `dip`, at `tzmon_attach`
   time, before devfsadm.  The property is a global in `kernel/drv/tzmon.conf`.  If the global
   `.conf` property is not yet associated with tzmon's node at that early point in attach, the
   lookup misses and the default (cut wanted) applies.  The nvidia path never exercises this
   (it wants the cut), so the opt-out read has had no on-hardware test on lixi.

2. **The booted BE did not carry the edited `tzmon.conf`.**  mkNouveauBootKernel appends the
   line to the base tree's `tzmon.conf` and asserts the base had one; a BE assembled or
   activated by a path that did not pick up that derivation's `tzmon.conf`, or an older base,
   would boot with the default.

Confirming which is step 1 of the lixi procedure below: read the opt-out log line (or its
absence), and the booted BE's `kernel/drv/tzmon.conf`, before touching the GPU.

Note a deeper point that holds even if the opt-out works perfectly.  With `solnix-dgpu-off=0`
honoured, tzmon leaves the dGPU in D0, powered, bound to `vgatext`, from the start of boot until
nouveau's forceattach binds and parks it in D3hot, seconds later.  `vgatext` does not boot
GSP-RM and does not throttle the card, so for that window the GA103 is powered and unmanaged,
the exact state that heated lixi 53 to 94 C in ten minutes idle (scripts/patches/0005).  The
window is short, but it is a powered-unmanaged window on a laptop whose EC cuts power near 95 C,
and nouveau's N5 park to D3hot keeps the slot powered anyway (`pr3=0`): an idle nouveau GPU on
lixi still draws slot power.  Whether D3hot actually cools the GA103 is unmeasured (gpu7's own
caveat); the EC2 A10G is a cooled server board and cannot tell D3hot from D0 thermally.

## Verdict on nvpower1's fix

- **Leg 1 (modeset=2 headless): irrelevant to this crash, and harmless to keep.**  The display
  engine is not what failed.  The solnix-76 log shows no nouveau connector, CRTC or disp line;
  "display@0" in the earlier logs is the PCI/OBP device-node name (the dGPU function is
  display-class 0x0300), which nouveau binds regardless of modeset, not evidence that the KMS
  display engine initialised.  nouveau did not even complete an attach, headless or not, because
  tzmon had offlined the node.  modeset=2 is still the correct setting for a muxless render-only
  dGPU and should stay, but it fixes a failure that did not occur.

- **Leg 2 (park on failed attach): irrelevant to this crash.**  That path runs inside
  `nouveau_il_drm_attach`, on a `nouveau_obsd_attach` failure.  On lixi nouveau never reached
  `nouveau_il_drm_attach` (the node was offline), so the failed-attach park never ran.  It is a
  reasonable safety belt for a GSP boot that fails *after* nouveau binds (a case the A10G can
  exercise), but it does not touch the boot-attach/tzmon race that actually broke lixi.

- **"nouveau has no quiesce()" is cosmetic.**  It is illumos's standard warning for
  `.devo_quiesce = ddi_quiesce_not_supported` (nouveau_illumos.c), printed on every nouveau
  module load, the same as "xnf has no quiesce()" in the network diagnostics.  It is not a
  failed-attach signal and carries no diagnostic weight here.

nvpower1's fix compiles and gates green, and the A10G render/idle results it leans on are real
(see below).  It simply addresses a different failure from the one lixi hit.

## What EC2 proved, and the boundary EC2 cannot cross

The brief's success bar (nouveau boots the dGPU, NVK renders a frame, the GPU idles back to low
power, the host survives a bring-up/render/idle loop) was already met on an EC2 A10G weeks
before this, under full modeset, on main's nouveau-driver lineage (module 83e9c2e9):

- gpu4 (2026-11-27): an 8-cycle open/render-BO/close/idle loop, run three times, 24/24 passes;
  GSP managed while open, the GPU parked to D3hot (managed 0, d3 1) after every cycle; llama-cpp
  bench and server survived forced power cycles; no kernel-heap growth across cycles.  Bank
  floki /scratch/solnix/solnix-bank-gpu4.
- nvx1 (2026-11-28): `nvrun vulkaninfo` names the A10G as an NVK GA102 device; `nvrun vkcube
  --wsi wayland` renders ~200 fps at 1080p through the wl_shm WSI path; GSP boots in ~2 s on the
  first open.  Bank floki /scratch/solnix/solnix-bank-nvx1.
- gpu7 (2026-11-30): on the boot-time forceattach path, the GPU parks in D3hot 2 s after the
  banner, and the first open brings it to D0 and renders.

So nouveau itself is not broken on Ampere under illumos: it boots GSP, renders NVK and idles.  A
fresh A10G run would re-confirm these banked results and tell us nothing new about lixi.

The A10G cannot reproduce the lixi crash, and this is structural, not a matter of effort:

- **No ThinkPad EC and no HKEY**, so `tzmon_dgpu_off` returns immediately (condition 2 fails)
  and the boot-attach/tzmon race does not exist on EC2.  The cut that broke lixi cannot happen
  there.
- **No muxless display topology**: the A10G has its own outputs and no iGPU, so there is no
  consconfig-vgatext-on-the-dGPU step and no "display engine for unwired outputs" question.
- **No ACPI `_PR3` on the root port**, so the slot-cut path (`PXP._OFF`/`_ON`, D3cold) that the
  real fix must coordinate with is untestable on EC2.  gpu7 verified this: EC2 root ports have
  no `_PR3`, and a cooled server board cannot even tell D3hot from D0 by temperature.

The honest conclusion: the remaining unknowns are all lixi-specific (the opt-out read on real
hardware, the GA103's D3hot thermals, the `_PR3` cold-attach for nouveau), and only lixi can
answer them, supervised.  EC2 has already given everything it can give.

## The real fix (already designed, not yet built)

The fix is the one gpu7 designed as "stage 2" and gpu4's successor named as follow-up (a): give
nouveau the same tzmon-cut-then-cold-attach model nvidia uses, so the boot-attach race cannot
strand the GPU.

1. **A shared `_PR3` power helper**, moved out of nvidia-oss patches 0002/0003 (not rewritten;
   nvidia's behaviour must not change, and its tests plus a lixi nvidia BE are the check): `_PR3`
   lookup on the parent, `_OFF` after D3hot, and `_ON` + Data Link Layer Link Active wait + the
   vendor-id poll + the Resizable BAR / BAR / MPS restore and verify (lixi's BAR1 is a 16 GB
   resized BAR, so the ReBAR step is not optional).

2. **nouveau keeps tzmon's boot cut** (no `solnix-dgpu-off=0`), so tzmon cuts the slot cold at
   boot exactly as for an nvidia BE, and the boot-attach race disappears: there is no powered
   unmanaged window and no stranded node, because the GPU is deliberately cut and the driver
   powers it on on demand.  nouveau's attach then reads the GPU's ids from the devinfo
   properties (as tzmon does), not from the config space of a cut GPU, and the first open runs
   the helper's `_ON` + restore + verify before `nouveau_obsd_attach` (a mis-sized BAR1 must
   never reach nvkm).  This is `pr3=1`-style behaviour wired to the boot cut, replacing today's
   `pr3=0` + opt-out.

3. **The guard** already accepts an off GPU (psta 0, pr3_sta 0, no reading) for nvidia's RTD3;
   add the nouveau-off selftest case.  With `EXPECT_OFF=1` the guard's first sample then expects
   the GPU off, matching the nvidia BE.

This removes the opt-out entirely (closing both candidate mechanisms for its failure), removes
the powered-unmanaged boot window, and gives nouveau a recovery from the slot being off.  It is
lixi-only work and its first run is on lixi, supervised; the A10G cannot test any of it (no
`_PR3`).

If stage 2 is not built, a weaker interim is possible: make the opt-out robust (set
`solnix-dgpu-off=0` where tzmon is guaranteed to see it, e.g. as a `-B` boot property through the
loader rather than only `tzmon.conf`, and assert tzmon logged the "left powered" line before the
guard arms).  That removes the cut but keeps the powered-unmanaged window and the uncut-D3hot
thermals, both unproven safe on the GA103.  Stage 2 is the real fix; the interim only narrows
the failure.

## The procedure for a future supervised lixi attempt

See docs/lixi-nvk-first-frame.md, rewritten around this cause: it now begins by proving which
mechanism stranded the GPU (the tzmon log line and the booted tzmon.conf), gates the attempt on
stage 2 being present (or the robust opt-out, with its residual risk stated), and keeps a hard
thermal abort plus a recovery that does not depend on a warm reboot clearing a stuck-hot dGPU
(the lixi history shows only a full cold power-drain cleared it).
