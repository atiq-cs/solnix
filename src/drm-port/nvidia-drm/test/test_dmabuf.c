/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * test_dmabuf.c -- card1's dma-buf fds (PRIME) in userland: export, import,
 * and every close and release order, against the code the module runs.
 * nvidia-drm-driver.nix builds it with -I test/dmabuf (obsd_prelude.h, the
 * kernel model) plus two files the build puts there:
 *   - obsd_file.c: obsd-compat/obsd_file.c unchanged (fnew, fdinsert,
 *     fd_getfile, obsd_frele, obsd_file_lastclose, the slot table);
 *   - dl_cut.c: OpenBSD drm_linux.c's dma-buf functions, cut by name and
 *     unchanged (dmabuf_close, dma_buf_export, dma_buf_get, dma_buf_put,
 *     dma_buf_fd, get_dma_buf, fd_install, get_unused_fd_flags,
 *     put_unused_fd).
 * nvidia_drm_dmabuf.h is the shell's own code (routing, open, close, size).
 * The cdev order around it is nvidia_drm_illumos.c's, transcribed. The GEM
 * and PRIME reference counts are transcribed from OpenBSD drm_prime.c
 * (drm_gem_prime_handle_to_fd and _to_dmabuf, export_and_register_object,
 * drm_gem_dmabuf_export and _release, drm_gem_prime_fd_to_handle, the
 * own-export path of drm_gem_prime_import_dev) and drm_gem.c (handle
 * create and put, release_handle, exported_dma_buf_free). Each GEM object
 * and each open DRM file holds the NVKMS device, as patches/0002 has it, so
 * "the dGPU can power off" is a count reaching 0.
 *
 * The rule under test: a buffer's pages go away exactly when its last
 * holder (a GEM handle, a dma-buf fd, a framebuffer being scanned out) lets
 * go. Never before: scanning out or importing freed pages is memory
 * corruption. Never after: a leak keeps the dGPU powered for the session.
 * Freed memory is poisoned and kept, so a late write shows too.
 *
 * Exit 0 = every expectation held. Each NVD_DMABUF_SABOTAGE (see
 * nvidia_drm_dmabuf.h) must make it exit 1.
 */
#include "obsd_prelude.h"
#include <signal.h>
#include <unistd.h>
#include "obsd_file.c"

int dmabuf_close(struct file *, struct proc *);
static const struct fileops dmabufops = { .fo_close = dmabuf_close };
#define	malloc(n, type, flags)	kmem_zalloc((n), 0)
#define	free(p, type, n)	kmem_free((p), (n))
#include "dl_cut.c"
#undef malloc
#undef free

#include "../../i915/i915_drmioc.h"
#include "../nvidia_drm_minor.h"
#define	NVD_DMABUF_GLUE
#include "../nvidia_drm_dmabuf.h"

#define	NVD_CTL_MINOR	0xffu
#define	MAJ_I915	300u
#define	MAJ_NVDRM	301u
#define	NFD		64
#define	NDEV		32
#define	NH		16

static int fails;

#define	EXPECT(c, ...) do {						\
	int ok_ = (c);							\
	printf("%s ", ok_ ? "PASS" : "FAIL");				\
	printf(__VA_ARGS__);						\
	printf("\n");							\
	fails += !ok_;							\
} while (0)

/* ------------------------------------------------ the kernel model */
struct tdb_freed tdb_freed[4096];
int tdb_nfreed;
struct proc tdb_proc;

void
tdb_assert_failed(const char *what)
{
	printf("FAIL assert: %s\n", what);
	exit(1);
}

void *
kmem_zalloc(size_t n, int flags)
{
	void *p = calloc(1, n != 0 ? n : 1);

	(void) flags;
	if (p == NULL)
		tdb_assert_failed("out of memory");
	return (p);
}

/* Poison the block and keep it: a late access shows as a changed byte. */
void
kmem_free(void *p, size_t n)
{
	memset(p, TDB_POISON, n);
	if (tdb_nfreed < (int)(sizeof (tdb_freed) / sizeof (tdb_freed[0]))) {
		tdb_freed[tdb_nfreed].p = p;
		tdb_freed[tdb_nfreed].n = n;
		tdb_nfreed++;
	}
}

