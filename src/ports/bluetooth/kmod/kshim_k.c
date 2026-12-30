/*
 * kshim_k.c: the NetBSD KPI of kshim_k.h over the illumos DDI (solnix, new
 * code). Part of misc/netbt.
 */
#include "kshim_k.h"
#include <netbt/bluetooth.h>
#include <netbt/hci.h>
#include "btabi.h"

static kmutex_t bt_lock_store;
kmutex_t *bt_lock = &bt_lock_store;

void
kshim_aprint_error_dev(device_t dev, const char *fmt, ...)
{
	char buf[160];
	va_list ap;

	va_start(ap, fmt);
	(void) vsnprintf(buf, sizeof (buf), fmt, ap);
	va_end(ap);
	cmn_err(CE_NOTE, "!%s: %s", dev != NULL ? dev->xname : "netbt", buf);
}

/*
 * malloc(9) with NetBSD's no-size free: the size rides in a 16-byte header,
 * so the payload keeps kmem's 16-byte alignment. Always zeroed (M_ZERO or
 * not: a NetBSD caller never relies on garbage).
 */
#define	KSHIM_HDR	16

void *
kshim_alloc(size_t sz, int flags)
{
	size_t *p = kmem_zalloc(sz + KSHIM_HDR,
	    (flags & M_NOWAIT) ? KM_NOSLEEP : KM_SLEEP);

	if (p == NULL)
		return (NULL);
	*p = sz + KSHIM_HDR;
	return ((char *)p + KSHIM_HDR);
}

void
kshim_free(void *v)
{
	size_t *p;

	if (v == NULL)
		return;
	p = (size_t *)(void *)((char *)v - KSHIM_HDR);
	kmem_free(p, *p);
}

/*
 * pool(9) is only reached through L2CAP PDUs, which need an ACL link (phase 3).
 * STUB: fails safe.
 */
void *
kshim_pool_get(struct pool *p, int f)
{
	(void) p;
	(void) f;
	cmn_err(CE_WARN, "netbt: STUB pool_get (L2CAP PDUs are phase 3)");
	return (NULL);
}

void
kshim_pool_put(struct pool *p, void *v)
{
	(void) p;
	(void) v;
}

void
kshim_callout_schedule(callout_t *c, int ticks)
{
	static int warned;

	(void) c;
	(void) ticks;
	if (!warned) {
		warned = 1;
		cmn_err(CE_WARN, "netbt: STUB callout_schedule (ACL link "
		    "expiry is phase 3); the link stays up");
	}
}

int
kshim_cv_timedwait_sig(kcondvar_t *cv, kmutex_t *m, int ticks)
{
	return (btabi_cv_rv(cv_reltimedwait_sig(cv, m, (clock_t)ticks,
	    TR_CLOCK_TICK)));
}

/*
 * Soft interrupts: netbt establishes one per unit (hci_rxint) and schedules
 * it from USBA callbacks under hci_devlock. Each handle owns a taskq_ent_t,
 * so a dispatch never allocates or fails (taskq_dispatch_ent).
 *
 * Lifetime: hci_disable disestablishes the softint BEFORE it disables the
 * transport, so an event callback can still hold the old pointer and call
 * softint_schedule after disestablish. A dead handle therefore stays valid
 * (schedule on it is a no-op) until no callback can reach it: a pending one
 * is freed by its handler, any other waits on kshim_dead, freed at the next
 * establish (under bt_lock, so every earlier hci_disable, transport close
 * included, has finished), at the barrier, or at module unload.
 */
struct kshim_softint {
	void		(*fn)(void *);
	void		*arg;
	kmutex_t	lock;
	int		pending;	/* dispatched, handler not yet entered */
	int		dead;		/* disestablished */
	taskq_ent_t	ent;
	struct kshim_softint *next_dead;
};

static kmutex_t kshim_dead_lock;
static struct kshim_softint *kshim_dead;

static taskq_t *kshim_tq;

static void
kshim_softint_free(struct kshim_softint *si)
{
	mutex_destroy(&si->lock);
	kmem_free(si, sizeof (*si));
}

