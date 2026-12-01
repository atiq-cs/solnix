/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * test_dmabuf_il.c -- misc/dmabuf in userland: two registered drm modules
 * and one unregistered one share the module's slot table, each through its
 * own copy of obsd_dmabuf.c and OpenBSD drm_linux.c's dma-buf functions (the
 * build cuts them unchanged into dl_cut.c), as their kernel links have them.
 * The kernel model (fd table, specfs open/last-close counting, a poisoning
 * allocator) is nvidia-drm/test/dmabuf/obsd_prelude.h's.
 *
 * The rules under test (dmabuf_il.h): a dma-buf fd of one registered driver
 * is the same dma_buf in the other; an unregistered driver can neither export
 * nor import; /dev/null, a regular file, a dma-buf minor of an unregistered
 * major and a minor naming another driver's live slot are EBADF; a sync_file
 * stays its driver's; a driver with a live file cannot unregister; the last
 * close of an fd releases the buffer exactly once, and never earlier.
 *
 * Exit 0 = every expectation held.  Each DMABUF_SABOTAGE (dmabuf.c) must make
 * it exit 1.
 */
#include "obsd_prelude.h"
#include <unistd.h>

#define	DMABUF_USERTEST
typedef unsigned long pfn_t;
#define	bzero(p, n)	memset((p), 0, (n))
#ifndef EOPNOTSUPP
#define	EOPNOTSUPP	ENOTSUP
#endif
#ifndef DTYPE_SYNC
#define	DTYPE_SYNC	9
#endif
#define	MAJ_A		300u	/* "i915" */
#define	MAJ_B		301u	/* "nouveau" */
#define	MAJ_C		302u	/* a drm module that never registers */
#define	MAJ_NULL	13u	/* /dev/null's mm driver */
#define	NFD		64
#define	NDEV		32

static int fails;
#define	EXPECT(c, ...) do {						\
	int ok_ = (c);							\
	printf("%s ", ok_ ? "PASS" : "FAIL");				\
	printf(__VA_ARGS__);						\
	printf("\n");							\
	fails += !ok_;							\
} while (0)

/* ------------------------------------------------ the kernel model */
struct tdb_freed tdb_freed[8192];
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
	(void) snprintf(buf, 64, "/pci@0,0/display@%lx", (unsigned long)dip);
	return (buf);
}

/* specfs: opens per dev_t; close(9E) runs at the last close of a dev_t. */
static struct {
	dev_t	dev;
	int	n;
} spec[NDEV];
static int cdev_open(dev_t);
static void cdev_close(dev_t);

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
	(void) fd; (void) flags;
}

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

/* An fd of some other node (or a plain file): no driver open runs. */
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

/* --------------------------------------- misc/dmabuf, unchanged */
#include "../dmabuf.c"

/* ------------------- three drm modules, each with its own copies */
#include "shim_names.h"
#define	malloc(n, type, flags)	kmem_zalloc((n), 0)
#define	free(p, type, n)	kmem_free((p), (n))

#define	DRV	A_
#include "../obsd_dmabuf.c"
int dmabuf_close(struct file *, struct proc *);
static const struct fileops dmabufops = { .fo_close = dmabuf_close };
#include "dl_cut.c"
#undef DRV

#define	DRV	B_
#include "../obsd_dmabuf.c"
int dmabuf_close(struct file *, struct proc *);
static const struct fileops dmabufops = { .fo_close = dmabuf_close };
#include "dl_cut.c"
#undef DRV

#define	DRV	C_
#include "../obsd_dmabuf.c"
int dmabuf_close(struct file *, struct proc *);
static const struct fileops dmabufops = { .fo_close = dmabuf_close };
#include "dl_cut.c"
#undef DRV
#undef malloc
#undef free

/* each driver's cdev, for its dma-buf minors (i915_illumos.c's order) */
static int
cdev_open(dev_t dev)
{
	uint32_t slot = getminor(dev) >> 16;
	struct file *fp;

	if ((getminor(dev) & 0xffu) != DMABUF_IL_KIND)
		return (ENXIO);
	switch (getmajor(dev)) {
	case MAJ_A: fp = A_obsd_file_get(slot); break;
	case MAJ_B: fp = B_obsd_file_get(slot); break;
	default: return (ENXIO);
	}
	if (fp == NULL)
		return (ENXIO);
	(void) dmabuf_il_frele(fp, curproc);
	return (0);
}

static void
cdev_close(dev_t dev)
{
	uint32_t slot = getminor(dev) >> 16;

	if ((getminor(dev) & 0xffu) != DMABUF_IL_KIND)
		return;
	if (getmajor(dev) == MAJ_A)
		A_obsd_file_lastclose(slot);
	else if (getmajor(dev) == MAJ_B)
		B_obsd_file_lastclose(slot);
}

/* ------------------------------------------------- the buffers */
struct tbuf {
	int	released;
	int	refs;		/* the exporter's GEM object references */
};

static void
tbuf_release(struct dma_buf *db)
{
	struct tbuf *b = db->priv;

	b->released++;
	b->refs--;
}

static const struct dma_buf_ops tbuf_ops = { .release = tbuf_release };

