/* SPDX-License-Identifier: MIT */
/*
 * uapi_test.c -- the nouveau uAPI NVK runs on, from userland, on a GPU.
 *
 *   uapi_test [/dev/dri/renderD128]
 *
 * One pass over what Mesa's nouveau winsys and NVK do before they draw:
 * DRM_IOCTL_VERSION and DRM_CAP_SYNCOBJ_TIMELINE; GETPARAM; VM_INIT with
 * NVK's kernel reservation; a GR channel; a GART BO and a VRAM BO, each
 * created, mmapped through the BO's map_handle (the cdev's devmap) and
 * written and read back from the CPU; VM_BIND of the GART BO; EXEC of a
 * push buffer whose one method releases a semaphore into that BO; and a
 * wait on the binary and the timeline syncobj EXEC signals.  Then the
 * negative control: a wait on a timeline point nothing signals must time
 * out.  Prints one line per step and "uapi_test: PASS" last; any failing
 * step prints FAIL with errno and exits 1.
 *
 * Built against the vendored v6.18.55 nouveau_drm.h and libdrm's drm.h,
 * whose Linux _IOC encoding (linux-ioctl-compat.h) is what the cdev
 * decodes.  No libdrm library: the ioctls are called directly.
 */
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include "drm.h"
#include "nouveau_drm.h"

#define	BO_SIZE		0x10000u	/* 64 KiB: push buffer + semaphore */
#define	SEM_OFF		0x1000u		/* the semaphore, inside the GART BO */
#define	USER_VA		0x100000000ull	/* below NVK's kernel reservation */
#define	KERN_START	(1ull << 39)	/* NOUVEAU_WS_DEVICE_KERNEL_RESERVATION_START */
#define	VA_TOP		(1ull << 40)
#define	SEM_MAGIC	0x4e564b35u	/* "NVK5" */

/* Host-class methods of AMPERE_CHANNEL_GPFIFO_A (clc56f.h). */
#define	NVC56F_SEM_ADDR_LO	0x005c
#define	NVC56F_SEM_EXECUTE	0x006c
#define	SEM_EXEC_RELEASE_WFI	(0x1u | (0x1u << 20))	/* RELEASE, WFI_EN, 32BIT */

static int fails;

/* Report one step; a failure counts and keeps errno in the line. */
static int
step(const char *what, int ok)
{
	if (ok)
		printf("ok   %s\n", what);
	else {
		printf("FAIL %s: %s\n", what, strerror(errno));
		fails++;
	}
	fflush(stdout);
	return (ok);
}

/* NVC0 "incrementing" method header (nv_push.h NVC0_FIFO_PKHDR_SQ). */
static uint32_t
pkhdr_sq(int subc, int mthd, unsigned n)
{
	return ((1u << 29) | (n << 16) | ((unsigned)subc << 13) |
	    ((unsigned)mthd >> 2));
}

static int64_t
mono_ns(void)
{
	struct timespec ts;

	(void) clock_gettime(CLOCK_MONOTONIC, &ts);
	return ((int64_t)ts.tv_sec * 1000000000 + ts.tv_nsec);
}

/* GEM_NEW in domain, then mmap it at its map_handle; NULL on failure. */
static uint32_t *
bo_new_map(int fd, uint32_t domain, struct drm_nouveau_gem_new *gn,
    const char *what)
{
	char line[96];
	void *p;

	memset(gn, 0, sizeof (*gn));
	gn->info.size = BO_SIZE;
	gn->info.domain = domain | NOUVEAU_GEM_DOMAIN_MAPPABLE;
	gn->align = 0x1000;
	(void) snprintf(line, sizeof (line), "GEM_NEW %s", what);
	if (!step(line, ioctl(fd, DRM_IOCTL_NOUVEAU_GEM_NEW, gn) == 0))
		return (NULL);
	printf("     handle %u map_handle 0x%llx domain 0x%x\n",
	    gn->info.handle, (unsigned long long)gn->info.map_handle,
	    gn->info.domain);
	p = mmap(NULL, BO_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
	    (off_t)gn->info.map_handle);
	(void) snprintf(line, sizeof (line), "mmap %s BO", what);
	if (!step(line, p != MAP_FAILED))
		return (NULL);
	return (p);
}

/* CPU write then read back of a whole mapped BO. */
static void
bo_cpu_check(uint32_t *p, const char *what)
{
	char line[96];
	unsigned i, bad = 0;

	for (i = 0; i < BO_SIZE / 4; i++)
		p[i] = 0xa5000000u | i;
	for (i = 0; i < BO_SIZE / 4; i++)
		bad += p[i] != (0xa5000000u | i);
	(void) snprintf(line, sizeof (line), "%s BO CPU write/read (%u bad)",
	    what, bad);
	errno = EIO;
	(void) step(line, bad == 0);
}

