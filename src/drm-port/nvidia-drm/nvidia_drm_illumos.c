/*
 * SPDX-FileCopyrightText: Copyright (c) 2026 solnix contributors
 * SPDX-License-Identifier: MIT
 *
 * Permission is hereby granted, free of charge, to any person obtaining a
 * copy of this software and associated documentation files (the "Software"),
 * to deal in the Software without restriction, including without limitation
 * the rights to use, copy, modify, merge, publish, distribute, sublicense,
 * and/or sell copies of the Software, and to permit persons to whom the
 * Software is furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
 * THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
 * FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER
 * DEALINGS IN THE SOFTWARE.
 */

/*
 * nvidia_drm_illumos.c -- the illumos module shell of nvidia-drm, in place of
 * nvidia-drm-linux.c (D2.1 of the RTX 3080 Ti track).
 *
 * nvidia_drm is a pseudo driver, like nvidia_modeset: nvidia_drm.conf makes
 * one node under /pseudo. Its attach runs nv_drm_init(), which takes NVKMS's
 * KAPI table from nvidia_modeset (nvKmsKapiGetFunctionsTable) and has NVKMS
 * enumerate the GPUs; for each one nvidia-drm calls back
 * nv_drm_sunos_dev_alloc() here, which builds the OpenBSD drm_device the way
 * OpenBSD's drm_attach() would (OpenBSD's drm has no drm_dev_alloc()), and
 * then registers it. The node then carries a card and a renderD minor per
 * GPU, ddi_display:drm, which the solnix devlink line names /dev/dri/<minor>.
 *
 * The character device entry points are i915_illumos.c's: a clone minor per
 * open, drmopen/drmclose/drmread/drmioctl of OpenBSD's drm core with the
 * OpenBSD minor (i915_drmioc.h), and the Linux ioctl encoding of solnix's
 * libdrm translated to OpenBSD's. GEM mmap is devmap(9E) of the GPU's FB
 * BAR (D2.3, below). Not here yet: dma-buf fds (D2.4) fail with an error.
 *
 * Order and the GPU: attach touches no GPU. It makes one minor, "ctl"
 * (ddi_pseudo, root only); the NVKMS/DRM start (nv_drm_init, whose
 * enumeration opens each GPU through NVKMS: RmInitAdapter and the GSP boot on
 * a GPU that is down) runs at the first open of ctl. A boot that configures
 * the pseudo node therefore cannot start a GPU before site/solnix-nvidia,
 * which opens ctl after its guarded first probe. nvidia_modeset fails to load
 * before nvidia's RM is up (0001 patch of nvidia-oss), and this module NEEDs
 * it. A start that registers no GPU fails the open (ENXIO); a later open
 * tries again. With patches/0002 the GPU's NVKMS device is released once the
 * start is over, and taken again by each card/renderD open.
 */

#include <sys/types.h>
#include <sys/modctl.h>
#include <sys/conf.h>
#include <sys/stat.h>
#include <sys/ddidevmap.h>
#include <sys/id_space.h>
#include <sys/gfx_private.h>
#include <obsd_prelude.h>
#include "i915_drmioc.h"
#include "nvidia_drm_illumos.h"
#include "nvidia_drm_bar1.h"
#include "nvidia_drm_minor.h"
#include "nvidia_drm_dmabuf.h"

/* nvidia-drm.c */
extern int nv_drm_init(void);
extern void nv_drm_exit(void);

/* OpenBSD's drm entry points (drm_drv.c, drm_ioctl.c). */
extern int drmopen(dev_t, int, int, struct proc *);
extern int drmclose(dev_t, int, int, struct proc *);
extern int drmread(dev_t, struct uio *, int);
extern int drmioctl(dev_t, u_long, caddr_t, int, struct proc *);

/*
 * Minor layout of i915_drmioc.h: clone << 16 | inst << 8 | kind. Here "inst"
 * is the N of the node's name, drm-card-base plus the GPU's index in nvd_gpus
 * (nvidia_drm_minor.h), not the DDI instance (there is one node).
 */
#define	NVD_MAXGPU	4
#define	NVD_CTL_MINOR	0xffu	/* kind 255, inst 0, clone 0: the ctl node */

struct nvd_gpu {
	struct drm_device	*g_drm;
	int			g_drmunit;	/* this module's drm_cd unit */
	dev_info_t		*g_gpu_dip;	/* the nvidia PCI node */
};