int
tdb_freed_intact(void)
{
	int i;
	size_t j;

	for (i = 0; i < tdb_nfreed; i++)
		for (j = 0; j < tdb_freed[i].n; j++)
			if (tdb_freed[i].p[j] != TDB_POISON)
				return (-1);
	return (0);
}

void
mutex_init(void *m, void *name, int type, void *arg)
{
	(void) name; (void) type; (void) arg;
	((kmutex_t *)m)->held = 0;
}

void
mutex_destroy(void *m)
{
	if (((kmutex_t *)m)->held)
		tdb_assert_failed("mutex_destroy of a held mutex");
}

/* A second enter by the one thread is a deadlock in the kernel. */
void
mutex_enter(void *m)
{
	if (((kmutex_t *)m)->held)
		tdb_assert_failed("mutex_enter of a held mutex (deadlock)");
	((kmutex_t *)m)->held = 1;
}

void
mutex_exit(void *m)
{
	if (!((kmutex_t *)m)->held)
		tdb_assert_failed("mutex_exit of a free mutex");
	((kmutex_t *)m)->held = 0;
}

void
cmn_err(int level, const char *fmt, ...)
{
	(void) level; (void) fmt;
}

id_space_t *
id_space_create(const char *name, int lo, int hi)
{
	id_space_t *s = kmem_zalloc(sizeof (*s), 0);

	(void) name;
	s->lo = lo;
	s->hi = hi;
	s->used = kmem_zalloc((size_t)hi, 0);
	return (s);
}

int
id_alloc_nosleep(id_space_t *s)
{
	int i;

	for (i = s->lo; i < s->hi; i++) {
		if (!s->used[i]) {
			s->used[i] = 1;
			return (i);
		}
	}
	return (-1);
}

void
id_free(id_space_t *s, int id)
{
	if (id < s->lo || id >= s->hi || !s->used[id])
		tdb_assert_failed("id_free of an id not allocated");
	s->used[id] = 0;
}

char *
ddi_pathname(dev_info_t *dip, char *buf)
{
	(void) dip;
	(void) strcpy(buf, "/pseudo/nvidia_drm@0");
	return (buf);
}

/* specfs: opens per dev_t; close(9E) runs at the last close of a dev_t. */
static struct {
	dev_t	dev;
	int	n;
} spec[NDEV];
static int cdev_open(dev_t);
static void cdev_close(dev_t);
static int64_t cdev_size(dev_t);

static int *
spec_count(dev_t d)
{
	int i, free_i = -1;

	for (i = 0; i < NDEV; i++) {
		if (spec[i].n != 0 && spec[i].dev == d)
			return (&spec[i].n);
		if (spec[i].n == 0 && free_i < 0)
			free_i = i;
	}
	if (free_i < 0)
		tdb_assert_failed("spec table full");
	spec[free_i].dev = d;
	return (&spec[free_i].n);
}

vnode_t *
makespecvp(dev_t d, int type)
{
	vnode_t *v = kmem_zalloc(sizeof (*v), 0);

	v->v_type = type;
	v->v_rdev = d;
	v->v_count = 1;
	return (v);
}

void
spec_assoc_vp_with_devi(vnode_t *vp, dev_info_t *dip)
{
	(void) vp; (void) dip;
}

void
vn_setpath_str(vnode_t *vp, const char *path, size_t len)
{
	(void) vp; (void) path; (void) len;
}

int
VOP_OPEN(vnode_t **vpp, int flag, void *cr, void *ct)
{
	dev_t d = (*vpp)->v_rdev;
	int err;

	(void) flag; (void) cr; (void) ct;
	if ((err = cdev_open(d)) == 0)
		(*spec_count(d))++;
	return (err);
}

void
VN_RELE(vnode_t *vp)
{
	if (--vp->v_count == 0)
		kmem_free(vp, sizeof (*vp));
}

