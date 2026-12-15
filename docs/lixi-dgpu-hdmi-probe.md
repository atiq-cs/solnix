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

## THE PRECONDITION: the BE must run full KMS (nouveau.conf modeset=1)

The default nouveau BE ships nouveau.conf `modeset=2` (headless):
nouveau_illumos.c and nouveau.conf are explicit that headless brings up the
render node and the acceleration engine (NVK's path) but NEVER the display
engine (dispnv50: connectors, CRTCs, HPD, the ACPI display notifier).  On a
headless BE `modetest -D /dev/dri/card1 -c` reports ZERO connectors and there is
nothing to light.  The display-engine code (dispnv50) IS compiled into the
module (47 objects); headless is a runtime choice, not missing code.

To probe or light the HDMI connector the BE must run nouveau with
`modeset=1` (full KMS).  As of this writing mkNouveauBootKernel
(modules/config/wireless-iwx.nix) hardwires modeset=2 and takes no modeset
parameter, so lighting the HDMI port needs a BE built with modeset=1.  That is
a deliberate step, not a default: the nouveau.conf comment warns that
initialising the GA10x display engine for unwired outputs is a modeset that can
hang the boot, so run a modeset=1 BE boot-once (beadm activate -t), supervised,
with the dump device and the thermal guard armed, exactly as
docs/lixi-nvk-first-frame.md requires for the render path.

Open question for the maintainer before the test: add a
`hardware.graphics.nvidia.kms` option that renders nouveau.conf modeset=1 (and
whether to keep the dGPU's card node off the COSMIC seat so cosmic-comp does
not grab it), or hand-edit nouveau.conf on the boot-once BE for the one test.

## The test (run on a modeset=1 nouveau BE, supervised, monitor plugged into the dGPU HDMI)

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