/*
 * The drm core linked here is private (nvidia-drm.mapfile), so its units
 * start at 0 whatever i915 has. The minor NAMES are global (/dev/dri/<name>),
 * so they count from "drm-card-base" (nvidia_drm.conf, default 1: i915 is
 * card0 and renderD128 on the X1E).
 */
static int		nvd_card_base = 1;

static dev_info_t	*nvd_dip;
static kmutex_t		nvd_lock;
static struct nvd_gpu	nvd_gpus[NVD_MAXGPU];
static int		nvd_ngpus;
static int		nvd_up;		/* started: GPUs registered, minors made */
static int		nvd_inited;	/* nv_drm_init() ran: NVKMS holds our callbacks */
static id_space_t	*nvd_clones;

/* ------------------------------------------------- drm_device for a GPU */
/*
 * Called by nvidia-drm-drv.c nv_drm_register_drm_device() from inside
 * nv_drm_init() (attach, nvd_lock held by this thread). os_device_ptr is the
 * nvidia node (kernel-illumos nvidia_modeset_interface.c). config_found_sm
 * (obsd_glue.c) runs OpenBSD's drm_attach(), which allocates the drm_device
 * and its minors and registers the unit in drm_cd; the pci_attach_args give
 * drm_attach the PCI identity it copies into dev->pdev.
 */
struct nvd_attach {
	struct obsd_pci_chipset	a_pc;
	struct obsd_bus_space	a_memt;
	struct bus_dma_tag	a_dmat;
	struct pci_attach_args	a_pa;
	struct device		a_parent;
	ddi_acc_handle_t	a_cfg;
};

extern struct drm_device *drm_attach_pci(const struct drm_driver *,
    struct pci_attach_args *, int, int, struct device *, struct drm_device *);

static int
nvd_bdf(dev_info_t *dip, int *bus, int *dev, int *fn)
{
	int *reg;
	uint_t n;

	if (ddi_prop_lookup_int_array(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "reg", &reg, &n) != DDI_PROP_SUCCESS || n < 5)
		return (DDI_FAILURE);
	*bus = (reg[0] >> 16) & 0xff;
	*dev = (reg[0] >> 11) & 0x1f;
	*fn = (reg[0] >> 8) & 0x7;
	ddi_prop_free(reg);
	return (DDI_SUCCESS);
}

struct drm_device *
nv_drm_sunos_dev_alloc(const struct drm_driver *driver,
    const struct NvKmsKapiGpuInfo *gpu_info)
{
	dev_info_t *gdip = nv_drm_sunos_gpu_dip(gpu_info);
	struct nvd_attach *a;
	struct drm_device *drm;
	int bus, d, fn, slot;

	/*
	 * Only nvd_start's nv_drm_init() enumerates; a later NVKMS probe
	 * callback (a GPU that appears after the start) would get no minor nodes.
	 * shortcut: one enumeration at the start, upgrade if hotplugged GPUs matter.
	 */
	if (nvd_dip == NULL || nvd_up)
		return (NULL);
	if (gdip == NULL || nvd_ngpus == NVD_MAXGPU ||
	    nvd_bdf(gdip, &bus, &d, &fn) != DDI_SUCCESS)
		return (NULL);
	slot = nvd_ngpus;
	a = kmem_zalloc(sizeof (*a), KM_SLEEP);
	if (pci_config_setup(gdip, &a->a_cfg) != DDI_SUCCESS) {
		kmem_free(a, sizeof (*a));
		return (NULL);
	}
	a->a_pc.pc_dip = gdip;
	a->a_pc.pc_cfg = a->a_cfg;
	a->a_pc.pc_self = pci_make_tag(NULL, bus, d, fn);
	a->a_memt.bs_dip = gdip;
	a->a_dmat.dt_dip = gdip;
	a->a_pa.pa_pc = &a->a_pc;
	a->a_pa.pa_memt = &a->a_memt;
	a->a_pa.pa_iot = &a->a_memt;
	a->a_pa.pa_dmat = &a->a_dmat;
	a->a_pa.pa_tag = a->a_pc.pc_self;
	a->a_pa.pa_bus = bus;
	a->a_pa.pa_device = d;
	a->a_pa.pa_function = fn;
	a->a_pa.pa_id = pci_conf_read(&a->a_pc, a->a_pa.pa_tag, PCI_ID_REG);
	a->a_pa.pa_class = pci_conf_read(&a->a_pc, a->a_pa.pa_tag,
	    PCI_CLASS_REG);
	(void) snprintf(a->a_parent.dv_xname, sizeof (a->a_parent.dv_xname),
	    "nvidia%d", ddi_get_instance(gdip));
	a->a_parent.dv_private = gdip;

	/* not the primary display: i915 drives the panel */
	drm = drm_attach_pci(driver, &a->a_pa, 0, 0, &a->a_parent, NULL);
	/* drm_attach clears dev_private when it fails part way */
	if (drm == NULL || !nv_drm_sunos_drm_attached(drm)) {
		cmn_err(CE_WARN, "nvidia_drm: drm attach failed for %s",
		    a->a_parent.dv_xname);
		/* NOTE: like i915, a failed OpenBSD attach is not undone */
		return (NULL);
	}
	nvd_gpus[slot].g_drm = drm;
	nvd_gpus[slot].g_gpu_dip = gdip;
	nvd_gpus[slot].g_drmunit = nv_drm_sunos_drm_unit(drm);
	nvd_ngpus++;
	return (drm);
}

