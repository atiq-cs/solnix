# lixi: bring up the dGPU under nouveau and prove NVK renders ONE frame (supervised)

This is the prove-it-first, boot-once path for the NVIDIA RTX 3080 Ti (GA103) on lixi
under the open NVK/nouveau stack.  It is the SIMPLE presentation path: NVK renders on
the dGPU and Mesa's Vulkan WSI copies each frame into a wl_shm buffer that COSMIC shows
like any shared-memory client (docs/gpu-offload-g2.md, "G2").  No dma-buf crosses from
nouveau to i915, so it needs no cosmic-comp, i915 or drm-core change, and it does not
need the zero-copy PRIME stack (the build-deferred wip/prime-rb1; that stack's sheet is
prime-rb1/LIXI-GPU-TEST-SHEET.md and comes later).

The maintainer drives every step, supervised, at the machine.  This lane did NOT touch
lixi and must not.  No step sends mail or posts anything.

## The driver-binding rule (why this is a BOOT-ONCE BE, not a live rebind)
One PCI function binds exactly one illumos driver.  The dGPU is bound to the PROPRIETARY
`nvidia` driver today (BE 74, the CUDA zone; nvidia-probe works).  NVK needs `nouveau`
bound instead.  The two cannot coexist on the card in one boot; the config enforces it
(an assertion: nvidia.driver = "nouveau" excludes nvidia.attachAtBoot).  So this is a
PER-BOOT choice:

- CUDA-LLM on the dGPU  -> a BE with the proprietary nvidia driver (attachAtBoot, BE 74).
- NVK-desktop on the dGPU -> a BE with nouveau (nvidia.driver = "nouveau"), THIS sheet.

NEVER rebind the dGPU on the live desktop (unbind nvidia / bind nouveau by hand): the CUDA
zone and BE 74 depend on nvidia, and a bad nouveau modeset freezes the live session.  Build
a boot-once BE, beadm activate -t it, reboot into it supervised, and a second reboot reverts
to BE 74.

## Build the nouveau BE (off lixi, no GPU; ORCH or a builder)
Add to lixi's config (nix-config lixi-cosmic) for a boot-once BE only:
```
hardware.graphics.i915.attachAtBoot = true;          # the iGPU drives the display (card0)
hardware.graphics.nvidia.acceptFirmwareLicense = true;
hardware.graphics.nvidia.driver = "nouveau";          # nouveau on the dGPU (card1/renderD129)
```
It evaluates clean on main b93d5d5f (nvk1 proved the toplevel .drv and its closure: it names
nouveau-driver, nouveau-firmware-20261019 and nvrun, and NOT nvidia-oss-modules / nvidia-drm /
nvidia-gsp).  Build the toplevel, beadm create the BE, beadm activate -t.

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

## 2. Bring up the dGPU under nouveau (GSP boot)
nouveau binds the dGPU at boot but parks it in PCI D3hot until the first USE (an open alone
does not wake it; a render ioctl does).  The thermal guard (nouveau:0:gsp:managed) is running.
```
ls -lL /dev/dri                                       # expect card1 + renderD129 (nouveau)
kstat -p nouveau:0:gsp:managed 2>/dev/null            # 0 before first use
kstat -p dgputemp:0:ec:gput_C 2>/dev/null             # EC dGPU temp (driver-independent)
egrep -i 'nouveau|gsp|panic|NMI' /var/adm/messages | tail -20
```
PASS: card1 + renderD129 exist; no panic; the EC temp reads a plausible value.

