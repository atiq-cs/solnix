# lixi: bring up the dGPU under nouveau, gated on the tzmon-cut fix, with a cold-safe abort

This is the supervised, boot-once procedure for the RTX 3080 Ti Laptop (GA103) on lixi under
the open NVK/nouveau stack, rewritten after two failed attempts (solnix-75, solnix-76) and the
corrected root cause (docs/nvamp1-lixi-tzmon-boot-attach-root-cause.md).

The failure both times was not the display engine and not a plain GSP boot failure.  It was a
boot-ordering race: consconfig binds `vgatext` to the dGPU's display function before tzmon runs,
tzmon's early force-attach sees the GPU bound only to a generic driver, the nouveau BE's
`solnix-dgpu-off=0` opt-out did not take, so tzmon offlined the GPU's functions and cut the slot
(`PEG1.PXP._OFF`), and an offlined node never attaches again, so nouveau could never bind.  The
GPU was then either cut (slot off) or, in the window before, powered and unmanaged on a laptop
whose EC cuts power near 95 C.  nvpower1's modeset=2 / park-on-failed-attach fix does not touch
this race (nouveau never ran its attach), so a BE carrying only that fix will fail the same way.

Do NOT run this until the gate below is met.  lixi is the daily driver and this path has
destabilised it twice, each needing a full cold power-drain to recover.  The maintainer drives
every step at the machine, supervised.

## The gate: do not attempt until ONE of these is true

**Preferred (stage 2, the real fix):** a solnix revision in which nouveau uses the shared `_PR3`
cold-attach helper and the nouveau BE KEEPS tzmon's boot cut (no `solnix-dgpu-off=0`), exactly
as the nvidia RTD3 BE does.  Then tzmon cuts the slot cold at boot, there is no powered
unmanaged window and no stranded node, and nouveau powers the GPU on deliberately on the first
open (`_ON` + Resizable BAR / BAR / MPS restore and verify) before it talks to nvkm.  This is
gpu7's "stage 2" and gpu4-successor follow-up (a); it is not built yet.

**Interim (weaker, with a stated residual risk):** a revision in which the `solnix-dgpu-off=0`
opt-out is made robust, so tzmon is guaranteed to leave the GPU powered (set it as a `-B` boot
property through the loader, not only in `tzmon.conf`, and verify tzmon logs the "discrete GPU
left powered" line).  The interim removes the cut but keeps two unproven-safe conditions on the
GA103: the powered-unmanaged boot window before nouveau binds, and whether nouveau's D3hot park
(`pr3=0`, slot stays powered) actually cools the card.  Only run the interim if the maintainer
accepts those.

Until one holds, there is nothing safe to boot.  A BE carrying only nvpower1's db6177c7 does NOT
meet the gate.

## 0. Preconditions (no GPU touched)

- Build the nouveau BE off lixi (ORCH or a builder), beadm create, `beadm activate -t` (boot
  once; a power-cycle reverts to the default nvidia BE).  Add to lixi's config:
  `hardware.graphics.i915.attachAtBoot = true;`, `nvidia.acceptFirmwareLicense = true;`,
  `nvidia.driver = "nouveau";`.  Do not set attachAtBoot/uvm/drm/modeset/rtd3 (the asserts
  forbid them with nouveau).
- A second terminal (ssh from floki) runs the 1 Hz watch loop in step 2 the whole time, logging
  to a file.  Start it before the first GPU step and keep it running.
- Lid open, on a hard surface, AC connected.  The dGPU cold at start.
- Note the current BE and the builder/other heavy services; stop any that would load the GPU.

## 1. Prove which state the boot left the GPU in (BEFORE any open) -- the diagnosis the last two attempts skipped

```
uname -v; beadm list                                  # the nouveau BE is running
egrep -i 'tzmon: solnix-dgpu-off' /var/adm/messages   # THE decisive line
cat /kernel/drv/tzmon.conf 2>/dev/null || cat /etc/driver/drv/tzmon.conf 2>/dev/null
kstat -p dgputemp:0:ec:pr3_sta dgputemp:0:ec:psta dgputemp:0:ec:gput_C 2>/dev/null
modinfo | egrep -i 'nouveau|tzmon|vgatext'
ls -lL /dev/dri 2>&1
```

Read the tzmon line first.  There are three outcomes:

- **"...discrete GPU left powered"**: the opt-out took.  The GPU is in D0 (or nouveau has parked
  it to D3hot).  This is the interim's expected state.  Confirm nouveau bound (card1 +
  renderD129 in /dev/dri; nouveau in modinfo) and gput_C reads a plausible, stable value.
  Proceed to step 2.
- **"...N function(s) ... _PR3 _OFF evaluated, _STA 1 -> 0"**: tzmon CUT the slot (this is what
  broke solnix-76).  The opt-out did NOT take (candidate 1 or 2 in the root-cause doc).
  pr3_sta/psta read 0, gput_C reads -1.  If the gate's stage-2 fix is present this is the
  intended cold state and nouveau's first open will power it on; proceed.  If only the interim
  was expected, STOP: the opt-out failed, do not open the node, reboot to revert, and report the
  booted tzmon.conf and the loader's boot properties.
