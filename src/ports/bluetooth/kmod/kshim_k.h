/*
 * kshim_k.h: the NetBSD kernel KPI the netbt HCI core and its socket layer use,
 * over the illumos DDI (solnix, new code; the kernel flavour of compat/kshim.h).
 * Force-included (-include) before every CORE kernel translation unit: the
 * vendored upstream/netbt C files, kshim_k.c, sock_k.c, sockbt.c and ubt.c.
 *
 * Every illumos header any of them needs is included HERE, before a single
 * NetBSD macro exists, so no macro below can rewrite an illumos declaration.
 * The vendored files' own #includes then resolve to these (include guards) or
 * to the empty shadows in kmod/sys.
 *
 * Locking model (bluetooth-phase1-plan.md 6): bt_lock is one adaptive kmutex
 * taken before any driver softc lock, never after; USBA callbacks take only
 * the unit's hci_devlock (hci_input_*) and ubt's own lock.
 */
#ifndef _SOLNIX_NETBT_KSHIM_K_H
#define	_SOLNIX_NETBT_KSHIM_K_H

#include <sys/types.h>
#include <sys/param.h>
#include <sys/systm.h>
#include <sys/sysmacros.h>
#include <sys/stdbool.h>
#include <sys/errno.h>
#include <sys/cmn_err.h>
#include <sys/kmem.h>
#include <sys/ksynch.h>
#include <sys/condvar.h>
#include <sys/taskq.h>
#include <sys/taskq_impl.h>	/* taskq_ent_t, taskq_dispatch_ent */
#include <sys/varargs.h>
#include <sys/disp.h>
#include <sys/cred.h>
#include <sys/policy.h>
#include <sys/time.h>
#include <sys/byteorder.h>
#include <sys/queue.h>
#include <sys/ioccom.h>
#include <sys/stropts.h>
#include <sys/socket.h>
#include <sys/socketvar.h>
#include <sys/socket_proto.h>
#include <sys/stream.h>
#include <sys/strsun.h>
#include <sys/tihdr.h>
#include <sys/modctl.h>
#include <sys/conf.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
/* the USBA client interface version ubt is written to, as hid.c */
#define	USBDRV_MAJOR_VER	2
#define	USBDRV_MINOR_VER	0
#include <sys/usb/usba.h>

#include "mbuf.h"

/*
 * illumos <sys/queue.h> SIMPLEQ_REMOVE_AFTER passes one argument to
 * SIMPLEQ_NEXT (see compat/kshim.h).
 */
#undef	SIMPLEQ_REMOVE_AFTER
#define	SIMPLEQ_REMOVE_AFTER(head, elm, field) do {			\
	if ((SIMPLEQ_NEXT((elm), field) =				\
	    SIMPLEQ_NEXT(SIMPLEQ_NEXT((elm), field), field)) == NULL)	\
		(head)->sqh_last = &SIMPLEQ_NEXT((elm), field);		\
} while (0)

#define	__KERNEL_RCSID(n, s)
#define	__arraycount(a)	(sizeof (a) / sizeof ((a)[0]))
#define	le16toh(x)	LE_16(x)
#define	htole16(x)	LE_16(x)
#ifndef AF_BLUETOOTH
#define	AF_BLUETOOTH	33	/* bluetooth-phase1-plan.md 2.5; not yet in the gate */
#endif
#define	EPASSTHROUGH	(-4)	/* NetBSD: "not mine", never returned to a caller */

/* ---- devices: a unit is named by a string ("ubt0"); priv is ubt's softc ---- */
struct kshim_device {
	char	xname[16];
	void	*priv;
};
typedef struct kshim_device *device_t;
#define	device_xname(d)		((const char *)(d)->xname)
#define	device_private(d)	((d)->priv)
#define	config_found(d, a, p, c)	((device_t)NULL)	/* no bthub(4) */
#define	config_detach(d, f)		((void)(d))
#define	DETACH_FORCE		0
#define	CFARGS(...)		0

/*
 * ---- printing and assertions ----
 * KASSERT is DIAGNOSTIC-only in NetBSD, so it is ASSERT here (a no-op in the
 * non-DEBUG kernel lixi runs); the userland flavour keeps it always on.
 */
void kshim_aprint_error_dev(device_t, const char *, ...)
    __attribute__((format(printf, 2, 3)));
#define	aprint_error_dev	kshim_aprint_error_dev
#define	KASSERT(e)	ASSERT(e)

/* ---- memory: NetBSD free() has no size, so kshim_alloc keeps it in a header ---- */
#define	M_BLUETOOTH	0
#define	M_WAITOK	0x0
#define	M_NOWAIT	0x1
#define	M_ZERO		0x100
#define	MALLOC_DEFINE(t, s, l)		extern int kshim_malloc_type_unused
#define	MALLOC_DECLARE(t)		extern int kshim_malloc_type_unused
void *kshim_alloc(size_t, int);		/* M_* flags; always zeroed */
void kshim_free(void *);
#define	malloc(sz, type, flags)	kshim_alloc((sz), (flags))
#define	free(p, type)		kshim_free(p)