static void
kshim_softint_run(void *arg)
{
	struct kshim_softint *si = arg;
	void (*fn)(void *);
	void *fa;
	int dead;

	/* copied under the lock: once pending is clear, disestablish may free si */
	mutex_enter(&si->lock);
	si->pending = 0;
	dead = si->dead;
	fn = si->fn;
	fa = si->arg;
	mutex_exit(&si->lock);
	if (dead) {
		kshim_softint_free(si);
		return;
	}
	fn(fa);		/* hci_intr(unit): takes bt_lock, then hci_devlock */
}

static void
kshim_softint_reap(void)
{
	struct kshim_softint *si;

	mutex_enter(&kshim_dead_lock);
	while ((si = kshim_dead) != NULL) {
		kshim_dead = si->next_dead;
		kshim_softint_free(si);
	}
	mutex_exit(&kshim_dead_lock);
}

void *
kshim_softint_establish(int flags, void (*fn)(void *), void *arg)
{
	struct kshim_softint *si;

	ASSERT(MUTEX_HELD(bt_lock));
	kshim_softint_reap();
	si = kmem_zalloc(sizeof (*si), KM_SLEEP);

	(void) flags;
	si->fn = fn;
	si->arg = arg;
	mutex_init(&si->lock, NULL, MUTEX_DRIVER, NULL);
	return (si);
}

void
kshim_softint_schedule(void *p)
{
	struct kshim_softint *si = p;
	int go;

	mutex_enter(&si->lock);
	go = !si->pending && !si->dead;
	if (go)
		si->pending = 1;
	mutex_exit(&si->lock);
	if (go)
		taskq_dispatch_ent(kshim_tq, kshim_softint_run, si, 0, &si->ent);
}

void
kshim_softint_disestablish(void *p)
{
	struct kshim_softint *si = p;
	int pending;

	mutex_enter(&si->lock);
	si->dead = 1;
	pending = si->pending;
	mutex_exit(&si->lock);
	if (pending)
		return;		/* its handler frees it */
	mutex_enter(&kshim_dead_lock);
	si->next_dead = kshim_dead;
	kshim_dead = si;
	mutex_exit(&kshim_dead_lock);
}

/*
 * Wait for every dispatched handler: call with no bt_lock held. A handler
 * may still be running hci_intr on a unit whose softint was just
 * disestablished (it was waiting for bt_lock), so a unit is freed only after
 * this (ubt_detach).
 */
void
kshim_softint_barrier(void)
{
	ASSERT(!MUTEX_HELD(bt_lock));
	taskq_wait(kshim_tq);
	kshim_softint_reap();	/* the caller's transport is closed */
}

/*
 * kauth: a caller with net_config passes everything; anyone else gets the
 * answer of the one listener (hci_socket.c's hci_device_cb).
 */
static kshim_kauth_cb_t kshim_kauth_cb;

void *
kshim_kauth_listen(kshim_kauth_cb_t cb)
{
	kshim_kauth_cb = cb;
	return ((void *)cb);
}

int
kshim_kauth_device(kauth_cred_t cr, kauth_action_t a, void *x, void *y)
{
	if (cr != NULL && secpolicy_net_config(cr, B_TRUE) == 0)
		return (0);
	if (kshim_kauth_cb != NULL &&
	    kshim_kauth_cb(cr, a, NULL, x, y, NULL, NULL) == KAUTH_RESULT_ALLOW)
		return (0);
	return (EPERM);
}

/* Called from netbt's _init/_fini (netbt_mod.c). */
int
kshim_init(void)
{
	mutex_init(&bt_lock_store, NULL, MUTEX_DRIVER, NULL);
	mutex_init(&kshim_dead_lock, NULL, MUTEX_DRIVER, NULL);
	kshim_tq = taskq_create("netbt_softint", 1, minclsyspri, 4, 64,
	    TASKQ_PREPOPULATE);
	return (kshim_tq == NULL ? ENOMEM : 0);
}

void
kshim_fini(void)
{
	taskq_destroy(kshim_tq);
	kshim_softint_reap();
	mutex_destroy(&kshim_dead_lock);
	mutex_destroy(&bt_lock_store);
}
