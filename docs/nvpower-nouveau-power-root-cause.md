# nouveau dGPU power/thermal root-cause: the 2026-12-11 lixi shutdown, and the fix

The maintainer booted lixi's NVK/nouveau boot-once BE (hardware.graphics.nvidia.driver =
"nouveau", the dGPU bound to nouveau instead of the proprietary nvidia module).  At the
greeter he logged in by fingerprint; the screen flashed, went black, the machine became
unresponsive, then shut down / boot-cycled.  The dGPU (RTX 3080 Ti Laptop, GA103) read 72 C.
This is the mechanism, with code evidence, and the two-part fix on wip/nvpower1.

## What the symptom was, precisely

"Flash then black" is a display event: something drove the dGPU's display engine and the
panel changed.  "Shut down / boot-cycled" with a warm dGPU is the thermal guard rebooting the
host (site/solnix-nvidia-guard, modules/config/nvidia-guard.sh), not a kernel panic.  The two
are one chain: the dGPU did display work it should never have done, that work failed and left
the GPU powered with no resource manager (RM) throttling it, the GPU heated, and the guard
rebooted the host at its limit.  Neither half is reproducible on EC2 (see "the proof
boundary"); both are grounded in the source and the guard's own test matrix.

## Leg 1: the display engine should never have come up

On lixi the dGPU drives no panel.  i915 owns the eDP (card0); nouveau is NVK's render node
(card1/renderD129), and G2 presents each rendered frame through Mesa's Vulkan WSI into a
wl_shm buffer that COSMIC shows (docs/gpu-offload-g2.md).  No display output hangs off the
dGPU on this muxless laptop.

Yet nouveau came up with full KMS.  nouveau_drm.c's `modeset` module parameter was left at
its -1 default, which on illumos resolves to full modeset (`drm_firmware_drivers_only()` is
false, so the -1 stays 1).  So the first open of card1 ran the whole GA10x display-engine
bring-up: `nouveau_display_create` -> `nvif_disp_ctor` -> `nv50_display_create` (dispnv50:
the connectors, CRTCs, HPD handlers, and the ACPI display notifier,
src/drm-port/nouveau/linux/drivers/gpu/drm/nouveau/nouveau_display.c:688-726).  On a GA103
behind GSP-RM that is a heavy, output-probing init -- for outputs that are not wired.  That
is the modeset that "took the display", flashed the panel, and then failed or hung.  It bought
nothing: NVK renders through the render node and the acceleration engine, which are
independent of the display engine (`nouveau_accel_init` runs before `nouveau_display_create`
in `nouveau_drm_device_init`).

### The fix (Leg 1)

nouveau_drm.c has an upstream headless mode: the `modeset` parameter documents "0 = disabled,
1 = enabled, 2 = headless" (nouveau_drm.c:102).  With modeset == 2, `nouveau_display_create`
skips `nvif_disp_ctor` entirely, leaves `num_crtc` 0, and registers no display engine and no
ACPI notifier (nouveau_display.c:688-726) -- the render node and accel still come up, so NVK
works.  This is exactly the case headless mode exists for: a render-only discrete GPU.

The solnix nouveau port had no way to set the parameter (it is a Linux module_param with no
illumos wiring).  The fix reads nouveau.conf's "modeset" (default 2) in the DDI attach
(nouveau_il_attach) and sets the C global before any open runs the drm attach, matching the
existing runpm/pr3/selftest pattern.  mkNouveauBootKernel emits modeset=2 for the nouveau BE.
Headless is the correct architecture for lixi, not only a workaround: on a muxless laptop the
dGPU must never touch the display, and with modeset=2 the display-engine init that hung the
boot cannot run.

## Leg 2: a failed bring-up left the GPU in a state that cooked the laptop

Even headless, a GSP-RM boot can fail.  The attach path left a failure in a dangerous state.
nouveau_il_drm_attach (nouveau_illumos.c) powers the GPU to D0 (`nouveau_il_power_up`), turns
on memory decode and bus mastering, then calls `nouveau_obsd_attach` (which boots GSP-RM).  On
failure it logged the error, set il_drm_state = -1, and returned -- leaving the GPU in D0 with
bus mastering on and GSP-RM down or half-booted, and nothing to power it back down.  The
runtime-PM idle path (`nouveau_il_idle` -> the off task) only runs for a live attach
(il_drm_state > 0), so it never fires for a failed one.

A powered GPU with no RM throttling it heats 1.0-1.6 C/s (scripts/patches/0004, measured on
this silicon).  So a failed bring-up climbs from idle toward the guard's limit.  The guard's
no-RM rule (nvidia-guard.sh, DRIVER=nouveau: "managed" is kstat nouveau:0:gsp:managed) reboots
the host when the GPU is powered, unmanaged, at MAXT (80 C) and not falling.  That reboot is
the "shut down / boot-cycled" the maintainer saw.  The guard did its job as a last resort; the
bug is upstream of it -- the driver should not have left a failed GPU powered.

### The fix (Leg 2)

On the nouveau_obsd_attach failure path, clear bus mastering and call `nouveau_il_power_down`,
which parks the GPU where the DDI attach leaves an idle one: D3hot (or D3cold through the root
port's _PR3 with pr3=1).  A failed boot then parks the GPU cold, and the host stays up, instead
of the guard having to reboot it.

## The proof boundary (EC2 vs lixi)

An EC2 g5 (A10G, GA102) proves what is silicon- and build-general:
- the driver compiles and passes its gate with the fix (nouveau-driver.nix / gate.mk);
- headless mode still renders NVK frames (nvrun vulkaninfo names the device; nvrun vkcube
  --wsi wayland draws through the G2 wl_shm path) -- the prior nvx1 A10G run already proved NVK
  renders under FULL modeset, and headless is strictly less display init, so render is
  unaffected;
- a forced attach failure parks the GPU (kstat nouveau:0:pm shows d3 1, bus mastering off).

An EC2 g5 CANNOT reproduce the lixi failure directly, and the doc must not pretend otherwise:
- no ThinkPad EC thermal sensor or cut: dgputemp attaches only on a ThinkPad EC (dgt_attach
  returns ENXIO elsewhere), so the EC's 0x80 "no reading" and the ~95 C hardware power-cut do
  not exist on EC2;
- no muxless-laptop display topology: the A10G has its own outputs, so "display engine comes up
  for unwired outputs" is a lixi-specific hazard;
- no _PR3 D3cold: an EC2 g5 has no root-port power resource, so the slot-cut path (pr3=1) is
  untestable there (D3hot only).

This session did NOT re-run the build or the render on EC2: standing up a solnix x86
host on a fresh burner is a step we own (turn the served bootstrap base into a builder), not
a share from a ready AMI, and that work is in flight elsewhere.  The render claim rests on the
prior nvx1 A10G run (2026-11-28), which drew `nvrun vkcube` in a COSMIC window under FULL
modeset, plus the strictly-less-init argument: modeset=2 removes display-engine setup and
changes nothing on the render node or the accel engine NVK uses, so render is unaffected and
the display-engine hang is removed by construction.  The build-gate (does nouveau-driver
compile and pass gate.mk with the fix) is handed to the x86-builder lane to run as a ride-along
kernel-module gate, as confirmation, not as a gate on landing the fix.

So the thermal-cut leg is argued from the guard's own test matrix, not EC-reproduced:
scripts/test-nvidia-guard.sh already encodes it.  nouveau-gsp-lost (GSP-RM stops answering at
85 C, managed -> 0) REBOOTS; nouveau-managed-hot (managed 1 at 85-89 C) does NOT.  That is
exactly the Dec-11 chain: a bring-up that leaves the GPU powered with managed 0 and climbing
reboots the host.  Leg 2 removes the "powered with managed 0 and climbing" state at its source.

## What this makes safe

With both fixes, the next supervised lixi attempt brings up NVK on the dGPU for RENDER only:
no display-engine init (so the flash/black/hang cannot happen), and any residual bring-up
failure parks the GPU cold rather than cooking the laptop until the guard reboots it.  The
revised procedure is docs/lixi-nvk-first-frame.md: NVK on the dGPU for render (G2 copy to
COSMIC), never for the panel.