/*
 * ioremap_wc for nvidia-drm-gem-nvkms-memory.c: the BAR1 range NVKMS
 * mapMemory(KERNEL) returns, write-combined, through gfx_private as
 * nvidia's os_map_kernel_space does.
 */
struct nvd_wcmap {
	struct nvd_wcmap	*w_next;
	void			*w_va;
	size_t			w_size;
};
static struct nvd_wcmap	*nvd_wcmaps;
static kmutex_t		nvd_wclock;

void *
nv_drm_sunos_ioremap_wc(uint64_t pa, size_t size)
{
	struct nvd_wcmap *w;
	void *va;

	if (pa == 0 || size == 0)
		return (NULL);
	va = gfxp_map_kernel_space(pa, size, GFXP_MEMORY_WRITECOMBINED);
	if (va == NULL)
		return (NULL);
	w = kmem_zalloc(sizeof (*w), KM_SLEEP);
	w->w_va = va;
	w->w_size = size;
	mutex_enter(&nvd_wclock);
	w->w_next = nvd_wcmaps;
	nvd_wcmaps = w;
	mutex_exit(&nvd_wclock);
	return (va);
}

/* iounmap has no size: it is the one ioremap_wc recorded. */
void
nv_drm_sunos_iounmap(void *va)
{
	struct nvd_wcmap **wp, *w = NULL;

	mutex_enter(&nvd_wclock);
	for (wp = &nvd_wcmaps; *wp != NULL; wp = &(*wp)->w_next) {
		if ((*wp)->w_va == va) {
			w = *wp;
			*wp = w->w_next;
			break;
		}
	}
	mutex_exit(&nvd_wclock);
	if (w == NULL) {
		cmn_err(CE_WARN, "nvidia_drm: iounmap of an unknown mapping %p",
		    va);
		return;
	}
	gfxp_unmap_kernel_space(w->w_va, w->w_size);
	kmem_free(w, sizeof (*w));
}

/* ------------------------------------------------------------- DDI */
/*
 * The NVKMS/DRM start, at an open of ctl (nvd_lock held). 0, or ENXIO.
 */
static int
nvd_start(void)
{
	dev_info_t *dip = nvd_dip;
	int g, err;

	ASSERT(MUTEX_HELD(&nvd_lock));
	if (nvd_up)
		return (0);
	if (nvd_inited)
		return (ENXIO);	/* GPUs registered but minor nodes failed */
	err = nv_drm_init();
	nvd_inited = (err == 0);
	if (err != 0 || nvd_ngpus == 0) {
		cmn_err(CE_WARN, "nvidia_drm: nv_drm_init: %d, %d GPU(s)", err,
		    nvd_ngpus);
		if (err == 0) {
			nv_drm_exit();
			nvd_inited = 0;
		}
		nvd_ngpus = 0;
		return (ENXIO);
	}
	nvd_up = 1;
	for (g = 0; g < nvd_ngpus; g++) {
		char card[16], render[16];
		int u = nvd_gpus[g].g_drmunit;

		(void) snprintf(card, sizeof (card), "card%d", nvd_card_base + g);
		(void) snprintf(render, sizeof (render), "renderD%d",
		    128 + nvd_card_base + g);
		if (u < 0 ||
		    ddi_create_minor_node(dip, card, S_IFCHR,
		    nvd_minor(nvd_card_base, g, I915_IL_CARD),
		    DDI_NT_DISPLAY_DRM, 0) != DDI_SUCCESS ||
		    ddi_create_minor_node(dip, render, S_IFCHR,
		    nvd_minor(nvd_card_base, g, I915_IL_RENDER),
		    DDI_NT_DISPLAY_DRM, 0) != DDI_SUCCESS) {
			cmn_err(CE_WARN, "nvidia_drm: minor nodes for GPU %d "
			    "(drm unit %d)", g, u);
			/* nvidia-drm devices stay registered: see detach */
			nvd_up = 0;
			return (ENXIO);
		}
		cmn_err(CE_CONT, "?nvidia_drm: GPU %d: %s, %s\n", g, card,
		    render);
	}
	return (0);
}

