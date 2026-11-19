/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * nvidia_drm_dmabuf.h -- dma-buf fds of card1/renderD129 (PRIME), kernel-free
 * so test/test_dmabuf.c runs the same code in userland. The includer provides
 * uint32_t and i915_drmioc.h (and, for NVD_DMABUF_GLUE, obsd_kern.h).
 *
 * obsd-compat's obsd_file.c (nvidia-drm links its own copy) makes each
 * exported dma-buf an illumos fd over a spec vnode of this driver's node at
 * minor slot<<16 | inst<<8 | I915_IL_DMABUF, as for i915. Those minors have
 * no /devices node: only fdinsert's VOP_OPEN opens one, and specfs calls
 * close(9E) once, at the last close of that dev_t. That close is the only
 * thing that drops the fds' references (obsd_file_lastclose), and the last
 * reference releases the GEM object, which holds the NVKMS device
 * (patches/0002). So a dma-buf minor must never reach the DRM file paths of
 * the cdev: their close would leave the object (and the dGPU) held forever,
 * and would free a clone id that was never allocated.
 *
 * nvd_minor_is_dmabuf() is the cdev's first test for every minor. The glue
 * half (NVD_DMABUF_GLUE, needs the OpenBSD struct file and struct dma_buf) is
 * i915_drmglue.c's dma-buf trio: open succeeds only for a live slot, close
 * drains the slot, size serves lseek(SEEK_END) through prop_op "Size",
 * which is how mesa's kms_swrast learns an imported buffer's size.
 *
 * Negative controls for the gate (each must make test_dmabuf FAIL):
 *   NVD_DMABUF_SABOTAGE=1  the close of a dma-buf minor never drains the slot
 *                          (the leak: object and dGPU held after every close)
 *   NVD_DMABUF_SABOTAGE=2  open drops the fd's reference (the early free:
 *                          the dma-buf is released while its fd is open, and
 *                          a later export reusing the slot hands that fd
 *                          another buffer's pages)
 *   NVD_DMABUF_SABOTAGE=3  dma-buf minors take the DRM path (BE 60's shell)
 */
#ifndef _NVIDIA_DRM_DMABUF_H
#define	_NVIDIA_DRM_DMABUF_H

#ifndef NVD_DMABUF_SABOTAGE
#define	NVD_DMABUF_SABOTAGE	0
#endif

/* A dma-buf minor: the cdev serves it before any DRM file path. */
static inline int
nvd_minor_is_dmabuf(uint32_t m)
{
	return (I915_IL_KIND(m) == I915_IL_DMABUF && NVD_DMABUF_SABOTAGE != 3);
}

#ifdef NVD_DMABUF_GLUE
/* open(9E) from fdinsert's VOP_OPEN: only a live slot opens. */
static inline int
nvd_dmabuf_open(uint32_t slot)
{
	struct file *fp = obsd_file_get(slot);

	if (fp == NULL)
		return (ENXIO);
	FRELE(fp, curproc);
#if NVD_DMABUF_SABOTAGE == 2
	FRELE(fp, curproc);	/* the fd's own reference, while the fd lives */
#endif
	return (0);
}

/* close(9E) of the slot: every fd of it is gone, drop their references. */
static inline void
nvd_dmabuf_close(uint32_t slot)
{
#if NVD_DMABUF_SABOTAGE == 1
	(void) slot;
#else
	obsd_file_lastclose(slot);
#endif
}

/* The exported object's size for prop_op "Size", or -1 (not a dma-buf). */
static inline int64_t
nvd_dmabuf_size(uint32_t slot)
{
	struct file *fp = obsd_file_get(slot);
	int64_t sz = -1;

	if (fp == NULL)
		return (-1);
	if (fp->f_type == DTYPE_DMABUF && fp->f_data != NULL)
		sz = (int64_t)((struct dma_buf *)fp->f_data)->size;
	FRELE(fp, curproc);
	return (sz);
}
#endif /* NVD_DMABUF_GLUE */

#endif /* _NVIDIA_DRM_DMABUF_H */
