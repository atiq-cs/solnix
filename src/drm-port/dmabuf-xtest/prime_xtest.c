/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * prime_xtest.c -- nouveau's PRIME export through misc/dmabuf, checked by
 * another driver (dmabuf_xtest), on a GPU.
 *
 *   prime_xtest [/dev/dri/renderD128] [/dev/dmabuf_xtest]
 *
 * For a GART BO and a VRAM BO: GEM_NEW, a CPU write of a pattern through
 * the BO's own mapping, PRIME_HANDLE_TO_FD, lseek(SEEK_END) = the size,
 * an mmap of the dma-buf fd that reads the pattern, PRIME_FD_TO_HANDLE back
 * to the same handle, and dmabuf_xtest's import, whose checksum of the
 * pinned pages must equal the checksum of the bytes written (for VRAM, the
 * pin migrates the BO to GART first).  Then the negative controls, each of
 * which must be refused: /dev/null and an fd of an unregistered driver are
 * EBADF in xtest AND in nouveau's PRIME_FD_TO_HANDLE; an alias (an fd over
 * xtest's own node naming nouveau's live slot) is EBADF in xtest.  Last,
 * xtest as the exporter: a buffer of its own pages imports back into xtest
 * through the table with the bytes written, nouveau's FD_TO_HANDLE of it is
 * EOPNOTSUPP (nouveau imports no foreign buffer), a "short" export hands
 * over one page fewer than the buffer has, and once the fds are closed no
 * export and no pin is left.  The last line is "prime_xtest: PASS"; a
 * failing step prints FAIL and exits 1.
 * No libdrm library: the ioctls are called directly, as uapi_test.c's.
 */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/mkdev.h>
#include "drm.h"
#include "nouveau_drm.h"

#define	BO_SIZE		0x200000u	/* 2 MiB */
#define	XTEST_IMPORT	(('x' << 8) | 1)
#define	XTEST_ALIAS	(('x' << 8) | 2)
#define	XTEST_REGISTER	(('x' << 8) | 3)
#define	XTEST_EXPORT	(('x' << 8) | 4)
#define	XTEST_STAT	(('x' << 8) | 5)
#define	XTEST_EXPORT_SHORT	0x1u
#define	XBUF_PAGES	2025u		/* a 1920x1080 XRGB8888 frame */

struct xtest_import {
	int32_t		xi_fd;
	int32_t		xi_err;
	uint64_t	xi_npages;
	uint64_t	xi_fnv;
};

struct xtest_export {
	uint64_t	xe_npages;
	uint64_t	xe_src;
	uint32_t	xe_flags;
	int32_t		xe_fd;
};

struct xtest_stat {
	uint32_t	xs_exports;
	uint32_t	xs_pins;
};

static int fails;

static int
step(const char *what, int ok)
{
	printf("%s %s", ok ? "ok  " : "FAIL", what);
	if (!ok) {
		printf(" (errno %d %s)", errno, strerror(errno));
		fails++;
	}
	printf("\n");
	fflush(stdout);
	return (ok);
}

static uint64_t
fnv(const uint8_t *p, size_t n)
{
	uint64_t h = 0xcbf29ce484222325ULL;
	size_t i;

	for (i = 0; i < n; i++) {
		h ^= p[i];
		h *= 0x100000001b3ULL;
	}
	return (h);
}

/* xtest's import of fd: its errno (0 = imported) and, on 0, the checksum */
static int
x_import(int xfd, int fd, uint64_t *npp, uint64_t *hp)
{
	struct xtest_import xi = { .xi_fd = fd };

	if (ioctl(xfd, XTEST_IMPORT, &xi) != 0)
		return (-errno);
	*npp = xi.xi_npages;
	*hp = xi.xi_fnv;
	return (xi.xi_err);
}

/* nouveau's PRIME import of fd: 0 and the handle, or the errno */
static int
n_import(int dfd, int fd, uint32_t *hp)
{
	struct drm_prime_handle ph = { .fd = fd };

	if (ioctl(dfd, DRM_IOCTL_PRIME_FD_TO_HANDLE, &ph) != 0)
		return (errno);
	*hp = ph.handle;
	return (0);
}

/* xtest's export of n pages of src: the fd, or -1 with errno set */
static int
x_export(int xfd, const void *src, uint64_t n, uint32_t flags)
{
	struct xtest_export xe = { .xe_npages = n,
	    .xe_src = (uint64_t)(uintptr_t)src, .xe_flags = flags };

	return (ioctl(xfd, XTEST_EXPORT, &xe) == 0 ? xe.xe_fd : -1);
}