static int
nvd_attach(dev_info_t *dip, ddi_attach_cmd_t cmd)
{
	if (cmd != DDI_ATTACH || nvd_dip != NULL)
		return (DDI_FAILURE);
	mutex_enter(&nvd_lock);
	nvd_card_base = ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "drm-card-base", 1);
	if (ddi_create_minor_node(dip, "ctl", S_IFCHR, NVD_CTL_MINOR,
	    DDI_PSEUDO, 0) != DDI_SUCCESS) {
		mutex_exit(&nvd_lock);
		return (DDI_FAILURE);
	}
	/* this module's own obsd_file.c: card1's dma-buf fds (PRIME) */
	obsd_dmabuf_register(dip, ddi_driver_major(dip), 0);
	nvd_dip = dip;
	mutex_exit(&nvd_lock);
	ddi_report_dev(dip);
	return (DDI_SUCCESS);
}

/*
 * NOTE: no detach once attached, as i915: nv_drm_exit() unregisters the drm
 * devices, but OpenBSD's drm_attach() state (drm_cd units, the drm core's
 * global init) has no matching teardown here yet. The module stays held.
 */
static int
nvd_detach(dev_info_t *dip, ddi_detach_cmd_t cmd)
{
	(void) dip; (void) cmd;
	return (DDI_FAILURE);
}

static int
nvd_getinfo(dev_info_t *dip, ddi_info_cmd_t cmd, void *arg, void **res)
{
	(void) dip; (void) arg;
	switch (cmd) {
	case DDI_INFO_DEVT2DEVINFO:
		if (nvd_dip == NULL)
			return (DDI_FAILURE);
		*res = nvd_dip;
		return (DDI_SUCCESS);
	case DDI_INFO_DEVT2INSTANCE:
		*res = (void *)0;
		return (DDI_SUCCESS);
	default:
		return (DDI_FAILURE);
	}
}

/* ------------------------------------------------------------- cdev */
static struct nvd_gpu *
nvd_gpu(dev_t dev)
{
	int g = nvd_minor_gpu(getminor(dev), nvd_card_base);

	if (!nvd_up || getminor(dev) == NVD_CTL_MINOR ||
	    nvd_minor_is_dmabuf(getminor(dev)) || g < 0 || g >= nvd_ngpus)
		return (NULL);
	return (&nvd_gpus[g]);
}

/* The dev_t the drm core sees: same major, the OpenBSD minor. */
static dev_t
nvd_odev(struct nvd_gpu *g, dev_t dev)
{
	return (makedevice(getmajor(dev),
	    i915_il_ominor(getminor(dev), (uint32_t)g->g_drmunit)));
}

static int
nvd_open(dev_t *devp, int flag, int otyp, cred_t *cr)
{
	struct nvd_gpu *g;
	minor_t m = getminor(*devp);
	id_t clone;
	dev_t ndev;
	int err;

	if (otyp != OTYP_CHR)
		return (ENXIO);
	if (m == NVD_CTL_MINOR) {
		/* the start: root only (drv_priv), as the card/renderD minors */
		if ((err = drv_priv(cr)) != 0)
			return (err);
		mutex_enter(&nvd_lock);
		err = nvd_start();
		mutex_exit(&nvd_lock);
		return (err);
	}
	/* only fdinsert's VOP_OPEN opens these, in the exporting process */
	if (nvd_minor_is_dmabuf(m))
		return (nv_drm_sunos_dmabuf_open(I915_IL_CLONE(m)));
	if ((g = nvd_gpu(*devp)) == NULL)
		return (ENXIO);
	if (I915_IL_CLONE(m) != 0)
		return (ENXIO);		/* clones are never opened by name */
	if (I915_IL_KIND(m) != I915_IL_CARD && I915_IL_KIND(m) != I915_IL_RENDER)
		return (ENXIO);		/* no text minors */
	/*
	 * Root only (seatd, a pfexec'd test tool), whatever the node's mode.
	 * The first open allocates the NVKMS device and powers the dGPU
	 * (patches/0002), and libdrm's illumos device scan opens every DRM
	 * node it can to read its PCI info (drm_sun_pciinfo), so a node a user
	 * can open would wake the GPU at every eglInitialize in the session.
	 * shortcut: root only until that scan stops opening nodes; lift it
	 * for render offload, which needs a user's renderD129.
	 */
	if ((err = drv_priv(cr)) != 0)
		return (err);
	if ((clone = id_alloc_nosleep(nvd_clones)) == -1)
		return (EBUSY);
	ndev = makedevice(getmajor(*devp),
	    I915_IL_MINOR(I915_IL_INST(m), I915_IL_KIND(m), clone));
	mutex_enter(&nvd_lock);
	err = drmopen(nvd_odev(g, ndev), (flag & FEXCL) ? O_EXCL : 0, S_IFCHR,
	    curproc);
	mutex_exit(&nvd_lock);
	if (err != 0) {
		id_free(nvd_clones, clone);
		return (err);
	}
	*devp = ndev;
	return (0);
}

