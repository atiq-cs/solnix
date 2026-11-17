/*
 * test_declock_race.c -- atomic_dec_and_lock() from the port's
 * include/linux/spinlock.h, driven the way i915_active drives it (lixi
 * vmdump.5). KERNEL_LOCK is a no-op in this port, so an execbuf thread's
 * acquire runs at the same time as a fence callback's retire.
 *
 * Built by `make test-declock` from the function as the build patches it
 * (DECLOCK_FN, cut from the header by the Makefile). With obsd-declock.patch
 * it must pass. Without it (the negative control) it must FAIL: a retire
 * with no activation behind it puts the object its owner still holds.
 *
 * The model follows i915_active.c, with a vma's callbacks:
 *  acquire:  atomic_add_unless(count, 1, 0), else under ref->mutex:
 *            ref->active() (= i915_vma_tryget: the object's kref, unless 0),
 *            then atomic_fetch_inc(count) under tree_lock;
 *  release:  atomic_add_unless(count, -1, 1), else __active_retire:
 *            atomic_dec_and_lock(count, tree_lock), then ref->retire()
 *            (= i915_vma_put: one object put).
 * The object starts with one reference, its owner's (intel_context's
 * ce->state). Each active() takes one and each retire() drops one, so the
 * count may never reach 0 while the owner holds its reference.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <pthread.h>
#include <signal.h>
#include <unistd.h>

/* what the function uses, as include/linux/atomic.h and the compat have it */
struct mutex { pthread_mutex_t m; };
#define mtx_enter(l)		pthread_mutex_lock(&(l)->m)
#define mtx_leave(l)		pthread_mutex_unlock(&(l)->m)
#define atomic_read(p)		(*(volatile int *)(p))
#define atomic_dec(p)		__sync_fetch_and_sub(p, 1)
#define atomic_sub_return(n, p)	__sync_sub_and_fetch(p, n)
#define atomic_dec_return(v)	atomic_sub_return(1, (v))
#define atomic_fetch_inc(p)	__sync_fetch_and_add(p, 1)
static inline int
atomic_add_unless(volatile int *v, int n, int u)
{
	int o;

	do {
		o = *v;
		if (o == u)
			return 0;
	} while (__sync_val_compare_and_swap(v, o, o + n) != o);
	return 1;
}

#include DECLOCK_FN

struct active {
	volatile int	count;		/* i915_active.count */
	struct mutex	tree_lock;	/* i915_active.tree_lock */
	struct mutex	mutex;		/* i915_active.mutex */
};

static struct active ref = {
	0, { PTHREAD_MUTEX_INITIALIZER }, { PTHREAD_MUTEX_INITIALIZER }
};
static volatile int obj_ref = 1;	/* the owner's reference */
static volatile long activations, retires, enoent;
static volatile int fails, stop;

#define FAIL(...) do {							\
	if (__sync_fetch_and_add(&fails, 1) < 4) {			\
		printf("FAIL: " __VA_ARGS__); fflush(stdout);		\
	}								\
} while (0)

/* __i915_vma_active: i915_vma_tryget = kref_get_unless_zero(&obj->base) */
static int
active_cb(void)
{
	if (!atomic_add_unless(&obj_ref, 1, 0)) {
		__sync_fetch_and_add(&enoent, 1);
		return -1;
	}
	__sync_fetch_and_add(&activations, 1);
	return 0;
}

/* __i915_vma_retire: i915_vma_put = i915_gem_object_put */
static void
retire_cb(void)
{
	__sync_fetch_and_add(&retires, 1);
	if (__sync_sub_and_fetch(&obj_ref, 1) <= 0)
		FAIL("object put to %d while its owner holds it "
		    "(a retire with no activation: freed under a live context)\n",
		    obj_ref);
}

static int
acquire(void)
{
	int err = 0;

	if (atomic_add_unless(&ref.count, 1, 0))
		return 0;
	mtx_enter(&ref.mutex);
	if (!atomic_add_unless(&ref.count, 1, 0)) {
		err = active_cb();
		if (!err) {
			mtx_enter(&ref.tree_lock);	/* __i915_active_activate */
			atomic_fetch_inc(&ref.count);
			mtx_leave(&ref.tree_lock);
		}
	}
	mtx_leave(&ref.mutex);
	return err;
}

static void
release(void)
{
	int c = atomic_read(&ref.count);

	if (c <= 0)
		FAIL("release with count %d (a lost retire left it idle)\n", c);
	if (atomic_add_unless(&ref.count, -1, 1))	/* active_retire */
		return;
	if (!atomic_dec_and_lock(&ref.count, &ref.tree_lock))
		return;					/* __active_retire */
	mtx_leave(&ref.tree_lock);
	retire_cb();
}

static void *
worker(void *a)
{
	unsigned s = (unsigned)(uintptr_t)a * 2654435761u;

	while (!stop) {
		if (acquire() != 0)
			continue;
		s = s * 1103515245u + 12345u;
		for (volatile unsigned i = (s >> 16) & 15; i > 0; i--)
			;			/* the pinned work, briefly */
		release();
	}
	return NULL;
}

static void
watchdog(int sig)
{
	static const char m[] = "FAIL: watchdog: no progress (a lost retire wedged the active)\n";

	(void)sig;
	(void)!write(1, m, sizeof (m) - 1);
	_exit(1);
}

int
main(void)
{
	int i, nth, secs = getenv("DECLOCK_SECS") ? atoi(getenv("DECLOCK_SECS")) : 3;
	long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
	pthread_t t[64];

	nth = ncpu < 2 ? 2 : ncpu > 16 ? 16 : (int)ncpu;
	signal(SIGALRM, watchdog);
	alarm(secs + 20);
	for (i = 0; i < nth; i++)
		pthread_create(&t[i], NULL, worker, (void *)(uintptr_t)(i + 1));
	sleep(secs);
	stop = 1;
	for (i = 0; i < nth; i++)
		pthread_join(t[i], NULL);
	alarm(0);
	if (ref.count != 0)
		FAIL("count %d after every holder released\n", ref.count);
	if (activations != retires)
		FAIL("%ld activations but %ld retires (%s)\n", activations,
		    retires, activations > retires ? "a lost retire leaks the object" :
		    "a double retire over-puts the object");
	if (obj_ref != 1)
		FAIL("object holds %d references at the end, not its owner's 1\n",
		    obj_ref);
	printf("%s: %ld activations, %ld retires, %ld ENOENT, %d threads, %d s, "
	    "%d failures\n", fails ? "FAIL" : "PASS", activations, retires,
	    enoent, nth, secs, fails);
	return (fails ? 1 : 0);
}
