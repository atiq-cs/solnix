/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * test_dmabuf_sg.c -- userland test of dmabuf_sg.h, the scatterlist an
 * importer (i915) builds from misc/dmabuf's pinned pfns, and of the
 * buffers it refuses.  The structs are the pinned OpenBSD tree's
 * (include/linux/scatterlist.h); sg_alloc_table is its drm_linux.c body.
 *
 * Checks: contiguous runs merge into one entry; every entry has __page NULL,
 * offset 0, a page-multiple length and DMA address ptob(pfn); the lengths
 * add up to the buffer; the last entry is marked the end and an sg_next walk
 * (i915's __sg_next) visits exactly nents entries; and each refusal:
 * EINVAL for a size that is 0 or not a page multiple,
 * for a hand-off shorter or longer than the buffer, and for no pfns.
 * Each DMABUF_SG_SABOTAGE must make it FAIL:
 *   1  no run merging (one entry per page)
 *   2  the address of the page index, not of the pfn
 *   3  the hand-off length is not checked against the buffer
 * Exit 0 = every expectation held.
 */
#include <errno.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef unsigned long pfn_t;
typedef uint64_t dma_addr_t;
#define	PAGESHIFT	12
#define	PAGE_SIZE	(1ul << PAGESHIFT)
#define	ptob(x)		((uint64_t)(x) << PAGESHIFT)

/* include/linux/scatterlist.h at the pinned OpenBSD revision */
struct vm_page;
struct scatterlist {
	struct vm_page *__page;
	dma_addr_t dma_address;
	unsigned int offset;
	unsigned int length;
	bool end;
};
struct sg_table {
	struct scatterlist *sgl;
	unsigned int nents;
	unsigned int orig_nents;
	void *dmamap;
};
#define	sg_is_last(sg)	((sg)->end)
static struct scatterlist *
sg_next(struct scatterlist *sgl)
{
	return (sg_is_last(sgl) ? NULL : ++sgl);
}
static void
sg_mark_end(struct scatterlist *sgl)
{
	sgl->end = true;
}
static int
sg_alloc_table(struct sg_table *t, unsigned int nents)
{
	t->sgl = calloc(nents, sizeof (struct scatterlist));
	if (t->sgl == NULL)
		return (-ENOMEM);
	t->nents = t->orig_nents = nents;
	sg_mark_end(&t->sgl[nents - 1]);
	return (0);
}

/* dmabuf_il.h's hand-off type, without the rest of the kernel interface */
typedef struct dmabuf_il_pages {
	size_t	dp_npages;
	pfn_t	*dp_pfns;
	void	*dp_cookie;
} dmabuf_il_pages_t;

#ifndef DMABUF_SG_SABOTAGE
#define	DMABUF_SG_SABOTAGE	0
#endif
#if DMABUF_SG_SABOTAGE == 1
#define	DMABUF_SG_RUN(dp, i)	true
#endif
#include "../dmabuf_sg.h"

static int fails;

#define	EXPECT(c, what) do { int ok_ = (c); \
	printf("%s %s\n", ok_ ? "ok  " : "FAIL", what); \
	if (!ok_) fails++; } while (0)

/*
 * Build dp's table and check it against an independent walk of the pfns:
 * returns the number of entries, or -1 after printing why it is wrong.
 */