static int
nvd_close(dev_t dev, int flag, int otyp, cred_t *cr)
{
	struct nvd_gpu *g = nvd_gpu(dev);
	minor_t m = getminor(dev);
	dev_t odev;
	int err;

	(void) flag; (void) otyp; (void) cr;
	if (m == NVD_CTL_MINOR)
		return (0);
	/* the slot's last fd is gone: drop the export's references */
	if (nvd_minor_is_dmabuf(m)) {
		nv_drm_sunos_dmabuf_close(I915_IL_CLONE(m));
		return (0);
	}
	if (g == NULL)
		return (ENXIO);
	if (I915_IL_CLONE(m) == 0)
		return (0);
	odev = nvd_odev(g, dev);
	mutex_enter(&nvd_lock);
	nv_drm_sunos_pollhead_clean(odev);
	err = drmclose(odev, 0, S_IFCHR, curproc);
	mutex_exit(&nvd_lock);
	id_free(nvd_clones, (id_t)I915_IL_CLONE(m));
	return (err);
}

static int
nvd_read(dev_t dev, struct uio *uio, cred_t *cr)
{
	struct nvd_gpu *g = nvd_gpu(dev);

	(void) cr;
	if (g == NULL || I915_IL_CLONE(getminor(dev)) == 0)
		return (ENXIO);
	return (drmread(nvd_odev(g, dev), uio,
	    (uio->uio_fmode & (FNDELAY | FNONBLOCK)) ? IO_NDELAY : 0));
}

static int
nvd_chpoll(dev_t dev, short events, int anyyet, short *reventsp,
    struct pollhead **phpp)
{
	struct nvd_gpu *g = nvd_gpu(dev);

	if (nvd_minor_is_dmabuf(getminor(dev))) {
		/* as i915: implicit fences are not waited for; always ready */
		(void) anyyet; (void) phpp;
		*reventsp = events & (POLLIN | POLLRDNORM | POLLOUT | POLLWRNORM);
		return (0);
	}
	if (g == NULL || I915_IL_CLONE(getminor(dev)) == 0)
		return (ENXIO);
	return (nv_drm_sunos_chpoll(nvd_odev(g, dev), events, anyyet,
	    reventsp, phpp));
}

/* As i915_il_ioctl: copy the Linux-encoded DRM argument in and out. */
static int
nvd_ioctl(dev_t dev, int cmd, intptr_t arg, int mode, cred_t *cr, int *rval)
{
	struct nvd_gpu *g = nvd_gpu(dev);
	struct i915_ioc x;
	caddr_t buf = NULL;
	int err;

	(void) cr;
	if (nvd_minor_is_dmabuf(getminor(dev))) {
		/* as i915: DMA_BUF_IOCTL_SYNC is a no-op, the rest ENOTTY */
		*rval = 0;
		return (I915_LIOC_TYPE((uint32_t)cmd) == 'b' &&
		    ((uint32_t)cmd & 0xffu) == 0 ? 0 : ENOTTY);
	}
	if (g == NULL || I915_IL_CLONE(getminor(dev)) == 0)
		return (ENXIO);
	if (i915_ioc_xlate((uint32_t)cmd, &x) != 0)
		return (ENOTTY);
	*rval = 0;
	if (x.size != 0) {
		buf = kmem_zalloc(x.size, KM_SLEEP);
		if (x.in && ddi_copyin((void *)arg, buf, x.size, mode) != 0) {
			kmem_free(buf, x.size);
			return (EFAULT);
		}
	}
	err = drmioctl(nvd_odev(g, dev), x.ocmd, buf, 0, curproc);
	if (err == ERESTART || err == EJUSTRETURN)
		err = EINTR;		/* illumos restarts nothing for drivers */
	if (err == 0 && x.out && ddi_copyout(buf, (void *)arg, x.size, mode))
		err = EFAULT;
	if (buf != NULL)
		kmem_free(buf, x.size);
	return (err);
}

