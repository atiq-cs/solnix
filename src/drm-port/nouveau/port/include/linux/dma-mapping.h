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

#define dma_sync_single_for_device(d, a, s, dir)	membar_producer()
#define dma_sync_single_for_cpu(d, a, s, dir)		membar_consumer()
#define dma_alloc_noncoherent(d, s, h, dir, gfp)	dma_alloc_coherent((d), (s), (h), (gfp))
#define dma_free_noncoherent(d, s, v, h, dir)		dma_free_coherent((d), (s), (v), (h))
#endif
