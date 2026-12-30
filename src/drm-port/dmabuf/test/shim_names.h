/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * shim_names.h -- test_dmabuf_il.c links two drm modules into one program:
 * each includes obsd_dmabuf.c and the drm_linux.c cut with every global they
 * define renamed to DRV<name>, as two modules' -Breduce links keep them apart.
 * DRV is defined (A_ or B_) before each include; the names expand at use.
 */
#define	CAT_(a, b)	a##b
#define	CAT(a, b)	CAT_(a, b)
#define	PFX(n)		CAT(DRV, n)
#define	obsd_dmabuf_owner	PFX(obsd_dmabuf_owner)
#define	obsd_dmabuf_register	PFX(obsd_dmabuf_register)
#define	obsd_dmabuf_register_pages	PFX(obsd_dmabuf_register_pages)
#define	fnew			PFX(fnew)
#define	obsd_frele		PFX(obsd_frele)
#define	obsd_file_get		PFX(obsd_file_get)
#define	obsd_file_lastclose	PFX(obsd_file_lastclose)
#define	fdalloc			PFX(fdalloc)
#define	fdremove		PFX(fdremove)
#define	fdinsert		PFX(fdinsert)
#define	fd_getfile		PFX(fd_getfile)
#define	fdexpand		PFX(fdexpand)
#define	fdplock			PFX(fdplock)
#define	fdpunlock		PFX(fdpunlock)
#define	dmabufops		PFX(dmabufops)
#define	dmabuf_close		PFX(dmabuf_close)
#define	dma_buf_export		PFX(dma_buf_export)
#define	dma_buf_get		PFX(dma_buf_get)
#define	dma_buf_put		PFX(dma_buf_put)
#define	dma_buf_fd		PFX(dma_buf_fd)
#define	get_dma_buf		PFX(get_dma_buf)
#define	fd_install		PFX(fd_install)
#define	get_unused_fd_flags	PFX(get_unused_fd_flags)
#define	put_unused_fd		PFX(put_unused_fd)