/*
 * GEM mmap (D2.3): dumb buffers and every nvkms-memory object in video
 * memory. MAP_DUMB (or NVIDIA's GEM_MAP_OFFSET) gives a fake offset; mmap(2)
 * of the DRM fd there maps the object's range of the GPU's FB BAR (BAR1),
 * write-combined, as upstream nv_drm_mmap() + drm_gem_mmap_obj() do on
 * Linux. The object stays referenced while any piece of the mapping exists,
 * and the object holds the NVKMS device (patches/0002), so the GPU stays
 * powered while mapped; it holds the GC6 blocker too (patches/0003).
 *
 * devmap(9E) runs before the user mapping exists and devmap_setup() frees
 * its handles without a devmap_unmap callback if making the mapping fails,
 * so it takes only a temporary reference: it checks everything (object,
 * permission, BAR range) and sets the handle up. devmap_map, once the
 * mapping exists, looks the object up again, checks it still lies where the
 * handle points, and keeps that reference. Until then (or if the check
 * fails) the mapping has no reference and nvd_dm_access refuses its faults;
 * devmap_map never fails, because devmap_setup leaves a segment behind with
 * no handles when it does. The last devmap_unmap runs under the address
 * space's writer lock, so the object is released from a taskq (it calls into
 * NVKMS and RM).
 */
struct nvd_map {
	void			*m_obj;		/* GEM object reference */
	volatile uint32_t	m_refs;		/* devmap handles sharing it */
	struct task		m_task;		/* the release (nvd_map_free) */
};

static struct taskq	*nvd_unmap_tq;

static ddi_device_acc_attr_t nvd_wc_attr = {
	.devacc_attr_version = DDI_DEVICE_ATTR_V0,
	.devacc_attr_endian_flags = DDI_NEVERSWAP_ACC,
	.devacc_attr_dataorder = DDI_MERGING_OK_ACC,	/* write-combining */
};

/* The GPU's FB BAR: its "reg" index and assigned address (nvidia_drm_bar1.h). */
static int
nvd_gpu_bar1(struct nvd_gpu *g, struct nvd_bar1 *b)
{
	int *reg, *aa;
	uint_t nreg, naa;
	int err;

	if (ddi_prop_lookup_int_array(DDI_DEV_T_ANY, g->g_gpu_dip,
	    DDI_PROP_DONTPASS, "reg", &reg, &nreg) != DDI_PROP_SUCCESS)
		return (ENXIO);
	if (ddi_prop_lookup_int_array(DDI_DEV_T_ANY, g->g_gpu_dip,
	    DDI_PROP_DONTPASS, "assigned-addresses", &aa, &naa) !=
	    DDI_PROP_SUCCESS) {
		ddi_prop_free(reg);
		return (ENXIO);
	}
	err = nvd_bar1_locate(reg, nreg, aa, naa, b);
	ddi_prop_free(aa);
	ddi_prop_free(reg);
	return (err);
}

/*
 * The object at fake offset off of the DRM file behind dev, referenced, and
 * where its first len bytes (rounded to pages) lie in the FB BAR. 0 or an
 * errno.
 */
static int
nvd_gem_lookup(struct nvd_gpu *g, dev_t dev, offset_t off, size_t len,
    struct nvd_bar1 *b, uint64_t *roffp, uint64_t *rlenp, void **objp)
{
	uint64_t start, pages, pa, size;
	int err;

	if ((err = nvd_vma_req(off, len, &start, &pages, rlenp)) != 0 ||
	    (err = nvd_gpu_bar1(g, b)) != 0)
		return (err);
	err = nv_drm_sunos_gem_map(nvd_odev(g, dev), start, pages, objp, &pa,
	    &size);
	if (err != 0)
		return (err);
	if ((err = nvd_bar1_range(b, pa, size, *rlenp, roffp)) != 0)
		nv_drm_sunos_gem_put(*objp);
	return (err);
}

static void
nvd_map_free(void *arg)
{
	struct nvd_map *m = arg;

	nv_drm_sunos_gem_put(m->m_obj);
	kmem_free(m, sizeof (*m));
}

