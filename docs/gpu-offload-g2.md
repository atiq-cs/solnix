# G2: an app on the NVIDIA dGPU, shown in COSMIC through the CPU

G2 is the second of the three display steps in gpu1's plan for the dGPU (G1 headless, G2 copy through the CPU, G3 real
PRIME).  An app renders on the NVIDIA GPU with NVK (Mesa's Vulkan driver for nouveau), and Mesa's Vulkan WSI copies
each finished frame into a wl_shm buffer.  COSMIC shows that buffer like any shared-memory client.  No dma-buf crosses
from nouveau to i915, so it needs no change to cosmic-comp, i915 or the drm core.  The price is a copy of every frame
through system memory.

Measured on an A10G (g5.xlarge, nouveau 83e9c2e9 = main's nouveau-driver, mesa-nvk 26.3.1 lfp9n1wb, which is now
part of pkgs.solnix.mesa), 2026-11-28.
Evidence: werk /home/gburd/solnix-bank-nvx1 (= floki /scratch/solnix-bank/nvx1-20261128).

## How to run an app with it

```sh
nvrun vkcube --wsi wayland
```

nvrun (pkgs.solnix.nvrun; add it to environment.systemPackages) sets two variables and execs the command:

| variable | value | why |
|---|---|---|
| VK_DRIVER_FILES | mesa-nvk's nouveau_icd.x86_64.json | NVK is the only Vulkan driver the app sees.  A COSMIC session sets this to the Intel ICD (desktop-cosmic-config.nix), so without nvrun the app runs on anv, or fails. |
| MESA_VK_WSI_DEBUG | sw | the WSI presents through wl_shm (Mesa wsi_common.c:80, wsi_common_wayland.c:3946) |

It also unsets VK_ADD_DRIVER_FILES and VK_ICD_FILENAMES, so no other ICD gets in.  Without MESA_VK_WSI_DEBUG=sw, NVK
needs the compositor's linux-dmabuf, and it doesn't fail cleanly.  On both g5 compositors (neither offers linux-dmabuf)
vkcube died with SIGSEGV in wsi_GetSwapchainImagesKHR.

This needs a BE with nouveau bound to the GPU.  hardware.graphics.nvidia.driver = "nouveau" (graphics-gpu.nix,
c99aba49) now builds such a BE: it lays nouveau and the GA102/GA103 GSP firmware, binds nouveau to the dGPU under the
thermal guard (nvidia-guard.sh judges "managed" by kstat nouveau:0:gsp:managed), excludes the proprietary nvidia
driver, and ships nvrun.  A nouveau toplevel evaluates clean and its closure names nouveau-driver, nouveau-firmware and
nvrun but none of nvidia-oss-modules, nvidia-drm or nvidia-gsp (nvk1, main b93d5d5f).  lixi has not booted one yet; it
is a boot-once BE (beadm activate -t) the maintainer runs supervised, per docs/lixi-nvk-first-frame.md.  The A10G ran on a
hand-made BE (gpu4's `gt.ksh be`).  The app holds the GPU while it runs, and N5 powers it off 5 s after the app exits; the first open after that costs
about 2 s (the GSP boot).

## What it costs

NVK in Mesa 26.3.1 has no VK_EXT_external_memory_host, so the WSI takes its SHM_MEMCPY path.  The GPU blits each frame
into a linear host-visible buffer, and the app's thread then memcpys it into the wl_shm buffer (wsi_common_wayland.c:3381).
That memcpy is the app's CPU cost, 8 MB per frame at 1080p.  Each run is the difference of two runs (N1 and N2 frames),
so start-up cancels.  CPU is user + sys from ptime.

vkcube, 1920x1080, NVK, MESA_VK_WSI_DEBUG=sw, compositor weston 15 with pixman:

| present mode | fps (3 runs) | app CPU per frame | compositor CPU per frame |
|---|---|---|---|
| MAILBOX (uncapped) | 199.6, 205.9, 202.5 | 0.56-0.64 ms | 0.50-0.56 ms |
| FIFO (vsync, 60 Hz output) | 60.0, 59.7, 60.0 | 0.72-0.75 ms | 1.75 ms |
| MAILBOX at 3840x2160 | 52.0 | 2.10 ms | 2.11 ms |
| MAILBOX at 320x240 (control) | 1709 | 0.11 ms | 0.27 ms |

Uncapped, a 1080p frame takes 5 ms but only 0.6 ms of it is CPU.  The rest scales with the frame size (the 320x240
control takes 0.6 ms a frame) and is spent waiting: on the GPU's blit, its fence, and the compositor's buffer release.
I did not break that down further.

The same app in a COSMIC session: a nested cosmic-comp 1.11 (the shipped binary, run with LD_LIBRARY_PATH=mesa-nvk and
GALLIUM_DRIVER=zink so it composites with Zink on NVK, a stand-in for lixi's iris), vkcube in a COSMIC window (852x496, the size COSMIC gave it), MAILBOX 152-156 fps, FIFO 50 fps.  Per frame, vkcube used 0.2-0.3 ms
of CPU and cosmic-comp 2.5-3.3 ms.  The screenshot (grim, the COSMIC output) is the bank's e2e-pos.png: `nvrun vkcube`
in a COSMIC window.  A cosmic-comp on the shipped Mesa 24.0.9 software GL (softpipe; the g5 has no iGPU) managed 2 fps
and used a whole core idle.  That's the g5's renderer, not G2: on lixi cosmic-comp composites on iris.

What G2 is good for, then: a 1080p window at 60 Hz costs about 0.7 ms of CPU per frame in the app plus the compositor's
upload of an 8 MB buffer, and tops out near 200 fps.  That covers tools, viewers, light 3D and older games at 1080p.  It
doesn't cover 4K: 52 fps uncapped at 2.1 ms of app CPU per frame, and 1.7 GB/s of readback.  That needs G3's PRIME.
Not measured: the i915 side on lixi (cosmic-comp's shm upload on iris) and the copy over the laptop's own PCIe link.

## OpenGL apps (Zink)

gpu1's PLAN guessed that Zink's GL windows take the same path through kopper.  They can, but no setting of
environment variables alone gets there on a compositor without linux-dmabuf.  Measured with a small GLES2 EGL Wayland
client on weston-pixman and on the nested COSMIC:

| environment | result |
|---|---|
| none, or MESA_LOADER_DRIVER_OVERRIDE=zink | eglInitialize fails: EGL's Wayland drm path needs linux-dmabuf or wl_drm, and mesa-nvk has no swrast to fall back to |
| GALLIUM_DRIVER=zink | GL runs on NVK ("zink Vulkan 1.4(NVIDIA A10G (NVK GA102))") but the window is black.  EGL takes its wl_shm platform with plain drisw, and drisw_swap_buffers hands the frame to zink_flush_frontbuffer, which returns at once (the back buffer is not a kopper swapchain), so nothing is copied into the wl_shm buffer (dtrace counts and a pixel census, against a softpipe control on the same compositor).  Its fps numbers are meaningless. |
| LIBGL_ALWAYS_SOFTWARE=1 MESA_LOADER_DRIVER_OVERRIDE=zink MESA_VK_WSI_DEBUG=sw | EGL takes the wl_shm platform with Zink, that is kopper, the right path, but Zink then reads LIBGL_ALWAYS_SOFTWARE too and demands a CPU Vulkan device: "ZINK: CPU device requested but none found" |

With a test shim that hides LIBGL_ALWAYS_SOFTWARE from libgallium alone, the third row works: correct pixels in COSMIC,
1080p MAILBOX 192 fps, FIFO 60 fps, 0.6-0.9 ms of app CPU per frame.  So kopper over the WSI's wl_shm path is G2 for GL
as well.

mesa now selects it without the shim: pkgs/illumos/mesa/mesa-26.3.1-egl-zink-swrast.patch changes EGL's fallback
(src/egl/main/eglapi.c:702) so that when MESA_LOADER_DRIVER_OVERRIDE=zink asked for Zink and the drm path fails, EGL
keeps Zink on the wl_shm platform instead of clearing it.  LIBGL_ALWAYS_SOFTWARE stays unset, so Zink picks the device
VK_DRIVER_FILES offers, and nvrun sets MESA_LOADER_DRIVER_OVERRIDE=zink.  Measured without a GPU (c7i.16xlarge, mesa
iqr6gn05, 2026-11-29): the same GLES2 client on weston-pixman headless (wl_shm only), Zink on lavapipe
(D3D_ALWAYS_SOFTWARE=1, which lets Zink take a CPU Vulkan device; NVK needs no such setting), and a pixel census of
weston's output:

| mesa, environment | GL_RENDERER | client pixels on screen |
|---|---|---|
| patched, none (control) | llvmpipe | 231939 |
| patched, MESA_LOADER_DRIVER_OVERRIDE=zink MESA_VK_WSI_DEBUG=sw | zink Vulkan 1.4 (llvmpipe) | 231939 |
| unpatched, the same | llvmpipe (EGL dropped Zink) | 231939 |
| patched, GALLIUM_DRIVER=zink MESA_VK_WSI_DEBUG=sw | zink Vulkan 1.4 (llvmpipe) | 0 (the black window above) |

On an A10G (g5.2xlarge, 2026-12-01): main's kernel, nouveau 27wznx9y, mesa fxbcadff and nvrun s4c2fk2y, the same
client and census, run as an unprivileged user.  On weston-pixman, `nvrun eglwl` reports "zink Vulkan 1.4 (NVIDIA
A10G (NVK GA102))" and puts all 231939 client pixels on screen in 10 runs of 10, at about 1100-1180 fps (640x480).
GALLIUM_DRIVER=zink instead of the override gives zink on NVK and a black window (0 pixels, 2 runs of 2), and dropping
the override gives llvmpipe.  Inside a nested cosmic-comp that composites with zink on NVK, the same client draws
its window at 175-179 fps.  The client asks for wl_shm buffers only.  Note that Zink's clear colour comes out one
step darker in red than llvmpipe's (25 against 26), so the census allows plus or minus one.

That nested cosmic-comp offers no linux-dmabuf (its winit backend can't bind one on the host's EGL), so EC2 has not
shown the case lixi has: a compositor on i915's KMS that offers linux-dmabuf, where EGL takes its drm platform.
There Zink still renders on NVK (nvrun's VK_DRIVER_FILES lists only NVK) and kopper presents through the Vulkan WSI,
which MESA_VK_WSI_DEBUG=sw keeps on wl_shm.  Even if a buffer did go the other way, no foreign dma-buf can reach
i915's import: obsd-compat's fd_getfile accepts only i915's own dma-buf minors, and nouveau can't export one yet.
So the `notyet` panic path in i915's import (docs/x1-gpu-runtime-audit.md) stays unreachable.  Run the first Zink GL
app on lixi with the maintainer anyway, after the Vulkan one.  Note that GALLIUM_DRIVER=zink gives black windows;
don't use it.
Xwayland's glxgears path does not exist: mesa and Xwayland are built without GLX.
