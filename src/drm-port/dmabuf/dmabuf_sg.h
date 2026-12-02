/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * dmabuf_sg.h -- how an importer turns misc/dmabuf's page hand-off
 * (dmabuf_il_pages_t: the exporter's pinned pfns) into the scatterlist its
 * GPU binds, and which buffers it must refuse.  Header-only, so the i915
 * import (obsd-i915import.patch) and its userland test
 * (test/test_dmabuf_sg.c) run the same code.
 *
 * The pages are another driver's: OpenBSD's obsd_vm knows nothing about them,
 * so there is no struct vm_page to hand i915 (PHYS_TO_VM_PAGE is NULL for
 * them).  Each entry therefore carries only a DMA address and a length, with
 * __page NULL.  i915 reads only sg_dma_address and sg_dma_len when it binds
 * an object into the GGTT or a PPGTT (__sgt_iter(sgl, true)), and this port
 * maps DMA address = physical address (dma_map_sg is a no-op; VT-d is not
 * used), so ptob(pfn) is the address to write.  Physically contiguous pfns
 * become one entry, as a Linux exporter's sg table would have them.
 *
 * NB: the caller includes the OpenBSD drm headers (struct scatterlist,
 * struct sg_table, sg_alloc_table, sg_mark_end) and dmabuf_il.h first.
 */
#ifndef _DMABUF_SG_H
#define	_DMABUF_SG_H

/*
 * Whether an importer may take a buffer of size bytes whose exporter pinned
 * dp: 0, or the errno the import fails with.  The hand-off must cover the
 * buffer exactly, in whole pages; anything else means the exporter and the
 * dma_buf disagree, and binding it would let the GPU reach pages past the
 * buffer.  (The importer's own size limit, E2BIG, is its business.)
 */
#ifndef DMABUF_SG_SABOTAGE
#define	DMABUF_SG_SABOTAGE	0	/* test/test_dmabuf_sg.c's NEGs */
#endif

static inline int
dmabuf_sg_check(const dmabuf_il_pages_t *dp, uint64_t size)
{
	if (size == 0 || (size & (PAGE_SIZE - 1)) != 0 || dp->dp_pfns == NULL ||
	    (dp->dp_npages != size / PAGE_SIZE && DMABUF_SG_SABOTAGE != 3))
		return (EINVAL);
	return (0);
}

#ifndef DMABUF_SG_RUN
/* Whether page i starts a new entry: the first, or not after page i - 1. */
#define	DMABUF_SG_RUN(dp, i) \
	((i) == 0 || (dp)->dp_pfns[i] != (dp)->dp_pfns[(i) - 1] + 1)
#endif

/* The number of scatterlist entries dp needs: one per contiguous run. */
static inline unsigned int
dmabuf_sg_nents(const dmabuf_il_pages_t *dp)
{
	unsigned int n = 0;
	size_t i;

	for (i = 0; i < dp->dp_npages; i++) {
		if (DMABUF_SG_RUN(dp, i))
			n++;
	}
	return (n);
}

/*
 * Fill st (from sg_alloc_table(st, dmabuf_sg_nents(dp), ...)) with dp's
 * pages: DMA address and length only, the last entry marked as the end.
 */
static inline void
dmabuf_sg_fill(struct sg_table *st, const dmabuf_il_pages_t *dp)
{
	struct scatterlist *sg = st->sgl - 1;
	size_t i;

	for (i = 0; i < dp->dp_npages; i++) {
		if (DMABUF_SG_RUN(dp, i)) {
			sg++;
			sg->__page = NULL;
			sg->offset = 0;
			sg->length = 0;
			sg->dma_address = DMABUF_SG_SABOTAGE == 2 ?
			    (dma_addr_t)ptob(i) : (dma_addr_t)ptob(dp->dp_pfns[i]);
		}
		sg->length += PAGE_SIZE;
	}
	st->nents = (unsigned int)(sg - st->sgl) + 1;
	sg_mark_end(sg);
}

#endif /* _DMABUF_SG_H */