/* "exports E pins P" is what xtest counts now */
static int
x_counts(int xfd, uint32_t e, uint32_t p)
{
	struct xtest_stat xs;

	return (ioctl(xfd, XTEST_STAT, &xs) == 0 && xs.xs_exports == e &&
	    xs.xs_pins == p);
}

/*
 * xtest as the exporter: its own pages through the table, nouveau's
 * refusal, the short hand-off, and nothing left after the closes.
 */
static void
export_checks(int dfd, int xfd)
{
	uint8_t *src = malloc((size_t)XBUF_PAGES * 4096);
	uint64_t np = 0, h = 0, want;
	uint32_t hh, i;
	int fd, e;

	if (!step("malloc", src != NULL))
		return;
	for (i = 0; i < XBUF_PAGES * 4096; i++)
		src[i] = (uint8_t)(i * 13 + (i >> 12));
	want = fnv(src, (size_t)XBUF_PAGES * 4096);
	(void) step("no export alive before", x_counts(xfd, 0, 0));
	fd = x_export(xfd, src, XBUF_PAGES, 0);
	if (!step("XTEST_EXPORT of xtest's own pages", fd >= 0)) {
		free(src);
		return;
	}
	(void) step("one export alive, nothing pinned", x_counts(xfd, 1, 0));
	e = x_import(xfd, fd, &np, &h);
	(void) step("xtest imports its export through the table: the pages "
	    "and the bytes written", e == 0 && np == XBUF_PAGES && h == want);
	(void) step("the import unpinned what it pinned", x_counts(xfd, 1, 0));
	e = n_import(dfd, fd, &hh);
	errno = e;
	(void) step("NEG nouveau FD_TO_HANDLE of an xtest export is "
	    "EOPNOTSUPP", e == EOPNOTSUPP);
	(void) step("nouveau's refusal left no pin", x_counts(xfd, 1, 0));
	(void) close(fd);
	(void) step("close: no export, no pin", x_counts(xfd, 0, 0));

	fd = x_export(xfd, src, XBUF_PAGES, XTEST_EXPORT_SHORT);
	e = fd >= 0 ? x_import(xfd, fd, &np, &h) : errno;
	(void) step("a short export hands over one page fewer",
	    e == 0 && np == XBUF_PAGES - 1);
	if (fd >= 0)
		(void) close(fd);
	errno = 0;
	(void) step("NEG XTEST_EXPORT of 0 pages is EINVAL",
	    x_export(xfd, src, 0, 0) == -1 && errno == EINVAL);
	(void) step("after all: no export, no pin", x_counts(xfd, 0, 0));
	free(src);
}

/* One BO through the whole path; returns its dma-buf fd (kept open). */
static int
one_bo(int dfd, int xfd, uint32_t domain, const char *what)
{
	struct drm_nouveau_gem_new gn;
	struct drm_prime_handle ph;
	struct drm_gem_close gc;
	char line[128];
	uint8_t *p, *q;
	uint64_t np = 0, h = 0, want;
	uint32_t h2 = 0;
	unsigned i;
	off_t sz;

	memset(&gn, 0, sizeof (gn));
	gn.info.size = BO_SIZE;
	gn.info.domain = domain | NOUVEAU_GEM_DOMAIN_MAPPABLE;
	gn.align = 0x1000;
	(void) snprintf(line, sizeof (line), "%s GEM_NEW", what);
	if (!step(line, ioctl(dfd, DRM_IOCTL_NOUVEAU_GEM_NEW, &gn) == 0))
		return (-1);
	p = mmap(NULL, BO_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, dfd,
	    (off_t)gn.info.map_handle);
	(void) snprintf(line, sizeof (line), "%s mmap of the BO", what);
	if (!step(line, p != MAP_FAILED))
		return (-1);
	for (i = 0; i < BO_SIZE; i++)
		p[i] = (uint8_t)(i * 7 + (i >> 12) + domain);
	want = fnv(p, BO_SIZE);
	(void) munmap(p, BO_SIZE);

	memset(&ph, 0, sizeof (ph));
	ph.handle = gn.info.handle;
	ph.flags = DRM_CLOEXEC | DRM_RDWR;
	(void) snprintf(line, sizeof (line), "%s PRIME_HANDLE_TO_FD", what);
	if (!step(line, ioctl(dfd, DRM_IOCTL_PRIME_HANDLE_TO_FD, &ph) == 0))
		return (-1);
	sz = lseek(ph.fd, 0, SEEK_END);
	(void) snprintf(line, sizeof (line), "%s lseek(SEEK_END) %lld",
	    what, (long long)sz);
	(void) step(line, sz == BO_SIZE);
	(void) lseek(ph.fd, 0, SEEK_SET);
	q = mmap(NULL, BO_SIZE, PROT_READ, MAP_SHARED, ph.fd, 0);
	(void) snprintf(line, sizeof (line), "%s mmap of the dma-buf reads "
	    "the pattern", what);
	if (step(line, q != MAP_FAILED))
		(void) step(line, fnv(q, BO_SIZE) == want), munmap(q, BO_SIZE);
	(void) snprintf(line, sizeof (line), "%s FD_TO_HANDLE gives the same "
	    "handle", what);
	(void) step(line, n_import(dfd, ph.fd, &h2) == 0 &&
	    h2 == gn.info.handle);
	errno = 0;
	i = (unsigned)x_import(xfd, ph.fd, &np, &h);
	(void) snprintf(line, sizeof (line), "%s xtest import: %u pages, fnv "
	    "%016llx, want %016llx (err %d)", what, (unsigned)np,
	    (unsigned long long)h, (unsigned long long)want, (int)i);
	(void) step(line, (int)i == 0 && np == BO_SIZE / 4096 && h == want);
	/* the handle goes; the fd keeps the buffer */
	memset(&gc, 0, sizeof (gc));
	gc.handle = gn.info.handle;
	(void) ioctl(dfd, DRM_IOCTL_GEM_CLOSE, &gc);
	i = (unsigned)x_import(xfd, ph.fd, &np, &h);
	(void) snprintf(line, sizeof (line), "%s after GEM_CLOSE the fd still "
	    "imports the pattern", what);
	(void) step(line, (int)i == 0 && h == want);
	return (ph.fd);
}

