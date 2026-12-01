/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * obsd_dmabuf.c -- OpenBSD's struct file calls (fnew, fdinsert, fd_getfile,
 * FRELE) on misc/dmabuf's shared slot table (dmabuf_il.h), for a drm module
 * that links it in place of obsd-compat/obsd_file.c (i915, nouveau).
 *
 * The module's registration is this file's one piece of state: until
 * obsd_dmabuf_register() runs, fnew() returns NULL, so drm_linux.c's
 * dma_buf_export fails with ENFILE and the driver exports nothing.  A driver
 * must register only once its cdev serves dma-buf minors (open, close ->
 * obsd_file_lastclose, prop_op "Size"), because fdinsert opens one.
 * fd_getfile() returns the file behind a dma-buf fd of ANY registered
 * driver (drm_linux.c's dma_buf_get then checks its type), and behind a
 * sync_file fd only of this driver.  NB: so a foreign dma-buf reaches this
 * driver's gem_prime_import, which must return an error for one it cannot
 * use (dmabuf/obsd-primeimport.patch), never panic.
 */
#include <obsd_prelude.h>
#include "obsd_kern.h"
#include "dmabuf_il.h"

static dmabuf_il_owner_t *obsd_dmabuf_owner;

/* attach: this driver's dma-buf minors live on (dip, maj, inst) */
void
obsd_dmabuf_register(dev_info_t *dip, major_t maj, int inst)
{
	obsd_dmabuf_owner = dmabuf_il_register(dip, maj, inst, NULL);
}

/* the same, for a driver whose exports other drivers may import */
void
obsd_dmabuf_register_pages(dev_info_t *dip, major_t maj, int inst,
    const dmabuf_il_pageops_t *ops)
{
	obsd_dmabuf_owner = dmabuf_il_register(dip, maj, inst, ops);
}

struct file *
fnew(struct proc *p)
{
	(void) p;
	return (dmabuf_il_fnew(obsd_dmabuf_owner));
}

int
obsd_frele(struct file *fp, struct proc *p)
{
	return (dmabuf_il_frele(fp, p));
}

/* this driver's slot -> file with a reference (FRELE it), or NULL */
struct file *
obsd_file_get(uint32_t slot)
{
	return (dmabuf_il_get(obsd_dmabuf_owner, slot));
}

/* close(9E) of one of this driver's dma-buf minors */
void
obsd_file_lastclose(uint32_t slot)
{
	dmabuf_il_lastclose(obsd_dmabuf_owner, slot, curproc);
}

int
fdalloc(struct proc *p, int want, int *fdp)
{
	(void) p; (void) want;
	if ((*fdp = ufalloc(0)) == -1)
		return (EMFILE);
	return (0);
}

void
fdremove(struct filedesc *fdp, int fd)
{
	(void) fdp;
	setf(fd, NULL);
}

void
fdinsert(struct filedesc *fdp, int fd, int flags, struct file *fp)
{
	(void) fdp;
	dmabuf_il_insert(fd, flags, fp, curproc);
}

struct file *
fd_getfile(struct filedesc *fdp, int fd)
{
	(void) fdp;
	return (dmabuf_il_getfile(obsd_dmabuf_owner, fd));
}

void fdexpand(struct proc *p) { (void) p; }
void fdplock(struct filedesc *fdp) { (void) fdp; }
void fdpunlock(struct filedesc *fdp) { (void) fdp; }
