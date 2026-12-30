# gpuprime1: NVK root-cause, the nvidia-vs-nouveau binding reality, and the NVK-desktop boot-once BE

Lane gpuprime1, 2026-12-10.  Supervised docs+EC2-build lane.  lixi was OFF-LIMITS for this
lane (stuck at the greeter, default BE 74 binds nvidia for CUDA); nothing here touched lixi.
All grounded in the solnix tree (wip/gpuprime1 off wip/prime-rb1 fa1094ee) and the EC2 build.

## 1. Why NVK "does not respond" on lixi: root cause

The brief's symptom was "nvidia-probe works (RM is up) but vulkaninfo via NVK times out on
lixi."  The cause is not a Vulkan driver bug.  It is that lixi's running config has the
proprietary nvidia kernel driver bound to the dGPU, and NVK cannot use it.  Two independent
facts stack up:

### 1a. NVK needs the nouveau kernel DRM node; lixi's default BE binds nvidia instead.
NVK (Mesa's Vulkan driver for NVIDIA, `mesa-nvk`, ICD nouveau_icd.x86_64.json) talks to the
NOUVEAU kernel driver through a DRM render node (renderD129 on lixi, drm-card-base=1).  On
lixi's default BE 74 the dGPU PCI node (pciex10de,2420) is bound to the proprietary `nvidia`
open module (nvidia + nvidia_modeset + nvidia_uvm 615.71.09), which exposes /dev/nvidia0,
/dev/nvidiactl and /dev/nvidia-uvm (the RM + CUDA path), NOT a nouveau DRM render node.
nvidia-probe talks to RM over /dev/nvidia0, so it gets a clean response; NVK looks for a
nouveau renderD12x node that nvidia never creates, finds nothing to drive, and the probe
stalls.  A DRM node can be bound by exactly one driver at a time, and lixi's BE bound nvidia.

This is not something to "fix" on lixi's running config.  It is the config working as
designed: see section 2.

### 1b. Even on a nouveau BE, a bare vulkaninfo picks the Intel ICD, not NVK.
A COSMIC session exports `VK_DRIVER_FILES` pointing at the Intel ANV ICD
(modules/config/desktop-cosmic-config.nix), so inside the session a plain `vulkaninfo` or
`vkcube` runs on anv (the iGPU), never on the dGPU.  NVK is reached only through the `nvrun`
wrapper (pkgs/illumos/mesa/nvrun.sh), which sets `VK_DRIVER_FILES=<NVK ICD>`,
`MESA_VK_WSI_DEBUG=sw`, `MESA_LOADER_DRIVER_OVERRIDE=zink`, and unsets VK_ADD_DRIVER_FILES /
VK_ICD_FILENAMES.  So on the correct (nouveau) BE, the command is `nvrun vulkaninfo`, not
`vulkaninfo`.  A bare vulkaninfo "not responding on NVK" is expected: nothing pointed it at NVK.

### 1c. The prime3 HOLD (Mesa WSI/NVK SVR3 major()/minor()) is already fixed.
prime3 flagged that Mesa's WSI and NVK read DRM dev_t with SVR3 major()/minor() on illumos
(wrong on a 32-bit dev_t), which would make two DRM nodes at the same instance look like one
GPU.  That fix landed in main as e2441340 ("mesa: read DRM device numbers with illumos' own
major/minor"), and wip/prime-rb1 confirmed it is in the base this stack rebases onto.  So it
is not a blocker for the NVK-desktop BE.  (It never bit lixi anyway: i915 at instance 0,
nouveau at instance 1 are distinct even under the buggy macro.)

### Conclusion for item 2
NVK's non-response on lixi is the nvidia-vs-nouveau binding, not a Vulkan fault.  To get NVK
on the dGPU, lixi must run a BE that binds nouveau (not nvidia) to the dGPU, and NVK apps
must run under `nvrun`.  That BE is a separate boot-once BE (section 3), never the default,
and cannot coexist with the CUDA BE (section 2).

## 2. The nvidia-vs-nouveau binding reality (the architecture decision)

### The hardware/config fact: one DRM driver per card, per boot.
The RTX 3080 Ti is one PCI device.  A DRM/GPU kernel driver binds that PCI node exclusively.
nouveau (NVK's kernel driver) and the proprietary nvidia open module are two different
drivers for it, with different GSP firmware handling and different GPU state.  They cannot
both be bound in one boot.  solnix enforces this in the config, not by convention:

modules/config/graphics-gpu.nix, config.assertions:
- `assertion = !(cfg.nvidia.driver == "nouveau" && cfg.nvidia.attachAtBoot)` — message:
  "...bind two drivers to one GPU: a BE binds exactly one."
- `nvidia.driver = "nouveau"` also forbids `rtd3`, `modeset`, `drm`, and `onMedia` (all of
  which belong to the proprietary nvidia driver), and `nvidia.uvm` needs `attachAtBoot`
  (the nvidia path), so a nouveau BE cannot lay nvidia_uvm.

So the choice is a single top-level config knob, `hardware.graphics.nvidia.driver`:
- `"none"` (default) + `nvidia.attachAtBoot = true` -> the proprietary nvidia stack: RM,
  /dev/nvidia0, and (with `nvidia.uvm`) /dev/nvidia-uvm.  This is the CUDA path.  CUDA runs
  in an lx zone on top of these host modules (docs/nvidia-compute-zone.md, 12/12 on an A10G).
- `"nouveau"` -> Linux nouveau bound to the dGPU, the kernel driver NVK needs.  This is the
  NVK-desktop / open-Vulkan path.  No CUDA (no RM, no nvidia_uvm).

### Can one card do both CUDA and NVK-desktop at once?  No.
Not in one boot, by hardware (one DRM binding) and by config (the asserts above).  CUDA's
kernel module is NVIDIA-proprietary and Linux-only; on illumos the CUDA path is the
`nvidia-oss` open modules + NVIDIA's Linux userspace (libcuda, nvidia-smi) in an lx zone
(docs/nvidia-compute-zone.md, docs/design-gpu-compute-parity.md: "full CUDA parity is likely
never ... proprietary, Linux-only kernel module; the open NVK/Nouveau path is the realistic
route").  NVK needs nouveau.  nvidia_uvm (CUDA managed memory) attaches only on the nvidia
driver.  The two driver stacks are mutually exclusive on one card.

### The maintainer's options (the real decision)
1. **Choose per use, by booting a different BE.**  Keep the default BE on nvidia for CUDA
   (today's BE 74).  When you want NVK on the desktop, boot-once into the nouveau BE
   (section 3).  A reboot switches between CUDA and NVK-desktop.  This is the cleanest fit
   for solnix's BE model and needs no new mechanism: `beadm activate -t <nvk-BE>; reboot`
   for NVK, a plain reboot to fall back to the CUDA default.  RECOMMENDED.
2. **dGPU compute-only, iGPU for display, no NVK-desktop.**  Keep nvidia bound for CUDA; the
   iGPU (i915/ANV) does all display and desktop Vulkan.  The dGPU never renders the desktop.
   This is what lixi does today and is the safe daily-driver state.  COSMIC already renders
   on the Iris Xe; the 16 GB dGPU is a compute device reached through the lx CUDA zone.
3. **dGPU-as-desktop-renderer via NVK PRIME (nouveau BE).**  The dGPU renders COSMIC apps,
   the iGPU scans out, through the M4 dmabuf PRIME stack (this lane's built modules).  This
   gives up CUDA for that boot.  It is unproven on hardware and ships only as the boot-once
   BE in section 3.

There is no "switch the running system from CUDA to NVK without a reboot" option: the DRM
binding is set at attach time, and solnix binds the dGPU driver from the BE's kernel tree
(driver_aliases) during boot.  Changing it means a different BE and a reboot.

## 3. How a user switches lixi to an NVK-desktop BE (documented, NOT applied)

This is a SEPARATE boot-once BE.  It is NOT applied here and must NOT become lixi's default.
Build it, `beadm activate -t`, reboot; a bad boot auto-reverts to the default BE on the next
reboot.  The mechanism is solnix's existing boot-once BE flow
(docs/x1e-gpu-runtime-bind.md sections B-D); this lane adds the PRIME dmabuf modules to it.

### 3a. The config for the NVK-desktop BE (in nix-config, lixi-cosmic)
```nix
hardware.graphics.i915.attachAtBoot = true;      # iGPU scans out (card0), already lixi's state
hardware.graphics.nvidia = {
  driver = "nouveau";                            # bind nouveau, NOT nvidia -> the asserts forbid the rest
  acceptFirmwareLicense = true;                  # GA103 nouveau needs NVIDIA's GSP-RM firmware
  maxTempC = 80;                                 # the EC thermal guard, same as the nvidia path
};
# PRIME render-offload modules (this lane's M4 stack = wip/gpuprime1 / wip/prime-rb1):
#   nouveau-driver (exports dma-buf + implicit sync), i915-driver (imports a foreign dma-buf),
#   dmabuf-module (the shared slot table), nvidia-drm-driver, dmabuf-xtest (the test exporter).
# These ride the BE via the solnix revision that carries wip/prime-rb1 (or its landed form).
```
NOTE: `driver = "nouveau"` + `attachAtBoot = true` together FAIL the assert (two drivers to
one GPU).  Use `driver = "nouveau"` alone; do not set `attachAtBoot`, `uvm`, `drm`, `modeset`
or `rtd3` in the same BE.

### 3b. Build and activate (supervised, maintainer at the machine)
```
# On lixi (or built on a builder and the BE shipped), as root:
solnix-rebuild boot --flake <nix-config NVK-BE>#lixi-cosmic   # builds BE N, next-boot default R
beadm list                                                     # confirm BE N exists
beadm activate -t solnix-<N>                                   # ONE boot only: N = T, old default stays R
beadm list                                                     # N shows T (temporary), N-1 shows R (default)
reboot
```
If the boot wedges before userland (a bad modeset can freeze the desktop), power-cycle: the
`-t` activation is spent, so the machine boots the previous default BE.  This is the safety
net the maintainer asked for.  To make the NVK BE permanent later (only after it proves out),
`beadm activate solnix-<N>` without `-t`; to discard it, `beadm destroy solnix-<N>`.

### 3c. The supervised bring-up + test, once booted into the NVK BE
Do NOT run these on lixi's current (CUDA) BE; they need the nouveau BE.  The full sheet is
prime-rb1/LIXI-GPU-TEST-SHEET.md; the key steps, each guarded (dGPU Vulkan probes can wedge
in-kernel, so bound every one with `timeout`):
1. Confirm the BE: `beadm list` shows the NVK BE running; `modinfo | egrep -i
   'i915|nouveau|dmabuf'` lists nouveau and the dmabuf module, and NOT nvidia.
2. VT-d/IOMMU MUST be off (`prtconf -v | grep -i dmar`): the dma-buf hand-off carries
   ptob(pfn) as the DMA address, correct only while VT-d is not remapping.
3. `ls -lL /dev/dri` -> card0/renderD128 (i915, display), card1/renderD129 (nouveau, render).
4. `timeout 30 nvrun vulkaninfo 2>&1 | egrep -i 'deviceName|driverName'` -> names the NVK
   GA103 device (this is the item-2 fix: `nvrun`, on the nouveau BE).
5. `timeout 60 nvrun vkcube` inside the COSMIC session -> frames on the i915 panel, dGPU
   renders.  With MESA_VK_WSI_DEBUG=sw (nvrun's default) it is the wl_shm copy path (G2,
   docs/gpu-offload-g2.md); dropping that env takes the zero-copy dma-buf PRIME path this
   lane's modules provide (unproven on hardware, measure the frame cost).
6. The dma-buf regression on the live nodes: `timeout 60 prime_xtest /dev/dri/renderD129
   20000` and `timeout 120 dmabuf_sync /dev/dri/renderD129 20000`.  These exercise the code
   under drm-card-base=1, the case the rebase fixes.

## 4. The 5 GPU-stack outs (built on EC2) — see DONE.md for hashes + verification.
