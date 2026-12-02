/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * dmabuf_xtest.c -- a test pseudo-driver for misc/dmabuf: a registered
 * importer with no drm core.  /dev/dmabuf_xtest's one ioctl takes a dma-buf
 * fd, finds the file behind it through misc/dmabuf (as another drm module's
 * fd_getfile would), pins the exporter's pages (dmabuf_il_pin) and returns
 * their count and a checksum (FNV-1a 64 over every byte, page by page,
 * through the kernel's direct map), then unpins.  A test compares that with
 * the checksum of the bytes it wrote through the exporter's own mapping.
 *
 * Its own registration makes it a driver whose major the table knows, so
 * XTEST_ALIAS (an fd over a minor of THIS driver naming another driver's
 * slot) must be refused like any alias.  Test hosts only: nothing lays it
 * in a system (pkgs.solnix.dmabuf-xtest).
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
#include <vm/hat.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
#include "dmabuf_il.h"

#define	XTEST_IMPORT	(('x' << 8) | 1)	/* struct xtest_import */
#define	XTEST_ALIAS	(('x' << 8) | 2)	/* int: slot -> an alias fd */
#define	XTEST_REGISTER	(('x' << 8) | 3)	/* int: 0 drop, 1 restore */

struct xtest_import {
	int32_t		xi_fd;		/* in: the dma-buf fd */
	int32_t		xi_err;		/* out: 0 or the errno */
	uint64_t	xi_npages;	/* out */
	uint64_t	xi_fnv;		/* out: FNV-1a 64 of the pages */
};

/* misc/dmabuf hands an importer the OpenBSD struct file; only its slot,
 * f_iflags, and nothing else of it is read here. */
struct file;
extern int dmabuf_il_frele(struct file *, struct proc *);

/* the direct map (kpm_enable=1 on solnix's amd64 kernels), as obsd_vm.c */
extern caddr_t hat_kpm_pfn2va(pfn_t);

static dev_info_t *xtest_dip;
static dmabuf_il_owner_t *xtest_owner;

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
	(void) dmabuf_il_frele(fp, curproc);
	return (err);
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

static int
xtest_close(dev_t dev, int flag, int otyp, cred_t *cr)
{
	(void) dev; (void) flag; (void) otyp; (void) cr;
	return (0);
}

/*
 * XTEST_ALIAS: a new fd over this driver's own node at a DMABUF-kind minor
 * naming slot `arg`, as a forged node would give.  xtest_open lets such a
 * minor open (and xtest_close ignores it), so specfs's counts balance.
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
	int err;

	(void) dev; (void) cr;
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
		(void) dmabuf_il_register(xtest_dip,
		    ddi_driver_major(xtest_dip), 0, NULL);
		return (0);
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
	xtest_owner = dmabuf_il_register(dip, ddi_driver_major(dip), 0, NULL);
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
	&mod_driverops, "solnix dma-buf import test", &xtest_dev_ops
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
