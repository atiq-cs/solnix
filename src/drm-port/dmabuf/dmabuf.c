/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * dmabuf.c -- misc/dmabuf: one dma-buf slot table for every drm module
 * (the interface and its rules are dmabuf/dmabuf_il.h).
 *
 * This is obsd-compat/obsd_file.c's design with the table moved out of the
 * drivers: each OpenBSD dma-buf (or sync_file) file owns a slot; its fd is an
 * illumos file_t over a spec vnode of the OWNER's node at minor
 * slot<<16 | inst<<8 | DMABUF_IL_KIND, so the fd passes over SCM_RIGHTS like
 * any fd, mmap goes to the owner's devmap, the last close to the owner's
 * close(9E), and lseek(SEEK_END) reads the owner's "Size" property.
 * References: f_count counts OpenBSD holders (FREF/FRELE).  As in OpenBSD,
 * an insert takes no reference of its own: the fd takes over the caller's,
 * and dmabuf_opens counts them.  specfs calls the owner's close(9E) once, at
 * the last close of the slot's dev_t with no mapping left, and that drops
 * them all (dmabuf_il_lastclose).
 *
 * What a registered driver may see: dmabuf_il_getfile() takes an fd of ANY
 * registered owner, and only a slot that owner created; dmabuf_il_get() and
 * dmabuf_il_lastclose() take only the caller's own slots.  Anything else
 * (an unregistered major, another kind, a regular file, /dev/null, a minor
 * naming a slot another owner holds) is NULL, which OpenBSD's dma_buf_get
 * turns into EBADF.
 */
#include <obsd_prelude.h>
#ifndef DMABUF_USERTEST
#include <sys/modctl.h>
#endif
#include <sys/id_space.h>
#include <sys/fs/snode.h>
#include "obsd_kern.h"
#include "dmabuf_il.h"

#define	DMABUF_OWNERS	8	/* registered driver instances */

/*
 * Negative controls for the build's model test (each must make it FAIL):
 *   1  a dma-buf minor of an unregistered major is taken (the wall is gone)
 *   2  a minor naming another owner's live slot is taken (an alias)
 *   3  a sync_file crosses drivers
 */
#ifndef DMABUF_SABOTAGE
#define	DMABUF_SABOTAGE	0
#endif

struct dmabuf_il_owner {
	dev_info_t	*o_dip;		/* NULL: the entry is free */
	major_t		o_major;
	int		o_inst;
	uint_t		o_live;		/* files of this owner */
	const dmabuf_il_pageops_t *o_ops;	/* NULL: pages not shared */
	char		o_path[MAXPATHLEN];	/* the node's /devices path */
};

static kmutex_t dmabuf_lock;
static id_space_t *dmabuf_ids;
static struct dmabuf_il_owner dmabuf_owner[DMABUF_OWNERS];
static struct file *dmabuf_slot[DMABUF_IL_SLOTS];
static struct dmabuf_il_owner *dmabuf_slot_owner[DMABUF_IL_SLOTS];
static uint_t dmabuf_opens[DMABUF_IL_SLOTS];	/* insert refs */

static uint32_t
dmabuf_slotof(struct file *fp)
{
	return ((uint32_t)(uintptr_t)fp->f_iflags);
}

/*
 * A driver instance's attach: its dma-buf minors live on (dip, maj, inst).
 * Registering the same (maj, inst) again (a re-attach) returns its entry.
 * NULL when DMABUF_OWNERS instances are registered: that driver's exports
 * then fail with ENFILE, as an unregistered driver's do.
 */
