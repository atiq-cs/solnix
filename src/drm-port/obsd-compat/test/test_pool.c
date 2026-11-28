/*
 * test_pool.c -- obsd_kern.c's pool_init() names its kmem cache after the
 * module it is linked into, so i915, nvidia_drm and nouveau, which each
 * link a copy of this layer and create the same pools ("idrpl", "xapl",
 * "gpubb"), get distinct cache names and so distinct kstats.  The real
 * pool_init() is cut out of obsd_kern.c by the Makefile (pool_init.inc)
 * and built here against stand-ins for mod_containing_pc() and
 * kmem_cache_create() that record what it asks for.  Exit 0 = all PASS.
 * Negative control: -DPOOL_SABOTAGE builds the body from before the fix
 * (the bare wchan as the cache name), which must FAIL.
 */
#include <stdio.h>
#include <string.h>
#include <stddef.h>
#include <sys/types.h>

typedef unsigned int u_int;
typedef struct kmem_cache kmem_cache_t;
struct pool {
	kmem_cache_t	*pr_cache;
	size_t		pr_size;
	const char	*pr_wchan;
};

static const char *fake_module;		/* what mod_containing_pc() reports */
static char created[4][64];		/* the names kmem_cache_create() got */
static int ncreated;

__attribute__((unused))		/* the sabotage body never asks */
static char *
mod_containing_pc(caddr_t pc)
{
	(void) pc;
	return ((char *)fake_module);
}

static kmem_cache_t *
kmem_cache_create(char *name, size_t size, size_t align, void *c, void *d,
    void *r, void *priv, void *vmp, int flags)
{
	(void) size; (void) align; (void) c; (void) d; (void) r; (void) priv;
	(void) vmp; (void) flags;
	(void) snprintf(created[ncreated++], sizeof (created[0]), "%s", name);
	return ((kmem_cache_t *)created);
}

#ifdef POOL_SABOTAGE
static void
pool_init(struct pool *pp, size_t size, u_int align, int ipl, int flags,
    const char *wchan, void *palloc)
{
	(void) ipl; (void) flags; (void) palloc;
	pp->pr_size = size;
	pp->pr_wchan = wchan;
	pp->pr_cache = kmem_cache_create((char *)wchan, size,
	    align ? align : 8, NULL, NULL, NULL, NULL, NULL, 0);
}
#else
static
#include "pool_init.inc"
#endif

static int fails;

static void
check(int ok, const char *what)
{
	printf("%s  %s\n", ok ? "PASS" : "FAIL", what);
	if (!ok)
		fails++;
}

int
main(void)
{
	struct pool a, b, c;

	fake_module = "i915";
	pool_init(&a, 64, 0, 0, 0, "idrpl", NULL);
	fake_module = "nvidia_drm";
	pool_init(&b, 64, 0, 0, 0, "idrpl", NULL);
	check(strcmp(created[0], created[1]) != 0,
	    "two modules' \"idrpl\" pools get different cache names");
	check(strcmp(created[0], "i915_idrpl") == 0,
	    "the cache is named <module>_<wchan> (i915_idrpl)");
	check(a.pr_wchan != NULL && strcmp(a.pr_wchan, "idrpl") == 0,
	    "pr_wchan keeps the OpenBSD name");
	fake_module = "a_module_name_of_thirty_chars_";
	pool_init(&c, 64, 0, 0, 0, "drm_sched_fence", NULL);
	check(strlen(created[2]) == 31, "a long name is cut at 31 chars");
	return (fails == 0 ? 0 : 1);
}
