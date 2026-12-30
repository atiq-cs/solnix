/*
 * compat/sys/event.h: the slice of NetBSD kqueue(2) that libbluetooth's
 * bt_devrecv() uses (solnix, new code): kqueue(), one EVFILT_READ change
 * with EV_ADD, and a wait for it with a timeout. compat/kevent.c builds it
 * on poll(2). Any other use fails with EINVAL rather than half-working.
 *
 * As NetBSD, kevent() returns 0 on a timeout and leaves the event list
 * alone, so bt_devrecv() reads the data field EV_SET() zeroed and reports
 * ETIMEDOUT. On readiness it returns 1 and sets data nonzero: NetBSD puts
 * the readable byte count there, and bt_devrecv() only tests it for zero.
 */
#ifndef _SOLNIX_BTCONFIG_SYS_EVENT_H
#define	_SOLNIX_BTCONFIG_SYS_EVENT_H

#include <stddef.h>
#include <stdint.h>
#include <time.h>

struct kevent {
	uintptr_t	ident;		/* the file descriptor */
	short		filter;
	unsigned short	flags;
	unsigned int	fflags;
	intptr_t	data;
	void		*udata;
};

#define	EVFILT_READ	0
#define	EV_ADD		0x0001

#define	EV_SET(kevp, a, b, c, d, e, f) do {				\
	(kevp)->ident = (uintptr_t)(a);					\
	(kevp)->filter = (b);						\
	(kevp)->flags = (c);						\
	(kevp)->fflags = (d);						\
	(kevp)->data = (e);						\
	(kevp)->udata = (void *)(uintptr_t)(f);				\
} while (0)

int kqueue(void);
int kevent(int, const struct kevent *, size_t, struct kevent *, size_t,
    const struct timespec *);

#endif	/* _SOLNIX_BTCONFIG_SYS_EVENT_H */