/* the fd table: fdres marks a number reserved (ufalloc) or in use */
static file_t *fdt[NFD];
static char fdres[NFD];
static short fdflags[NFD];

int
falloc(vnode_t *vp, int flag, file_t **fpp, int *fdp)
{
	file_t *f = kmem_zalloc(sizeof (*f), 0);

	(void) flag; (void) fdp;
	f->f_vnode = vp;
	f->f_count = 1;
	f->f_tlock.held = 1;	/* falloc returns with f_tlock held */
	*fpp = f;
	return (0);
}

int
ufalloc(int start)
{
	int i;

	(void) start;
	for (i = 3; i < NFD; i++) {
		if (fdt[i] == NULL && !fdres[i]) {
			fdres[i] = 1;
			fdflags[i] = 0;
			return (i);
		}
	}
	return (-1);
}

void
setf(int fd, file_t *f)
{
	fdt[fd] = f;
	if (f == NULL)
		fdres[fd] = 0;
}

file_t *
getf(int fd)
{
	return (fd >= 0 && fd < NFD ? fdt[fd] : NULL);
}

void
releasef(int fd)
{
	(void) fd;
}

void
f_setfd_or(int fd, short flags)
{
	fdflags[fd] |= flags;
}

/* ------------------------------------------ userland's calls on fds */
static int
u_close(int fd)
{
	file_t *f = getf(fd);
	vnode_t *vp;

	if (f == NULL)
		return (EBADF);
	fdt[fd] = NULL;
	fdres[fd] = 0;
	if (--f->f_count != 0)
		return (0);
	vp = f->f_vnode;
	if (vp->v_type == VCHR && --(*spec_count(vp->v_rdev)) == 0)
		cdev_close(vp->v_rdev);
	VN_RELE(vp);
	kmem_free(f, sizeof (*f));
	return (0);
}

static int
u_dup(int fd)
{
	file_t *f = getf(fd);
	int n = ufalloc(0);

	fdt[n] = f;
	f->f_count++;
	return (n);
}

/* lseek(fd, 0, SEEK_END): specfs's spec_size, the "Size" property */
static int64_t
u_size(int fd)
{
	file_t *f = getf(fd);

	if (f == NULL || f->f_vnode->v_type != VCHR)
		return (-1);
	return (cdev_size(f->f_vnode->v_rdev));
}

/* An fd of another driver's node (i915's dma-buf minor) or a plain file. */
static int
u_open_other(int type, dev_t d)
{
	vnode_t *vp = makespecvp(d, type);
	file_t *f;
	int fd = ufalloc(0);

	if (type == VCHR)
		(*spec_count(d))++;
	(void) falloc(vp, FREAD, &f, NULL);
	mutex_exit(&f->f_tlock);
	setf(fd, f);
	return (fd);
}

static int
fds_open(void)
{
	int i, n = 0;

	for (i = 0; i < NFD; i++)
		n += (fdt[i] != NULL || fdres[i]);
	return (n);
}

/* ---------------- the shell's cdev (nvidia_drm_illumos.c), transcribed */
static int
cdev_open(dev_t dev)
{
	minor_t m = getminor(dev);

	if (getmajor(dev) != MAJ_NVDRM || m == NVD_CTL_MINOR)
		return (ENXIO);
	if (nvd_minor_is_dmabuf(m))
		return (nvd_dmabuf_open(I915_IL_CLONE(m)));
	/* the DRM path: nvd_gpu() finds no GPU behind instance 0 */
	return (nvd_minor_gpu(m, 1) < 0 ? ENXIO : EINVAL);
}

static void
cdev_close(dev_t dev)
{
	minor_t m = getminor(dev);

	if (getmajor(dev) != MAJ_NVDRM || m == NVD_CTL_MINOR)
		return;
	if (nvd_minor_is_dmabuf(m))
		nvd_dmabuf_close(I915_IL_CLONE(m));
	/* else the DRM path: nvd_gpu() == NULL, ENXIO, nothing drained */
}

static int64_t
cdev_size(dev_t dev)
{
	minor_t m = getminor(dev);

	if (getmajor(dev) == MAJ_NVDRM && nvd_minor_is_dmabuf(m))
		return (nvd_dmabuf_size(I915_IL_CLONE(m)));
	return (-1);
}

