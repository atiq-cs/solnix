#!/bin/sh
# nvrun COMMAND [ARG ...]: run COMMAND with NVK (nouveau, the NVIDIA dGPU) as its only Vulkan driver, presenting
# through Mesa's Vulkan WSI software path (MESA_VK_WSI_DEBUG=sw).  Each frame is copied into a wl_shm buffer, which
# COSMIC shows like any shared-memory client, so no dma-buf has to cross from nouveau to i915.
# docs/gpu-offload-g2.md says what it costs.
if [ $# -eq 0 ]; then
	echo "usage: nvrun command [arg ...]" >&2
	exit 2
fi
VK_DRIVER_FILES=@icd@
MESA_VK_WSI_DEBUG=sw
export VK_DRIVER_FILES MESA_VK_WSI_DEBUG
# Note that the loader adds VK_ADD_DRIVER_FILES to the list, and older loaders read VK_ICD_FILENAMES.
unset VK_ADD_DRIVER_FILES VK_ICD_FILENAMES
exec "$@"