int
main(int argc, char **argv)
{
	const char *node = argc > 1 ? argv[1] : "/dev/dri/renderD128";
	const char *xnode = argc > 2 ? argv[2] : "/dev/dmabuf_xtest";
	int dfd = open(node, O_RDWR), xfd = open(xnode, O_RDWR);
	int gart, vram, nul, alias, e;
	struct stat st;
	uint64_t np, h;
	uint32_t hh;

	if (!step("open the render node", dfd >= 0) ||
	    !step("open /dev/dmabuf_xtest", xfd >= 0))
		return (1);
	gart = one_bo(dfd, xfd, NOUVEAU_GEM_DOMAIN_GART, "GART");
	vram = one_bo(dfd, xfd, NOUVEAU_GEM_DOMAIN_VRAM, "VRAM");

	/* negative controls */
	nul = open("/dev/null", O_RDWR);
	e = x_import(xfd, nul, &np, &h);
	errno = e;
	(void) step("NEG /dev/null: xtest import is EBADF", e == EBADF);
	e = n_import(dfd, nul, &hh);
	errno = e;
	(void) step("NEG /dev/null: nouveau FD_TO_HANDLE is EBADF", e == EBADF);
	/* the slot is the dma-buf minor's bits 31:16 (dmabuf_il.h) */
	alias = gart >= 0 && fstat(gart, &st) == 0 ?
	    ioctl(xfd, XTEST_ALIAS, (intptr_t)(minor(st.st_rdev) >> 16)) : -1;
	(void) step("make an alias fd (xtest's major, a live nouveau slot)",
	    alias >= 0);
	if (alias >= 0) {
		e = x_import(xfd, alias, &np, &h);
		errno = e;
		(void) step("NEG alias: xtest import is EBADF", e == EBADF);
		e = n_import(dfd, alias, &hh);
		errno = e;
		(void) step("NEG alias: nouveau FD_TO_HANDLE is EBADF",
		    e == EBADF);
		(void) step("drop xtest's registration",
		    ioctl(xfd, XTEST_REGISTER, 0) == 0);
		e = n_import(dfd, alias, &hh);
		errno = e;
		(void) step("NEG an unregistered driver's fd: nouveau "
		    "FD_TO_HANDLE is EBADF", e == EBADF);
		(void) step("restore xtest's registration",
		    ioctl(xfd, XTEST_REGISTER, 1) == 0);
		(void) close(alias);
	}
	(void) close(nul);
	export_checks(dfd, xfd);
	if (gart >= 0)
		(void) close(gart);
	if (vram >= 0)
		(void) close(vram);
	printf("prime_xtest: %s (%d failed)\n", fails ? "FAIL" : "PASS", fails);
	return (fails != 0);
}