/* --------------------------- GEM and PRIME (OpenBSD drm), transcribed */
struct tdev {
	int	nvkms;		/* NVKMS device holders (patches/0002) */
	int	refs;		/* drm_device kref */
};
struct tgem {
	struct tdev	*dev;
	int		refcount, handle_count;
	struct dma_buf	*dma_buf;
	unsigned char	*pages;
	size_t		size;
	unsigned char	pat;
};
struct tmember {
	struct dma_buf	*db;
	uint32_t	h;
};
struct tfile {
	struct tdev	*dev;
	struct tgem	*obj[NH];
	struct tmember	pm[NH];
};
/* A framebuffer on a CRTC: the engine scans the pages it was given. */
struct tfb {
	struct tgem	*o;
	unsigned char	*scan;
	size_t		n;
	unsigned char	pat;
};

static struct tdev gpu = { 0, 1 };
static int nlive;	/* GEM objects not freed */

static void
gem_get(struct tgem *o)
{
	o->refcount++;
}

static void
gem_put(struct tgem *o)
{
	if (--o->refcount > 0)
		return;
	if (o->refcount < 0)
		tdb_assert_failed("GEM object put below zero");
	nlive--;
	o->dev->nvkms--;
	kmem_free(o->pages, o->size);
	kmem_free(o, sizeof (*o));
}

/* drm_gem_handle_create_tail: the first handle holds the object */
static uint32_t
handle_create(struct tfile *f, struct tgem *o)
{
	uint32_t h;

	if (o->handle_count++ == 0)
		gem_get(o);
	for (h = 1; h < NH; h++) {
		if (f->obj[h] == NULL) {
			f->obj[h] = o;
			return (h);
		}
	}
	tdb_assert_failed("handle table full");
	return (0);
}

/* drm_gem_object_handle_put_unlocked + exported_dma_buf_free */
static void
handle_put(struct tgem *o)
{
	if (--o->handle_count != 0)
		return;
	if (o->dma_buf != NULL) {
		dma_buf_put(o->dma_buf);
		o->dma_buf = NULL;
	}
	gem_put(o);
}

static uint32_t
dumb_create(struct tfile *f, size_t size, unsigned char pat)
{
	struct tgem *o = kmem_zalloc(sizeof (*o), 0);
	uint32_t h;

	o->dev = f->dev;
	o->refcount = 1;
	o->size = size;
	o->pat = pat;
	o->pages = kmem_zalloc(size, 0);
	memset(o->pages, pat, size);
	nlive++;
	o->dev->nvkms++;
	h = handle_create(f, o);
	gem_put(o);		/* the handle holds it now */
	return (h);
}

static void
prime_add(struct tfile *f, struct dma_buf *db, uint32_t h)
{
	int i;

	get_dma_buf(db);
	for (i = 0; i < NH; i++) {
		if (f->pm[i].db == NULL) {
			f->pm[i].db = db;
			f->pm[i].h = h;
			return;
		}
	}
	tdb_assert_failed("prime table full");
}

static struct dma_buf *
prime_by_handle(struct tfile *f, uint32_t h)
{
	int i;

	for (i = 0; i < NH; i++)
		if (f->pm[i].db != NULL && f->pm[i].h == h)
			return (f->pm[i].db);
	return (NULL);
}

static int
prime_handle_of(struct tfile *f, struct dma_buf *db, uint32_t *hp)
{
	int i;

	for (i = 0; i < NH; i++) {
		if (f->pm[i].db == db) {
			*hp = f->pm[i].h;
			return (0);
		}
	}
	return (-ENOENT);
}

static void
prime_remove_handle(struct tfile *f, uint32_t h)
{
	int i;

	for (i = 0; i < NH; i++) {
		if (f->pm[i].db != NULL && f->pm[i].h == h) {
			dma_buf_put(f->pm[i].db);
			f->pm[i].db = NULL;
		}
	}
}