- **No tzmon line and no nouveau bind**: tzmon did nothing but nouveau also did not bind.  STOP,
  collect the log, reboot.

Do not proceed to an open until this step has explained the GPU's power state.

## 2. The watch loop (keep it running the whole time)

```
# 1 Hz: EC dGPU sensor (reads in D0 and D3hot, -1 when the slot is cut), THM0, power GPIO,
# PXP _STA, fan, and who holds the nouveau nodes.  Log to a file.
while :; do
  date +%T
  kstat -p dgputemp:0:ec:gput_C dgputemp:0:ec:tmp0_C dgputemp:0:ec:psta \
    dgputemp:0:ec:pr3_sta dgputemp:0:ec:fan_rpm 2>/dev/null
  kstat -p nouveau:0:gsp:managed nouveau:0:pm:d3 nouveau:0:pm:offs nouveau:0:pm:ons 2>/dev/null
  fuser -d /dev/dri/card1 /dev/dri/renderD129 2>/dev/null
  sleep 1
done | tee /var/tmp/nvamp-watch.$(date +%H%M).log
```

## 3. First render (timeout-guarded; an immature nouveau path can wedge in-kernel)

Run as the unprivileged desktop user inside the COSMIC session.  Each probe is wrapped in
`timeout`.

```
timeout 60 nvrun vulkaninfo 2>&1 | egrep -i 'deviceName|driverName|apiVersion' | head
kstat -p nouveau:0:gsp:managed 2>/dev/null            # 1 while NVK holds the GPU
timeout 30 nvrun vkcube --wsi wayland 2>&1 | tail      # Ctrl-C after a few frames
```

PASS: vulkaninfo names the GA103 (driverName = NVK); vkcube draws in a COSMIC window (rendered
on the dGPU, shown by cosmic-comp on the iGPU).  The watch loop shows managed go to 1 and gput
rise moderately while the app runs.

## 4. Idle back to low power

```
sleep 8
kstat -p nouveau:0:gsp:managed nouveau:0:pm:d3 nouveau:0:pm:offs 2>/dev/null
kstat -p dgputemp:0:ec:gput_C 2>/dev/null
```

PASS: ~5-6 s after nvrun exits, managed 0, pm:d3 1, gput falling.  Repeat steps 3 and 4 a few
times: each cycle boots GSP (~2 s), renders, idles back; the host stays stable.  That loop is
the proof the brief asks for, and the A10G already showed it works for nouveau itself; the lixi
question is whether the GA103's power and the EC stay in bounds across it.

## 5. The hard thermal abort and a cold-safe recovery

**Abort immediately if any of these:** gput_C >= 80 and not falling; managed 0 while gput_C
climbs (powered, unmanaged); any Vulkan probe hangs past its timeout; any nouveau or i915 WARN
or panic; the panel flashes (should be impossible headless, and means something is wrong).

The recovery must NOT assume a warm reboot clears a stuck-hot dGPU.  The lixi history is
explicit: after the earlier crashes, warm reboots did NOT recover the machine; only a full cold
power-drain (power off, unplug AC, remove the battery path / hold ~5 min) cleared the stuck-hot
dGPU.  So the abort sequence is:

1. Kill every holder of the nouveau nodes (`fuser -d` named them), so the GPU can idle.
2. Watch gput for 10-15 s.  If it falls below ~60 and managed goes 0 / d3 1, a plain `reboot`
   is safe (it reverts to the nvidia BE, where tzmon cuts the GPU cold at ~2 s).
3. If gput stays high, or the sensor reads -1 while the slot shows powered, or the machine is
   unresponsive: do a FULL COLD POWER-DRAIN.  Do not attempt a warm reboot; it will not clear a
   stuck-hot GA103 and risks the EC cut cycling the box.
4. After recovery, confirm the default BE is active (`beadm list`) and the dGPU is off
   (dgputemp gput_C = -1 or a low idle, pr3_sta 0 under the nvidia RTD3 default).

## 6. Revert

A plain reboot lands in the default nvidia BE (the nouveau BE was `activate -t`).  Confirm with
`beadm list`.

## What this proves, and what it does not

- PROVES (if it passes): the stage-2 (or interim) fix lets nouveau bind on lixi without the
  tzmon cut stranding it, NVK renders headless through the wl_shm WSI path in a COSMIC window,
  and the GA103 idles back to low power with the host stable across repeated cycles.
- Does NOT prove anything about the display engine (headless, unused) or the zero-copy PRIME
  stack (a later optimisation).
- The residual lixi-specific risk, after a passing run: the GA103's GSP firmware differs from
  the A10G's GA102, and the ThinkPad EC is the last-resort thermal cut.  The guard and this
  procedure keep the EC cut as a backstop, not the first response.