/* Wait on a timeline point with an absolute timeout ms from now. */
static int
timeline_wait(int fd, uint32_t h, uint64_t point, int ms)
{
	struct drm_syncobj_timeline_wait tw;

	memset(&tw, 0, sizeof (tw));
	tw.handles = (uintptr_t)&h;
	tw.points = (uintptr_t)&point;
	tw.count_handles = 1;
	tw.timeout_nsec = mono_ns() + (int64_t)ms * 1000000;
	tw.flags = DRM_SYNCOBJ_WAIT_FLAGS_WAIT_FOR_SUBMIT;
	return (ioctl(fd, DRM_IOCTL_SYNCOBJ_TIMELINE_WAIT, &tw));
}

int
main(int argc, char **argv)
{
	const char *path = argc > 1 ? argv[1] : "/dev/dri/renderD128";
	char name[32] = "";
	struct drm_version ver;
	struct drm_get_cap cap;
	struct drm_nouveau_getparam gp;
	struct drm_nouveau_vm_init vi;
	struct drm_nouveau_channel_alloc ca;
	struct drm_nouveau_channel_free cf;
	struct drm_nouveau_gem_new gart, vram;
	struct drm_nouveau_vm_bind_op op;
	struct drm_nouveau_vm_bind vb;
	struct drm_nouveau_exec_push push;
	struct drm_nouveau_sync sig[2];
	struct drm_nouveau_exec ex;
	struct drm_syncobj_create sc_bin, sc_tl;
	struct drm_syncobj_wait sw;
	struct drm_gem_close gc;
	uint32_t *g, *v, *pb, n = 0;
	volatile uint32_t *sem;
	uint64_t sem_va = USER_VA + SEM_OFF;
	int fd, rc;

	(void) alarm(60);	/* a hang in any wait fails the run, not the host */
	fd = open(path, O_RDWR);
	if (!step("open", fd >= 0))
		return (1);

	/* The device and the caps NVK checks first. */
	memset(&ver, 0, sizeof (ver));
	ver.name = name;
	ver.name_len = sizeof (name) - 1;
	if (step("VERSION", ioctl(fd, DRM_IOCTL_VERSION, &ver) == 0))
		printf("     %s %d.%d.%d\n", name, ver.version_major,
		    ver.version_minor, ver.version_patchlevel);
	memset(&cap, 0, sizeof (cap));
	cap.capability = DRM_CAP_SYNCOBJ_TIMELINE;
	errno = ENOTSUP;
	(void) step("CAP_SYNCOBJ_TIMELINE = 1",
	    ioctl(fd, DRM_IOCTL_GET_CAP, &cap) == 0 && cap.value == 1);
	memset(&gp, 0, sizeof (gp));
	gp.param = NOUVEAU_GETPARAM_CHIPSET_ID;
	if (step("GETPARAM CHIPSET_ID",
	    ioctl(fd, DRM_IOCTL_NOUVEAU_GETPARAM, &gp) == 0))
		printf("     chipset 0x%llx\n", (unsigned long long)gp.value);
	gp.param = NOUVEAU_GETPARAM_EXEC_PUSH_MAX;
	if (step("GETPARAM EXEC_PUSH_MAX",
	    ioctl(fd, DRM_IOCTL_NOUVEAU_GETPARAM, &gp) == 0))
		printf("     push max %llu\n", (unsigned long long)gp.value);

	/* VM_INIT before any channel, as nouveau_ws_device_new. */
	vi.kernel_managed_addr = KERN_START;
	vi.kernel_managed_size = VA_TOP - KERN_START;
	if (!step("VM_INIT", ioctl(fd, DRM_IOCTL_NOUVEAU_VM_INIT, &vi) == 0))
		return (1);
	memset(&ca, 0, sizeof (ca));
	ca.fb_ctxdma_handle = ~0u;
	ca.tt_ctxdma_handle = NOUVEAU_FIFO_ENGINE_GR;
	if (!step("CHANNEL_ALLOC gr",
	    ioctl(fd, DRM_IOCTL_NOUVEAU_CHANNEL_ALLOC, &ca) == 0))
		return (1);
	printf("     channel %d\n", ca.channel);

	/* BOs and their CPU mappings: GART (system pages) and VRAM (BAR1). */
	g = bo_new_map(fd, NOUVEAU_GEM_DOMAIN_GART, &gart, "GART");
	v = bo_new_map(fd, NOUVEAU_GEM_DOMAIN_VRAM, &vram, "VRAM");
	if (g == NULL)
		return (1);
	bo_cpu_check(g, "GART");
	if (v != NULL)
		bo_cpu_check(v, "VRAM");

	/* The GART BO into the user VA range. */
	memset(&op, 0, sizeof (op));
	op.op = DRM_NOUVEAU_VM_BIND_OP_MAP;
	op.handle = gart.info.handle;
	op.addr = USER_VA;
	op.range = BO_SIZE;
	memset(&vb, 0, sizeof (vb));
	vb.op_count = 1;
	vb.op_ptr = (uintptr_t)&op;
	if (!step("VM_BIND map", ioctl(fd, DRM_IOCTL_NOUVEAU_VM_BIND, &vb) == 0))
		return (1);

	/* A push buffer that releases SEM_MAGIC into the semaphore. */
	sem = (volatile uint32_t *)((char *)g + SEM_OFF);
	*sem = 0;
	pb = g;
	pb[n++] = pkhdr_sq(0, NVC56F_SEM_ADDR_LO, 4);
	pb[n++] = (uint32_t)sem_va;
	pb[n++] = (uint32_t)(sem_va >> 32);
	pb[n++] = SEM_MAGIC;
	pb[n++] = 0;					/* PAYLOAD_HI */
	pb[n++] = pkhdr_sq(0, NVC56F_SEM_EXECUTE, 1);
	pb[n++] = SEM_EXEC_RELEASE_WFI;

	memset(&sc_bin, 0, sizeof (sc_bin));
	memset(&sc_tl, 0, sizeof (sc_tl));
	(void) step("SYNCOBJ_CREATE binary",
	    ioctl(fd, DRM_IOCTL_SYNCOBJ_CREATE, &sc_bin) == 0);
	(void) step("SYNCOBJ_CREATE timeline",
	    ioctl(fd, DRM_IOCTL_SYNCOBJ_CREATE, &sc_tl) == 0);

	/* EXEC the push and signal both syncobjs (the timeline at point 1). */
	memset(&push, 0, sizeof (push));
	push.va = USER_VA;
	push.va_len = n * 4;
	memset(sig, 0, sizeof (sig));
	sig[0].flags = DRM_NOUVEAU_SYNC_SYNCOBJ;
	sig[0].handle = sc_bin.handle;
	sig[1].flags = DRM_NOUVEAU_SYNC_TIMELINE_SYNCOBJ;
	sig[1].handle = sc_tl.handle;
	sig[1].timeline_value = 1;
	memset(&ex, 0, sizeof (ex));
	ex.channel = (uint32_t)ca.channel;
	ex.push_count = 1;
	ex.push_ptr = (uintptr_t)&push;
	ex.sig_count = 2;
	ex.sig_ptr = (uintptr_t)sig;
	if (!step("EXEC", ioctl(fd, DRM_IOCTL_NOUVEAU_EXEC, &ex) == 0))
		return (1);

	/* Both waits, then the value the GPU wrote. */
	memset(&sw, 0, sizeof (sw));
	sw.handles = (uintptr_t)&sc_bin.handle;
	sw.count_handles = 1;
	sw.timeout_nsec = mono_ns() + 5000000000ll;
	sw.flags = DRM_SYNCOBJ_WAIT_FLAGS_WAIT_FOR_SUBMIT;
	(void) step("SYNCOBJ_WAIT binary",
	    ioctl(fd, DRM_IOCTL_SYNCOBJ_WAIT, &sw) == 0);
	(void) step("SYNCOBJ_TIMELINE_WAIT point 1",
	    timeline_wait(fd, sc_tl.handle, 1, 5000) == 0);
	errno = EIO;
	if (!step("semaphore released by the GPU", *sem == SEM_MAGIC))
		printf("     semaphore 0x%08x\n", *sem);

	/* Negative control: nothing signals point 2, so the wait must time out. */
	rc = timeline_wait(fd, sc_tl.handle, 2, 200);
	printf("     point 2 wait: rc %d errno %d (%s)\n", rc, rc ? errno : 0,
	    rc ? strerror(errno) : "-");
	(void) step("negative control: unsignalled point 2 times out",
	    rc != 0 && (errno == ETIME || errno == ETIMEDOUT));

	/* Teardown in the order NVK does it. */
	op.op = DRM_NOUVEAU_VM_BIND_OP_UNMAP;
	op.handle = 0;
	(void) step("VM_BIND unmap",
	    ioctl(fd, DRM_IOCTL_NOUVEAU_VM_BIND, &vb) == 0);
	(void) munmap((void *)g, BO_SIZE);
	if (v != NULL)
		(void) munmap((void *)v, BO_SIZE);
	gc.handle = gart.info.handle;
	gc.pad = 0;
	(void) step("GEM_CLOSE GART", ioctl(fd, DRM_IOCTL_GEM_CLOSE, &gc) == 0);
	if (v != NULL) {
		gc.handle = vram.info.handle;
		(void) step("GEM_CLOSE VRAM",
		    ioctl(fd, DRM_IOCTL_GEM_CLOSE, &gc) == 0);
	}
	cf.channel = ca.channel;
	(void) step("CHANNEL_FREE",
	    ioctl(fd, DRM_IOCTL_NOUVEAU_CHANNEL_FREE, &cf) == 0);
	(void) close(fd);
	printf("uapi_test: %s (%d failed)\n", fails ? "FAIL" : "PASS", fails);
	return (fails ? 1 : 0);
}
