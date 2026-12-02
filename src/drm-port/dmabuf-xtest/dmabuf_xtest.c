/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * dmabuf_xtest.c -- a test pseudo-driver for misc/dmabuf, both an importer
 * and an exporter with no drm core.
 *
 * As an importer: XTEST_IMPORT takes a dma-buf fd, finds the file behind it
 * through misc/dmabuf (as another drm module's fd_getfile would), pins the
 * exporter's pages (dmabuf_il_pin) and returns their count and a checksum
 * (FNV-1a 64 over every byte, page by page, through the kernel's direct
 * map), then unpins.  A test compares that with the checksum of the bytes
 * it wrote through the exporter's own mapping.
 *
 * As an exporter: XTEST_EXPORT makes a dma-buf of xtest's own pages, for a
 * host whose second GPU can't export (arnold: our nouveau can't drive its
 * GTX 1050 Ti), so i915 can import pages no GPU supplied.  The file and its
 * struct dma_buf have the layout every drm module reads (obsd_kern.h's
 * struct file; the pinned OpenBSD tree's struct dma_buf, cut into
 * xtest_obsd.h by the build), with xtest's own fileops and dma_buf_ops, so
 * i915 takes its foreign-import path and nouveau its EOPNOTSUPP.
 * XTEST_STAT counts live exports and pins, to check an importer's balance.
 *
 * Its own registration makes it a driver whose major the table knows, so
 * XTEST_ALIAS (an fd over a minor of THIS driver naming another driver's
 * slot) must be refused like any alias.  Test hosts only: nothing lays it
 * in a system but a test configuration (pkgs.solnix.dmabuf-xtest).
 */
#include <sys/types.h>
#include <sys/modctl.h>
#include <sys/conf.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <sys/vnode.h>
#include <sys/fs/snode.h>
#include <sys/cred.h>
#include <sys/errno.h>
#include <sys/kmem.h>
#include <sys/vm.h>
#include <sys/x86_archext.h>
#include <vm/hat.h>
#include <vm/as.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
#include <obsd_prelude.h>
#include "dmabuf_il.h"
#include "xtest_obsd.h"

#define	XTEST_IMPORT	(('x' << 8) | 1)	/* struct xtest_import */
#define	XTEST_ALIAS	(('x' << 8) | 2)	/* int: slot -> an alias fd */
#define	XTEST_REGISTER	(('x' << 8) | 3)	/* int: 0 drop, 1 restore */
#define	XTEST_EXPORT	(('x' << 8) | 4)	/* struct xtest_export */
#define	XTEST_STAT	(('x' << 8) | 5)	/* struct xtest_stat */

struct xtest_import {
	int32_t		xi_fd;		/* in: the dma-buf fd */
	int32_t		xi_err;		/* out: 0 or the errno */
	uint64_t	xi_npages;	/* out */
	uint64_t	xi_fnv;		/* out: FNV-1a 64 of the pages */
};

struct xtest_export {
	uint64_t	xe_npages;	/* in: 1 .. XTEST_MAXPAGES */
	uint64_t	xe_src;		/* in: user address of the bytes, or 0 */
	uint32_t	xe_flags;	/* in: XTEST_EXPORT_SHORT */
	int32_t		xe_fd;		/* out: the dma-buf fd */
};
#define	XTEST_EXPORT_SHORT	0x1u	/* the hand-off is one page short */
#define	XTEST_MAXPAGES		65536u	/* 256 MiB */

struct xtest_stat {
	uint32_t	xs_exports;	/* exported buffers still alive */
	uint32_t	xs_pins;	/* pins of them not yet unpinned */
};

/*
 * One exported buffer: its file's f_data is xb_dmabuf, whose priv is the
 * buffer.  The pages are ddi_umem_alloc's (locked kernel memory, physically
 * scattered), so the hand-off has many runs, as a GART BO's has.
 */
struct xtest_buf {
	struct dma_buf		xb_dmabuf;
	caddr_t			xb_va;
	ddi_umem_cookie_t	xb_cookie;
	size_t			xb_npages;
	boolean_t		xb_short;
	pfn_t			xb_pfns[];
};

/* the direct map (kpm_enable=1 on solnix's amd64 kernels), as obsd_vm.c */
extern caddr_t hat_kpm_pfn2va(pfn_t);

static dev_info_t *xtest_dip;
static dmabuf_il_owner_t *xtest_owner;
static volatile uint32_t xtest_nexports;
static volatile uint32_t xtest_npins;

static uint64_t
xtest_fnv(const uint8_t *p, size_t n, uint64_t h)
{
	size_t i;

	for (i = 0; i < n; i++) {
		h ^= p[i];
		h *= 0x100000001b3ULL;
	}
	return (h);
}

