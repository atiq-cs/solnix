/* SPDX-License-Identifier: MIT */
/*
 * nv_busdma.h -- bus_dmamem_alloc_range, the bus_dma(9) call through which
 * OpenBSD's TTM page pool says where its pages may lie.
 *
 * ttm_pool_alloc_page (ttm/ttm_pool.c) hands the pool's address range to
 * the allocator (no_constraint, or dma_constraint for a pool that needs
 * DMA32 pages) only under #ifdef bus_dmamem_alloc_range.  Without the
 * macro it falls back to bus_dmamem_alloc with flags that never carry
 * BUS_DMA_64BIT, and every GTT page then comes from below 4 GB: on the A10G
 * GTT stopped near 1 GiB with 8 GB free.  On OpenBSD amd64 the name is a
 * macro over the tag's method table; here it names port/nv_busdma.c's
 * function, so the macro expands to itself.
 *
 * gate.mk force-includes this file into nouveau's drm core objects, after
 * obsd-compat's prelude (which defines the bus_dma types).  i915 and
 * nvidia-drm build their drm core without it.
 */
#ifndef _NV_BUSDMA_H
#define	_NV_BUSDMA_H

#define	bus_dmamem_alloc_range	bus_dmamem_alloc_range
extern int bus_dmamem_alloc_range(bus_dma_tag_t, bus_size_t, bus_size_t,
    bus_size_t, bus_dma_segment_t *, int, int *, int, paddr_t, paddr_t);

#endif /* _NV_BUSDMA_H */
