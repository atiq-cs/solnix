/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * dmabuf_il.h -- the interface of misc/dmabuf (src/drm-port/dmabuf), the one
 * dma-buf slot table that every drm module registered with it shares.
 *
 * Each drm module links its own copy of OpenBSD's drm core, so a dma-buf
 * made by one module is invisible to another unless the table that maps an
 * fd back to its OpenBSD struct file lives outside both.  misc/dmabuf is that
 * table.  A driver registers its node (dip, major, instance) once at attach;
 * its exports become fds over a spec vnode of ITS node at minor
 * slot<<16 | inst<<8 | DMABUF_IL_KIND, and any registered driver's
 * dmabuf_il_getfile() finds the file behind such an fd.  The struct file and
 * struct dma_buf are the exporter's: their f_ops and dma_buf ops point into
 * the exporter's code, which therefore stays loaded while any file of its
 * lives (dmabuf_il_unregister() refuses, and drm_gem_dmabuf_export holds the
 * exporter's drm device).
 *
 * dmabuf/obsd_dmabuf.c turns these calls into the OpenBSD names
 * drm_linux.c uses (fnew, fdinsert, fd_getfile, FRELE), so the drm core is
 * unchanged.  NB: only illumos types and pointers to the OpenBSD struct file
 * and struct proc cross this interface; struct file's layout is obsd_kern.h's
 * in every module that includes this header.
 */
#ifndef _DMABUF_IL_H
#define	_DMABUF_IL_H

#define	DMABUF_IL_KIND	192u	/* i915_drmioc.h I915_IL_DMABUF */
#define	DMABUF_IL_SLOTS	4096

struct file;
struct proc;
typedef struct dmabuf_il_owner dmabuf_il_owner_t;

/*
 * The pages behind an exported dma-buf, for an importer in another driver
 * (the exporter's drm core cannot hand them over: OpenBSD's dma_buf_ops has
 * only release, and its attach path is notyet).  dpo_pin pins the buffer in
 * system memory and fills dp_pfns (dp_npages entries, owned by the exporter
 * until dpo_unpin) and dp_cookie; 0 or an errno.  The importer holds a file
 * reference (dma_buf_get) from before the pin until after the unpin.  An
 * owner registered without pageops exports buffers no other driver can use:
 * dmabuf_il_pin() is EOPNOTSUPP for them.
 */
typedef struct dmabuf_il_pages {
	size_t	dp_npages;
	pfn_t	*dp_pfns;
	void	*dp_cookie;	/* the exporter's */
} dmabuf_il_pages_t;
typedef struct dmabuf_il_pageops {
	int	(*dpo_pin)(struct file *, dmabuf_il_pages_t *);
	void	(*dpo_unpin)(struct file *, dmabuf_il_pages_t *);
} dmabuf_il_pageops_t;

extern dmabuf_il_owner_t *dmabuf_il_register(dev_info_t *, major_t, int,
    const dmabuf_il_pageops_t *);
extern int dmabuf_il_unregister(dmabuf_il_owner_t *);
extern struct file *dmabuf_il_fnew(dmabuf_il_owner_t *);
extern int dmabuf_il_frele(struct file *, struct proc *);
extern struct file *dmabuf_il_get(dmabuf_il_owner_t *, uint32_t);
extern void dmabuf_il_insert(int, int, struct file *, struct proc *);
extern struct file *dmabuf_il_getfile(dmabuf_il_owner_t *, int);
extern void dmabuf_il_lastclose(dmabuf_il_owner_t *, uint32_t,
    struct proc *);
extern int dmabuf_il_pin(struct file *, dmabuf_il_pages_t *);
extern void dmabuf_il_unpin(struct file *, dmabuf_il_pages_t *);

#endif /* _DMABUF_IL_H */
