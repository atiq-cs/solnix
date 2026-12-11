# lixi: bring up the dGPU under nouveau (HEADLESS, render only) and prove NVK renders

This is the prove-it-first, boot-once path for the RTX 3080 Ti Laptop (GA103) on lixi under
the open NVK/nouveau stack, revised after the 2026-12-11 shutdown
(docs/nvpower-nouveau-power-root-cause.md).  The one change that makes it safe: nouveau comes
up HEADLESS (nouveau.conf modeset=2) -- the render node and the acceleration engine (what NVK
uses) but NEVER the display engine.  On this muxless laptop the dGPU drives no panel (i915 owns
the eDP, card0); nouveau is NVK's render node (card1/renderD129) and nothing else.  The display
engine that nouveau used to bring up here is what flashed the panel and hung the boot on
2026-12-11; headless removes it entirely.

This is the SIMPLE presentation path: NVK renders on the dGPU and Mesa's Vulkan WSI copies each
frame into a wl_shm buffer that COSMIC shows like any shared-memory client (docs/gpu-offload-g2.md,
"G2").  No dma-buf crosses from nouveau to i915, so it needs no cosmic-comp, i915 or drm-core
change, and it does not need the zero-copy PRIME stack.

The maintainer drives every step, supervised, at the machine.  Do NOT run heavy dGPU work on
lixi beyond this: lixi is the daily driver, and the NVK path has destabilised it before.

## The rule: NVK on the dGPU for RENDER, never for the panel

One PCI function binds exactly one illumos driver.  The dGPU is bound to the PROPRIETARY
`nvidia` driver in lixi's default BE (the CUDA zone).  NVK needs `nouveau` bound instead, in a
separate boot-once BE; a second reboot reverts to the default.  NEVER rebind the dGPU on the
live desktop.  In the nouveau BE, the dGPU is a RENDER device only: COSMIC stays on card0
(the iGPU), and nvrun runs a Vulkan or GL program on the dGPU's render node.  The dGPU never
drives a display.

## Build the HEADLESS nouveau BE (off lixi, no GPU; ORCH or a builder)

Add to lixi's config (nix-config lixi-cosmic) for a boot-once BE only:
```
hardware.graphics.i915.attachAtBoot = true;          # the iGPU drives the display (card0)
hardware.graphics.nvidia.acceptFirmwareLicense = true;
hardware.graphics.nvidia.driver = "nouveau";          # nouveau on the dGPU (card1/renderD129), HEADLESS
```
Do NOT also set attachAtBoot/uvm/drm/modeset/rtd3 (the asserts forbid them with the nouveau
driver).  On a solnix revision carrying wip/nvpower1 (or its landed form), the nouveau BE's
nouveau.conf carries `modeset=2;` (headless) and `pr3=0;` (D3hot park).  Build the toplevel,
beadm create the BE, beadm activate -t.  A bad boot auto-reverts: the -t activation is spent,
so a power-cycle boots the previous default BE.

## 0. Record the starting state (no GPU touched)
```
uname -v; beadm list                                  # confirm the nouveau BE is the running BE
prtconf -pv | grep -A2 -iE 'pciex8086,46a6|pciex10de,2420'   # both GPUs present
prtconf -v | grep -i dmar; grep -i immu /var/adm/messages    # VT-d/IOMMU MUST be off
modinfo | egrep -i 'i915|nouveau|dmabuf|drm'
ls -lL /dev/dri 2>&1
```
STOP if immu/dmar is active.  STOP if the proprietary `nvidia` module is loaded (wrong BE).

## 1. The iGPU and the display
```
ls -lL /dev/dri/card0                                 # i915, the display
egrep -i 'i915' /var/adm/messages | tail -10          # no i915 WARN, no panic
```
PASS: card0 present, no i915 WARN.