static int
nvd_dm_map(devmap_cookie_t dhp, dev_t dev, uint_t flags, offset_t off,
    size_t len, void **pvtp)
{
	devmap_handle_t *h = (devmap_handle_t *)dhp;
	struct nvd_gpu *g = nvd_gpu(dev);
	struct nvd_bar1 b;
	struct nvd_map *m;
	uint64_t roff, rlen;
	void *obj;

	*pvtp = NULL;
	if (g == NULL || (flags & MAP_TYPE) != MAP_SHARED ||
	    nvd_gem_lookup(g, dev, off, len, &b, &roff, &rlen, &obj) != 0)
		goto dead;
	if (rlen != len ||
	    h->dh_pfn != (pfn_t)((b.base + roff) >> NVD_PAGE_SHIFT)) {
		nv_drm_sunos_gem_put(obj);
		goto dead;
	}
	m = kmem_zalloc(sizeof (*m), KM_SLEEP);
	m->m_obj = obj;
	m->m_refs = 1;
	membar_producer();	/* devmap_map holds no lock: a fork's dup may read it */
	*pvtp = m;
	return (0);
dead:
	/* the object went away (or moved) between devmap(9E) and here */
	cmn_err(CE_NOTE, "!nvidia_drm: mmap at 0x%llx: no object there any "
	    "more; the mapping faults", (unsigned long long)off);
	return (0);
}

static int
nvd_dm_access(devmap_cookie_t dhp, void *pvtp, offset_t off, size_t len,
    uint_t type, uint_t rw)
{
	if (pvtp == NULL)
		return (EFAULT);	/* no object reference behind it */
	return (devmap_default_access(dhp, pvtp, off, len, type, rw));
}

static int
nvd_dm_dup(devmap_cookie_t dhp, void *pvtp, devmap_cookie_t ndhp,
    void **npvtp)
{
	struct nvd_map *m = pvtp;

	(void) dhp; (void) ndhp;
	if (m != NULL)
		atomic_inc_32(&m->m_refs);
	*npvtp = m;
	return (0);
}

static void
nvd_dm_unmap(devmap_cookie_t dhp, void *pvtp, offset_t off, size_t len,
    devmap_cookie_t ndhp1, void **npvtp1, devmap_cookie_t ndhp2,
    void **npvtp2)
{
	struct nvd_map *m = pvtp;

	(void) dhp; (void) off; (void) len;
	/* a partial unmap leaves one or two pieces that keep the reference */
	if (ndhp1 != NULL) {
		if (m != NULL)
			atomic_inc_32(&m->m_refs);
		*npvtp1 = m;
	}
	if (ndhp2 != NULL) {
		if (m != NULL)
			atomic_inc_32(&m->m_refs);
		*npvtp2 = m;
	}
	if (m == NULL || atomic_dec_32_nv(&m->m_refs) != 0)
		return;
	task_set(&m->m_task, nvd_map_free, m);
	(void) task_add(nvd_unmap_tq, &m->m_task);
}

static struct devmap_callback_ctl nvd_dm_ops = {
	.devmap_rev = DEVMAP_OPS_REV,
	.devmap_map = nvd_dm_map,
	.devmap_access = nvd_dm_access,
	.devmap_dup = nvd_dm_dup,
	.devmap_unmap = nvd_dm_unmap,
};

static int
nvd_devmap(dev_t dev, devmap_cookie_t dhp, offset_t off, size_t len,
    size_t *maplen, uint_t model)
{
	struct nvd_gpu *g = nvd_gpu(dev);
	struct nvd_bar1 b;
	uint64_t roff, rlen;
	void *obj;
	int err;

	(void) model;
	if (g == NULL || I915_IL_CLONE(getminor(dev)) == 0)
		return (ENXIO);
	if ((err = nvd_gem_lookup(g, dev, off, len, &b, &roff, &rlen,
	    &obj)) != 0)
		return (err);
	/* no PROT_EXEC: video memory is not code */
	if (devmap_devmem_setup(dhp, g->g_gpu_dip, &nvd_dm_ops, b.rnumber,
	    (offset_t)roff, (size_t)rlen, PROT_READ | PROT_WRITE | PROT_USER,
	    0, &nvd_wc_attr) != DDI_SUCCESS)
		err = ENXIO;
	nv_drm_sunos_gem_put(obj);	/* devmap_map takes the lasting one */
	if (err == 0)
		*maplen = (size_t)rlen;
	return (err);
}

/* devmap needs shared mappings: a private copy of video memory is not one */
static int
nvd_segmap(dev_t dev, off_t off, struct as *as, caddr_t *addrp, off_t len,
    uint_t prot, uint_t maxprot, uint_t flags, cred_t *cr)
{
	if ((flags & MAP_TYPE) != MAP_SHARED)
		return (EINVAL);
	return (ddi_devmap_segmap(dev, off, as, addrp, len, prot, maxprot,
	    flags, cr));
}