static int
xtest_import(struct xtest_import *xi)
{
	struct file *fp;
	dmabuf_il_pages_t dp;
	uint64_t h = 0xcbf29ce484222325ULL;
	size_t i;
	int err;

	if ((fp = dmabuf_il_getfile(xtest_owner, xi->xi_fd)) == NULL)
		return (EBADF);
	if ((err = dmabuf_il_pin(fp, &dp)) == 0) {
		for (i = 0; i < dp.dp_npages; i++)
			h = xtest_fnv((uint8_t *)hat_kpm_pfn2va(dp.dp_pfns[i]),
			    PAGESIZE, h);
		xi->xi_npages = dp.dp_npages;
		xi->xi_fnv = h;
		dmabuf_il_unpin(fp, &dp);
	}
	(void) dmabuf_il_frele(fp, NULL);
	return (err);
}

/*
 * The last reference to an export's file is gone (misc/dmabuf's FRELE):
 * free it through its dma_buf_ops, in the order OpenBSD's dmabuf_close
 * uses.  Nothing can reach the buffer any more, so no lock is needed.
 */
static void
xtest_release(struct dma_buf *db)
{
	struct xtest_buf *xb = db->priv;

	ddi_umem_free(xb->xb_cookie);
	kmem_free(xb, sizeof (*xb) + xb->xb_npages * sizeof (pfn_t));
	atomic_dec_32(&xtest_nexports);
}

static int
xtest_fo_close(struct file *fp, struct proc *p)
{
	struct dma_buf *db = fp->f_data;

	(void) p;
	fp->f_data = NULL;
	db->ops->release(db);
	return (0);
}

static const struct dma_buf_ops xtest_dmabuf_ops = {
	.release = xtest_release,
};
static const struct fileops xtest_fileops = {
	.fo_close = xtest_fo_close,
};

/*
 * The page hand-off of an export (dmabuf_il.h).  The pages stay put for
 * the buffer's life, so a pin only counts.  A "short" export hands over
 * one page fewer than the buffer has, which a correct importer refuses.
 */
static int
xtest_pin(struct file *fp, dmabuf_il_pages_t *dp)
{
	struct dma_buf *db = fp->f_data;
	struct xtest_buf *xb;

	if (db == NULL || db->ops != &xtest_dmabuf_ops)
		return (EINVAL);
	xb = db->priv;
	atomic_inc_32(&xtest_npins);
	dp->dp_npages = xb->xb_short ? xb->xb_npages - 1 : xb->xb_npages;
	dp->dp_pfns = xb->xb_pfns;
	dp->dp_cookie = xb;
	return (0);
}

static void
xtest_unpin(struct file *fp, dmabuf_il_pages_t *dp)
{
	(void) fp; (void) dp;
	atomic_dec_32(&xtest_npins);
}

static const dmabuf_il_pageops_t xtest_pageops = {
	.dpo_pin = xtest_pin,
	.dpo_unpin = xtest_unpin,
};

/*
 * XTEST_EXPORT: xe_npages zeroed pages, or the caller's bytes at xe_src,
 * written back from the CPU caches (an importer may bind them uncached, as
 * i915 does, and a display engine does not snoop), then a dma-buf fd over
 * them in misc/dmabuf's table.  From the fd's insert on, the file owns the
 * buffer: its last FRELE frees it.
 */