dmabuf_il_owner_t *
dmabuf_il_register(dev_info_t *dip, major_t maj, int inst,
    const dmabuf_il_pageops_t *ops)
{
	struct dmabuf_il_owner *o, *found = NULL, *free_o = NULL;
	int i;

	mutex_enter(&dmabuf_lock);
	for (i = 0; i < DMABUF_OWNERS; i++) {
		o = &dmabuf_owner[i];
		if (o->o_dip != NULL && o->o_major == maj &&
		    o->o_inst == inst)
			found = o;
		else if (o->o_dip == NULL && free_o == NULL)
			free_o = o;
	}
	if (found == NULL && (found = free_o) != NULL) {
		found->o_major = maj;
		found->o_inst = inst;
		found->o_live = 0;
		(void) ddi_pathname(dip, found->o_path);
	}
	if (found != NULL) {
		found->o_dip = dip;
		found->o_ops = ops;
	}
	mutex_exit(&dmabuf_lock);
	if (found == NULL)
		cmn_err(CE_WARN, "!dmabuf: no free owner for major %u inst %d",
		    maj, inst);
	return (found);
}

/* A driver's detach: EBUSY while a file it made is alive. */
int
dmabuf_il_unregister(dmabuf_il_owner_t *o)
{
	int err = 0;

	mutex_enter(&dmabuf_lock);
	if (o->o_live != 0)
		err = EBUSY;
	else
		o->o_dip = NULL;
	mutex_exit(&dmabuf_lock);
	return (err);
}

/* OpenBSD fnew(): a new file in a slot of owner o, f_count 1; NULL if none. */
struct file *
dmabuf_il_fnew(dmabuf_il_owner_t *o)
{
	struct file *fp;
	id_t id;

	if (o == NULL || (id = id_alloc_nosleep(dmabuf_ids)) == -1)
		return (NULL);
	fp = kmem_zalloc(sizeof (*fp), KM_SLEEP);
	mtx_init(&fp->f_mtx, IPL_NONE);
	fp->f_count = 1;
	fp->f_iflags = (u_int)id;	/* the slot (OpenBSD's FIF_* unused) */
	mutex_enter(&dmabuf_lock);
	dmabuf_slot[id] = fp;
	dmabuf_slot_owner[id] = o;
	o->o_live++;
	mutex_exit(&dmabuf_lock);
	return (fp);
}

/* OpenBSD FRELE: the last reference runs the owner's close (dmabuf_close). */
int
dmabuf_il_frele(struct file *fp, struct proc *p)
{
	uint32_t slot = dmabuf_slotof(fp);
	struct dmabuf_il_owner *o;
	int err = 0;

	/* under the lock, so dmabuf_il_get never revives a dying file */
	mutex_enter(&dmabuf_lock);
	if (atomic_dec_uint_nv(&fp->f_count) != 0) {
		mutex_exit(&dmabuf_lock);
		return (0);
	}
	dmabuf_slot[slot] = NULL;
	o = dmabuf_slot_owner[slot];
	dmabuf_slot_owner[slot] = NULL;
	mutex_exit(&dmabuf_lock);
	if (fp->f_ops != NULL && fp->f_ops->fo_close != NULL)
		err = fp->f_ops->fo_close(fp, p);
	mutex_enter(&dmabuf_lock);
	o->o_live--;	/* after the close: the owner's code ran until here */
	mutex_exit(&dmabuf_lock);
	id_free(dmabuf_ids, (id_t)slot);
	mutex_destroy(&fp->f_mtx);
	kmem_free(fp, sizeof (*fp));
	return (err);
}

/* slot -> file with a reference (FRELE it), or NULL; only o's own slots. */
static struct file *
dmabuf_get_locked(struct dmabuf_il_owner *o, uint32_t slot)
{
	struct file *fp;

	if (o == NULL || slot == 0 || slot >= DMABUF_IL_SLOTS)
		return (NULL);
	if ((fp = dmabuf_slot[slot]) == NULL ||
	    (dmabuf_slot_owner[slot] != o && DMABUF_SABOTAGE != 2))
		return (NULL);
	FREF(fp);
	return (fp);
}

struct file *
dmabuf_il_get(dmabuf_il_owner_t *o, uint32_t slot)
{
	struct file *fp;

	mutex_enter(&dmabuf_lock);
	fp = dmabuf_get_locked(o, slot);
	mutex_exit(&dmabuf_lock);
	return (fp);
}

/*
 * OpenBSD fdinsert, the publish step of a reserved fd number: open the
 * slot's vnode on the owner's node, wrap it in a file_t, setf() it.
 */