## 3. THE PROOF: NVK renders one frame (timeout-guarded)
Every Vulkan probe is wrapped in `timeout`: an immature NVK/nouveau path can wedge in-kernel
(a prior llama-cli hang left an unkillable O-state process cleared only by reboot).  Run as
an unprivileged user inside the COSMIC session.
```
# a. NVK lists the dGPU (this wakes the GPU; GSP boots ~2 s):
timeout 60 nvrun vulkaninfo 2>&1 | egrep -i 'deviceName|driverName|apiVersion' | head
# b. kstat confirms RM is now managing the GPU:
kstat -p nouveau:0:gsp:managed 2>/dev/null            # 1 while NVK holds the GPU
# c. one rendered frame to the panel (Ctrl-C after a few frames):
timeout 30 nvrun vkcube --wsi wayland 2>&1 | tail
```
PASS: vulkaninfo names the device (deviceName = the GA103, driverName = NVK); vkcube draws a
spinning cube in a COSMIC window.  nvrun sets VK_DRIVER_FILES to mesa's NVK ICD,
MESA_VK_WSI_DEBUG=sw (the wl_shm path), MESA_LOADER_DRIVER_OVERRIDE=zink.  This matches the
A10G (GA102): nvrun vkcube drew at measured fps, GSP boot ~2 s (docs/gpu-offload-g2.md).

STOP-AND-REPORT if vulkaninfo times out, wedges, or lists no NVK device, or vkcube SIGSEGVs
in wsi_GetSwapchainImagesKHR (that was the symptom WITHOUT MESA_VK_WSI_DEBUG=sw; nvrun sets it,
so a SIGSEGV here is a real blocker, not that).  Collect /var/adm/messages.  Do NOT proceed.

## 4. The system monitor sees the dGPU
Two monitors, two answers:
- `bottom` (CLI): reads GPU MEMORY from the illumos sysinfo 0.40.3 backend, which reads the
  PROPRIETARY nvidia driver's kstat nvidia:N:mem.  Under nouveau that kstat is ABSENT, so
  bottom shows no GPU memory row here.  dGPU TEMP is separate: dgputemp:0:ec:gput_C (the EC
  sensor) works under either driver.  To see the dGPU's MEMORY in bottom, boot the nvidia BE
  (attachAtBoot / BE 74), where nvidia:N:mem is live and fresh.
- `cosmic-monitor` (System76 GUI): has NO GPU source on solnix at all -- its sysinfo is the
  0.39.2 fork with no GPU module, and NVML is dropped (no illumos NVML build).  So it shows
  no GPU under either driver.  That is the "doesn't see a supported GPU" the maintainer saw;
  it is NOT a driver-binding problem, it is a missing sysinfo-GPU backend in cosmic-monitor.
```
# Under THIS (nouveau) BE: bottom's Temperatures widget shows the dGPU temp (EC dGPU) but no
# memory row for the dGPU.
timeout 20 btm 2>&1 | head        # or run bottom interactively; read the Temperatures widget
kstat -p dgputemp:0:ec:gput_C             # the temp source bottom reads (sysinfo Components)
# To see dGPU MEMORY in bottom, that is the nvidia-driver BE, not this one.
```
PASS (this BE): bottom reads the dGPU temp; cosmic-monitor shows no GPU (known gap, item 5).

## 5. Power management and revert
```
# nvrun exits -> the GPU drops to D3hot ~5-6 s after the last close:
kstat -p nouveau:0:gsp:managed 2>/dev/null    # falls to 0 ~5-6 s after the app exits
egrep -i 'nouveau|panic|WARN' /var/adm/messages | tail -10
```
Then REVERT: a plain reboot lands back in BE 74 (the boot-once BE was activate -t), restoring
the proprietary nvidia driver and the CUDA zone.  Confirm with `beadm list` after.

## ABORT conditions
Any panic, a hang over 30 s, any nouveau/i915 WARN, GSP boot failure, or immu/dmar active.
On abort collect /var/adm/messages and any vmdump; reboot reverts to BE 74; do not retry blind.

## What this proves, and what it does NOT
- PROVES: NVK renders on lixi's GA103 through nouveau, presented via the wl_shm WSI path, in a
  COSMIC window.  This is the first NVK-renders-a-frame on this exact silicon (the A10G proved
  GA102).
- Does NOT need, and does NOT exercise, the zero-copy PRIME stack (wip/prime-rb1): that is the
  later optimization for 4K/high-fps, where the per-frame wl_shm memcpy dominates.  Its own
  sheet (prime-rb1/LIXI-GPU-TEST-SHEET.md) comes after this frame draws.
- The dGPU-memory widget in a monitor stays an nvidia-driver-BE feature until a nouveau:0:mem
  kstat plus a sysinfo fallback exist (item 5, open; out of this sheet's scope).