/* DRM_IOCTL_GEM_CLOSE: drm_gem_object_release_handle */
static void
gem_close(struct tfile *f, uint32_t h)
{
	struct tgem *o = f->obj[h];

	f->obj[h] = NULL;
	prime_remove_handle(f, h);
	handle_put(o);
}

/* drm_gem_dmabuf_release: the export's object and device references */
static void
gem_dmabuf_release(struct dma_buf *db)
{
	struct tgem *o = db->priv;
	struct tdev *dev = o->dev;

	gem_put(o);
	dev->refs--;
}

static const struct dma_buf_ops tdb_prime_ops = {
	.release = gem_dmabuf_release
};

/* drm_gem_prime_export -> drm_gem_dmabuf_export */
static struct dma_buf *
gem_export(struct tgem *o)
{
	struct dma_buf_export_info info = {
		.ops = &tdb_prime_ops, .size = o->size, .priv = o
	};
	struct dma_buf *db = dma_buf_export(&info);

	if (IS_ERR(db))
		return (db);
	o->dev->refs++;
	gem_get(o);
	return (db);
}

/* drm_gem_prime_handle_to_dmabuf with export_and_register_object */
static struct dma_buf *
handle_to_dmabuf(struct tfile *f, uint32_t h)
{
	struct tgem *o = f->obj[h];
	struct dma_buf *db;

	if (o == NULL)
		return (ERR_PTR(-ENOENT));
	gem_get(o);
	if ((db = prime_by_handle(f, h)) != NULL) {
		get_dma_buf(db);
		goto out;
	}
	if (o->dma_buf != NULL) {
		db = o->dma_buf;
		get_dma_buf(db);
	} else {
		db = gem_export(o);
		if (IS_ERR(db))
			goto out;
		o->dma_buf = db;
		get_dma_buf(db);
	}
	prime_add(f, db, h);
out:
	gem_put(o);
	return (db);
}

/* DRM_IOCTL_PRIME_HANDLE_TO_FD: drm_gem_prime_handle_to_fd */
static int
handle_to_fd(struct tfile *f, uint32_t h, int *fdp)
{
	int fd = get_unused_fd_flags(O_CLOEXEC);
	struct dma_buf *db;

	if (fd < 0)
		return (fd);
	db = handle_to_dmabuf(f, h);
	if (IS_ERR(db)) {
		put_unused_fd(fd);
		return (PTR_ERR(db));
	}
	fd_install(fd, db->file);
	*fdp = fd;
	return (0);
}

/* DRM_IOCTL_PRIME_FD_TO_HANDLE: drm_gem_prime_fd_to_handle */
static int
fd_to_handle(struct tfile *f, int fd, uint32_t *hp)
{
	struct dma_buf *db = dma_buf_get(fd);
	struct tgem *o;

	if (IS_ERR(db))
		return (PTR_ERR(db));
	if (prime_handle_of(f, db, hp) == 0)
		goto out;
	/* drm_gem_prime_import_dev: its non-own branch panics (notyet) */
	if (db->ops != &tdb_prime_ops ||
	    ((struct tgem *)db->priv)->dev != f->dev)
		tdb_assert_failed("a foreign dma-buf reached the import panic");
	o = db->priv;
	gem_get(o);
	if (o->dma_buf == NULL) {
		o->dma_buf = db;
		get_dma_buf(db);
	} else if (o->dma_buf != db) {
		tdb_assert_failed("object exported twice");
	}
	*hp = handle_create(f, o);
	gem_put(o);
	prime_add(f, db, *hp);
out:
	dma_buf_put(db);
	return (0);
}

/* open(2) of card1 and the last close: drm_release drops every handle */
static void
file_open(struct tfile *f)
{
	memset(f, 0, sizeof (*f));
	f->dev = &gpu;
	gpu.nvkms++;
}

static void
file_close(struct tfile *f)
{
	uint32_t h;
	int i, left = 0;

	for (h = 1; h < NH; h++)
		if (f->obj[h] != NULL)
			gem_close(f, h);
	for (i = 0; i < NH; i++)
		left += (f->pm[i].db != NULL);
	EXPECT(left == 0, "drm file close: no PRIME member left (%d)", left);
	f->dev->nvkms--;
}

