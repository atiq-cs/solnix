/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * prime_i915.c -- i915's import of another driver's dma-buf (misc/dmabuf,
 * hybrid M4 part 3) on Intel hardware, with dmabuf_xtest as the exporter:
 * the pages come from no GPU, so a host whose dGPU our nouveau can't drive
 * (arnold) still tests the import and the scanout.
 *
 *   prime_i915 import|scanout SECS|read [/dev/dri/card0] [xtest node]
 *
 * import:  i915 imports an xtest buffer (PRIME_FD_TO_HANDLE): one pin for
 *          the object's life, the same handle for a second import, no CPU
 *          mmap (MAP_DUMB refused), and after the fd and the handle close
 *          xtest's export and pin are gone.  Refusals: a hand-off one page
 *          short is EINVAL; /dev/null and an alias fd naming i915's live
 *          slot are EBADF; an i915 dumb buffer's fd is EOPNOTSUPP in xtest.
 * scanout: the first connected connector shows the imported buffer for
 *          SECS seconds (ADDFB2 XR24 LINEAR, SETCRTC), then the old CRTC is
 *          put back.  Look at the panel: eight colour bars over a grey ramp
 *          in a one-pixel white frame.  A wrong stride shears the bars,
 *          stale cache lines show as wrong 64-byte blocks.  NEG: the same
 *          buffer with I915_FORMAT_MOD_X_TILED is EINVAL, while an i915
 *          dumb buffer with X tiling still makes a framebuffer.
 * read:    GEM_PREAD of the imported object.  It has no struct pages, so
 *          i915 reads it through the GGTT (i915_gem_gtt_pread): the bytes
 *          must be the ones xtest exported, so the binding maps the right
 *          pages in the right order.
 *
 * Every mode first checks that the node is i915 (DRM_IOCTL_VERSION) and
 * ends with xtest's counts at zero (i915 frees an object from a worker, so
 * that is waited for, up to 5 s).  Run as root, with no compositor.  The
 * last line is "prime_i915 <mode>: PASS"; a failing step prints FAIL.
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
#include <xf86drm.h>
#include <xf86drmMode.h>
#include <drm_fourcc.h>
#include <i915_drm.h>

#define	XTEST_IMPORT	(('x' << 8) | 1)
#define	XTEST_ALIAS	(('x' << 8) | 2)
#define	XTEST_EXPORT	(('x' << 8) | 4)
#define	XTEST_STAT	(('x' << 8) | 5)
#define	XTEST_EXPORT_SHORT	0x1u
#define	PG		4096u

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

