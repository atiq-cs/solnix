/* SPDX-License-Identifier: MIT */
/*
 * nv_busdma.c -- the part of OpenBSD's bus_dma(9) that TTM calls, on the
 * obsd-compat page allocator (obsd_vm.c uvm_pglistalloc).
 *
 * nouveau puts its push buffers and every GART buffer in TTM_PL_TT, and
 * OpenBSD's TTM backs those with bus_dma: ttm_sg_tt_init creates one map per
 * ttm_tt, and ttm_pool_alloc_page allocates each 2^order run with
 * bus_dmamem_alloc_range, loads it with bus_dmamap_load_raw and finds its pages
 * with PHYS_TO_VM_PAGE.  obsd-compat stubs those calls (obsd_glue.c), so the
 * first GART buffer failed and channel creation returned -ENOMEM.
 * port/obsd-compat-busdma.patch drops the stubs from nouveau's private copy
 * of obsd-compat; i915 and nvidia-drm keep theirs.
 *
 * Memory comes from uvm_pglistalloc, so every page is one obsd_vm.c knows:
 * PHYS_TO_VM_PAGE, vmap and kmap work on it as on any other TTM page.  A
 * segment's bus address is its physical address, as OpenBSD's dma_map_page
 * already assumes on this port.  NB: that needs untranslated DMA, which the
 * gate's rootnex.conf gives (immu-enable="false"; illumos's immu is Intel
 * VT-d only).
 *
 * Only the calls TTM makes are here.  bus_dmamap_load, bus_dmamem_map,
 * bus_dmamem_unmap and bus_dmamem_mmap stay obsd-compat stubs: nouveau's
 * dma_alloc_coherent is its own (port/nv_illumos.c), and nothing else in
 * this module maps a bus_dma buffer.
 */
#include <linux/types.h>

#include "nv_busdma.h"

/*
 * A map with room for maxsegs segments.  struct bus_dmamap ends in
 * dm_segs[1], so the allocation is that struct plus maxsegs - 1 more
 * segments, and the header remembers the count for bus_dmamap_destroy.
 */
struct nv_dmamap {
	int			nm_maxsegs;
	struct bus_dmamap	nm_map;		/* last: dm_segs runs on */
};

static size_t
nv_dmamap_size(int maxsegs)
{
	return (offsetof(struct nv_dmamap, nm_map.dm_segs) +
	    (size_t)maxsegs * sizeof (bus_dma_segment_t));
}

int
bus_dmamap_create(bus_dma_tag_t t, bus_size_t size, int nsegments,
    bus_size_t maxsegsz, bus_size_t boundary, int flags, bus_dmamap_t *mapp)
{
	struct nv_dmamap *nm;

	(void) t; (void) size; (void) maxsegsz; (void) boundary;
	*mapp = NULL;
	if (nsegments < 1)
		return (EINVAL);
	nm = kmem_zalloc(nv_dmamap_size(nsegments),
	    (flags & BUS_DMA_NOWAIT) ? KM_NOSLEEP : KM_SLEEP);
	if (nm == NULL)
		return (ENOMEM);
	nm->nm_maxsegs = nsegments;
	*mapp = &nm->nm_map;
	return (0);
}

void
bus_dmamap_destroy(bus_dma_tag_t t, bus_dmamap_t map)
{
	struct nv_dmamap *nm;

	(void) t;
	if (map == NULL)
		return;
	nm = (struct nv_dmamap *)((char *)map - offsetof(struct nv_dmamap,
	    nm_map));
	kmem_free(nm, nv_dmamap_size(nm->nm_maxsegs));
}

/*
 * Load segments bus_dmamem_alloc returned.  With no IOMMU the bus view of a
 * segment is the segment itself, so loading copies them into the map.
 */
int
bus_dmamap_load_raw(bus_dma_tag_t t, bus_dmamap_t map, bus_dma_segment_t *segs,
    int nsegs, bus_size_t size, int flags)
{
	struct nv_dmamap *nm;
	int i;

	(void) t; (void) flags;
	nm = (struct nv_dmamap *)((char *)map - offsetof(struct nv_dmamap,
	    nm_map));
	if (nsegs < 1 || nsegs > nm->nm_maxsegs)
		return (EFBIG);
	for (i = 0; i < nsegs; i++)
		map->dm_segs[i] = segs[i];
	map->dm_nsegs = nsegs;
	map->dm_mapsize = size;
	return (0);
}

void
bus_dmamap_unload(bus_dma_tag_t t, bus_dmamap_t map)
{
	(void) t;
	map->dm_nsegs = 0;
	map->dm_mapsize = 0;
}

/*
 * size bytes of pages within [low, high], as at most nsegs physically
 * contiguous segments.  nsegs == 1 asks uvm_pglistalloc for one contiguous
 * run; otherwise the pages may be scattered and adjacent ones are merged
 * into a segment.  TTM's page pool calls this with its own range (see
 * nv_busdma.h): all of memory, or below 4 GB for a DMA32 pool.
 *
 * A contiguous run of more than one page never waits for memory: Linux TTM
 * asks for high orders with __GFP_NORETRY and drops to a lower order when
 * one fails, and a sleeping contig_alloc can wait a long time for a free
 * 2 MB run that a lower order does not need.
 *
 * Any other wait is bounded, and ends at once for a process being killed.
 * GTT pages are locked kernel memory, so when they are what used memory up,
 * a sleeping allocation (KM_SLEEP, or contig_alloc's page_create_io loop)
 * waits for memory that never comes back, and kill -9 cannot end it (the
 * A10G, 2026-11-26).  So every try is KM_NOSLEEP, and between tries the
 * thread sleeps 10 ms (uvm_wait) while pageout and the ARC give memory
 * back, NV_DMAMEM_TRIES times at most.  That is Linux's __GFP_RETRY_MAYFAIL,
 * which TTM's pool asks for: reclaim and retry, fail rather than wait
 * forever, and give up on a fatal signal.  The pool then returns -ENOMEM
 * to the ioctl.  page_needfree() during the sleep tells pageout and the ARC
 * how much is wanted; the ARC frees at least that much when it is set.
 *
 * A try also waits when the pages would take availrmem below
 * nv_dmamem_floor(), even if the pages are there.
 */
