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

/*
 * Small Linux kernel helpers OpenBSD's linux compat lacks (N1b).  Each is
 * Linux's definition or a direct call into the OpenBSD/illumos equivalent;
 * the ones with real bodies are in port/nv_linux.c and port/nv_illumos.c.
 */
/*
 * Linux 7.0's typed allocators (include/linux/slab.h): kzalloc_obj(*p) and
 * friends allocate sizeof (typeof (*p)) (times COUNT, or plus COUNT flexible
 * array members), with GFP_KERNEL unless a flags argument follows.  A size that
 * overflows yields NULL, where Linux saturates it so the allocation fails.
 * Linux's __set_flex_counter is a no-op here: OpenBSD's __counted_by is empty.
 */
#define __nv_default_gfp(a, b, ...)	b
#define nv_default_gfp(...)		__nv_default_gfp(, ##__VA_ARGS__, GFP_KERNEL)
#define __nv_alloc_objs(KMALLOC, GFP, TYPE, COUNT) ({				\
	size_t __nv_sz;								\
	__builtin_mul_overflow(sizeof (TYPE), (size_t)(COUNT), &__nv_sz) ?	\
	    (TYPE *)NULL : (TYPE *)KMALLOC(__nv_sz, GFP); })
#define __nv_alloc_flex(KMALLOC, GFP, TYPE, FAM, COUNT) ({			\
	size_t __nv_sz;								\
	(__builtin_mul_overflow(sizeof (((TYPE *)0)->FAM[0]), (size_t)(COUNT),	\
	    &__nv_sz) || __builtin_add_overflow(__nv_sz, sizeof (TYPE), &__nv_sz)) ? \
	    (TYPE *)NULL : (TYPE *)KMALLOC(__nv_sz, GFP); })
#define kmalloc_obj(P, ...)	__nv_alloc_objs(kmalloc, nv_default_gfp(__VA_ARGS__), typeof(P), 1)
#define kmalloc_objs(P, N, ...)	__nv_alloc_objs(kmalloc, nv_default_gfp(__VA_ARGS__), typeof(P), N)
#define kzalloc_obj(P, ...)	__nv_alloc_objs(kzalloc, nv_default_gfp(__VA_ARGS__), typeof(P), 1)
#define kzalloc_objs(P, N, ...)	__nv_alloc_objs(kzalloc, nv_default_gfp(__VA_ARGS__), typeof(P), N)
#define kzalloc_flex(P, FAM, N, ...)	\
	__nv_alloc_flex(kzalloc, nv_default_gfp(__VA_ARGS__), typeof(P), FAM, N)
#define kvmalloc_obj(P, ...)	__nv_alloc_objs(kvmalloc, nv_default_gfp(__VA_ARGS__), typeof(P), 1)
#define kvmalloc_objs(P, N, ...)	__nv_alloc_objs(kvmalloc, nv_default_gfp(__VA_ARGS__), typeof(P), N)
#define kvzalloc_obj(P, ...)	__nv_alloc_objs(kvzalloc, nv_default_gfp(__VA_ARGS__), typeof(P), 1)
#define kvzalloc_objs(P, N, ...)	__nv_alloc_objs(kvzalloc, nv_default_gfp(__VA_ARGS__), typeof(P), N)

/* Linux 7.0's stddef.h: a flexible-array struct overlapped by the members that follow it. */
#define TRAILING_OVERLAP(TYPE, NAME, FAM, MEMBERS)				\
	union {									\
		TYPE NAME;							\
		struct {							\
			unsigned char __offset_to_FAM[offsetof(TYPE, FAM)];	\
			MEMBERS							\
		};								\
	}

/*
 * drm core names from Linux 7.0 that OpenBSD's drm (at 6.18.55) has under
 * their old names: ttm_bo_fini() is ttm_bo_put() (7.0's ttm_bo.c defines it
 * as exactly that), and drm_gpuvm_bo_obtain_locked() is the renamed
 * drm_gpuvm_bo_obtain() (9bf4ca1e; it only adds a WARN for immediate-mode
 * VMs, which nouveau's is not).
 */
#define ttm_bo_fini(bo)				ttm_bo_put(bo)
#define drm_gpuvm_bo_obtain_locked(gpuvm, obj)	drm_gpuvm_bo_obtain((gpuvm), (obj))