/*
 * prop_op(9E): specfs sizes a character device from its "Size" property
 * (spec_size), which is what lseek(fd, 0, SEEK_END) on a dma-buf fd returns.
 * Mesa's kms_swrast reads an imported buffer's size that way.
 */
static int
nvd_prop_op(dev_t dev, dev_info_t *dip, ddi_prop_op_t op, int flags,
    char *name, caddr_t valuep, int *lengthp)
{
	int64_t sz;

	if (dev != DDI_DEV_T_ANY && dev != DDI_DEV_T_NONE &&
	    nvd_minor_is_dmabuf(getminor(dev)) &&
	    (sz = nv_drm_sunos_dmabuf_size(I915_IL_CLONE(getminor(dev)))) >= 0)
		return (ddi_prop_op_size(dev, dip, op, flags, name, valuep,
		    lengthp, (uint64_t)sz));
	return (ddi_prop_op(dev, dip, op, flags, name, valuep, lengthp));
}

static struct cb_ops nvd_cb_ops = {
	.cb_open = nvd_open,
	.cb_close = nvd_close,
	.cb_strategy = nodev,
	.cb_print = nodev,
	.cb_dump = nodev,
	.cb_read = nvd_read,
	.cb_write = nodev,
	.cb_ioctl = nvd_ioctl,
	.cb_devmap = nvd_devmap,
	.cb_mmap = nodev,
	.cb_segmap = nvd_segmap,
	.cb_chpoll = nvd_chpoll,
	.cb_prop_op = nvd_prop_op,
	.cb_str = NULL,
	.cb_flag = D_NEW | D_MP | D_64BIT | D_DEVMAP,
	.cb_rev = CB_REV,
	.cb_aread = nodev,
	.cb_awrite = nodev,
};

static struct dev_ops nvd_dev_ops = {
	.devo_rev = DEVO_REV,
	.devo_refcnt = 0,
	.devo_getinfo = nvd_getinfo,
	.devo_identify = nulldev,
	.devo_probe = nulldev,
	.devo_attach = nvd_attach,
	.devo_detach = nvd_detach,
	.devo_reset = nodev,
	.devo_cb_ops = &nvd_cb_ops,
	.devo_bus_ops = NULL,
	.devo_power = NULL,
	.devo_quiesce = ddi_quiesce_not_needed,
};

/*
 * drv/nvidia_modeset: NVKMS (nvKmsKapiGetFunctionsTable, the KAPI F16/F32
 * helpers) and, through its own NEEDED, drv/nvidia. misc/gfx_private: the
 * write-combined kernel mappings.
 */
char _depends_on[] = "drv/nvidia_modeset misc/gfx_private";

static struct modldrv nvd_modldrv = {
	&mod_driverops,
	"nvidia-drm (NVKMS over OpenBSD drm)",
	&nvd_dev_ops,
};

static struct modlinkage nvd_modlinkage = {
	MODREV_1, { &nvd_modldrv, NULL }
};

int
_init(void)
{
	int err;

	mutex_init(&nvd_lock, NULL, MUTEX_DRIVER, NULL);
	mutex_init(&nvd_wclock, NULL, MUTEX_DRIVER, NULL);
	obsd_compat_init();
	nvd_clones = id_space_create("nvidia_drm_clone", 1,
	    I915_IL_CLONE_MAX + 1);
	nvd_unmap_tq = taskq_create("nvidia_drm_unmap", 1, IPL_TTY, 0);
	if ((err = mod_install(&nvd_modlinkage)) != 0) {
		taskq_destroy(nvd_unmap_tq);
		id_space_destroy(nvd_clones);
		obsd_compat_fini();
		mutex_destroy(&nvd_wclock);
		mutex_destroy(&nvd_lock);
	}
	return (err);
}

int
_fini(void)
{
	int err;

	/* NVKMS calls back into nvidia-drm (callbacks, drm devices) */
	if (nvd_inited)
		return (EBUSY);
	if ((err = mod_remove(&nvd_modlinkage)) != 0)
		return (err);
	taskq_destroy(nvd_unmap_tq);	/* waits for pending releases */
	id_space_destroy(nvd_clones);
	obsd_compat_fini();
	mutex_destroy(&nvd_wclock);
	mutex_destroy(&nvd_lock);
	return (0);
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&nvd_modlinkage, mi));
}
