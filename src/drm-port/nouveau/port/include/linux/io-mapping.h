/* SPDX-License-Identifier: MIT */
/*
 * <linux/io-mapping.h> for nouveau: io_mapping_create_wc()/io_mapping_free(),
 * which devinit's fbmem.h uses for a write-combined window on VRAM.  The
 * window is mapped once with ioremap_wc() (port/nv_illumos.c); OpenBSD's
 * io_mapping_map_wc() then hands out offsets into it.
 */
#ifndef _NVK2_LINUX_IO_MAPPING_H
#define _NVK2_LINUX_IO_MAPPING_H
#include_next <linux/io-mapping.h>
#include <linux/slab.h>

extern void *ioremap_wc(resource_size_t, unsigned long);
extern void iounmap(volatile void *);

static inline struct io_mapping *
io_mapping_create_wc(resource_size_t base, unsigned long size)
{
	struct io_mapping *m = kzalloc(sizeof (*m), GFP_KERNEL);

	if (m == NULL)
		return (NULL);
	m->base = base;
	m->size = size;
	m->iomem = ioremap_wc(base, size);
	if (m->iomem == NULL) {
		kfree(m);
		return (NULL);
	}
	return (m);
}

static inline void
io_mapping_free(struct io_mapping *m)
{
	iounmap(m->iomem);
	kfree(m);
}
#endif
