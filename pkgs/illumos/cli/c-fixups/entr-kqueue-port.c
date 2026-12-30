/*
 * entr-kqueue-port.c -- kqueue(2)/kevent(2) for entr on illumos, on event ports (port_create(3C)).
 *
 * entr is written to kqueue; on Linux it links missing/kqueue_inotify.c instead.  illumos has neither
 * kqueue nor (without the lx brand's driver) /dev/inotify, but it has event ports: PORT_SOURCE_FILE
 * watches a path's timestamps, PORT_SOURCE_FD a descriptor.  This file emulates exactly the subset
 * entr.c uses, as kqueue_inotify.c does:
 *   - EVFILT_VNODE with EV_ADD | EV_CLEAR (NOTE_DELETE NOTE_WRITE NOTE_RENAME NOTE_TRUNCATE NOTE_ATTRIB)
 *     and EV_DELETE, the ident being the file's open descriptor and udata its WatchFile;
 *   - EVFILT_READ on STDIN_FILENO with EV_ADD and EV_DELETE.  Its association is renewed when the next
 *     wait starts, after entr has read the byte: renewed at once, the port would report the unread byte
 *     again and entr's next read(2) on the tty would block.
 * A port association is one-shot (port_associate(3C): "at most one event notification will be
 * generated per associated file_obj"), so after a write or attribute event the watch is associated
 * again, which is kqueue's EV_CLEAR behaviour.  After a delete or rename the watch is left
 * dissociated: entr answers those with EV_DELETE and a fresh EV_ADD on the reopened file.
 * Built with entr's BSD Makefile and -Imissing, which supplies the sys/event.h definitions.
 */

#include <sys/types.h>
#include <sys/stat.h>
#include <sys/event.h>

#include <err.h>
#include <errno.h>
#include <poll.h>
#include <port.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "compat.h"
#include "../data.h"

/* One watched file: its path object (fo_name points into the WatchFile) and its state. */
typedef struct {
	WatchFile *file;
	file_obj_t fo;
	int associated;	/* currently associated with the port */
	int pending;	/* a NOTE_DELETE to report without waiting (the path vanished at EV_ADD) */
} PortWatch;

static PortWatch **watches;	/* indexed by the kevent ident (entr's open descriptor) */
static size_t n_watches;
static int read_stdin;		/* EVFILT_READ on stdin is registered */
static int stdin_associated;	/* ... and stdin is associated with the port now */

#define FILE_EVENTS (FILE_MODIFIED | FILE_ATTRIB | FILE_TRUNC)

int
kqueue(void) {
	return port_create();
}

/* The watch for <ident>, growing the table when <create> is set. */
static PortWatch *
watch_for(u_int ident, int create) {
	if (ident >= n_watches) {
		size_t n = n_watches ? n_watches : 64;

		if (!create)
			return NULL;
		while (n <= ident)
			n *= 2;
		watches = realloc(watches, n * sizeof(*watches));
		if (watches == NULL)
			err(1, "realloc");
		memset(watches + n_watches, 0, (n - n_watches) * sizeof(*watches));
		n_watches = n;
	}
	if (watches[ident] == NULL && create) {
		watches[ident] = calloc(1, sizeof(PortWatch));
		if (watches[ident] == NULL)
			err(1, "calloc");
	}
	return watches[ident];
}

/*
 * Associate <w>'s path with the port, with the timestamps it has now: a change after this stat
 * (even one before port_associate) is reported, because the port compares the passed timestamps
 * with the file's.  A path that is gone is reported as deleted at the next wait.
 */
static int
associate(int kq, PortWatch *w) {
	struct stat sb;

	if (stat(w->file->fn, &sb) == -1) {
		if (errno != ENOENT)
			return -1;
		w->pending = 1;
		return 0;
	}
	w->fo.fo_atime = sb.st_atim;
	w->fo.fo_mtime = sb.st_mtim;
	w->fo.fo_ctime = sb.st_ctim;
	w->fo.fo_name = w->file->fn;
	if (port_associate(kq, PORT_SOURCE_FILE, (uintptr_t) &w->fo, FILE_EVENTS, w) == -1) {
		if (errno != ENOENT)
			return -1;
		w->pending = 1;
		return 0;
	}
	w->associated = 1;
	return 0;
}

static void
dissociate(int kq, PortWatch *w) {
	if (w->associated)
		(void) port_dissociate(kq, PORT_SOURCE_FILE, (uintptr_t) &w->fo);
	w->associated = 0;
	w->pending = 0;
}

