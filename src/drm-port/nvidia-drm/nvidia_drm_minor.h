/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * nvidia_drm_minor.h -- the card/renderD minor numbers of nvidia-drm's
 * nodes, with no kernel dependency, so test/test_minor.c runs the same code
 * in userland. The includer provides uint32_t and i915_drmioc.h.
 *
 * Userland names a DRM node from its minor alone: drm-rs's illumos_node_dev
 * (pkgs/illumos/graphics/cosmic-comp-vendor-fixup.sh) and libdrm's
 * drm_minor (patches/libdrm-2.4.120-illumos-device.patch) both read the
 * minor's instance field as the N of /dev/dri/cardN and renderD(128+N), and
 * require that node to carry this dev_t. nvidia-drm names its GPU g
 * "card(base+g)", so the instance field must be base+g too: with g alone,
 * card1 resolves to /dev/dri/card0 (i915's), the match fails, and no
 * userland DRM client (smithay's DrmNode, drmGetDevice, Mesa's loader)
 * sees card1 as a DRM device.
 */
#ifndef _NVIDIA_DRM_MINOR_H
#define	_NVIDIA_DRM_MINOR_H

/*
 * The clone-0 minor of GPU g's node of the given kind (I915_IL_CARD or
 * I915_IL_RENDER), the one ddi_create_minor_node makes and /dev/dri links.
 */
static inline uint32_t
nvd_minor(int base, int g, uint32_t kind)
{
#ifdef NVD_MINOR_SABOTAGE
	/* negative control: the instance field without the name base */
	base = 0;
#endif
	return (I915_IL_MINOR((uint32_t)(base + g), kind, 0));
}

/*
 * The GPU index a minor (any clone) belongs to, or -1 for an instance
 * below the base, which is not one of this module's GPU nodes. The caller
 * checks the upper bound against the number of GPUs it has.
 */
static inline int
nvd_minor_gpu(uint32_t m, int base)
{
	int inst = (int)I915_IL_INST(m);

	return (inst < base ? -1 : inst - base);
}

#endif /* _NVIDIA_DRM_MINOR_H */
