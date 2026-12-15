# lixi: probe the dGPU's HDMI connector and attempt first light (supervised)

The maintainer wants the RTX 3080 Ti Laptop (GA103, nouveau/NVK) to drive an
external monitor on lixi's NATIVE HDMI port, which is dGPU-wired and muxless.
ORCH confirmed the dGPU powers on, nouveau attaches and NVK renders
(docs/gpu-offload-g2.md, docs/lixi-nvk-first-frame.md).  What was missing was a
way to read the dGPU's raw DRM connectors and a stable warm window to probe
them in.  This procedure supplies both and lays out the supervised test.

ORCH builds the tools and runs this WITH the maintainer at the machine.  Do not
run it unsupervised; lixi is the daily driver and the dGPU path has
destabilised it before (docs/lixi-nvk-first-frame.md, its abort section).

## The tools (all in a nouveau BE's systemPackages, modules/config/wireless-iwx.nix)

- `hold-dgpu [-s SECS] [NODE]` (pkgs.solnix.hold-dgpu,
  src/drm-port/nvidia-oss-tools/hold-dgpu.c): opens the dGPU's card node
  (default /dev/dri/card1), issues one attach-triggering ioctl (drmGetVersion ->
  DRM_IOCTL_VERSION, which nouveau_il_live promotes, powering the GPU on and
  binding nouveau), and HOLDS the fd open so the driver's 5 s idle sweep (N5)
  leaves the GPU attached.  Default 120 s; `-s 0` holds until killed.  It
  prevents only the IDLE park.  It does NOT touch the thermal fail-safe:
  site/solnix-nvidia-guard keeps sampling the EC's dGPU sensor and still
  SIGSTOPs, kills or reboots on a real fault.
- `modetest` (pkgs.solnix.libdrm-tests): lists connectors, encoders, CRTCs,
  reads EDID, and SETS a mode.  On illumos use the path form `-D /dev/dri/card1`
  (the `-M nouveau` form does not work: drmOpenByName has no sysfs or fixed DRM
  major on illumos; the libdrm-tests patch makes `-D <path>` open that node).
- `drm_info /dev/dri/card1` (pkgs.solnix.drm_info): a read-only topology dump of
  the same connector/CRTC/EDID state, no modeset.  Always pass a node path
  (its no-argument enumeration uses drmGetDevices, not reliable on illumos).

## THE PRECONDITION: build a display-capable BE (hardware.graphics.nvidia.nouveauDisplay = true)

The default nouveau BE ships nouveau.conf `modeset=2` (headless):
nouveau_illumos.c and nouveau.conf are explicit that headless brings up the
render node and the acceleration engine (NVK's path) but NEVER the display
engine (dispnv50: connectors, CRTCs, HPD, the ACPI display notifier).  On a
headless BE `modetest -D /dev/dri/card1 -c` reports ZERO connectors and there is
nothing to light.  The display-engine code (dispnv50) IS compiled into the
module (47 objects); headless is a runtime choice, not missing code.

To probe or light the HDMI connector the BE must run nouveau with `modeset=1`
(full KMS).  That is now a gated option:

```nix
hardware.graphics.nvidia.driver = "nouveau";
hardware.graphics.nvidia.acceptFirmwareLicense = true;
hardware.graphics.nvidia.nouveauDisplay = true;   # renders nouveau.conf modeset=1
```

The option defaults to false, so every existing BE keeps modeset=2 unchanged.
Only a BE that sets `nouveauDisplay = true` gets modeset=1.  It flows through
mkNouveauBootKernel's `modeset` parameter (modules/config/wireless-iwx.nix ->
pkgs/illumos/default.nix); an assertion requires driver = "nouveau".  It
composes with the rest of the nouveau BE (pr3 cold-attach, the thermal guard,
the tools), so the display-test BE is the render BE plus this one flag.

## CRITICAL SAFETY: the display-test BE MUST be boot-once (hang -> auto-revert)

The nouveau.conf comment warns that initialising the GA10x display engine for
unwired or mis-probed outputs is a modeset that CAN HANG THE BOOT, and the
display engine has never run on the GA103 on this hardware.  So:

- Build the `nouveauDisplay = true` BE OFF lixi (ORCH or a builder).
- `beadm create` it, then `beadm activate -t` (BOOT-ONCE).  A boot-once BE
  boots exactly once; a power-cycle reverts to the default BE (today's
  known-good solnix-86).  So if modeset=1 hangs the boot, the maintainer
  power-cycles and lands back on solnix-86 with no manual recovery.