struct pool { size_t size; };
#define	PR_NOWAIT	M_NOWAIT
void *kshim_pool_get(struct pool *, int);
void kshim_pool_put(struct pool *, void *);
#define	pool_get	kshim_pool_get
#define	pool_put	kshim_pool_put

/*
 * ---- locks: the illumos kmutex/kcondvar ----
 * NetBSD's mutex_init takes (m, type, ipl) and cv_init (cv, name). Both
 * macros take any argument list, so the NetBSD 3- and 2-argument calls and
 * the solnix code's illumos 4-argument calls give the same adaptive
 * MUTEX_DRIVER / CV_DRIVER init.
 */
#define	IPL_SOFTNET	0
#define	IPL_NONE	0
#define	mutex_init(m, ...)	mutex_init((m), NULL, MUTEX_DRIVER, NULL)
#define	mutex_obj_hold(m)	((void)(m))
#define	cv_init(cv, ...)	cv_init((cv), NULL, CV_DRIVER, NULL)
extern kmutex_t *bt_lock;

/*
 * NetBSD cv_timedwait_sig: relative ticks; 0 = woken, EWOULDBLOCK = timeout,
 * EINTR = signal. illumos cv_timedwait_sig takes an ABSOLUTE time (condvar.h),
 * so this goes to cv_reltimedwait_sig (>0 woken, -1 timeout, 0 signal) and
 * kshim_cv_rv (kabi.h, unit-tested) translates.
 */
int kshim_cv_timedwait_sig(kcondvar_t *, kmutex_t *, int);
#define	cv_timedwait_sig	kshim_cv_timedwait_sig
#define	microtime(tv)		uniqtime(tv)

/*
 * ---- soft interrupts: one single-thread taskq for the whole stack ----
 * softint_schedule dispatches at most once while pending. disestablish is
 * called under bt_lock, so it never waits: it marks the handle dead and the
 * last dispatch frees it. ubt detach calls kshim_softint_barrier() (no
 * bt_lock held) before hci_detach_pcb frees the unit.
 */
#define	SOFTINT_NET	0
void *kshim_softint_establish(int, void (*)(void *), void *);
void kshim_softint_schedule(void *);
void kshim_softint_disestablish(void *);
void kshim_softint_barrier(void);
#define	softint_establish	kshim_softint_establish
#define	softint_schedule	kshim_softint_schedule
#define	softint_disestablish	kshim_softint_disestablish

/*
 * ---- callout(9) ----
 * Only ACL links arm one (hci_link.c idle expiry), and phase 1 makes no links.
 * STUB: scheduling one warns once and arms nothing (an idle link then stays up
 * until the peer drops it). It never panics: this code runs on lixi.
 */
struct kshim_callout {
	void	(*fn)(void *);
	void	*arg;
};
#define	callout_t		struct kshim_callout
#define	callout_init(c, f)	((void)((c)->fn = NULL))
#define	callout_setfunc(c, f, a)	((void)((c)->fn = (f), (c)->arg = (a)))
void kshim_callout_schedule(callout_t *, int);
#define	callout_schedule	kshim_callout_schedule
#define	callout_stop(c)		((void)(c))
#define	callout_invoking(c)	(0)
#define	callout_ack(c)		((void)(c))
#define	callout_destroy(c)	((void)(c))

/*
 * ---- kauth(9) -> secpolicy ----
 * NetBSD's secmodel lets a privileged caller do anything and asks the
 * listeners otherwise; hci_init registers the one netbt has (hci_device_cb:
 * the safe-command list). Privileged = secpolicy_net_config (plan 2.3).
 */
typedef cred_t *kauth_cred_t;
typedef int kauth_action_t;
#define	KAUTH_SCOPE_DEVICE		"device"
#define	KAUTH_RESULT_ALLOW		0
#define	KAUTH_RESULT_DENY		1
#define	KAUTH_RESULT_DEFER		2
#define	KAUTH_DEVICE_BLUETOOTH_SETPRIV	1
#define	KAUTH_DEVICE_BLUETOOTH_SEND	2
#define	KAUTH_DEVICE_BLUETOOTH_RECV	3
#define	KAUTH_ARG(x)			((void *)(uintptr_t)(x))
typedef int (*kshim_kauth_cb_t)(kauth_cred_t, kauth_action_t, void *, void *,
    void *, void *, void *);
void *kshim_kauth_listen(kshim_kauth_cb_t);
int kshim_kauth_device(kauth_cred_t, kauth_action_t, void *, void *);
#define	kauth_listen_scope(s, cb, c)	kshim_kauth_listen(cb)
#define	kauth_authorize_device(c, a, u, x, y, z)	kshim_kauth_device((c), (a), (u), (x))
#define	kauth_cred_get()		CRED()
#define	kauth_cred_dup(c)		(crhold(CRED()), CRED())	/* c names curlwp: never expanded */
#define	kauth_cred_free(c)		crfree(c)

#endif	/* _SOLNIX_NETBT_KSHIM_K_H (continued in sock_k.h) */
#include "sock_k.h"
