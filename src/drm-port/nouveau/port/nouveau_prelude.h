/* SPDX-License-Identifier: MIT */
/*
 * nouveau_prelude.h -- solnix shims for Linux nouveau on the OpenBSD drm layer.
 *
 * Force-included after obsd-compat/obsd_prelude.h for every nouveau object.
 * Each entry fills a Linux kernel interface that nouveau uses and OpenBSD's
 * include/linux does not provide.  Anything that needs a real body on illumos
 * is declared extern here and implemented later (N1c in PLAN.md), so a missing
 * body shows up in the gate's unresolved list instead of hiding as a no-op.
 */
#ifndef _NOUVEAU_PRELUDE_H
#define _NOUVEAU_PRELUDE_H

/*
 * Lock initialisers renamed by port/transform.sed.  Linux's struct mutex is
 * OpenBSD's struct rwlock; Linux's spinlock_t and rwlock_t are OpenBSD's
 * struct mutex at IPL_TTY, as OpenBSD's own i915 port initialises them.
 */
#define nouveau_mutex_init(l)		rw_init((l), "nouveau")
#define nouveau_spin_lock_init(l)	mtx_init((l), IPL_TTY)

/*
 * struct_group_tagged(TAG, NAME, members...): the members are reachable both
 * directly and as one struct TAG named NAME.  nvif/ioctl.h relies on it.
 */
#ifndef struct_group_tagged
#define struct_group_tagged(TAG, NAME, ...)	\
	union {					\
		struct { __VA_ARGS__ };		\
		struct TAG { __VA_ARGS__ } NAME; \
	}
#endif

/* nouveau_drv.h's u_memcpya() copies an ioctl array in; kernel memory is fine. */
#define vmemdup_user(src, len)		memdup_user((src), (len))

/*
 * Linux reaches the PCI device through the generic struct device; the
 * OpenBSD drm keeps a struct pci_dev in drm_device (dev->pdev) instead.
 * nouveau calls to_pci_dev() on drm_device.dev and on nvkm's device->dev,
 * both of which the illumos attach code will point at the device's dip
 * wrapper.  The lookup is a function so that attach code (N2) owns it.
 */
struct device;
struct pci_dev;
extern struct pci_dev *nouveau_to_pci_dev(struct device *);
#define to_pci_dev(d)			nouveau_to_pci_dev(d)

/* Linux 6.10's on-stack flexible-array struct (include/linux/overflow.h). */
#ifndef DEFINE_RAW_FLEX
#define DEFINE_RAW_FLEX(type, name, member, count)				\
	union {									\
		unsigned char bytes[sizeof (type) +				\
		    (count) * sizeof (((type *)0)->member[0])];			\
		type obj;							\
	} name##_u = { };							\
	type *name = &name##_u.obj
#endif
#ifndef __member_size
#define __member_size(p)		__builtin_object_size((p), 1)
#endif
#ifndef __struct_size
#define __struct_size(p)		__builtin_object_size((p), 0)
#endif

/*
 * nouveau's software i2c bit-bang data (Linux's struct i2c_algo_bit_data;
 * OpenBSD's struct of that name wraps its own controller).  Renamed by
 * port/transform.sed.  nouveau_i2c_bit_add_bus() needs a body (N1c).
 */
struct i2c_adapter;
struct nouveau_i2c_algo_bit_data {
	void	*data;
	void	(*setsda)(void *, int);
	void	(*setscl)(void *, int);
	int	(*getsda)(void *);
	int	(*getscl)(void *);
	int	(*pre_xfer)(struct i2c_adapter *);
	void	(*post_xfer)(struct i2c_adapter *);
	int	udelay;
	int	timeout;
};
extern int nouveau_i2c_bit_add_bus(struct i2c_adapter *);

/*
 * Linux reaches these two through linux/module.h and linux/mm_types.h, so
 * nouveau files use them without an include (r535/gsp.c, nouveau_uvmm.h).
 * OpenBSD's versions of those headers don't pull them in.
 */
#include <linux/elf.h>
#include <linux/maple_tree.h>

#endif /* _NOUVEAU_PRELUDE_H */