#define	NV_DMAMEM_TRIES	1000		/* 10 ms each: about 10 s */

/*
 * The kernel's own thresholds, declared here as obsd_vm.c declares
 * contig_alloc: this file builds against the Linux headers, not vm/page.h.
 */
extern pgcnt_t pages_pp_maximum;
extern pgcnt_t swapfs_minfree;
extern void page_needfree(spgcnt_t);

/*
 * The availrmem that GTT pages leave to the rest of the system.  GTT pages
 * are kmem, so each one takes a page of availrmem, as the ARC's do.  Below
 * pages_pp_maximum, page locking (mlock, page_pp_lock) fails; below
 * swapfs_minfree, an unprivileged process cannot reserve anon memory on a
 * host with no swap device (lixi has none), so fork and malloc fail.  The
 * ARC keeps above each of these; GTT stops above both together.  That is
 * 1.1 GiB on the 16 GB A10G host, and about 1.7 GiB on 32 GB.
 */
static pgcnt_t
nv_dmamem_floor(void)
{
	return (pages_pp_maximum + swapfs_minfree);
}

/* SIGKILL is posted or the process is exiting: stop waiting for memory. */
static int
nv_dmamem_killed(void)
{
	proc_t *p = ttoproc(curthread);

	return ((p->p_flag & (SKILLED | SEXITING | SEXITLWPS)) != 0);
}

int
bus_dmamem_alloc_range(bus_dma_tag_t t, bus_size_t size, bus_size_t alignment,
    bus_size_t boundary, bus_dma_segment_t *segs, int nsegs, int *rsegs,
    int flags, paddr_t low, paddr_t high)
{
	struct pglist plist;
	struct vm_page *pg, *prev = NULL;
	spgcnt_t npages;
	int pla = 0, n = -1, wait, tries;

	(void) t;
	if (size == 0 || nsegs < 1)
		return (EINVAL);
	wait = !(flags & BUS_DMA_NOWAIT) && !(nsegs == 1 && size > PAGE_SIZE);
	pla |= UVM_PLA_NOWAIT;
	if (flags & BUS_DMA_ZERO)
		pla |= UVM_PLA_ZERO;
	npages = btopr(size);
	TAILQ_INIT(&plist);
	for (tries = 0; availrmem < nv_dmamem_floor() + npages ||
	    uvm_pglistalloc(size, low, high, alignment, boundary, &plist,
	    nsegs, pla) != 0; tries++) {
		if (!wait || tries == NV_DMAMEM_TRIES || nv_dmamem_killed())
			return (ENOMEM);
		page_needfree(npages);
		uvm_wait("nvdmamem");
		page_needfree(-npages);
	}

	/* Merge physically adjacent pages into segments. */
	TAILQ_FOREACH(pg, &plist, pageq) {
		if (prev != NULL &&
		    VM_PAGE_TO_PHYS(pg) == VM_PAGE_TO_PHYS(prev) + PAGE_SIZE) {
			segs[n].ds_len += PAGE_SIZE;
		} else if (++n < nsegs) {
			segs[n].ds_addr = VM_PAGE_TO_PHYS(pg);
			segs[n].ds_len = PAGE_SIZE;
			segs[n]._ds_va = 0;
		} else {
			uvm_pglistfree(&plist);
			return (EFBIG);
		}
		prev = pg;
	}
	*rsegs = n + 1;
	return (0);
}

/* Without BUS_DMA_64BIT the pages lie below 4 GB, as on OpenBSD amd64. */
int
bus_dmamem_alloc(bus_dma_tag_t t, bus_size_t size, bus_size_t alignment,
    bus_size_t boundary, bus_dma_segment_t *segs, int nsegs, int *rsegs,
    int flags)
{
	paddr_t high = (flags & BUS_DMA_64BIT) ? (paddr_t)-1 : 0xffffffffUL;

	return (bus_dmamem_alloc_range(t, size, alignment, boundary, segs,
	    nsegs, rsegs, flags, 0, high));
}

/* Free what bus_dmamem_alloc returned: every page of every segment. */
void
bus_dmamem_free(bus_dma_tag_t t, bus_dma_segment_t *segs, int nsegs)
{
	struct pglist plist;
	struct vm_page *pg;
	bus_size_t off;
	int i;

	(void) t;
	TAILQ_INIT(&plist);
	for (i = 0; i < nsegs; i++) {
		for (off = 0; off < segs[i].ds_len; off += PAGE_SIZE) {
			pg = PHYS_TO_VM_PAGE(segs[i].ds_addr + off);
			VERIFY3P(pg, !=, NULL);
			TAILQ_INSERT_TAIL(&plist, pg, pageq);
		}
	}
	uvm_pglistfree(&plist);
}