void
dmabuf_il_insert(int fd, int flags, struct file *fp, struct proc *p)
{
	uint32_t slot = dmabuf_slotof(fp);
	struct dmabuf_il_owner *o;
	vnode_t *vp;
	file_t *ifp;
	char path[MAXPATHLEN + 16];	/* "/devices<node>:dmabufN" */
	int err;

	mutex_enter(&dmabuf_lock);
	o = dmabuf_slot_owner[slot];
	mutex_exit(&dmabuf_lock);
	vp = makespecvp(makedevice(o->o_major,
	    (slot << 16) | ((uint32_t)o->o_inst << 8) | DMABUF_IL_KIND), VCHR);
	spec_assoc_vp_with_devi(vp, o->o_dip);
	/* specfind (segdev_create, mmap) skips shadow snodes with no v_path */
	(void) snprintf(path, sizeof (path), "/devices%s:dmabuf%u",
	    o->o_path, slot);
	vn_setpath_str(vp, path, strlen(path));
	if ((err = VOP_OPEN(&vp, FREAD | FWRITE, CRED(), NULL)) != 0 ||
	    (err = falloc(vp, FREAD | FWRITE, &ifp, NULL)) != 0) {
		/* shortcut: the OpenBSD caller cannot see this failure;
		 * the fd number is released and the export stays unreachable. */
		cmn_err(CE_WARN, "!dmabuf: slot %u open failed: %d",
		    slot, err);
		VN_RELE(vp);
		(void) dmabuf_il_frele(fp, p);	/* the fd would have owned it */
		setf(fd, NULL);
		return;
	}
	/* counted only once open: a close(9E) of this slot still running
	 * (spec_open waited for it) must not drain this fd's reference */
	mutex_enter(&dmabuf_lock);
	dmabuf_opens[slot]++;	/* the caller's reference, now the fd's */
	mutex_exit(&dmabuf_lock);
	mutex_exit(&ifp->f_tlock);
	setf(fd, ifp);
	if (flags & UF_EXCLOSE)
		f_setfd_or(fd, FD_CLOEXEC);
}

/* The registered owner of a dev_t, or NULL.  dmabuf_lock held. */
static struct dmabuf_il_owner *
dmabuf_owner_of(dev_t d)
{
	int i;

	for (i = 0; i < DMABUF_OWNERS; i++) {
		if (dmabuf_owner[i].o_dip != NULL &&
		    dmabuf_owner[i].o_major == getmajor(d) &&
		    dmabuf_owner[i].o_inst == (int)((getminor(d) >> 8) & 0xffu))
			return (&dmabuf_owner[i]);
	}
	return (NULL);
}

/*
 * OpenBSD fd_getfile for a registered caller: fd -> the file behind a
 * registered owner's dma-buf fd, or behind one of the caller's own files of
 * any type.  An unregistered caller (NULL) gets nothing, as before.
 */
struct file *
dmabuf_il_getfile(dmabuf_il_owner_t *caller, int fd)
{
	struct dmabuf_il_owner *o;
	struct file *fp = NULL, *cand;
	file_t *ifp;
	vnode_t *vp;
	minor_t m;

	if (caller == NULL || (ifp = getf(fd)) == NULL)
		return (NULL);	/* an unregistered driver sees no dma-buf */
	vp = ifp->f_vnode;
	mutex_enter(&dmabuf_lock);
	if (vp != NULL && vp->v_type == VCHR &&
	    ((m = getminor(vp->v_rdev)) & 0xffu) == DMABUF_IL_KIND) {
		o = dmabuf_owner_of(vp->v_rdev);
		if (DMABUF_SABOTAGE == 1 && o == NULL)
			o = dmabuf_slot_owner[(m >> 16) % DMABUF_IL_SLOTS];
		/*
		 * Only a dma-buf crosses drivers.  A sync_file's fence is its
		 * owner's object: another drm core would wait on it with its
		 * own code.
		 */
		cand = (m >> 16) < DMABUF_IL_SLOTS ? dmabuf_slot[m >> 16] : NULL;
		if (o != caller && cand != NULL &&
		    cand->f_type != DTYPE_DMABUF && DMABUF_SABOTAGE != 3)
			o = NULL;
		fp = dmabuf_get_locked(o, m >> 16);
	}
	mutex_exit(&dmabuf_lock);
	releasef(fd);
	return (fp);
}