static void
fb_create(struct tfb *fb, struct tfile *f, uint32_t h)
{
	fb->o = f->obj[h];
	gem_get(fb->o);
	fb->scan = fb->o->pages;
	fb->n = fb->o->size;
	fb->pat = fb->o->pat;
}

static int
fb_scanout_ok(const struct tfb *fb)
{
	size_t i;

	for (i = 0; i < fb->n; i++)
		if (fb->scan[i] != fb->pat)
			return (0);
	return (1);
}

static void
fb_rm(struct tfb *fb)
{
	gem_put(fb->o);
	fb->o = NULL;
}

/* What an importer of fd sees: lseek's size, and the buffer behind it. */
static int
fd_shows(int fd, size_t size, unsigned char pat)
{
	struct dma_buf *db;
	struct tgem *o;
	int ok;

	if (u_size(fd) != (int64_t)size)
		return (0);
	db = dma_buf_get(fd);
	if (IS_ERR(db))
		return (0);
	o = db->priv;
	/* a freed object reads TDB_POISON as its pat: no page access then */
	ok = db->size == size && o->pat == pat && o->pages[0] == pat &&
	    o->pages[size - 1] == pat;
	dma_buf_put(db);
	return (ok);
}

static int
slots_live(void)
{
	struct file *fp;
	uint32_t s;
	int n = 0;

	for (s = 1; s < OBSD_FILE_SLOTS; s++) {
		if ((fp = obsd_file_get(s)) != NULL) {
			n++;
			FRELE(fp, curproc);
		}
	}
	return (n);
}

static void
expect_clean(const char *s)
{
	int i, spec_left = 0;

	for (i = 0; i < NDEV; i++)
		spec_left += spec[i].n;
	EXPECT(nlive == 0, "%s: every buffer released (%d live)", s, nlive);
	EXPECT(gpu.nvkms == 0, "%s: NVKMS device unheld, dGPU can power off "
	    "(%d holders)", s, gpu.nvkms);
	EXPECT(gpu.refs == 1, "%s: drm_device refs back to 1 (%d)", s,
	    gpu.refs);
	EXPECT(slots_live() == 0, "%s: no dma-buf slot left (%d)", s,
	    slots_live());
	EXPECT(fds_open() == 0 && spec_left == 0, "%s: no fd and no device "
	    "open left (%d, %d)", s, fds_open(), spec_left);
}

/* ------------------------------------------------------------ cases */
#define	SZ_A	8192u
#define	SZ_B	12288u

/* BE 60's module never registered: every export fails, nothing leaks. */
static void
case_unregistered(void)
{
	struct tfile f;
	uint32_t h;
	int fd = -1, e;

	file_open(&f);
	h = dumb_create(&f, SZ_A, 0x11);
	e = handle_to_fd(&f, h, &fd);
	EXPECT(e == -ENFILE, "unregistered: HANDLE_TO_FD fails (ENFILE) "
	    "(%d)", e);
	EXPECT(fds_open() == 0, "unregistered: the fd number is given back");
	file_close(&f);
	expect_clean("unregistered");
}

/* export, close the fd, then the handle */
static void
case_fd_first(void)
{
	struct tfile f;
	uint32_t h;
	int fd = -1;

	file_open(&f);
	h = dumb_create(&f, SZ_A, 0x11);
	EXPECT(handle_to_fd(&f, h, &fd) == 0 && fd >= 0,
	    "fd-first: HANDLE_TO_FD gives an fd (%d)", fd);
	EXPECT(fd_shows(fd, SZ_A, 0x11),
	    "fd-first: the fd is the buffer (size by lseek, pages)");
	EXPECT(fd >= 0 && (fdflags[fd] & FD_CLOEXEC),
	    "fd-first: the fd is close-on-exec");
	(void) u_close(fd);
	EXPECT(nlive == 1, "fd-first: the handle still holds the buffer");
	gem_close(&f, h);
	EXPECT(nlive == 0, "fd-first: released at the handle's close");
	file_close(&f);
	expect_clean("fd-first");
}