/* Apply one kevent change; 0 or -1 with errno, as kevent(2). */
static int
apply_change(int kq, const struct kevent *kev) {
	PortWatch *w;

	if (kev->filter == EVFILT_READ) {
		if (kev->flags & EV_ADD)
			read_stdin = 1;
		if (kev->flags & EV_DELETE) {
			read_stdin = 0;
			if (stdin_associated)
				(void) port_dissociate(kq, PORT_SOURCE_FD, kev->ident);
			stdin_associated = 0;
		}
		return 0;
	}
	if (kev->filter != EVFILT_VNODE)
		return 0;
	if (kev->flags & EV_DELETE) {
		if ((w = watch_for(kev->ident, 0)) != NULL)
			dissociate(kq, w);
		return 0;
	}
	if (kev->flags & EV_ADD) {
		w = watch_for(kev->ident, 1);
		dissociate(kq, w);
		w->file = (WatchFile *) kev->udata;
		return associate(kq, w);
	}
	return 0;
}

/* The kqueue flags for a PORT_SOURCE_FILE event mask. */
static u_int
note_flags(int events) {
	u_int f = 0;

	if (events & FILE_MODIFIED)
		f |= NOTE_WRITE;
	if (events & FILE_TRUNC)
		f |= NOTE_TRUNCATE;
	if (events & FILE_ATTRIB)
		f |= NOTE_ATTRIB;
	if (events & (FILE_DELETE | UNMOUNTED | MOUNTEDOVER))
		f |= NOTE_DELETE;
	if (events & (FILE_RENAME_FROM | FILE_RENAME_TO))
		f |= NOTE_RENAME;
	return f;
}

static void
set_vnode(struct kevent *ev, PortWatch *w, u_int fflags) {
	ev->ident = (u_int) w->file->fd;
	ev->filter = EVFILT_VNODE;
	ev->flags = 0;
	ev->fflags = fflags;
	ev->data = 0;
	ev->udata = w->file;
}

/* Report the watches whose path vanished at EV_ADD; the number of events written. */
static int
take_pending(struct kevent *eventlist, int nevents) {
	size_t i;
	int n = 0;

	for (i = 0; i < n_watches && n < nevents; i++) {
		if (watches[i] == NULL || !watches[i]->pending)
			continue;
		watches[i]->pending = 0;
		set_vnode(&eventlist[n++], watches[i], NOTE_DELETE);
	}
	return n;
}

int
kevent(int kq, const struct kevent *changelist, int nchanges, struct kevent *eventlist, int nevents,
    const struct timespec *timeout) {
	port_event_t pe[32];
	uint_t max, nget = 1, i;
	int n, r;

	for (n = 0; n < nchanges; n++)
		if (apply_change(kq, &changelist[n]) == -1)
			return -1;
	if (nevents == 0)
		return 0;

	/* Step 1: vanished paths are reported at once (no wait). */
	if ((n = take_pending(eventlist, nevents)) > 0)
		return n;

	/* Step 2: wait for at least one port event; a timeout returns what arrived, as kevent(2). */
	if (read_stdin && !stdin_associated) {
		if (port_associate(kq, PORT_SOURCE_FD, STDIN_FILENO, POLLIN, NULL) == -1)
			return -1;
		stdin_associated = 1;
	}
	max = (uint_t) nevents < 32 ? (uint_t) nevents : 32;
	r = port_getn(kq, pe, max, &nget, (timespec_t *) timeout);
	if (r == -1) {
		if (errno != ETIME)
			return -1;
		if (nget == 0)
			return 0;
	}

	/* Step 3: translate, and associate each surviving watch again (EV_CLEAR). */
	for (i = 0, n = 0; i < nget; i++) {
		if (pe[i].portev_source == PORT_SOURCE_FD) {
			eventlist[n].ident = (u_int) pe[i].portev_object;
			eventlist[n].filter = EVFILT_READ;
			eventlist[n].flags = 0;
			eventlist[n].fflags = 0;
			eventlist[n].data = 0;
			eventlist[n].udata = NULL;
			n++;
			stdin_associated = 0;
		} else if (pe[i].portev_source == PORT_SOURCE_FILE) {
			PortWatch *w = (PortWatch *) pe[i].portev_user;
			u_int f = note_flags(pe[i].portev_events);

			w->associated = 0;
			if (!(f & (NOTE_DELETE | NOTE_RENAME)) && associate(kq, w) == -1)
				return -1;
			if (f == 0)
				continue;
			set_vnode(&eventlist[n++], w, f);
		}
	}
	return n;
}
