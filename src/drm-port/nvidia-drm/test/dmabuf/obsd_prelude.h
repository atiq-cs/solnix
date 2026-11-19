/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * test/dmabuf/obsd_prelude.h -- a userland model of what obsd-compat's
 * obsd_file.c and OpenBSD drm_linux.c's dma-buf functions use from the
 * illumos kernel, for test/test_dmabuf.c. obsd_file.c and the drm_linux.c
 * cut are compiled unchanged against it (the build copies obsd_file.c next
 * to this file, so its "obsd_kern.h" and <sys/...> includes land here).
 *
 * What the model keeps of the kernel's contracts:
 *   - an fd table: ufalloc reserves the lowest free number, setf publishes
 *     or clears it, getf/releasef look it up;
 *   - specfs: makespecvp gives a held vnode for a dev_t; VOP_OPEN calls the
 *     driver's open(9E) on every open and counts opens per dev_t; the last
 *     close of a dev_t (all fds of all vnodes on it) calls close(9E) once;
 *     lseek(SEEK_END) is the driver's "Size" property (spec_size);
 *   - falloc returns the new file_t with f_tlock held;
 *   - kmem_free never really frees: it poisons the block and keeps it, so
 *     any later write through a stale pointer (a use after free) and any read
 *     of freed pages (a scanout of a released buffer) is detectable.
 */
#ifndef _TEST_DMABUF_PRELUDE_H
#define	_TEST_DMABUF_PRELUDE_H

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/param.h>

#ifndef __sun
typedef unsigned int uint_t;
typedef uint32_t major_t;
typedef uint32_t minor_t;
#endif

/* ---- poisoning allocator ---- */
#define	TDB_POISON	0xa5
#define	KM_SLEEP	0
#define	M_DRM		0
#define	M_WAITOK	0
#define	M_ZERO		1

struct tdb_freed {
	unsigned char	*p;
	size_t		n;
};
extern struct tdb_freed tdb_freed[];
extern int tdb_nfreed;
extern void *kmem_zalloc(size_t, int);
extern void kmem_free(void *, size_t);
/* 0 if every freed block still holds its poison */
extern int tdb_freed_intact(void);

/* ---- locks, atomics, messages ---- */
typedef struct {
	int	held;
} kmutex_t;
struct mutex {
	kmutex_t	m;
};
#define	MUTEX_DRIVER	0
#define	IPL_NONE	0
extern void mutex_init(void *, void *, int, void *);
extern void mutex_destroy(void *);
extern void mutex_enter(void *);
extern void mutex_exit(void *);
#define	mtx_init(m, ipl)	mutex_init((m), NULL, MUTEX_DRIVER, NULL)
#define	atomic_inc_uint(p)	((void)(++*(p)))
#define	atomic_dec_uint_nv(p)	(--*(p))
#ifndef CE_WARN
#define	CE_WARN		2
#endif
extern void cmn_err(int, const char *, ...);
#define	KASSERT(x)	do { if (!(x)) tdb_assert_failed(#x); } while (0)
extern void tdb_assert_failed(const char *);
#define	KERNEL_LOCK()	((void)0)
#define	KERNEL_UNLOCK()	((void)0)

/* ---- id spaces ---- */
typedef struct id_space {
	int		lo, hi;
	unsigned char	*used;
} id_space_t;
extern id_space_t *id_space_create(const char *, int, int);
extern int id_alloc_nosleep(id_space_t *);
extern void id_free(id_space_t *, int);

/* ---- devices, vnodes, the fd table ---- */
#undef makedevice
#undef getmajor
#undef getminor
#define	makedevice(ma, mi)	(((dev_t)(ma) << 32) | (dev_t)(uint32_t)(mi))
#define	getmajor(d)		((major_t)((uint64_t)(d) >> 32))
#define	getminor(d)		((minor_t)((d) & 0xffffffffu))
typedef struct dev_info dev_info_t;
extern char *ddi_pathname(dev_info_t *, char *);

#define	VREG	1
#define	VCHR	4
typedef struct vnode {
	int	v_type;
	dev_t	v_rdev;
	int	v_count;
} vnode_t;
extern vnode_t *makespecvp(dev_t, int);
extern void spec_assoc_vp_with_devi(vnode_t *, dev_info_t *);
extern void vn_setpath_str(vnode_t *, const char *, size_t);
extern int VOP_OPEN(vnode_t **, int, void *, void *);
extern void VN_RELE(vnode_t *);
#define	CRED()		NULL

typedef struct ifile {
	kmutex_t	f_tlock;
	vnode_t		*f_vnode;
	int		f_count;
} file_t;
#ifndef FREAD
#define	FREAD		1
#define	FWRITE		2
#endif
extern int falloc(vnode_t *, int, file_t **, int *);
extern int ufalloc(int);
extern void setf(int, file_t *);
extern file_t *getf(int);
extern void releasef(int);
extern void f_setfd_or(int, short);

/* ---- OpenBSD's struct file, struct proc (as obsd_kern.h) ---- */
struct filedesc;
struct proc {
	struct filedesc	*p_fd;
};
extern struct proc tdb_proc;
#undef curproc
#define	curproc		(&tdb_proc)

struct file;
struct fileops {
	int	(*fo_close)(struct file *, struct proc *);
};
struct file {
	struct mutex		f_mtx;
	u_int			f_flag;
	u_int			f_iflags;
	int			f_type;
	u_int			f_count;
	const struct fileops	*f_ops;
	off_t			f_offset;
	void			*f_data;
	file_t			*f_illumos;
};
#define	DTYPE_VNODE	1
#define	DTYPE_DMABUF	8
#define	UF_EXCLOSE	0x01
extern int fdalloc(struct proc *, int, int *);
extern void fdremove(struct filedesc *, int);
extern void fdinsert(struct filedesc *, int, int, struct file *);
extern void fdexpand(struct proc *);
extern void fdplock(struct filedesc *);
extern void fdpunlock(struct filedesc *);
extern struct file *fd_getfile(struct filedesc *, int);
extern struct file *fnew(struct proc *);
#define	FREF(fp)	atomic_inc_uint(&(fp)->f_count)
extern int obsd_frele(struct file *, struct proc *);
#define	FRELE(fp, p)	obsd_frele((fp), (p))
extern struct file *obsd_file_get(uint32_t);
extern void obsd_file_lastclose(uint32_t);
extern void obsd_dmabuf_register(dev_info_t *, major_t, int);

/* ---- linux/dma-buf.h and linux/err.h, as OpenBSD's drm has them ---- */
struct list_head {
	struct list_head	*next, *prev;
};
#define	INIT_LIST_HEAD(l)	((l)->next = (l)->prev = (l))
struct dma_buf;
struct dma_buf_ops {
	void	(*release)(struct dma_buf *);
};
struct dma_buf {
	const struct dma_buf_ops	*ops;
	void				*priv;
	size_t				size;
	struct file			*file;
	struct list_head		attachments;
	void				*resv;
};
struct dma_buf_export_info {
	const struct dma_buf_ops	*ops;
	size_t				size;
	int				flags;
	void				*priv;
	void				*resv;
};
#define	ERR_PTR(e)	((void *)(intptr_t)(e))
#define	PTR_ERR(p)	((int)(intptr_t)(p))
#define	IS_ERR(p)	((uintptr_t)(p) >= (uintptr_t)-4095)

#endif /* _TEST_DMABUF_PRELUDE_H */
