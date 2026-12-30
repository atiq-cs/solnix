/*
 * mbuf_k.c: the allocator under the shared BSD mbuf code (../netbt/mbuf.c and
 * mbuf_ops.c, compiled unchanged) in the kernel flavour (solnix, new code).
 * Those files call calloc(1, sizeof (struct mbuf)) and free(); kshim_k's
 * shadow <stdlib.h> maps both here. Every block is one struct mbuf (MLEN 64),
 * so a kmem cache serves them, and KM_NOSLEEP because netbt allocates mbufs
 * from USBA callbacks and under bt_lock.
 */
#include <sys/types.h>
#include <sys/systm.h>
#include <sys/kmem.h>
#include <sys/cmn_err.h>
#include "mbuf.h"

static kmem_cache_t *mbuf_k_cache;

void *
mbuf_k_calloc(size_t n, size_t sz)
{
	void *p;

	if (n != 1 || sz != sizeof (struct mbuf))
		return (NULL);	/* mbuf.c only ever asks for one mbuf */
	if ((p = kmem_cache_alloc(mbuf_k_cache, KM_NOSLEEP)) != NULL)
		bzero(p, sz);
	return (p);
}

void
mbuf_k_free(void *p)
{
	if (p != NULL)
		kmem_cache_free(mbuf_k_cache, p);
}

void
mbuf_k_abort(void)
{
	panic("netbt: mbuf invariant broken (see the message above)");
}

int
mbuf_k_init(void)
{
	mbuf_k_cache = kmem_cache_create("netbt_mbuf", sizeof (struct mbuf), 16,
	    NULL, NULL, NULL, NULL, NULL, 0);
	return (mbuf_k_cache == NULL ? ENOMEM : 0);
}

void
mbuf_k_fini(void)
{
	kmem_cache_destroy(mbuf_k_cache);
}