/* export, close the handle, the fd still holds the buffer */
static void
case_handle_first(void)
{
	struct tfile f;
	uint32_t h;
	int fd = -1;

	file_open(&f);
	h = dumb_create(&f, SZ_A, 0x22);
	(void) handle_to_fd(&f, h, &fd);
	gem_close(&f, h);
	EXPECT(nlive == 1, "handle-first: the fd still holds the buffer");
	EXPECT(fd_shows(fd, SZ_A, 0x22),
	    "handle-first: the fd still is the buffer, pages intact");
	file_close(&f);
	EXPECT(fd_shows(fd, SZ_A, 0x22),
	    "handle-first: and after the DRM file's close");
	EXPECT(gpu.nvkms == 1, "handle-first: the buffer holds the dGPU");
	(void) u_close(fd);
	expect_clean("handle-first");
}

/* a framebuffer scanned out past every close: pages live until it goes */
static void
case_scanout(void)
{
	struct tfile f;
	struct tfb fb;
	uint32_t h;
	int fd = -1;

	file_open(&f);
	h = dumb_create(&f, SZ_B, 0x33);
	fb_create(&fb, &f, h);
	(void) handle_to_fd(&f, h, &fd);
	(void) u_close(fd);
	gem_close(&f, h);
	EXPECT(nlive == 1 && fb_scanout_ok(&fb),
	    "scanout: fd and handle closed, the CRTC scans intact pages");
	fb_rm(&fb);
	EXPECT(nlive == 0, "scanout: released when the framebuffer goes");
	file_close(&f);
	expect_clean("scanout");
}

/* card1 -> card1: the same file gets its handle back, another a new one */
static void
case_self_import(void)
{
	struct tfile f1, f2;
	uint32_t h, h1 = 0, h2 = 0;
	int fd = -1, e1, e2;

	file_open(&f1);
	file_open(&f2);
	h = dumb_create(&f1, SZ_A, 0x44);
	(void) handle_to_fd(&f1, h, &fd);
	e1 = fd_to_handle(&f1, fd, &h1);
	EXPECT(e1 == 0 && h1 == h, "self-import: same file, same handle "
	    "(%d, %u)", e1, h1);
	e2 = fd_to_handle(&f2, fd, &h2);
	EXPECT(e2 == 0 && h2 != 0 && f2.obj[h2] == f1.obj[h],
	    "self-import: other file, a handle to the same object (%d)", e2);
	file_close(&f1);
	(void) u_close(fd);
	EXPECT(nlive == 1 && f2.obj[h2]->pages[0] == 0x44,
	    "self-import: the importer still holds intact pages");
	gem_close(&f2, h2);
	file_close(&f2);
	expect_clean("self-import");
}

/* two exports of one handle (two vnodes, one slot) and a dup(2) */
static void
case_two_fds(void)
{
	struct tfile f;
	uint32_t h;
	int fd1 = -1, fd2 = -1, fd3;

	file_open(&f);
	h = dumb_create(&f, SZ_A, 0x55);
	(void) handle_to_fd(&f, h, &fd1);
	(void) handle_to_fd(&f, h, &fd2);
	fd3 = u_dup(fd2);
	gem_close(&f, h);
	(void) u_close(fd1);
	EXPECT(fd_shows(fd2, SZ_A, 0x55) && fd_shows(fd3, SZ_A, 0x55),
	    "two-fds: one closed, the others still are the buffer");
	(void) u_close(fd2);
	EXPECT(fd_shows(fd3, SZ_A, 0x55), "two-fds: the dup still is it");
	(void) u_close(fd3);
	EXPECT(nlive == 0, "two-fds: released at the last fd's close");
	file_close(&f);
	expect_clean("two-fds");
}