static int
xtest_export(struct xtest_export *xe, int mode)
{
	struct xtest_buf *xb;
	struct file *fp;
	size_t n = (size_t)xe->xe_npages, len = ptob(n), i;
	int fd;

	if (n == 0 || n > XTEST_MAXPAGES ||
	    (xe->xe_flags & ~XTEST_EXPORT_SHORT) != 0)
		return (EINVAL);
	xb = kmem_zalloc(sizeof (*xb) + n * sizeof (pfn_t), KM_SLEEP);
	xb->xb_npages = n;
	xb->xb_short = (xe->xe_flags & XTEST_EXPORT_SHORT) != 0;
	xb->xb_va = ddi_umem_alloc(len, DDI_UMEM_SLEEP, &xb->xb_cookie);
	if (xe->xe_src != 0 && ddi_copyin((void *)(uintptr_t)xe->xe_src,
	    xb->xb_va, len, mode) != 0) {
		ddi_umem_free(xb->xb_cookie);
		kmem_free(xb, sizeof (*xb) + n * sizeof (pfn_t));
		return (EFAULT);
	}
	for (i = 0; i < len; i += x86_clflush_size)
		clflush_insn(xb->xb_va + i);
	mfence_insn();
	for (i = 0; i < n; i++)
		xb->xb_pfns[i] = hat_getpfnum(kas.a_hat, xb->xb_va + ptob(i));

	xb->xb_dmabuf.ops = &xtest_dmabuf_ops;
	xb->xb_dmabuf.priv = xb;
	xb->xb_dmabuf.size = len;
	xb->xb_dmabuf.attachments.next = &xb->xb_dmabuf.attachments;
	xb->xb_dmabuf.attachments.prev = &xb->xb_dmabuf.attachments;
	if ((fp = dmabuf_il_fnew(xtest_owner)) == NULL) {
		ddi_umem_free(xb->xb_cookie);
		kmem_free(xb, sizeof (*xb) + n * sizeof (pfn_t));
		return (ENFILE);
	}
	atomic_inc_32(&xtest_nexports);
	fp->f_type = DTYPE_DMABUF;
	fp->f_ops = &xtest_fileops;
	fp->f_data = &xb->xb_dmabuf;
	xb->xb_dmabuf.file = fp;
	if ((fd = ufalloc(0)) == -1) {
		(void) dmabuf_il_frele(fp, NULL);
		return (EMFILE);
	}
	/* NB: insert takes over fnew's reference, and on failure drops it
	 * and releases the fd number, which getf() then cannot find */
	dmabuf_il_insert(fd, 0, fp, NULL);
	if (getf(fd) == NULL)
		return (ENXIO);
	releasef(fd);
	xe->xe_fd = fd;
	return (0);
}

static int
xtest_open(dev_t *devp, int flag, int otyp, cred_t *cr)
{
	(void) flag;
	if (otyp != OTYP_CHR)
		return (EINVAL);
	if ((getminor(*devp) & 0xffu) == DMABUF_IL_KIND)
		return (0);	/* XTEST_ALIAS's own open, from the kernel */
	return (drv_priv(cr));
}

/*
 * The last close of a DMABUF-kind minor: an export's fds are gone, so drop
 * their references (dmabuf_il_lastclose).  For an alias naming another
 * driver's slot that is a no-op: lastclose takes only xtest's own slots.
 */
static int
xtest_close(dev_t dev, int flag, int otyp, cred_t *cr)
{
	(void) flag; (void) otyp; (void) cr;
	if ((getminor(dev) & 0xffu) == DMABUF_IL_KIND)
		dmabuf_il_lastclose(xtest_owner, getminor(dev) >> 16, NULL);
	return (0);
}

/*
 * XTEST_ALIAS: a new fd over this driver's own node at a DMABUF-kind minor
 * naming slot `arg`, as a forged node would give.  xtest_open lets such a
 * minor open (and xtest_close drops nothing for it), so specfs's counts
 * balance.
 * XTEST_REGISTER (arg 0 or 1) drops or restores xtest's registration, so
 * the same alias is an fd of an unregistered driver.
 */
static int
xtest_alias(int slot, int *rval)
{
	vnode_t *vp;
	file_t *fp;
	int fd, err;

	vp = makespecvp(makedevice(ddi_driver_major(xtest_dip),
	    ((uint32_t)slot << 16) | DMABUF_IL_KIND), VCHR);
	spec_assoc_vp_with_devi(vp, xtest_dip);
	if ((err = VOP_OPEN(&vp, FREAD, CRED(), NULL)) != 0) {
		VN_RELE(vp);
		return (err);
	}
	if ((err = falloc(vp, FREAD, &fp, &fd)) != 0) {
		(void) VOP_CLOSE(vp, FREAD, 1, 0, CRED(), NULL);
		VN_RELE(vp);
		return (err);
	}
	mutex_exit(&fp->f_tlock);
	setf(fd, fp);
	*rval = fd;
	return (0);
}

