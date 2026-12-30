/* SPDX-License-Identifier: MIT */
/*
 * <linux/scatterlist.h> for nouveau: sg_init_one(), sg_virt(), and the DMA
 * page iterator.  OpenBSD's struct scatterlist keeps one DMA address per
 * entry for a physically contiguous range, so its page iterator already
 * yields DMA page addresses: Linux's DMA iterator is the same walk over the
 * mapped entries (nents).
 */
#ifndef _NVK2_LINUX_SCATTERLIST_H
#define _NVK2_LINUX_SCATTERLIST_H
#include_next <linux/scatterlist.h>
#include <linux/mm.h>

static inline void
sg_init_one(struct scatterlist *sg, const void *buf, unsigned int len)
{
	memset(sg, 0, sizeof (*sg));
	sg_set_page(sg, virt_to_page(buf), len, (vaddr_t)buf & PAGE_MASK);
	sg_mark_end(sg);
}

#define sg_virt(sg)	((void *)(pmap_map_direct(sg_page(sg)) + (sg)->offset))

#define sg_dma_page_iter	sg_page_iter
#define for_each_sgtable_dma_page(st, iter, pgoffset) \
	for_each_sg_page((st)->sgl, iter, (st)->nents, pgoffset)
#endif
