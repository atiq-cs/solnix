#!/bin/sh
# nvrun COMMAND [ARG ...]: run COMMAND with NVK (nouveau, the NVIDIA dGPU) as its only Vulkan driver, presenting
# through Mesa's Vulkan WSI software path (MESA_VK_WSI_DEBUG=sw).  Each frame is copied into a wl_shm buffer, which
# COSMIC shows like any shared-memory client, so no dma-buf has to cross from nouveau to i915.  A GL app gets zink
# on NVK: MESA_LOADER_DRIVER_OVERRIDE=zink, which EGL keeps on its wl_shm platform when the compositor offers
# no dma-buf (mesa-26.3.1-egl-zink-swrast.patch).
# docs/gpu-offload-g2.md says what it costs.
if [ $# -eq 0 ]; then
	echo "usage: nvrun command [arg ...]" >&2
	exit 2
fi
VK_DRIVER_FILES=@icd@
MESA_VK_WSI_DEBUG=sw
MESA_LOADER_DRIVER_OVERRIDE=zink
# libdrm with the device-number fix (pkgs/illumos/libdrm-devfix.nix), searched before every RUNPATH: the shared
# libdrm reads a DRM node's instance as 0, so NVK would find no GPU at card1.  Remove it with that package.
LD_LIBRARY_PATH_64=@drmfix@${LD_LIBRARY_PATH_64:+:$LD_LIBRARY_PATH_64}
export VK_DRIVER_FILES MESA_VK_WSI_DEBUG MESA_LOADER_DRIVER_OVERRIDE LD_LIBRARY_PATH_64
# Note that the loader adds VK_ADD_DRIVER_FILES to the list, and older loaders read VK_ICD_FILENAMES.
unset VK_ADD_DRIVER_FILES VK_ICD_FILENAMES
exec "$@"