## 2. Confirm nouveau is headless and parked (NO display engine)
nouveau binds the dGPU at boot and parks it in PCI D3hot until the first USE (an open alone
does not wake it; a render ioctl does).  Headless means nouveau brings up NO connectors or
CRTCs: the dGPU must show NONE in the log, and the panel must NOT flash at any point in boot.
```
ls -lL /dev/dri                                       # expect card1 + renderD129 (nouveau)
kstat -p nouveau:0:gsp:managed 2>/dev/null            # 0 before first use
kstat -p nouveau:0:pm:d3 2>/dev/null                  # 1: parked in D3hot
kstat -p dgputemp:0:ec:gput_C 2>/dev/null             # EC dGPU temp (driver-independent)
egrep -i 'nouveau|gsp|disp|crtc|connector|panic|NMI' /var/adm/messages | tail -30
```
PASS: card1 + renderD129 exist; nouveau:0:pm:d3 is 1; NO connector/CRTC/disp lines from
nouveau (headless); the panel did not flash; no panic; the EC temp reads a plausible value.
STOP-AND-REPORT if the panel flashed during boot, or the log shows nouveau bringing up a
display engine: that means modeset=2 did not take (check the BE's nouveau.conf).

## 3. THE PROOF: NVK renders one frame (timeout-guarded)
Every Vulkan probe is wrapped in `timeout`: an immature NVK/nouveau path can wedge in-kernel.
Run as an unprivileged user inside the COSMIC session.
```
# a. NVK lists the dGPU (this wakes the GPU; GSP boots ~2 s):
timeout 60 nvrun vulkaninfo 2>&1 | egrep -i 'deviceName|driverName|apiVersion' | head
# b. kstat confirms GSP-RM is now managing the GPU:
kstat -p nouveau:0:gsp:managed 2>/dev/null            # 1 while NVK holds the GPU
# c. one rendered frame to the panel, SHOWN BY COSMIC ON card0 (Ctrl-C after a few frames):
timeout 30 nvrun vkcube --wsi wayland 2>&1 | tail
```
PASS: vulkaninfo names the device (deviceName = the GA103, driverName = NVK); vkcube draws a
spinning cube in a COSMIC window (rendered on the dGPU, shown by cosmic-comp on the iGPU).
nvrun sets VK_DRIVER_FILES to mesa's NVK ICD and MESA_VK_WSI_DEBUG=sw (the wl_shm path).

STOP-AND-REPORT if vulkaninfo times out, wedges, or lists no NVK device, or vkcube SIGSEGVs.
Collect /var/adm/messages.  Do NOT proceed.

## 4. The dGPU idles back to low power (the power-management proof)
```
# nvrun exits -> the GPU drops to D3hot ~5-6 s after the last close:
sleep 8
kstat -p nouveau:0:gsp:managed 2>/dev/null            # back to 0 (GSP-RM shut down)
kstat -p nouveau:0:pm:d3 2>/dev/null                  # back to 1 (D3hot)
kstat -p nouveau:0:pm 2>/dev/null                     # offs/ons count the cycles
kstat -p dgputemp:0:ec:gput_C 2>/dev/null             # falling back toward idle
egrep -i 'nouveau|panic|WARN' /var/adm/messages | tail -10
```
PASS: 5-6 s after nvrun exits, managed is 0, pm:d3 is 1, the temp falls.  Repeat step 3 and
step 4 a few times: each bring-up boots GSP (~2 s), renders, and idles back to D3hot; the host
stays stable throughout.  This is the bring-up -> render -> idle -> repeat loop.

## 5. Revert
A plain reboot lands back in the default BE (the nouveau BE was activate -t), restoring the
proprietary nvidia driver and the CUDA zone.  Confirm with `beadm list` after.

## ABORT conditions (tighter than before)
Any of these: abort, collect /var/adm/messages and any vmdump, power-cycle (reverts to the
default BE), and do NOT retry blind.
- the panel FLASHES during boot or at login (headless should make this impossible; if it
  happens, modeset=2 did not take -- report it, do not proceed);
- any nouveau connector/CRTC/disp line in the log (the display engine came up: not headless);
- a hang over 30 s on any Vulkan probe (a wedged in-kernel path);
- any nouveau or i915 WARN or panic;
- the dGPU temp climbing with nouveau:0:gsp:managed 0 (an unmanaged powered GPU: the guard will
  reboot at 80 C -- abort first and collect the log);
- immu/dmar active.

## The safety belt, if a bring-up fails anyway
wip/nvpower1 makes a FAILED nouveau attach park the GPU in D3hot (bus mastering cleared) instead
of leaving it powered to heat.  So even a GSP boot failure parks the GPU cold and the host stays
up: the thermal guard's reboot is the last resort, not the first response.  If step 3 fails, the
expected state is nouveau:0:pm:d3 back to 1 and the temp falling -- confirm that before any retry.

## What this proves, and what it does NOT
- PROVES: NVK renders on lixi's GA103 through nouveau HEADLESS, presented via the wl_shm WSI
  path in a COSMIC window, and the dGPU idles back to D3hot after the app exits, with the host
  stable across repeated bring-up/render/idle cycles.
- Does NOT need, and does NOT exercise, the display engine (headless) or the zero-copy PRIME
  stack (a later optimisation for 4K/high-fps).
- The dGPU drives no display on this laptop, by design; the dGPU-memory widget in a monitor
  stays an nvidia-driver-BE feature (docs/gpu-offload-g2.md item 5).