/*
 * Linux 7.0's ttm_device_init() takes TTM_ALLOCATION_POOL_* flags where
 * OpenBSD's (6.18.55) takes the two booleans they replaced; transform.sed
 * renames nouveau's call to this.
 */
#define TTM_ALLOCATION_POOL_USE_DMA_ALLOC	(1U << 8)
#define TTM_ALLOCATION_POOL_USE_DMA32		(1U << 9)
#define nouveau_ttm_device_init(bdev, funcs, dev, mapping, vma, flags)		\
	ttm_device_init((bdev), (funcs), (dev), (mapping), (vma),		\
	    ((flags) & TTM_ALLOCATION_POOL_USE_DMA_ALLOC) != 0,			\
	    ((flags) & TTM_ALLOCATION_POOL_USE_DMA32) != 0)
#ifndef SZ_256
#define SZ_256					256
#endif
#define __mutex_init(l, name, key)	rw_init((l), (name))
extern int kstrtol(const char *, unsigned int, long *);

/* ioctl number fields in OpenBSD's encoding (sys/ioccom.h). */
#define _IOC_NR(cmd)			((cmd) & 0xff)
#define _IOC_SIZE(cmd)			IOCPARM_LEN(cmd)

/* Linux's PAGE_MASK (transform.sed renames nouveau's uses): the page-aligned part of an address. */
#define LINUX_PAGE_MASK			(~((unsigned long)PAGE_SIZE - 1))

/* GSP-RM's maxUserVa: the top of the user address space. */
#define TASK_SIZE			((u64)USERLIMIT)

/*
 * Linux's reference count on a struct device.  On illumos the device's
 * lifetime is its attach/detach, which outlasts every nouveau object holding
 * a reference, so the count is kept (dv_ref) but never frees.
 */
#define get_device(d)			({ struct device *__d = (d); \
					   atomic_inc_int(&__d->dv_ref); __d; })
#define put_device(d)			atomic_dec_int(&(d)->dv_ref)

/*
 * Kernel module autoloading.  nouveau asks for an i2c client module only for
 * external thermal sensors (pre-GSP therm/ic.c) and NV04-era TV encoders
 * (dispnv04); illumos has no such modules, and on the GPUs in scope (GA10x,
 * GSP-RM) neither path runs.  Linux returns an error when the module is
 * missing, and both callers carry on without it.
 */
#define I2C_MODULE_PREFIX		"i2c:"
#define request_module(fmt, ...)	(-ENOENT)

/*
 * The HDA audio component link (dispnv50 HDMI/DP audio).  Linux's device
 * link only orders runtime PM between the GPU and its HDA function; illumos
 * has no device-link graph and no drm_audio_component client yet, so the
 * link is a record nothing reads.
 */
struct device_link { struct device *supplier, *consumer; };
#define DL_FLAG_STATELESS		0x01
extern struct device_link *device_link_add(struct device *, struct device *, u32);
extern void device_link_del(struct device_link *);

/*
 * Runtime PM (N5).  Until RTD3 under nouveau exists the GPU is never
 * runtime-suspended, so "get" finds it active (Linux returns 1 for that),
 * and an autosuspend request has nothing to do.  Hotplug of the GPU's slot
 * is not something illumos's pcieb does for this device.
 */
#define pm_runtime_get(dev)		1
#define pm_runtime_autosuspend(dev)	0
#define pci_ignore_hotplug(pdev)	do { } while (0)

/* r570 GSP boot info: is this GPU the firmware's boot display (port/nv_illumos.c)? */
extern bool nouveau_video_is_primary_device(struct device *);
#define video_is_primary_device(dev)	nouveau_video_is_primary_device(dev)

/* Apple's gmux display multiplexer exists only in MacBook Pros. */
#define apple_gmux_present()		false

/* Linux crc32_le() (bit-reflected, polynomial 0xedb88320), port/nv_linux.c. */
extern u32 crc32_le(u32, const void *, size_t);

/*
 * PCI helpers.  pci_get_domain_bus_and_slot() is only used by NV04..NV1x
 * code (dispnv04, ramnv1a) to read host-bridge registers; port/nv_illumos.c
 * returns a config-space handle for any bus/devfn.
 */
