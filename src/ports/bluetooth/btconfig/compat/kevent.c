/*
 * kevent.c: kqueue()/kevent() for libbluetooth (solnix, new code).
 * compat/sys/event.h says which subset and why.
 *
 * The wait is poll(2) on the one descriptor, not an event port: port_get()
 * with a zero timeout returns 0 on illumos without delivering an event, so
 * a port-based kevent() would report readiness on an idle socket (seen on
 * x1, 2026-11-30, with bt_devrecv(s, ..., 0)). kqueue() still returns a real
 * descriptor, from port_create(), because bt_devrecv() closes it.
 */
#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <port.h>
#include <sys/event.h>

int
kqueue(void)
{
	return (port_create());
}

/* ch and ev may be the same struct (bt_devrecv passes one): ch is read in full first. */
int
kevent(int kq, const struct kevent *ch, size_t nch, struct kevent *ev,
    size_t nev, const struct timespec *ts)
{
	struct pollfd pfd;
	void *udata;
	long long ms;
	int r;

	(void) kq;
	if (nch != 1 || nev != 1 || ch->filter != EVFILT_READ ||
	    ch->flags != EV_ADD) {
		errno = EINVAL;
		return (-1);
	}
	pfd.fd = (int)ch->ident;
	pfd.events = POLLIN;
	pfd.revents = 0;
	udata = ch->udata;
	ms = -1;
	if (ts != NULL) {
		ms = (long long)ts->tv_sec * 1000 + ts->tv_nsec / 1000000;
		if (ms > INT_MAX)
			ms = INT_MAX;
	}
	if ((r = poll(&pfd, 1, (int)ms)) <= 0)
		return (r);	/* 0: timed out, ev untouched; -1: errno (EINTR is retried by the caller) */
	ev->ident = (uintptr_t)pfd.fd;
	ev->filter = EVFILT_READ;
	ev->flags = 0;
	ev->fflags = 0;
	ev->data = 1;		/* readable (NetBSD: the byte count; only zero matters) */
	ev->udata = udata;
	return (1);
}