static struct dma_buf *
export_a(struct tbuf *b)
{
	struct dma_buf_export_info info = {
		.ops = &tbuf_ops, .size = 8192, .priv = b
	};
	struct dma_buf *db = A_dma_buf_export(&info);

	if (!IS_ERR(db))
		b->refs++;
	return (db);
}

static int
slot_of(int fd)
{
	return ((int)(getminor(getf(fd)->f_vnode->v_rdev) >> 16));
}

static int dev_a, dev_b, dev_c;

/* a dma-buf of A is the same dma_buf in B; released once, at the last close */
static void
case_cross(void)
{
	struct tbuf b = { 0, 0 };
	struct dma_buf *db = export_a(&b), *ia, *ib;
	int fd;

	EXPECT(!IS_ERR(db), "cross: A exports");
	fd = A_dma_buf_fd(db, O_CLOEXEC);
	EXPECT(fd >= 3, "cross: A's dma-buf fd %d", fd);
	ia = A_dma_buf_get(fd);
	ib = B_dma_buf_get(fd);
	EXPECT(ia == db, "cross: A imports its own fd");
	EXPECT(ib == db, "cross: B imports A's fd as the same dma_buf");
	if (!IS_ERR(ia))
		A_dma_buf_put(ia);
	if (!IS_ERR(ib))
		B_dma_buf_put(ib);
	EXPECT(b.released == 0, "cross: not released while the fd is open");
	EXPECT(u_close(fd) == 0 && b.released == 1 && b.refs == 0,
	    "cross: released exactly once at the last close (%d)", b.released);
}

/* two fds of one dma-buf: the second close releases it */
static void
case_two_fds(void)
{
	struct tbuf b = { 0, 0 };
	struct dma_buf *db = export_a(&b);
	int fd1 = A_dma_buf_fd(db, O_CLOEXEC), fd2;

	A_get_dma_buf(db);
	fd2 = A_dma_buf_fd(db, O_CLOEXEC);
	(void) u_close(fd1);
	EXPECT(b.released == 0, "two fds: alive after the first close");
	(void) u_close(fd2);
	EXPECT(b.released == 1, "two fds: released at the second (%d)",
	    b.released);
}

/* an unregistered driver neither exports nor sees a registered fd */
static void
case_unregistered(void)
{
	struct tbuf b = { 0, 0 }, c = { 0, 0 };
	struct dma_buf_export_info info = {
		.ops = &tbuf_ops, .size = 4096, .priv = &c
	};
	struct dma_buf *db = C_dma_buf_export(&info), *ic;
	int fd;

	EXPECT(IS_ERR(db) && PTR_ERR(db) == -ENFILE,
	    "unregistered: C's export is ENFILE");
	db = export_a(&b);
	fd = A_dma_buf_fd(db, O_CLOEXEC);
	ic = C_dma_buf_get(fd);
	EXPECT(IS_ERR(ic) && PTR_ERR(ic) == -EBADF,
	    "unregistered: C's import of A's fd is EBADF");
	(void) u_close(fd);
	EXPECT(b.released == 1, "unregistered: A's buffer released");
}

/* fds that are not a registered dma-buf: EBADF in every driver */
static void
case_not_dmabuf(void)
{
	struct tbuf b = { 0, 0 };
	struct dma_buf *db = export_a(&b), *r;
	int fd = A_dma_buf_fd(db, O_CLOEXEC);
	uint32_t s = (uint32_t)slot_of(fd);
	int fnull = u_open_other(VCHR, makedevice(MAJ_NULL, 2));
	int freg = u_open_other(VREG, 0);
	int fumaj = u_open_other(VCHR, makedevice(MAJ_C,
	    (s << 16) | DMABUF_IL_KIND));
	int falias = u_open_other(VCHR, makedevice(MAJ_B,
	    (s << 16) | DMABUF_IL_KIND));

	r = B_dma_buf_get(fnull);
	EXPECT(IS_ERR(r) && PTR_ERR(r) == -EBADF, "/dev/null is EBADF");
	r = B_dma_buf_get(freg);
	EXPECT(IS_ERR(r) && PTR_ERR(r) == -EBADF, "a regular file is EBADF");
	r = B_dma_buf_get(fumaj);
	EXPECT(IS_ERR(r) && PTR_ERR(r) == -EBADF,
	    "an unregistered major naming A's live slot %u is EBADF", s);
	r = A_dma_buf_get(falias);
	EXPECT(IS_ERR(r) && PTR_ERR(r) == -EBADF,
	    "B's major naming A's live slot %u (an alias) is EBADF in A", s);
	r = B_dma_buf_get(falias);
	EXPECT(IS_ERR(r) && PTR_ERR(r) == -EBADF,
	    "the alias is EBADF in B too");
	(void) u_close(fnull); (void) u_close(freg);
	(void) u_close(fumaj); (void) u_close(falias);
	EXPECT(b.released == 0, "not-dmabuf: A's buffer untouched");
	(void) u_close(fd);
	EXPECT(b.released == 1, "not-dmabuf: released at its own close");
}

