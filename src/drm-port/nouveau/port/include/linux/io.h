/* SPDX-License-Identifier: MIT */
/*
 * <linux/io.h> for nouveau: ioremap()/ioremap_wc()/iounmap() (port/nv_illumos.c)
 * and Linux's write-combining MTRR hooks.  With PAT, Linux's
 * arch_phys_wc_add() returns 0 and adds no MTRR, because each mapping carries
 * its own cache type (ioremap_wc, TTM's prefetchable bus_space_map); illumos
 * always runs with PAT, so these are Linux's PAT-path behaviour.
 */
#ifndef _NVK2_LINUX_IO_H
#define _NVK2_LINUX_IO_H
#include_next <linux/io.h>

extern void *ioremap(resource_size_t, unsigned long);
extern void *ioremap_wc(resource_size_t, unsigned long);
extern void iounmap(volatile void *);
#define arch_phys_wc_add(base, size)		0
#define arch_phys_wc_del(handle)		do { (void)(handle); } while (0)
#define arch_io_reserve_memtype_wc(base, size)	0
#define arch_io_free_memtype_wc(base, size)	do { } while (0)
#endif