/*
 * An importer's pin of a dma-buf it holds a reference to: the exporter's
 * dpo_pin.  EOPNOTSUPP when the exporter shares no pages or the file is not
 * a dma-buf (a sync_file), EINVAL for a file of no registered owner.
 */
int
dmabuf_il_pin(struct file *fp, dmabuf_il_pages_t *dp)
{
	struct dmabuf_il_owner *o;
	uint32_t slot = dmabuf_slotof(fp);

	mutex_enter(&dmabuf_lock);
	o = slot < DMABUF_IL_SLOTS && dmabuf_slot[slot] == fp ?
	    dmabuf_slot_owner[slot] : NULL;
	mutex_exit(&dmabuf_lock);
	if (o == NULL)
		return (EINVAL);
	if (o->o_ops == NULL || fp->f_type != DTYPE_DMABUF)
		return (EOPNOTSUPP);
	bzero(dp, sizeof (*dp));
	return (o->o_ops->dpo_pin(fp, dp));
}

/* Undo a dmabuf_il_pin() that returned 0. */
void
dmabuf_il_unpin(struct file *fp, dmabuf_il_pages_t *dp)
{
	struct dmabuf_il_owner *o;

	mutex_enter(&dmabuf_lock);
	o = dmabuf_slot_owner[dmabuf_slotof(fp)];
	mutex_exit(&dmabuf_lock);
	o->o_ops->dpo_unpin(fp, dp);
}

/* close(9E) of one of o's slots: every fd and mapping of it is gone. */
void
dmabuf_il_lastclose(dmabuf_il_owner_t *o, uint32_t slot, struct proc *p)
{
	struct file *fp;
	uint_t n;

	mutex_enter(&dmabuf_lock);
	if ((fp = dmabuf_get_locked(o, slot)) == NULL) {
		mutex_exit(&dmabuf_lock);
		return;
	}
	n = dmabuf_opens[slot];
	dmabuf_opens[slot] = 0;
	mutex_exit(&dmabuf_lock);
	while (n-- > 0)
		(void) dmabuf_il_frele(fp, p);
	(void) dmabuf_il_frele(fp, p);		/* dmabuf_get_locked's */
}

#ifndef DMABUF_USERTEST
static struct modlmisc dmabuf_modlmisc = {
	&mod_miscops, "solnix shared dma-buf table"
};
static struct modlinkage dmabuf_modlinkage = {
	MODREV_1, { &dmabuf_modlmisc, NULL }
};

int
_init(void)
{
	int err;

	mutex_init(&dmabuf_lock, NULL, MUTEX_DRIVER, NULL);
	dmabuf_ids = id_space_create("dmabuf", 1, DMABUF_IL_SLOTS);
	if ((err = mod_install(&dmabuf_modlinkage)) != 0) {
		id_space_destroy(dmabuf_ids);
		mutex_destroy(&dmabuf_lock);
	}
	return (err);
}

/* krtld keeps a module loaded while a dependent is; this is the backstop. */
int
_fini(void)
{
	int i, err;

	for (i = 0; i < DMABUF_OWNERS; i++) {
		if (dmabuf_owner[i].o_dip != NULL)
			return (EBUSY);
	}
	if ((err = mod_remove(&dmabuf_modlinkage)) != 0)
		return (err);
	id_space_destroy(dmabuf_ids);
	mutex_destroy(&dmabuf_lock);
	return (0);
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&dmabuf_modlinkage, mi));
}
#else
/* the userland model test calls this in place of _init */
void
dmabuf_usertest_init(void)
{
	mutex_init(&dmabuf_lock, NULL, MUTEX_DRIVER, NULL);
	dmabuf_ids = id_space_create("dmabuf", 1, DMABUF_IL_SLOTS);
}
#endif