- NEVER `beadm activate` it without `-t`, and NEVER make modeset=1 the default
  or a permanent BE, until it has booted cleanly on the hardware.
- Arm the dump device and the thermal guard, exactly as the render path
  (docs/lixi-nvk-first-frame.md preconditions).
- Plug the external monitor into the dGPU's native HDMI port BEFORE the boot,
  so the display engine has a wired output to probe at init (an unwired output
  is the riskier case for a boot hang).
- Watch the console during boot (the physical screen on the iGPU, and ssh from
  floki once it is up).  Capture the boot result: booted, or hung.  If it
  hangs, power-cycle; the next boot is solnix-86.

## The test (boot-once nouveauDisplay BE, supervised, monitor plugged into the dGPU HDMI)

0. The boot itself is the first result.  The maintainer reboots into the
   boot-once BE with the external monitor already plugged into the dGPU's
   native HDMI port.  If the boot HANGS (no console progress, no ssh), that is
   the modeset=1 boot-hang the safety section warns of: power-cycle (reverts to
   solnix-86) and report it; the display engine cannot init on this GA103 yet,
   which is itself the key diagnosis.  Only if it boots does the rest run.

1. Prove the boot's GPU power state first, exactly as
   docs/lixi-nvk-first-frame.md step 1 (read the tzmon line, pr3_sta/psta/gput).
   Start the 1 Hz watch loop from that doc's step 2 and keep it running.

2. Attach and hold the dGPU:

   ```
   pfexec hold-dgpu -s 0 /dev/dri/card1 &      # holds until killed
   ```

   Expect `hold-dgpu: attached /dev/dri/card1 ... driver 'nouveau' ...` and the
   watch loop to show nouveau:0:gsp:managed go to 1 and gput rise moderately.
   If drmGetVersion fails, the attach failed: read /var/adm/messages and the
   guard, stop, do not proceed.

3. List the connectors and read the HDMI monitor's EDID:

   ```
   pfexec modetest -D /dev/dri/card1 -c        # connectors + their status + modes
   pfexec drm_info /dev/dri/card1              # read-only cross-check
   ```

   The pass for this step: an HDMI (or DP, if the port reports as DP) connector
   shows `connected` with a mode list read from the monitor's EDID.  If it shows
   `disconnected` with the monitor plugged in, the display engine saw no HPD:
   that is a nouveau display-path finding (HPD, the GA10x display init, or the
   ACPI notifier), not a tool problem, and is the key diagnosis to report.

4. If a connector is connected, attempt to light it:

   ```
   pfexec modetest -D /dev/dri/card1 -s <connector_id>:<mode>
   ```

   (modetest holds the mode until Enter; keep hold-dgpu running in the other
   shell so the GPU stays attached.)  Observe the external monitor.

   PASS = the external monitor shows modetest's test pattern, driven from the
   dGPU's HDMI port.

5. Stop and cold-park:

   ```
   kill %hold-dgpu      # or Ctrl-C it; it closes the fd cleanly
   ```

   The watch loop should show managed go to 0 and gput fall ~5 s later (N5
   parks it).  Revert the BE with a plain reboot (it was boot-once).

## Abort

Use docs/lixi-nvk-first-frame.md step 5 unchanged: abort on gput >= 80 and not
falling, managed 0 while gput climbs, any hang past a timeout, any WARN/panic.
`kill` every holder of the nouveau nodes (hold-dgpu and modetest named by
`fuser -d /dev/dri/card1`), watch gput fall, then a plain reboot if it drops, a
full cold power-drain if it does not.  The thermal guard is the backstop, not
the first response.

## What this proves, and what it does not

- PROVES (if it passes): nouveau's display engine brings up the dGPU's HDMI
  connector, reads the monitor's EDID, and a modeset lights the external
  monitor from the dGPU's native port.  That is the muxless-HDMI first light.
- Does NOT prove: any PRIME path to the iGPU, COSMIC using the dGPU output, or
  that the display stays stable under a compositor.  Those are later steps.
- Residual risk: the display engine has not run on the GA103 on lixi; modeset=1
  on unwired or mis-probed outputs can hang the boot, which is why this is a
  supervised boot-once BE with the thermal guard and dump device armed.