/* a sync_file of A is A's alone */
static int sync_closed;
static int
sync_close(struct file *fp, struct proc *p)
{
	(void) fp; (void) p;
	sync_closed++;
	return (0);
}
static const struct fileops sync_ops = { .fo_close = sync_close };

static void
case_sync_file(void)
{
	struct file *fp = A_fnew(curproc), *g;
	int fd;

	fp->f_type = DTYPE_SYNC;
	fp->f_ops = &sync_ops;
	(void) A_fdalloc(curproc, 0, &fd);
	A_fdinsert(NULL, fd, 0, fp);
	g = A_fd_getfile(NULL, fd);
	EXPECT(g == fp, "sync_file: A finds its own");
	if (g != NULL)
		(void) dmabuf_il_frele(g, curproc);
	g = B_fd_getfile(NULL, fd);
	EXPECT(g == NULL, "sync_file: B does not see A's");
	if (g != NULL)
		(void) dmabuf_il_frele(g, curproc);
	(void) u_close(fd);
	EXPECT(sync_closed == 1, "sync_file: closed once");
}

/* B shares its pages; A does not: an importer pins only B's */
static pfn_t tpfns[2] = { 0x1234, 0x1235 };
static int tpins;
static int
tpin(struct file *fp, dmabuf_il_pages_t *dp)
{
	(void) fp;
	dp->dp_npages = 2;
	dp->dp_pfns = tpfns;
	tpins++;
	return (0);
}
static void
tunpin(struct file *fp, dmabuf_il_pages_t *dp)
{
	(void) fp; (void) dp;
	tpins--;
}
static const dmabuf_il_pageops_t tpageops = { tpin, tunpin };

static void
case_pages(void)
{
	struct tbuf a = { 0, 0 }, b = { 0, 0 };
	struct dma_buf_export_info info = {
		.ops = &tbuf_ops, .size = 8192, .priv = &b
	};
	struct dma_buf *da = export_a(&a), *dbb = B_dma_buf_export(&info), *g;
	int fa = A_dma_buf_fd(da, O_CLOEXEC), fb;
	dmabuf_il_pages_t dp;

	b.refs++;
	fb = B_dma_buf_fd(dbb, O_CLOEXEC);
	g = A_dma_buf_get(fb);
	EXPECT(!IS_ERR(g) && dmabuf_il_pin(g->file, &dp) == 0 &&
	    dp.dp_npages == 2 && dp.dp_pfns[1] == 0x1235 && tpins == 1,
	    "pages: A pins B's buffer and reads its pfns");
	if (!IS_ERR(g)) {
		dmabuf_il_unpin(g->file, &dp);
		A_dma_buf_put(g);
	}
	EXPECT(tpins == 0, "pages: unpinned");
	g = B_dma_buf_get(fa);
	EXPECT(!IS_ERR(g) && dmabuf_il_pin(g->file, &dp) == EOPNOTSUPP,
	    "pages: A shares no pages, B's pin is EOPNOTSUPP");
	if (!IS_ERR(g))
		B_dma_buf_put(g);
	(void) u_close(fa);
	(void) u_close(fb);
	EXPECT(a.released == 1 && b.released == 1, "pages: both released");
}

/* a driver with a live file cannot unregister; then it can, and re-attach */
static void
case_unregister(void)
{
	struct tbuf b = { 0, 0 };
	struct dma_buf *db = export_a(&b);
	int fd = A_dma_buf_fd(db, O_CLOEXEC);
	dmabuf_il_owner_t *o = A_obsd_dmabuf_owner;

	EXPECT(dmabuf_il_unregister(o) == EBUSY,
	    "unregister: EBUSY with a live dma-buf");
	(void) u_close(fd);
	EXPECT(dmabuf_il_unregister(o) == 0, "unregister: 0 once closed");
	A_obsd_dmabuf_register((dev_info_t *)&dev_a, MAJ_A, 0);
	EXPECT(A_obsd_dmabuf_owner == o, "unregister: re-attach, same entry");
}

int
main(void)
{
	int i, n = 0;

	dmabuf_usertest_init();
	A_obsd_dmabuf_register((dev_info_t *)&dev_a, MAJ_A, 0);
	B_obsd_dmabuf_register_pages((dev_info_t *)&dev_b, MAJ_B, 0, &tpageops);
	(void) dev_c;
	EXPECT(A_obsd_dmabuf_owner != NULL && B_obsd_dmabuf_owner != NULL &&
	    A_obsd_dmabuf_owner != B_obsd_dmabuf_owner, "two owners");
	case_cross();
	case_two_fds();
	case_unregistered();
	case_not_dmabuf();
	case_sync_file();
	case_pages();
	case_unregister();
	for (i = 0; i < NFD; i++)
		n += (fdt[i] != NULL || fdres[i]);
	EXPECT(n == 0, "no fd left open (%d)", n);
	EXPECT(A_obsd_dmabuf_owner->o_live == 0 &&
	    B_obsd_dmabuf_owner->o_live == 0, "no file left alive");
	EXPECT(tdb_freed_intact() == 0, "no write to freed memory");
	printf("%s: %d failed\n", fails ? "FAIL" : "PASS", fails);
	return (fails != 0);
}
