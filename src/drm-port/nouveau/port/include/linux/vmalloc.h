/* SPDX-License-Identifier: MIT */
/*
 * <linux/vmalloc.h> for nouveau: Linux's vunmap() takes only the address;
 * OpenBSD's also takes the size.  nouveau's vmap() calls go through
 * nouveau_vmap(), which records each mapping's size so nouveau_vunmap() can
 * hand it back (port/nv_linux.c).  VM_MAP is a Linux vm_struct flag that
 * OpenBSD's vmap() has no use for.
 */
#ifndef _NVK2_LINUX_VMALLOC_H
#define _NVK2_LINUX_VMALLOC_H
#include_next <linux/vmalloc.h>

#ifndef VM_MAP
#define VM_MAP		0x00000004
#endif
extern void *nouveau_vmap(struct vm_page **, unsigned int, unsigned long, pgprot_t);
extern void nouveau_vunmap(const void *);
#define vmap(p, n, f, prot)	nouveau_vmap((p), (n), (f), (prot))
#define vunmap(a)		nouveau_vunmap(a)
#endif