/* One xtest buffer imported into i915. */
struct buf {
	uint32_t	w, h, pitch;
	size_t		size;
	uint8_t		*bytes;		/* what xtest exported */
	int		fd;		/* xtest's dma-buf fd */
	uint32_t	handle;		/* i915's */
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

static void
gem_close(int dfd, uint32_t handle)
{
	struct drm_gem_close gc = { .handle = handle };

	(void) drmIoctl(dfd, DRM_IOCTL_GEM_CLOSE, &gc);
}

/* xtest's counts, or -1 each if XTEST_STAT fails */
static void
x_stat(int xfd, int *e, int *p)
{
	struct xtest_stat xs;

	*e = *p = -1;
	if (ioctl(xfd, XTEST_STAT, &xs) == 0) {
		*e = (int)xs.xs_exports;
		*p = (int)xs.xs_pins;
	}
}

/* Wait up to 5 s for xtest's counts to reach (e, p): i915's free is deferred. */
static int
x_wait(int xfd, int e, int p)
{
	int i, ce, cp;

	for (i = 0; i < 50; i++) {
		x_stat(xfd, &ce, &cp);
		if (ce == e && cp == p)
			return (1);
		(void) usleep(100000);
	}
	printf("     xtest counts: exports %d pins %d, want %d %d\n", ce, cp,
	    e, p);
	return (0);
}

/* The test picture: 8 colour bars over a grey ramp, in a white frame. */
static void
pattern(struct buf *b)
{
	static const uint32_t bar[8] = { 0xffffff, 0xffff00, 0x00ffff,
	    0x00ff00, 0xff00ff, 0xff0000, 0x0000ff, 0x000000 };
	uint32_t x, y, v;

	for (y = 0; y < b->h; y++) {
		uint32_t *row = (uint32_t *)(b->bytes + (size_t)y * b->pitch);

		for (x = 0; x < b->w; x++) {
			if (x == 0 || y == 0 || x == b->w - 1 || y == b->h - 1)
				v = 0xffffff;
			else if (y < b->h * 2 / 3)
				v = bar[x * 8 / b->w];
			else
				v = (x * 255 / b->w) * 0x010101u;
			row[x] = v;
		}
	}
}

/* xtest exports b's bytes (flags: XTEST_EXPORT_SHORT); the fd, or -1. */
static int
x_export(int xfd, const struct buf *b, uint32_t flags)
{
	struct xtest_export xe = { .xe_npages = b->size / PG,
	    .xe_src = (uint64_t)(uintptr_t)b->bytes, .xe_flags = flags };

	return (ioctl(xfd, XTEST_EXPORT, &xe) == 0 ? xe.xe_fd : -1);
}

/* A w x h XRGB8888 buffer exported by xtest and imported by i915. */
static int
buf_import(int dfd, int xfd, uint32_t w, uint32_t h, struct buf *b)
{
	char line[160];

	memset(b, 0, sizeof (*b));
	b->w = w;
	b->h = h;
	b->pitch = (w * 4 + 63) & ~63u;
	b->size = ((size_t)b->pitch * h + PG - 1) & ~(size_t)(PG - 1);
	b->fd = -1;
	if ((b->bytes = calloc(1, b->size)) == NULL)
		return (step("calloc", 0));
	pattern(b);
	b->fd = x_export(xfd, b, 0);
	(void) snprintf(line, sizeof (line), "XTEST_EXPORT %ux%u pitch %u, "
	    "%zu pages", w, h, b->pitch, b->size / PG);
	if (!step(line, b->fd >= 0))
		return (0);
	(void) snprintf(line, sizeof (line), "i915 PRIME_FD_TO_HANDLE of the "
	    "xtest buffer");
	if (!step(line, drmPrimeFDToHandle(dfd, b->fd, &b->handle) == 0))
		return (0);
	return (step("the import pinned the pages once", x_wait(xfd, 1, 1)));
}

/* Close the fd and the handle; xtest's export and pin must go. */
static void
buf_free(int dfd, int xfd, struct buf *b)
{
	if (b->fd >= 0) {
		(void) close(b->fd);
		(void) step("the handle alone keeps the buffer after close(fd)",
		    b->handle == 0 || x_wait(xfd, 1, 1));
	}
	if (b->handle != 0)
		gem_close(dfd, b->handle);
	(void) step("GEM_CLOSE: xtest's export and pin are gone",
	    x_wait(xfd, 0, 0));
	free(b->bytes);
}

/* The refusals of the sheet's step 4 and step 6. */
static void
refusals(int dfd, int xfd, const struct buf *b)
{
	struct drm_mode_create_dumb cd = { .width = 64, .height = 64,
	    .bpp = 32 };
	struct xtest_import xi;
	struct stat st;
	uint32_t h;
	int fd, nul;

	fd = x_export(xfd, b, XTEST_EXPORT_SHORT);
	errno = 0;
	(void) step("NEG a hand-off one page short: FD_TO_HANDLE is EINVAL",
	    fd >= 0 && drmPrimeFDToHandle(dfd, fd, &h) != 0 &&
	    errno == EINVAL);
	if (fd >= 0)
		(void) close(fd);
	(void) step("the refused import unpinned", x_wait(xfd, 0, 0));

	nul = open("/dev/null", O_RDWR);
	errno = 0;
	(void) step("NEG /dev/null: FD_TO_HANDLE is EBADF",
	    drmPrimeFDToHandle(dfd, nul, &h) != 0 && errno == EBADF);
	(void) close(nul);

	if (!step("i915 CREATE_DUMB", drmIoctl(dfd,
	    DRM_IOCTL_MODE_CREATE_DUMB, &cd) == 0))
		return;
	(void) step("i915 PRIME_HANDLE_TO_FD of a dumb buffer",
	    drmPrimeHandleToFD(dfd, cd.handle, DRM_CLOEXEC | DRM_RDWR,
	    &fd) == 0);
	(void) step("its own fd imports back to the same handle",
	    drmPrimeFDToHandle(dfd, fd, &h) == 0 && h == cd.handle);
	xi.xi_fd = fd;
	(void) step("NEG xtest import of an i915 dma-buf is EOPNOTSUPP",
	    ioctl(xfd, XTEST_IMPORT, &xi) == 0 && xi.xi_err == EOPNOTSUPP);
	/* the slot is the dma-buf minor's bits 31:16 (dmabuf_il.h) */
	nul = fstat(fd, &st) == 0 ? ioctl(xfd, XTEST_ALIAS,
	    (intptr_t)(minor(st.st_rdev) >> 16)) : -1;
	errno = 0;
	(void) step("NEG an alias naming i915's live slot: FD_TO_HANDLE is "
	    "EBADF", nul >= 0 && drmPrimeFDToHandle(dfd, nul, &h) != 0 &&
	    errno == EBADF);
	if (nul >= 0)
		(void) close(nul);
	(void) close(fd);
	gem_close(dfd, cd.handle);
}

/* The sheet's step 6: import, its rules, the refusals. */
static void
do_import(int dfd, int xfd)
{
	struct drm_mode_map_dumb md;
	struct buf b;
	uint32_t h2 = 0;

	if (buf_import(dfd, xfd, 1920, 1080, &b)) {
		(void) step("a second FD_TO_HANDLE gives the same handle",
		    drmPrimeFDToHandle(dfd, b.fd, &h2) == 0 &&
		    h2 == b.handle);
		(void) step("... and pins nothing more", x_wait(xfd, 1, 1));
		md.handle = b.handle;
		md.pad = 0;
		errno = 0;
		(void) step("NEG MAP_DUMB of the import is refused (NO_MMAP)",
		    drmIoctl(dfd, DRM_IOCTL_MODE_MAP_DUMB, &md) != 0);
		refusals(dfd, xfd, &b);
	}
	buf_free(dfd, xfd, &b);
}

/* ADDFB2 of handle as XR24 with the given modifier; the fb id or 0. */
static uint32_t
addfb(int dfd, uint32_t handle, uint32_t w, uint32_t h, uint32_t pitch,
    uint64_t mod)
{
	uint32_t hs[4] = { handle }, ps[4] = { pitch }, os[4] = { 0 }, fb = 0;
	uint64_t ms[4] = { mod };

	if (drmModeAddFB2WithModifiers(dfd, w, h, DRM_FORMAT_XRGB8888, hs, ps,
	    os, ms, &fb, DRM_MODE_FB_MODIFIERS) != 0)
		return (0);
	return (fb);
}

/* The first connected connector with a mode, and a CRTC its encoder has. */
static int
pick_output(int dfd, drmModeConnector **cp, uint32_t *crtcp)
{
	drmModeRes *r = drmModeGetResources(dfd);
	drmModeConnector *c;
	drmModeEncoder *e;
	int i, j;

	if (r == NULL)
		return (0);
	for (i = 0; i < r->count_connectors; i++) {
		c = drmModeGetConnector(dfd, r->connectors[i]);
		if (c == NULL || c->connection != DRM_MODE_CONNECTED ||
		    c->count_modes == 0 || c->count_encoders == 0) {
			drmModeFreeConnector(c);
			continue;
		}
		e = drmModeGetEncoder(dfd, c->encoders[0]);
		for (j = 0; e != NULL && j < r->count_crtcs; j++) {
			if (e->possible_crtcs & (1u << j)) {
				*crtcp = r->crtcs[j];
				*cp = c;
				drmModeFreeEncoder(e);
				drmModeFreeResources(r);
				return (1);
			}
		}
		drmModeFreeEncoder(e);
		drmModeFreeConnector(c);
	}
	drmModeFreeResources(r);
	return (0);
}

/* The NEGs of the sheet's step 7: tiling on an import vs on i915's own. */
static void
tiling_negs(int dfd, const struct buf *b)
{
	struct drm_mode_create_dumb cd = { .width = 1024, .height = 64,
	    .bpp = 32 };
	uint32_t fb;

	errno = 0;
	(void) step("NEG ADDFB2 of the import with X tiling is EINVAL",
	    addfb(dfd, b->handle, b->w, b->h, b->pitch,
	    I915_FORMAT_MOD_X_TILED) == 0 && errno == EINVAL);
	if (!step("i915 CREATE_DUMB 1024x64", drmIoctl(dfd,
	    DRM_IOCTL_MODE_CREATE_DUMB, &cd) == 0))
		return;
	fb = addfb(dfd, cd.handle, 1024, 64, cd.pitch,
	    I915_FORMAT_MOD_X_TILED);
	(void) step("control: an i915 dumb buffer with X tiling still makes "
	    "a framebuffer", fb != 0);
	if (fb != 0)
		(void) drmModeRmFB(dfd, fb);
	gem_close(dfd, cd.handle);
}

/* The sheet's step 7: the imported buffer on the panel for secs seconds. */
static void
do_scanout(int dfd, int xfd, unsigned secs)
{
	drmModeConnector *c = NULL;
	drmModeModeInfo *m;
	drmModeCrtc *old;
	struct buf b;
	uint32_t crtc = 0, fb;
	char line[160];

	if (!step("a connected output", pick_output(dfd, &c, &crtc)))
		return;
	m = &c->modes[0];
	if (buf_import(dfd, xfd, m->hdisplay, m->vdisplay, &b)) {
		fb = addfb(dfd, b.handle, b.w, b.h, b.pitch,
		    DRM_FORMAT_MOD_LINEAR);
		if (step("ADDFB2 of the import, XR24 LINEAR", fb != 0)) {
			old = drmModeGetCrtc(dfd, crtc);
			(void) snprintf(line, sizeof (line), "SETCRTC %u on "
			    "connector %u, %s, for %u s: LOOK AT THE PANEL",
			    crtc, c->connector_id, m->name, secs);
			if (step(line, drmModeSetCrtc(dfd, crtc, fb, 0, 0,
			    &c->connector_id, 1, m) == 0))
				(void) sleep(secs);
			if (old != NULL && old->mode_valid)
				(void) drmModeSetCrtc(dfd, crtc, old->buffer_id,
				    old->x, old->y, &c->connector_id, 1,
				    &old->mode);
			drmModeFreeCrtc(old);
			(void) drmModeRmFB(dfd, fb);
		}
		tiling_negs(dfd, &b);
	}
	buf_free(dfd, xfd, &b);
	drmModeFreeConnector(c);
}

/* The GGTT read-back: i915's view of the pages must be xtest's bytes. */
static void
do_read(int dfd, int xfd)
{
	struct drm_i915_gem_pread pr;
	uint8_t *got;
	struct buf b;

	if (buf_import(dfd, xfd, 1920, 1080, &b) &&
	    step("malloc", (got = calloc(1, b.size)) != NULL)) {
		memset(&pr, 0, sizeof (pr));
		pr.handle = b.handle;
		pr.size = b.size;
		pr.data_ptr = (uint64_t)(uintptr_t)got;
		if (step("GEM_PREAD of the import (through the GGTT)",
		    drmIoctl(dfd, DRM_IOCTL_I915_GEM_PREAD, &pr) == 0))
			(void) step("the bytes read are the bytes exported",
			    fnv(got, b.size) == fnv(b.bytes, b.size));
		free(got);
	}
	buf_free(dfd, xfd, &b);
}

int
main(int argc, char **argv)
{
	const char *mode = argc > 1 ? argv[1] : "";
	int scan = strcmp(mode, "scanout") == 0, a = scan ? 3 : 2;
	const char *node = argc > a ? argv[a] : "/dev/dri/card0";
	const char *xnode = argc > a + 1 ? argv[a + 1] :
	    "/devices/pseudo/dmabuf_xtest@0:dmabuf_xtest";
	drmVersionPtr v;
	int dfd, xfd;

	if ((!scan && strcmp(mode, "import") != 0 && strcmp(mode, "read") != 0)
	    || (scan && argc < 3)) {
		fprintf(stderr, "usage: prime_i915 import|scanout SECS|read "
		    "[card] [xtest node]\n");
		return (2);
	}
	dfd = open(node, O_RDWR);
	xfd = open(xnode, O_RDWR);
	if (!step("open the i915 node", dfd >= 0) ||
	    !step("open the xtest node", xfd >= 0))
		return (1);
	v = drmGetVersion(dfd);
	if (!step("the node is i915", v != NULL && strcmp(v->name, "i915") == 0))
		return (1);
	drmFreeVersion(v);
	(void) step("no xtest export alive before", x_wait(xfd, 0, 0));
	if (scan)
		do_scanout(dfd, xfd, (unsigned)atoi(argv[2]));
	else if (strcmp(mode, "read") == 0)
		do_read(dfd, xfd);
	else
		do_import(dfd, xfd);
	printf("prime_i915 %s: %s (%d failed)\n", mode, fails ? "FAIL" : "PASS",
	    fails);
	return (fails != 0);
}
