/* SPDX-License-Identifier: MIT */
/*
 * <linux/dma-mapping.h> for nouveau.  x86 DMA is cache-coherent, and the
 * OpenBSD layer maps pages 1:1 without bounce buffers, so a sync has no cache
 * work to do (Linux's dma-direct does none on x86 either); the barrier
 * orders the CPU's stores before the device is told to read, and the device's
 * writes before the CPU reads.  dma_alloc_noncoherent() is coherent memory
 * here, which satisfies every caller.
 */
#ifndef _NVK2_LINUX_DMA_MAPPING_H
#define _NVK2_LINUX_DMA_MAPPING_H
#include_next <linux/dma-mapping.h>

/*
 * Coherent DMA memory through the DDI on the GPU's dip (port/nv_illumos.c):
 * OpenBSD's dma_alloc_coherent() goes through bus_dma, which obsd-compat does
 * not implement.  GSP-RM's queues and the falcon images come from here.
 */
extern void *nouveau_dma_alloc_coherent(struct device *, size_t, dma_addr_t *, int);
extern void nouveau_dma_free_coherent(struct device *, size_t, void *, dma_addr_t);
#define dma_alloc_coherent(d, s, h, gfp)	nouveau_dma_alloc_coherent((d), (s), (h), (gfp))
#define dma_free_coherent(d, s, v, h)		nouveau_dma_free_coherent((d), (s), (v), (h))

#define dma_sync_single_for_device(d, a, s, dir)	membar_producer()
#define dma_sync_single_for_cpu(d, a, s, dir)		membar_consumer()
#define dma_alloc_noncoherent(d, s, h, dir, gfp)	dma_alloc_coherent((d), (s), (h), (gfp))
#define dma_free_noncoherent(d, s, v, h, dir)		dma_free_coherent((d), (s), (v), (h))
#endif