/* a freed slot is reused: an old fd must never show the new buffer */
static void
case_slot_reuse(void)
{
	struct tfile f;
	uint32_t ha, hb;
	int fa = -1, fb = -1;

	file_open(&f);
	ha = dumb_create(&f, SZ_A, 0x66);
	(void) handle_to_fd(&f, ha, &fa);
	gem_close(&f, ha);
	hb = dumb_create(&f, SZ_B, 0x77);
	(void) handle_to_fd(&f, hb, &fb);
	EXPECT(fd_shows(fa, SZ_A, 0x66), "slot-reuse: fd A is still A");
	EXPECT(fd_shows(fb, SZ_B, 0x77), "slot-reuse: fd B is B");
	(void) u_close(fa);
	EXPECT(fd_shows(fb, SZ_B, 0x77) && nlive == 1,
	    "slot-reuse: A released, B intact");
	(void) u_close(fb);
	gem_close(&f, hb);
	file_close(&f);
	expect_clean("slot-reuse");
}

/* i915's dma-buf fds and plain files never reach nvidia-drm's import */
static void
case_foreign(void)
{
	struct tfile f;
	uint32_t h = 0, hx;
	int fi, fr, fx = -1, e;

	file_open(&f);
	/* a live export, so the i915 fd below names a slot that holds a buffer */
	hx = dumb_create(&f, SZ_A, 0x11);
	EXPECT(handle_to_fd(&f, hx, &fx) == 0 && fx >= 0,
	    "foreign: HANDLE_TO_FD gives an fd (%d)", fx);
	fi = u_open_other(VCHR, makedevice(MAJ_I915, I915_IL_MINOR(0,
	    I915_IL_DMABUF, I915_IL_CLONE(getminor(getf(fx)->f_vnode->v_rdev)))));
	e = fd_to_handle(&f, fi, &h);
	EXPECT(e == -EBADF, "foreign: an i915 dma-buf fd is EBADF (%d)", e);
	fr = u_open_other(VREG, 0);
	e = fd_to_handle(&f, fr, &h);
	EXPECT(e == -EBADF, "foreign: a plain file is EBADF (%d)", e);
	e = fd_to_handle(&f, 40, &h);
	EXPECT(e == -EBADF, "foreign: a closed fd is EBADF (%d)", e);
	(void) u_close(fi);
	(void) u_close(fr);
	(void) u_close(fx);
	gem_close(&f, hx);
	file_close(&f);
	expect_clean("foreign");
}

/* Only dma-buf minors take the dma-buf path; card1's nodes never do. */
static void
case_route(void)
{
	EXPECT(!nvd_minor_is_dmabuf(nvd_minor(1, 0, I915_IL_CARD)),
	    "route: card1 is a DRM node");
	EXPECT(!nvd_minor_is_dmabuf(nvd_minor(1, 0, I915_IL_RENDER)),
	    "route: renderD129 is a DRM node");
	EXPECT(!nvd_minor_is_dmabuf(I915_IL_MINOR(1, I915_IL_CARD, 7)),
	    "route: a card1 clone is a DRM file");
	EXPECT(!nvd_minor_is_dmabuf(NVD_CTL_MINOR), "route: ctl is not");
	EXPECT(nvd_minor_is_dmabuf(I915_IL_MINOR(0, I915_IL_DMABUF, 5)),
	    "route: slot 5's minor is a dma-buf");
}

/* A fault here is a dereference of freed (poisoned) memory. */
static void
on_fault(int sig)
{
	static const char m[] = "FAIL fault: use of freed memory\nFAIL\n";

	(void) sig;
	(void) write(1, m, sizeof (m) - 1);
	_exit(1);
}

int
main(void)
{
	static int dip;

	setvbuf(stdout, NULL, _IONBF, 0);
	(void) signal(SIGSEGV, on_fault);
	(void) signal(SIGBUS, on_fault);
	case_route();
	case_unregistered();
	obsd_dmabuf_register((dev_info_t *)&dip, MAJ_NVDRM, 0);
	case_fd_first();
	case_handle_first();
	case_scanout();
	case_self_import();
	case_two_fds();
	case_slot_reuse();
	case_foreign();
	EXPECT(tdb_freed_intact() == 0, "no write to freed memory");
	printf("%s: %d failure(s)\n", fails ? "FAIL" : "PASS", fails);
	return (fails != 0);
}
