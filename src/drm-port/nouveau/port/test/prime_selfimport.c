/* SPDX-License-Identifier: MIT */
/*
 * prime_selfimport.c -- the same-device PRIME round-trip smithay's DrmCompositor
 * needs on card1 (nouveau), and that cosmic-comp fails on solnix-97.
 *
 *   prime_selfimport [node]        (default /dev/dri/renderD129)
 *
 * smithay renders every output's frame into a GBM scanout buffer, then imports
 * that buffer's dma-buf back as an EGLImage to render into it.  On nouveau the
 * importer is NVK (zink), whose winsys does drmPrimeFDToHandle(dev->fd, fd)
 * (Mesa nouveau_bo.c nouveau_ws_bo_from_dma_buf).  That ioctl is failing with
 * EOPNOTSUPP ("Operation not supported on transport endpoint", errno 122) on
 * nouveau, which stops the card1 output from ever initialising.
 *
 * This probe is that one ioctl, with nothing else in the way: create a dumb BO
 * on the node, PRIME-export it to a dma-buf fd (DRM_IOCTL_PRIME_HANDLE_TO_FD),
 * then import the SAME fd back on the SAME node (DRM_IOCTL_PRIME_FD_TO_HANDLE).
 * A same-device import must return a handle; the OpenBSD drm core's
 * drm_gem_prime_import_dev has a shortcut (drm_gem_is_prime_exported_dma_buf)
 * that returns the original object for a buffer this device exported, so no
 * driver import runs.  If it instead returns EOPNOTSUPP, the shortcut did not
 * fire and the import fell to the illumos blanket-refuse stub
 * (dmabuf/obsd-primeimport.patch) -- the bug.
 *
 * Exit 0 and "prime_selfimport: PASS" when the import returns a handle; exit 1
 * and the errno otherwise.  Run on lixi with a nouveau BE bound (dGPU up).
 */
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>

#include <drm/drm.h>
#include <drm/drm_mode.h>

/* The two PRIME ioctls (drm.h names; defined here in case the uapi lags). */
#ifndef DRM_IOCTL_PRIME_HANDLE_TO_FD
#define	DRM_IOCTL_PRIME_HANDLE_TO_FD \
	DRM_IOWR(0x2d, struct drm_prime_handle)
#endif
#ifndef DRM_IOCTL_PRIME_FD_TO_HANDLE
#define	DRM_IOCTL_PRIME_FD_TO_HANDLE \
	DRM_IOWR(0x2e, struct drm_prime_handle)
#endif

/* Retry on EINTR, as libdrm's drmIoctl does. */
static int
retry_ioctl(int fd, unsigned long req, void *arg)
{
	int r;

	do {
		r = ioctl(fd, (int)req, arg);
	} while (r == -1 && (errno == EINTR || errno == EAGAIN));
	return (r);
}

int
main(int argc, char **argv)
{
	const char *node = argc > 1 ? argv[1] : "/dev/dri/renderD129";
	struct drm_mode_create_dumb cd;
	struct drm_prime_handle exp, imp;
	struct drm_mode_destroy_dumb dd;
	int fd;

	fd = open(node, O_RDWR | O_CLOEXEC);
	if (fd < 0) {
		fprintf(stderr, "prime_selfimport: open %s: %s\n",
		    node, strerror(errno));
		return (1);
	}

	/* A small dumb BO: the simplest GEM object the node can PRIME-export. */
	memset(&cd, 0, sizeof (cd));
	cd.width = 64;
	cd.height = 64;
	cd.bpp = 32;
	if (retry_ioctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &cd) != 0) {
		fprintf(stderr, "prime_selfimport: CREATE_DUMB: %s\n",
		    strerror(errno));
		return (1);
	}

	/* Export the BO as a dma-buf fd (gbm_bo_get_fd's ioctl). */
	memset(&exp, 0, sizeof (exp));
	exp.handle = cd.handle;
	exp.flags = DRM_CLOEXEC | DRM_RDWR;
	if (retry_ioctl(fd, DRM_IOCTL_PRIME_HANDLE_TO_FD, &exp) != 0) {
		fprintf(stderr, "prime_selfimport: HANDLE_TO_FD: %s\n",
		    strerror(errno));
		return (1);
	}

	/* Import the SAME fd back on the SAME node: the failing step. */
	memset(&imp, 0, sizeof (imp));
	imp.fd = exp.fd;
	if (retry_ioctl(fd, DRM_IOCTL_PRIME_FD_TO_HANDLE, &imp) != 0) {
		fprintf(stderr,
		    "prime_selfimport: FD_TO_HANDLE: %s (errno %d)\n",
		    strerror(errno), errno);
		fprintf(stderr, "prime_selfimport: FAIL -- the same-device "
		    "import shortcut did not fire; nouveau refused its own "
		    "dma-buf.  This is the cosmic-comp card1 blocker.\n");
		return (1);
	}

	printf("prime_selfimport: PASS (handle %u -> fd %d -> handle %u)\n",
	    cd.handle, exp.fd, imp.handle);

	memset(&dd, 0, sizeof (dd));
	dd.handle = cd.handle;
	(void) retry_ioctl(fd, DRM_IOCTL_MODE_DESTROY_DUMB, &dd);
	(void) close(exp.fd);
	(void) close(fd);
	return (0);
}