static int
xtest_ioctl(dev_t dev, int cmd, intptr_t arg, int mode, cred_t *cr,
    int *rval)
{
	struct xtest_import xi;
	struct xtest_export xe;
	struct xtest_stat xs;
	dmabuf_il_owner_t *o;
	int err;

	(void) cr;
	if ((getminor(dev) & 0xffu) == DMABUF_IL_KIND)
		return (ENOTTY);	/* an export's fd is not the control node */
	switch (cmd) {
	case XTEST_IMPORT:
		if (ddi_copyin((void *)arg, &xi, sizeof (xi), mode) != 0)
			return (EFAULT);
		xi.xi_npages = 0;
		xi.xi_fnv = 0;
		xi.xi_err = xtest_import(&xi);
		*rval = 0;
		err = ddi_copyout(&xi, (void *)arg, sizeof (xi), mode) != 0 ?
		    EFAULT : 0;
		return (err);
	case XTEST_ALIAS:
		return (xtest_alias((int)arg, rval));
	case XTEST_REGISTER:
		if (arg == 0)
			return (dmabuf_il_unregister(xtest_owner));
		/* the entry may move: an earlier one may have come free */
		if ((o = dmabuf_il_register(xtest_dip,
		    ddi_driver_major(xtest_dip), 0, &xtest_pageops)) == NULL)
			return (ENFILE);
		xtest_owner = o;
		return (0);
	case XTEST_EXPORT:
		if (ddi_copyin((void *)arg, &xe, sizeof (xe), mode) != 0)
			return (EFAULT);
		if ((err = xtest_export(&xe, mode)) != 0)
			return (err);
		*rval = 0;
		return (ddi_copyout(&xe, (void *)arg, sizeof (xe), mode) != 0 ?
		    EFAULT : 0);
	case XTEST_STAT:
		xs.xs_exports = xtest_nexports;
		xs.xs_pins = xtest_npins;
		*rval = 0;
		return (ddi_copyout(&xs, (void *)arg, sizeof (xs), mode) != 0 ?
		    EFAULT : 0);
	default:
		return (ENOTTY);
	}
}

static int
xtest_attach(dev_info_t *dip, ddi_attach_cmd_t cmd)
{
	if (cmd != DDI_ATTACH || ddi_get_instance(dip) != 0)
		return (DDI_FAILURE);
	if (ddi_create_minor_node(dip, "dmabuf_xtest", S_IFCHR, 0,
	    DDI_PSEUDO, 0) != DDI_SUCCESS)
		return (DDI_FAILURE);
	xtest_dip = dip;
	xtest_owner = dmabuf_il_register(dip, ddi_driver_major(dip), 0,
	    &xtest_pageops);
	if (xtest_owner == NULL) {
		ddi_remove_minor_node(dip, NULL);
		return (DDI_FAILURE);
	}
	return (DDI_SUCCESS);
}

static int
xtest_detach(dev_info_t *dip, ddi_detach_cmd_t cmd)
{
	if (cmd != DDI_DETACH || dmabuf_il_unregister(xtest_owner) != 0)
		return (DDI_FAILURE);
	ddi_remove_minor_node(dip, NULL);
	xtest_dip = NULL;
	return (DDI_SUCCESS);
}

static int
xtest_getinfo(dev_info_t *dip, ddi_info_cmd_t cmd, void *arg, void **res)
{
	(void) dip; (void) arg;
	switch (cmd) {
	case DDI_INFO_DEVT2DEVINFO:
		*res = xtest_dip;
		return (xtest_dip != NULL ? DDI_SUCCESS : DDI_FAILURE);
	case DDI_INFO_DEVT2INSTANCE:
		*res = (void *)0;
		return (DDI_SUCCESS);
	default:
		return (DDI_FAILURE);
	}
}

static struct cb_ops xtest_cb_ops = {
	.cb_open = xtest_open,
	.cb_close = xtest_close,
	.cb_strategy = nodev,
	.cb_print = nodev,
	.cb_dump = nodev,
	.cb_read = nodev,
	.cb_write = nodev,
	.cb_ioctl = xtest_ioctl,
	.cb_devmap = nodev,
	.cb_mmap = nodev,
	.cb_segmap = nodev,
	.cb_chpoll = nochpoll,
	.cb_prop_op = ddi_prop_op,
	.cb_str = NULL,
	.cb_flag = D_NEW | D_MP | D_64BIT,
	.cb_rev = CB_REV,
	.cb_aread = nodev,
	.cb_awrite = nodev,
};

static struct dev_ops xtest_dev_ops = {
	.devo_rev = DEVO_REV,
	.devo_getinfo = xtest_getinfo,
	.devo_identify = nulldev,
	.devo_probe = nulldev,
	.devo_attach = xtest_attach,
	.devo_detach = xtest_detach,
	.devo_reset = nodev,
	.devo_cb_ops = &xtest_cb_ops,
	.devo_quiesce = ddi_quiesce_not_needed,
};

static struct modldrv xtest_modldrv = {
	&mod_driverops, "solnix dma-buf import/export test", &xtest_dev_ops
};
static struct modlinkage xtest_modlinkage = {
	MODREV_1, { &xtest_modldrv, NULL }
};

char _depends_on[] = "misc/dmabuf";

int
_init(void)
{
	return (mod_install(&xtest_modlinkage));
}

int
_fini(void)
{
	return (mod_remove(&xtest_modlinkage));
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&xtest_modlinkage, mi));
}