extern struct pci_dev *pci_get_domain_bus_and_slot(int, unsigned int, unsigned int);
#define PCI_VENDOR_ID_NVIDIA		0x10de
#define PCI_VENDOR_ID_NVIDIA_SGS	0x12d2
#define PCI_CAP_ID_AGP			PCI_CAP_AGP
#define pci_find_capability(pdev, cap)	nouveau_pci_find_capability((pdev), (cap))
extern int nouveau_pci_find_capability(struct pci_dev *, int);
#define IORESOURCE_MEM_64		0x00100000
#define pci_resource_flags(pdev, bar)	nouveau_pci_resource_flags((pdev), (bar))
extern unsigned long nouveau_pci_resource_flags(struct pci_dev *, int);

/*
 * Case conversion: Linux's linux/ctype.h has it and nouveau's files get it
 * through other headers; OpenBSD's ctype has only the class table.
 * nvkm/core/firmware.c lower-cases chip names into firmware paths.
 */
static inline int
tolower(int c)
{
	return ((c >= 'A' && c <= 'Z') ? c - 'A' + 'a' : c);
}

/* See port/transform.sed: the bridge's link capability, and the backlight's connector. */
#define nouveau_bus_max_speed(bus)	\
	((bus)->self != NULL ? pcie_get_speed_cap((bus)->self) : PCI_SPEED_UNKNOWN)
#define nouveau_bl_connector(bd)	\
	(&((struct nouveau_encoder *)bl_get_data(bd))->conn->base)

/* Linux 6.x GUID constructor (include/linux/uuid.h), into OpenBSD's guid_t. */
#define GUID_INIT(a, b, c, d0, d1, d2, d3, d4, d5, d6, d7)		\
	((guid_t){ { (a) & 0xff, ((a) >> 8) & 0xff, ((a) >> 16) & 0xff,	\
	  ((a) >> 24) & 0xff, (b) & 0xff, ((b) >> 8) & 0xff, (c) & 0xff,	\
	  ((c) >> 8) & 0xff, (d0), (d1), (d2), (d3), (d4), (d5), (d6), (d7) } })

/* The PCI expansion ROM (port/nv_illumos.c). */
extern int pci_enable_rom(struct pci_dev *);
extern void pci_disable_rom(struct pci_dev *);
extern void *pci_map_rom(struct pci_dev *, size_t *);
extern void pci_unmap_rom(struct pci_dev *, void *);

/*
 * illumos's kernel sprintf() returns its buffer (char *), Linux's returns
 * the length.  nouveau's callers advance a cursor by the return value.
 */
#define sprintf(buf, ...)		snprintf((buf), SIZE_MAX, __VA_ARGS__)

/*
 * drm_file's pid: obsd-norcu.patch leaves it a plain pointer that OpenBSD's
 * drm_file.c never sets (a Linux struct pid has no OpenBSD counterpart), so
 * the client name nouveau builds shows the opening process's pid instead.
 */
#define pid_nr(p)			((int)curproc->p_p->ps_pid)

/*
 * Tegra-only interfaces.  These calls sit in the Tegra SoC paths (gk20a
 * volt and clk, gp10b ltc, gk20a instmem), which the PCI probe never
 * reaches: an x86 nouveau only creates them from the Tegra platform device.
 * Linux's own x86 build compiles the same files against its regulator and
 * clk stubs, which fail the same way: -ENODEV and 0.
 */
struct regulator;
#define regulator_get_voltage(r)		(-ENODEV)
#define regulator_set_voltage(r, lo, hi)	(-ENODEV)
#define tegra_dev_iommu_get_stream_id(dev, sid)	false
#define DMA_ATTR_WEAK_ORDERING			(1 << 3)
#define DMA_ATTR_WRITE_COMBINE			(1 << 4)
#define dma_alloc_attrs(d, s, h, gfp, attrs)	((void)(attrs), NULL)
#define dma_free_attrs(d, s, v, h, attrs)	do { } while (0)
#define iommu_map(dom, iova, pa, sz, prot, gfp)	(-ENODEV)
/* Linux's !CONFIG_COMMON_CLK stubs, for gp10b's clk (Tegra). */
#define clk_round_rate(c, rate)			((void)(c), 0L)
#define clk_set_rate(c, rate)			((void)(c), 0)

#endif /* _NOUVEAU_PRELUDE_H */