static int
build_and_check(const dmabuf_il_pages_t *dp, struct sg_table *st)
{
	unsigned int want = dmabuf_sg_nents(dp), seen = 0;
	struct scatterlist *sg;
	size_t page = 0;
	uint64_t total = 0;

	if (sg_alloc_table(st, want) != 0)
		return (-1);
	dmabuf_sg_fill(st, dp);
	for (sg = st->sgl; sg != NULL; sg = sg_next(sg)) {
		size_t n = sg->length / PAGE_SIZE, k;

		if (sg->__page != NULL || sg->offset != 0 || n == 0 ||
		    sg->length % PAGE_SIZE != 0 || page + n > dp->dp_npages) {
			printf("  entry %u: page %p offset %u length %u\n", seen,
			    (void *)sg->__page, sg->offset, sg->length);
			return (-1);
		}
		for (k = 0; k < n; k++) {
			if (dp->dp_pfns[page + k] != dp->dp_pfns[page] + k) {
				printf("  entry %u spans a gap at page %zu\n",
				    seen, page + k);
				return (-1);
			}
		}
		if (sg->dma_address != ptob(dp->dp_pfns[page])) {
			printf("  entry %u: address %#llx, want %#llx\n", seen,
			    (unsigned long long)sg->dma_address,
			    (unsigned long long)ptob(dp->dp_pfns[page]));
			return (-1);
		}
		page += n;
		total += sg->length;
		seen++;
	}
	if (seen != st->nents || seen != want || page != dp->dp_npages ||
	    total != dp->dp_npages * PAGE_SIZE) {
		printf("  %u entries walked, nents %u, want %u; %zu pages\n",
		    seen, st->nents, want, page);
		return (-1);
	}
	return ((int)seen);
}

int
main(void)
{
	pfn_t one[1] = { 0x5000 };
	pfn_t mixed[8] = { 0x100, 0x101, 0x102, 0x200, 0x7, 0x8, 0x300, 0x301 };
	pfn_t big[8100];
	dmabuf_il_pages_t dp;
	struct sg_table st;
	size_t i;
	int n;

	/* The sg build. */
	dp = (dmabuf_il_pages_t){ 1, one, NULL };
	n = build_and_check(&dp, &st);
	EXPECT(n == 1 && st.sgl[0].dma_address == 0x5000000ull &&
	    st.sgl[0].length == PAGE_SIZE, "one page: one entry at ptob(pfn)");
	free(st.sgl);

	dp = (dmabuf_il_pages_t){ 8, mixed, NULL };
	n = build_and_check(&dp, &st);
	EXPECT(n == 4 && st.sgl[0].length == 3 * PAGE_SIZE &&
	    st.sgl[1].length == PAGE_SIZE && st.sgl[2].dma_address == 0x7000ull &&
	    st.sgl[3].length == 2 * PAGE_SIZE,
	    "mixed: runs 3+1+2+2 pages merge into 4 entries");
	free(st.sgl);

	/* A 4K frame of pages, every other one swapped: no merging at all. */
	for (i = 0; i < 8100; i++)
		big[i] = 0x40000 + (i ^ 1);
	dp = (dmabuf_il_pages_t){ 8100, big, NULL };
	n = build_and_check(&dp, &st);
	EXPECT(n == 8100, "4K frame (8100 pages), no two adjacent: 8100 entries");
	free(st.sgl);

	/* The same frame contiguous: one entry. */
	for (i = 0; i < 8100; i++)
		big[i] = 0x40000 + i;
	n = build_and_check(&dp, &st);
	EXPECT(n == 1 && st.sgl[0].length == 8100 * PAGE_SIZE,
	    "4K frame contiguous: 1 entry of 8100 pages");
	free(st.sgl);

	/* The refusals. */
	dp = (dmabuf_il_pages_t){ 8, mixed, NULL };
	EXPECT(dmabuf_sg_check(&dp, 8 * PAGE_SIZE) == 0,
	    "check: a hand-off that covers the buffer is taken");
	EXPECT(dmabuf_sg_check(&dp, 8 * PAGE_SIZE - 512) == EINVAL,
	    "check: a size that is not a page multiple is EINVAL");
	EXPECT(dmabuf_sg_check(&dp, 0) == EINVAL, "check: size 0 is EINVAL");
	EXPECT(dmabuf_sg_check(&dp, 9 * PAGE_SIZE) == EINVAL,
	    "check: a hand-off shorter than the buffer is EINVAL");
	EXPECT(dmabuf_sg_check(&dp, 7 * PAGE_SIZE) == EINVAL,
	    "check: a hand-off longer than the buffer is EINVAL");
	dp = (dmabuf_il_pages_t){ 8, NULL, NULL };
	EXPECT(dmabuf_sg_check(&dp, 8 * PAGE_SIZE) == EINVAL,
	    "check: no pfns is EINVAL");

	printf("test_dmabuf_sg: %s (%d failed)\n", fails ? "FAIL" : "PASS",
	    fails);
	return (fails ? 1 : 0);
}
