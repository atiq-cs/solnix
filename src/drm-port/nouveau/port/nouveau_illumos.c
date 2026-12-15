/* SPDX-License-Identifier: MIT */
/*
 * nouveau_illumos.c -- the illumos driver entry points for Linux nouveau on
 * the OpenBSD drm layer, in the shape of src/drm-port/i915/i915_illumos.c.
 *
 * What it does:
 *   _init/_fini/_info: modlinkage for the "nouveau" driver; _init brings up
 *     the OpenBSD compat layer (obsd_compat_init).
 *   attach (DDI): pci_config_setup, check the node is an NVIDIA display
 *     controller, create the card<N> and renderD<128+N> minors.  No BAR is
 *     mapped and no firmware is read.  It also sets nouveau_drm.c's modeset
 *     parameter from nouveau.conf's "modeset" (default 2, headless: the render
 *     node and accel but no display engine, since these laptops' dGPU drives
 *     no panel), before any open runs the drm attach.  With runpm (the
 *     default) the GPU is parked in PCI D3hot until the first open, and
 *     nouveau.conf's ddi-forceattach brings this attach to early boot.
 *   first use of an open card or renderD clone (any ioctl but
 *     DRM_IOCTL_GET_PCIINFO, a read, a poll or an mmap; nouveau_il_live): the
 *     nouveau attach (nouveau_obsd_attach in the port patch of nouveau_drm.c:
 *     drm_attach_pci, then nvkm_device_pci_new and nouveau_drm_device_init,
 *     which boots GSP-RM), then drmopen.  An open alone does neither, so a
 *     device scan that opens every DRM node for its PCI ids (libdrm's
 *     drmGetDevices2, run by Mesa's EGL and Vulkan loaders) leaves the GPU
 *     in D3hot; GET_PCIINFO is answered from the node's properties.
 *   cdev: clone minors per open (i915_drmioc.h layout) into drmopen/
 *     drmclose/drmread/drmioctl; ioctls decoded from the Linux _IOC encoding
 *     solnix userland uses (i915_ioc_xlate), the argument copied in and out
 *     here as OpenBSD's sys_ioctl does; poll over the drm_file's selinfo.
 *   detach: nouveau_obsd_detach (nouveau_drm_device_remove, the Linux remove
 *     path), then the drm child; refused while a file, a devmap mapping or a
 *     drm reference holds the device.
 *   runtime power-off (N5, nouveau.conf runpm, default 1): the same detach
 *     once nothing has held the device for NOUVEAU_IL_HOLDOFF_S, then PCI
 *     D3hot, or D3cold through the root port's _PR3 with pr3=1
 *     (src/drm-port/dgpu-pr3); the next open of card or renderD brings the
 *     GPU back to D0 and attaches again (nouveau_il_power_off).
 *
 * NOT BOUND TO ANYTHING.  Nothing installs an alias for this driver unless a
 * system sets hardware.graphics.nvidia.driver = "nouveau"
 * (modules/config/graphics-gpu.nix).
 *
 *   devmap: mmap of a drm clone at a BO's map_handle maps the whole BO
 *     (nouveau_glue_bo_map pins it): a BO behind the BAR straight from
 *     BAR1, system pages through a kernel map, as i915_il_devmap does for
 *     dumb buffers.
 *   kstat nouveau:<inst>:gsp {managed}: 1 while GSP-RM runs on the GPU and
 *     answers (nouveau_glue_gsp_managed), read live; the thermal guard's
 *     "managed" test (N5).
 *   kstat nouveau:<inst>:pm {d3, d3cold, offs, ons}: 1 while the GPU is in
 *     D3hot, 1 while its slot is cut, and the runtime power-offs and
 *     power-ons so far.
 *   kstat nouveau:<inst>:mem {used, total}: the dGPU's VRAM in bytes, read
 *     passively (nouveau_il_mem_update): nonzero only while the attach is up
 *     and GSP-RM manages the GPU, 0 when it is parked cold.  The read never
 *     touches the hardware, so a reader (btm's memory widget) cannot wake
 *     the GPU.
 */
#include <sys/types.h>
#include <sys/modctl.h>
#include <sys/conf.h>
#include <sys/stat.h>
#include <sys/file.h>
#include <sys/id_space.h>
#include <sys/kstat.h>
#include <sys/gfx_private.h>
#include <sys/ddidevmap.h>
#include <obsd_prelude.h>
#include "i915_drmioc.h"
#include "nvidia_drm_bar1.h"
#include "dgpu_pr3.h"

/* The port patch of nouveau_drm.c (nouveau-glue.patch). */
struct drm_device;
extern int nouveau_obsd_attach(struct pci_attach_args *, struct device *,
    struct drm_device **);
extern void nouveau_obsd_detach(struct drm_device *);
/*
 * nouveau_drm.c's modeset module parameter (0 off, 1 full KMS, 2 headless).
 * The DDI attach sets it from nouveau.conf's "modeset" before the first drm
 * attach reads it (nouveau_obsd_attach).
 */
extern int nouveau_modeset;
/* nouveau_glue.c */
extern int nouveau_glue_drm_unit(struct drm_device *);
extern int nouveau_glue_chpoll(dev_t, short, int, short *, struct pollhead **);
extern void nouveau_glue_pollhead_clean(dev_t);
extern int nouveau_glue_open_count(struct drm_device *);
extern int nouveau_glue_drm_refs(struct drm_device *);
extern void nouveau_glue_drm_free(struct drm_device *);
extern void nouveau_glue_selftest(struct drm_device *);
extern int nouveau_glue_bo_map(dev_t, uint64_t, size_t, void **, uint64_t *,
    size_t *, int *, void **);
extern void nouveau_glue_bo_unmap(void *);
extern int nouveau_glue_gsp_managed(struct drm_device *);
extern void nouveau_glue_vram(struct drm_device *, uint64_t *, uint64_t *);
extern int nouveau_glue_nvif(dev_t, void *, uint32_t);
extern void nouveau_glue_dmabuf_register(dev_info_t *, major_t, int);
extern int nouveau_glue_dmabuf_open(uint32_t);
extern void nouveau_glue_dmabuf_close(uint32_t);
extern int64_t nouveau_glue_dmabuf_size(uint32_t);
extern int nouveau_glue_dmabuf_chpoll(uint32_t, short, int, short *,
    struct pollhead **);
extern int nouveau_glue_dmabuf_export_sync(uint32_t, uint32_t, int *);
extern int nouveau_glue_dmabuf_import_sync(uint32_t, uint32_t, int);
extern int nouveau_glue_dmabuf_map(uint32_t, void **, uint64_t *, size_t *,
    int *, void **);

/* DRM_COMMAND_BASE + DRM_NOUVEAU_NVIF (nouveau_drm.h): the ioctl number byte. */
#define	NOUVEAU_IL_NVIF_NR	(0x40 + 0x07)
/*
 * drm_sched's fence pool (scheduler/sched_fence.c).  Linux creates it in
 * the gpu-sched module's init; this module carries its own copy of the
 * scheduler, so _init and _fini do it.  The VM_BIND and EXEC jobs take
 * their fences from it.
 */
extern int drm_sched_fence_slab_init(void);
extern void drm_sched_fence_slab_fini(void);

#define	NOUVEAU_IL_MAXUNIT	4	/* obsd_glue.c OBSD_DRM_MAXUNIT */
#define	PCI_VENDOR_NVIDIA	0x10de
#define	PCI_CLASS_DISPLAY_BASE	0x03
/*
 * The pseudo node's cold-attach minor (nouveau-poweron, root only): a kind
 * (bits 7:0) that is none of card/render/dmabuf/bl/text, so it can never
 * collide with a GPU node's minors (i915_drmioc.h I915_IL_MINOR).  Its open
 * powers on and attaches a GPU tzmon cut at boot (nouveau_il_cold_poweron).
 */
#define	NOUVEAU_IL_MINOR_POWERON	0x000000feu
/* Linux nouveau's runtime PM autosuspend delay (nouveau_drm.c, 5000 ms). */
#define	NOUVEAU_IL_HOLDOFF_S	5
#define	NOUVEAU_IL_PMCSR_NSR	0x0008	/* PMCSR No_Soft_Reset */
/* The config saved at a power-off: the command register and BARs 0-5. */
#define	NOUVEAU_IL_NCFG		7

struct nouveau_il {
	dev_info_t		*il_dip;
	ddi_acc_handle_t	il_cfg;
	struct obsd_pci_chipset	il_pc;
	struct obsd_bus_space	il_memt, il_iot;
	struct bus_dma_tag	il_dmat;
	struct pci_attach_args	il_pa;
	struct device		il_parent;	/* the "pci" parent */
	struct drm_device	*il_drm;	/* drm_attach_pci's device */
	int			il_bus, il_dev, il_fn;
	int			il_cardn;	/* the N of card<N>, -1 unset */
	kmutex_t		il_lock;	/* drm attach, detach, power */
	int			il_drm_state;	/* 0 not up, 1 up, -1 failed */
	int			il_drmunit;	/* drm_cd unit */
	kstat_t			*il_intr_ks;	/* nouveau:<inst>:intr */
	kstat_t			*il_gsp_ks;	/* nouveau:<inst>:gsp */
	kstat_t			*il_mem_ks;	/* nouveau:<inst>:mem */
	kstat_t			*il_pm_ks;	/* nouveau:<inst>:pm */
	uint_t			il_maps;	/* live devmap pins */
	ddi_taskq_t		*il_pmtq;	/* off task; NULL: runpm=0 */
	kcondvar_t		il_pmcv;	/* wakes the off task */
	int			il_off_pending;	/* off task queued or waiting */
	int			il_pmstop;	/* detach: off task ends */
	clock_t			il_idle_since;	/* lbolt of the idle edge */
	int			il_pmcap;	/* PM cap offset, 0 unknown */
	int			il_d3;		/* in D3hot (since an off) */
	int			il_pr3mode;	/* nouveau.conf pr3 */
	dgpu_pr3_t		*il_pr3;	/* pr3=1 and a _PR3 resource */
	int			il_cold;	/* slot cut (D3cold) */
	int			il_nod3_noted;	/* no-D3hot note logged */
	uint32_t		il_cfgsave[NOUVEAU_IL_NCFG];
	uint64_t		il_offs, il_ons;
	uint_t			il_npend;	/* clones opened, not promoted */
	uint64_t		il_pciinfo;	/* GET_PCIINFO without an attach */
};

/*
 * A clone's state (nouveau_il_clone_st, by clone index; il_lock of its
 * instance).  An open makes a PENDING clone: no drm_file and nothing done to
 * the GPU.  Its first use beyond DRM_IOCTL_GET_PCIINFO promotes it
 * (nouveau_il_live): the nouveau attach if the GPU is not up, then drmopen.
 */
#define	NOUVEAU_IL_CL_PENDING	0x1
#define	NOUVEAU_IL_CL_EXCL	0x2	/* opened FEXCL */
#define	NOUVEAU_IL_CL_LIVE	0x4	/* drmopen done: a drm_file */
static uint8_t nouveau_il_clone_st[I915_IL_CLONE_MAX + 1];

/* struct drm_pciinfo (OpenBSD drm.h), the argument of DRM_IOCTL_GET_PCIINFO. */
struct nouveau_il_pciinfo {
	uint16_t	domain;
	uint8_t		bus, dev, func;
	uint16_t	vendor_id, device_id, subvendor_id, subdevice_id;
	uint8_t		revision_id;
};
CTASSERT(sizeof (struct nouveau_il_pciinfo) == 16);
#define	NOUVEAU_IL_PCIINFO_NR	0x15	/* DRM_IOR(0x15, struct drm_pciinfo) */

/*
 * The interrupt counters of one instance, as kstat nouveau:<inst>:intr:
 * every call of the handler, and the calls nvkm claimed (IRQ_HANDLED).
 * A fixed line is shared, so unclaimed calls are other devices' interrupts.
 */
struct nouveau_il_intr_kstat {
	kstat_named_t	ik_calls;
	kstat_named_t	ik_claimed;
};

/*
 * kstat nouveau:<inst>:gsp, computed at each read (nouveau_il_gsp_update):
 * managed is 1 only while the drm attach is up and GSP-RM runs and answers.
 */
struct nouveau_il_gsp_kstat {
	kstat_named_t	gk_managed;
};

/*
 * kstat nouveau:<inst>:mem, computed at each read (nouveau_il_mem_update):
 * the dGPU's VRAM in bytes.  Read passively, only while the drm attach is
 * up and GSP-RM manages the GPU; when the GPU is parked cold both fields
 * read 0 and nothing touches the hardware (nouveau_il_mem_update), so a
 * reader such as btm never wakes it.
 */
struct nouveau_il_mem_kstat {
	kstat_named_t	mk_used;
	kstat_named_t	mk_total;
};

/* kstat nouveau:<inst>:pm, computed at each read (nouveau_il_pm_update). */
struct nouveau_il_pm_kstat {
	kstat_named_t	pk_d3;
	kstat_named_t	pk_d3cold;
	kstat_named_t	pk_offs;
	kstat_named_t	pk_ons;
	kstat_named_t	pk_pciinfo;
};

static void *nouveau_il_state;
/* Clone indices for card/render opens, shared by every instance. */
static id_space_t *nouveau_il_clones;
/* Instance of each interrupt cookie (nouveau_il_irq_dip). */
static dev_info_t *nouveau_il_dips[NOUVEAU_IL_MAXUNIT];
/* nouveau.conf's drm-card-base, as the last attach read it (default 0). */
static int nouveau_il_card_base;
/* The pseudo node (nouveau-poweron): its dip, for getinfo. */
static dev_info_t *nouveau_il_poweron_dip;

/*
 * Count one call of nouveau's interrupt handler for the instance behind
 * cookie irq (nouveau_il_irq_dip's numbering).  Called by the interrupt
 * trampoline in port/nv_illumos.c, at interrupt level.
 */
void
nouveau_il_intr_note(unsigned int irq, int claimed)
{
	struct nouveau_il *il;
	struct nouveau_il_intr_kstat *ik;

	if (irq == 0 || irq > NOUVEAU_IL_MAXUNIT)
		return;
	il = ddi_get_soft_state(nouveau_il_state, (int)irq - 1);
	if (il == NULL || il->il_intr_ks == NULL)
		return;
	ik = il->il_intr_ks->ks_data;
	atomic_inc_64(&ik->ik_calls.value.ui64);
	if (claimed)
		atomic_inc_64(&ik->ik_claimed.value.ui64);
}

/*
 * ks_update for nouveau:<inst>:gsp.  il_lock orders the read against the
 * drm attach and detach, so il_drm is either up or not looked at.
 */
static int
nouveau_il_gsp_update(kstat_t *ks, int rw)
{
	struct nouveau_il *il = ks->ks_private;
	struct nouveau_il_gsp_kstat *gk = ks->ks_data;

	if (rw == KSTAT_WRITE)
		return (EACCES);
	mutex_enter(&il->il_lock);
	gk->gk_managed.value.ui32 = il->il_drm_state > 0 ?
	    (uint32_t)nouveau_glue_gsp_managed(il->il_drm) : 0;
	mutex_exit(&il->il_lock);
	return (0);
}

/*
 * ks_update for nouveau:<inst>:mem.  il_lock orders the read against the
 * drm attach and detach, like the gsp kstat's.  The VRAM figures come only
 * from a GPU that is attached and GSP-RM manages (gsp:managed); when it is
 * parked cold (D3cold, no attach, or GSP down) both fields read 0 and
 * nouveau_glue_vram is never called, so the read never touches the hardware
 * and never wakes the GPU.  This mirrors the gsp kstat's managed guard.
 */
static int
nouveau_il_mem_update(kstat_t *ks, int rw)
{
	struct nouveau_il *il = ks->ks_private;
	struct nouveau_il_mem_kstat *mk = ks->ks_data;
	uint64_t used = 0, total = 0;

	if (rw == KSTAT_WRITE)
		return (EACCES);
	mutex_enter(&il->il_lock);
	if (il->il_drm_state > 0 && nouveau_glue_gsp_managed(il->il_drm))
		nouveau_glue_vram(il->il_drm, &used, &total);
	mk->mk_used.value.ui64 = used;
	mk->mk_total.value.ui64 = total;
	mutex_exit(&il->il_lock);
	return (0);
}

/* ks_update for nouveau:<inst>:pm, ordered by il_lock as the gsp kstat's. */
static int
nouveau_il_pm_update(kstat_t *ks, int rw)
{
	struct nouveau_il *il = ks->ks_private;
	struct nouveau_il_pm_kstat *pk = ks->ks_data;

	if (rw == KSTAT_WRITE)
		return (EACCES);
	mutex_enter(&il->il_lock);
	pk->pk_d3.value.ui32 = (uint32_t)il->il_d3;
	pk->pk_d3cold.value.ui32 = (uint32_t)il->il_cold;
	pk->pk_offs.value.ui64 = il->il_offs;
	pk->pk_ons.value.ui64 = il->il_ons;
	pk->pk_pciinfo.value.ui64 = il->il_pciinfo;
	mutex_exit(&il->il_lock);
	return (0);
}

/*
 * Move the GPU to D3hot (to_d3 1) or back to D0 (0) through its PM
 * capability's PMCSR, with il_lock held and no drm attach up.
 *
 * D3hot is entered only when PMCSR reads No_Soft_Reset 1: the function
 * then keeps its configuration (BARs, command register, Resizable BAR
 * sizes) across D3hot -> D0, so the next attach finds the BIOS layout.
 * A GPU without it stays in D0, and that is logged once.  On the way in,
 * the command register and BARs are saved, and on the way back they are
 * compared with what the GPU reads after its 10 ms D3hot -> D0 delay
 * (PCIe 5.0 5.9); any difference is put back and logged.  Nothing powers
 * the slot off here: the root port's _PR3 power resource is not touched.
 */
static void
nouveau_il_pci_power(struct nouveau_il *il, int to_d3)
{
	int inst = ddi_get_instance(il->il_dip), i;
	uint16_t pmcsr;
	uint32_t v;

	if (il->il_pmcap == 0 && pci_get_capability(&il->il_pc,
	    il->il_pc.pc_self, PCI_CAP_PWRMGMT, &il->il_pmcap, NULL) == 0)
		return;
	pmcsr = pci_config_get16(il->il_cfg, il->il_pmcap + PCI_PMCSR);
	if (to_d3) {
		if (!(pmcsr & NOUVEAU_IL_PMCSR_NSR)) {
			if (!il->il_nod3_noted)
				cmn_err(CE_NOTE, "!nouveau%d: no D3hot (PMCSR "
				    "0x%x: No_Soft_Reset 0): stays in D0 while "
				    "detached", inst, pmcsr);
			il->il_nod3_noted = 1;
			return;
		}
		il->il_cfgsave[0] = pci_config_get32(il->il_cfg,
		    PCI_COMMAND_STATUS_REG);
		for (i = 1; i < NOUVEAU_IL_NCFG; i++)
			il->il_cfgsave[i] = pci_config_get32(il->il_cfg,
			    PCI_MAPREG_START + 4 * (i - 1));
		pci_config_put16(il->il_cfg, il->il_pmcap + PCI_PMCSR,
		    (pmcsr & ~PCI_PMCSR_STATE_MASK) | PCI_PMCSR_STATE_D3);
		drv_usecwait(10000);
		pmcsr = pci_config_get16(il->il_cfg, il->il_pmcap + PCI_PMCSR);
		il->il_d3 =
		    (pmcsr & PCI_PMCSR_STATE_MASK) == PCI_PMCSR_STATE_D3;
		if (!il->il_d3)
			cmn_err(CE_WARN, "nouveau%d: D3hot refused (PMCSR "
			    "0x%x)", inst, pmcsr);
		return;
	}
	if (!il->il_d3)
		return;
	pci_config_put16(il->il_cfg, il->il_pmcap + PCI_PMCSR,
	    (pmcsr & ~PCI_PMCSR_STATE_MASK) | PCI_PMCSR_STATE_D0);
	drv_usecwait(10000);
	il->il_d3 = 0;
	for (i = 1; i < NOUVEAU_IL_NCFG; i++) {
		v = pci_config_get32(il->il_cfg,
		    PCI_MAPREG_START + 4 * (i - 1));
		if (v == il->il_cfgsave[i])
			continue;
		cmn_err(CE_WARN, "nouveau%d: BAR%d 0x%x after D3hot, was 0x%x: "
		    "restored", inst, i - 1, v, il->il_cfgsave[i]);
		pci_config_put32(il->il_cfg, PCI_MAPREG_START + 4 * (i - 1),
		    il->il_cfgsave[i]);
	}
	v = pci_config_get32(il->il_cfg, PCI_COMMAND_STATUS_REG) & 0xffff;
	if (v != (il->il_cfgsave[0] & 0xffff))
		pci_config_put16(il->il_cfg, PCI_COMMAND_STATUS_REG,
		    (uint16_t)il->il_cfgsave[0]);
}

/* The power state nouveau left the GPU in, for the log. */
static const char *
nouveau_il_pstate(struct nouveau_il *il)
{
	return (il->il_cold ? "D3cold" : il->il_d3 ? "D3hot" : "D0");
}

/*
 * Power the GPU down, with il_lock held and no drm attach up: D3cold
 * through the root port's _PR3 power resource when nouveau.conf's pr3=1
 * found one at attach (dgpu_pr3.c), else N5's D3hot.  A D3cold that cannot
 * save the config space cuts nothing, and D3hot is used.
 */
static void
nouveau_il_power_down(struct nouveau_il *il)
{
	if (il->il_pr3 != NULL && dgpu_pr3_off(il->il_pr3, il->il_cfg) == 0) {
		il->il_cold = 1;
		return;
	}
	nouveau_il_pci_power(il, 1);
}

/*
 * Back to D0 for the nouveau attach, with il_lock held.  From D3cold: _ON,
 * then the Resizable BAR, BAR and Max_Payload_Size restore and its verify,
 * before nvkm maps a BAR (the X1 Extreme Gen 5's BAR1 is a 16 GB resized
 * BAR, and its _ON restores no config space).  From D3hot: N5's exit, and
 * with pr3=2 the same restore and verify (the restore's code, on a GPU
 * whose slot cannot be cut).  0, or EIO: the GPU is not fit for nvkm (after
 * a D3cold it is cut again, and the next open tries again).
 */
static int
nouveau_il_power_up(struct nouveau_il *il)
{
	uint16_t cmd;

	if (il->il_cold) {
		if (dgpu_pr3_on(il->il_pr3, il->il_cfg) != 0)
			return (EIO);
		il->il_cold = 0;
		return (0);
	}
	nouveau_il_pci_power(il, 0);
	if (il->il_pr3mode != 2)
		return (0);
	if (dgpu_restore_bars(il->il_dip, il->il_cfg, "pr3 check", &cmd) != 0)
		return (EIO);
	pci_config_put16(il->il_cfg, PCI_COMMAND_STATUS_REG, cmd);
	return (0);
}

/* PCI bus/dev/fn of the node, from the first "reg" entry's phys.hi. */
static int
nouveau_il_bdf(dev_info_t *dip, int *bus, int *dev, int *fn)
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

/*
 * The dip behind an interrupt cookie: nouveau_obsd_attach sets pdev->irq to
 * the parent's unit plus one, which is this instance's number plus one.
 * Called by nouveau_request_irq (port/nv_illumos.c).
 */
dev_info_t *
nouveau_il_irq_dip(unsigned int irq)
{
	if (irq == 0 || irq > NOUVEAU_IL_MAXUNIT)
		return (NULL);
	return (nouveau_il_dips[irq - 1]);
}

static int
nouveau_il_attach(dev_info_t *dip, ddi_attach_cmd_t cmd)
{
	struct nouveau_il *il;
	uint16_t ven;
	uint32_t class;
	int inst = ddi_get_instance(dip), bus, d, fn, base;
	char card[16], render[16];

	if (cmd != DDI_ATTACH)
		return (DDI_FAILURE);
	/*
	 * The pseudo node (nouveau.conf name="nouveau" parent="pseudo"): it
	 * attaches regardless of the GPU node's state, so it is still here when
	 * tzmon has cut the slot and offlined the GPU node at boot.  It owns
	 * only the root-only nouveau-poweron minor, whose open powers the GPU
	 * on and attaches nouveau to it (nouveau_il_cold_poweron).  It touches
	 * no GPU and allocates no soft state; nouveau's GPU attach runs on the
	 * real display node (below) once the cold attach onlines it.
	 */
	if (strcmp(ddi_node_name(ddi_get_parent(dip)), "pseudo") == 0) {
		if (ddi_create_minor_node(dip, "nouveau-poweron", S_IFCHR,
		    NOUVEAU_IL_MINOR_POWERON, DDI_PSEUDO, 0) != DDI_SUCCESS) {
			cmn_err(CE_WARN, "!nouveau: no nouveau-poweron minor: no "
			    "cold attach");
			return (DDI_FAILURE);
		}
		nouveau_il_poweron_dip = dip;
		ddi_report_dev(dip);
		return (DDI_SUCCESS);
	}
	if (inst >= NOUVEAU_IL_MAXUNIT ||
	    ddi_soft_state_zalloc(nouveau_il_state, inst) != DDI_SUCCESS)
		return (DDI_FAILURE);
	il = ddi_get_soft_state(nouveau_il_state, inst);
	il->il_dip = dip;
	il->il_cardn = -1;
	if (pci_config_setup(dip, &il->il_cfg) != DDI_SUCCESS)
		goto fail;
	ven = pci_config_get16(il->il_cfg, PCI_ID_REG);
	class = pci_config_get32(il->il_cfg, PCI_CLASS_REG) >> 8;
	if (ven != PCI_VENDOR_NVIDIA || (class >> 16) != PCI_CLASS_DISPLAY_BASE) {
		cmn_err(CE_NOTE, "!nouveau%d: %04x class %06x: not an NVIDIA "
		    "display controller", inst, ven, class);
		goto fail;
	}
	if (nouveau_il_bdf(dip, &bus, &d, &fn) != DDI_SUCCESS)
		goto fail;
	il->il_bus = bus;
	il->il_dev = d;
	il->il_fn = fn;
	il->il_drmunit = -1;
	/* the config-space tag the drm attach and the PM code read through */
	il->il_pc.pc_dip = dip;
	il->il_pc.pc_cfg = il->il_cfg;
	il->il_pc.pc_self = pci_make_tag(NULL, bus, d, fn);
	mutex_init(&il->il_lock, NULL, MUTEX_DRIVER, NULL);
	cv_init(&il->il_pmcv, NULL, CV_DRIVER, NULL);

	/*
	 * The names are global (/dev/dri/<name>, devlink.tab's
	 * ddi_display:drm rule), so they count from "drm-card-base"
	 * (nouveau.conf, default 0), as nvidia_drm.conf's: a hybrid laptop
	 * where i915 is card0 sets 1.  The minor's instance field is that N,
	 * not the driver instance: libdrm (drm_minor) and drm-rs name a node
	 * from the field alone and require /dev/dri/card<field> to carry the
	 * node's dev_t, as nvidia_drm_minor.h explains.  With the driver
	 * instance there, card1 resolved to card0's name, and no DRM client
	 * (NVK's device scan, smithay's DrmNode) saw card1 as a DRM device.
	 */
	nouveau_il_card_base = ddi_prop_get_int(DDI_DEV_T_ANY, dip,
	    DDI_PROP_DONTPASS, "drm-card-base", 0);
	base = nouveau_il_card_base + inst;
	(void) snprintf(card, sizeof (card), "card%d", base);
	(void) snprintf(render, sizeof (render), "renderD%d", 128 + base);
	if (ddi_create_minor_node(dip, card, S_IFCHR,
	    I915_IL_MINOR(base, I915_IL_CARD, 0), DDI_NT_DISPLAY_DRM, 0) !=
	    DDI_SUCCESS ||
	    ddi_create_minor_node(dip, render, S_IFCHR,
	    I915_IL_MINOR(base, I915_IL_RENDER, 0), DDI_NT_DISPLAY_DRM, 0) !=
	    DDI_SUCCESS) {
		ddi_remove_minor_node(dip, NULL);
		cv_destroy(&il->il_pmcv);
		mutex_destroy(&il->il_lock);
		goto fail;
	}
	il->il_intr_ks = kstat_create("nouveau", inst, "intr", "misc",
	    KSTAT_TYPE_NAMED, sizeof (struct nouveau_il_intr_kstat) /
	    sizeof (kstat_named_t), 0);
	if (il->il_intr_ks != NULL) {
		struct nouveau_il_intr_kstat *ik = il->il_intr_ks->ks_data;

		kstat_named_init(&ik->ik_calls, "calls", KSTAT_DATA_UINT64);
		kstat_named_init(&ik->ik_claimed, "claimed", KSTAT_DATA_UINT64);
		kstat_install(il->il_intr_ks);
	}
	il->il_gsp_ks = kstat_create("nouveau", inst, "gsp", "misc",
	    KSTAT_TYPE_NAMED, sizeof (struct nouveau_il_gsp_kstat) /
	    sizeof (kstat_named_t), 0);
	if (il->il_gsp_ks != NULL) {
		struct nouveau_il_gsp_kstat *gk = il->il_gsp_ks->ks_data;

		kstat_named_init(&gk->gk_managed, "managed", KSTAT_DATA_UINT32);
		il->il_gsp_ks->ks_private = il;
		il->il_gsp_ks->ks_update = nouveau_il_gsp_update;
		kstat_install(il->il_gsp_ks);
	}
	il->il_mem_ks = kstat_create("nouveau", inst, "mem", "misc",
	    KSTAT_TYPE_NAMED, sizeof (struct nouveau_il_mem_kstat) /
	    sizeof (kstat_named_t), 0);
	if (il->il_mem_ks != NULL) {
		struct nouveau_il_mem_kstat *mk = il->il_mem_ks->ks_data;

		kstat_named_init(&mk->mk_used, "used", KSTAT_DATA_UINT64);
		kstat_named_init(&mk->mk_total, "total", KSTAT_DATA_UINT64);
		il->il_mem_ks->ks_private = il;
		il->il_mem_ks->ks_update = nouveau_il_mem_update;
		kstat_install(il->il_mem_ks);
	}
	il->il_pm_ks = kstat_create("nouveau", inst, "pm", "misc",
	    KSTAT_TYPE_NAMED, sizeof (struct nouveau_il_pm_kstat) /
	    sizeof (kstat_named_t), 0);
	if (il->il_pm_ks != NULL) {
		struct nouveau_il_pm_kstat *pk = il->il_pm_ks->ks_data;

		kstat_named_init(&pk->pk_d3, "d3", KSTAT_DATA_UINT32);
		kstat_named_init(&pk->pk_d3cold, "d3cold", KSTAT_DATA_UINT32);
		kstat_named_init(&pk->pk_offs, "offs", KSTAT_DATA_UINT64);
		kstat_named_init(&pk->pk_ons, "ons", KSTAT_DATA_UINT64);
		kstat_named_init(&pk->pk_pciinfo, "pciinfo", KSTAT_DATA_UINT64);
		il->il_pm_ks->ks_private = il;
		il->il_pm_ks->ks_update = nouveau_il_pm_update;
		kstat_install(il->il_pm_ks);
	}
	/*
	 * "modeset" in nouveau.conf (default 2, headless) is nouveau_drm.c's
	 * module parameter: 2 brings up the render node and the acceleration
	 * engine (NVK's path) but never the display engine (dispnv50: the
	 * connectors, CRTCs, HPD and the ACPI display notifier).  On the hybrid
	 * laptops in scope the dGPU drives no panel (i915 owns the eDP), so
	 * headless is both correct and safe: initialising the GA10x display
	 * engine for outputs that are not wired is the modeset that hung lixi's
	 * boot (2026-12-11).  1 is full KMS, for a GPU that does drive a display.
	 * Set it here, once, before the first open can run the drm attach.
	 */
	nouveau_modeset = ddi_prop_get_int(DDI_DEV_T_ANY, dip,
	    DDI_PROP_DONTPASS, "modeset", 2);
	/*
	 * "runpm=0" in nouveau.conf keeps the GPU attached from its first open
	 * until modunload, as before N5.  Without the taskq the same holds.
	 */
	if (ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS, "runpm",
	    1) != 0)
		il->il_pmtq = ddi_taskq_create(dip, "nouveau_pm", 1,
		    TASKQ_DEFAULTPRI, 0);
	/*
	 * Until the first open nothing manages the GPU (GSP-RM is not up), and
	 * a powered GPU nothing manages heats: the X1 Extreme Gen 5's went 53
	 * to 94 C in ten minutes (scripts/patches/0005).  So with runtime
	 * power-off on, put it where N5 leaves it after a detach, D3hot; the
	 * first open brings it back to D0 through the same BAR check
	 * (nouveau_il_drm_attach).
	 * shortcut: no check for a boot framebuffer inside this GPU's BARs (a
	 * BIOS discrete-only graphics mode), so set runpm=0 there; lixi runs
	 * hybrid with its console on i915, and a g5 has no framebuffer.
	 */
	/*
	 * "pr3=1" (nouveau.conf, default 0 until the X1 Extreme Gen 5 has run
	 * it): the power-downs cut the slot through the root port's _PR3
	 * (dgpu_pr3.c).  The GPU's other functions (HDMI audio) lose power
	 * with it, so they go offline first, before any of them attaches, and
	 * stay offline.  Without a _PR3 resource (an EC2 g5), or with a
	 * function that will not go offline, the GPU uses D3hot as with pr3=0.
	 * "pr3=2" keeps D3hot and runs the BAR restore and its verify at each
	 * return to D0 (nouveau_il_power_up).
	 */
	il->il_pr3mode = ddi_prop_get_int(DDI_DEV_T_ANY, dip,
	    DDI_PROP_DONTPASS, "pr3", 0);
	if (il->il_pmtq != NULL && il->il_pr3mode == 1) {
		const char *why = NULL;

		il->il_pr3 = dgpu_pr3_init(dip, &why);
		if (il->il_pr3 != NULL &&
		    dgpu_pr3_offline_siblings(il->il_pr3) != 0) {
			why = "a function of the GPU will not go offline";
			dgpu_pr3_fini(il->il_pr3);
			il->il_pr3 = NULL;
		}
		if (il->il_pr3 == NULL)
			cmn_err(CE_NOTE, "!nouveau%d: pr3=1: %s; D3hot "
			    "instead", inst, why);
	}
	if (il->il_pmtq != NULL) {
		mutex_enter(&il->il_lock);
		nouveau_il_power_down(il);
		if (il->il_d3 || il->il_cold)
			il->il_offs++;
		mutex_exit(&il->il_lock);
	}
	nouveau_il_dips[inst] = dip;
	il->il_cardn = base;
	/*
	 * PRIME exports become fds on this node's DMABUF-kind minors
	 * (misc/dmabuf); the cdev below serves them before any drm path.
	 * Register the card base, not the driver instance: misc/dmabuf
	 * builds each export's spec vnode from the minor instance field,
	 * which nouveau_il_get() maps through il_cardn.
	 */
	nouveau_glue_dmabuf_register(dip, ddi_driver_major(dip), base);
	cmn_err(CE_CONT, "?nouveau%d: %04x:%04x; nouveau attach on first "
	    "open, %s until then\n", inst, ven,
	    pci_config_get16(il->il_cfg, PCI_ID_REG + 2),
	    nouveau_il_pstate(il));
	ddi_report_dev(dip);
	return (DDI_SUCCESS);

fail:
	if (il->il_cfg != NULL)
		pci_config_teardown(&il->il_cfg);
	ddi_soft_state_free(nouveau_il_state, inst);
	return (DDI_FAILURE);
}

/*
 * The nouveau attach, run from the first open of card0 or renderD128 with
 * il_lock held, and again from the first open after a runtime power-off
 * (nouveau_il_power_off).  0, or ENXIO if it failed; a failure is final for
 * this instance, as i915's.
 */
static int
nouveau_il_drm_attach(struct nouveau_il *il)
{
	dev_info_t *dip = il->il_dip;
	int inst = ddi_get_instance(dip);
	struct pci_attach_args *pa = &il->il_pa;
	pcireg_t csr;
	int err;

	if (il->il_drm_state != 0)
		return (il->il_drm_state > 0 ? 0 : ENXIO);
	/* back from a runtime power-off: D0 first (nouveau_il_power_up) */
	if ((err = nouveau_il_power_up(il)) != 0)
		return (err);
	il->il_drm_state = -1;
	il->il_memt.bs_dip = dip;
	il->il_iot.bs_dip = dip;
	il->il_iot.bs_io = 1;
	il->il_dmat.dt_dip = dip;
	pa->pa_pc = &il->il_pc;
	pa->pa_memt = &il->il_memt;
	pa->pa_iot = &il->il_iot;
	pa->pa_dmat = &il->il_dmat;
	pa->pa_tag = il->il_pc.pc_self;
	pa->pa_bus = il->il_bus;
	pa->pa_device = il->il_dev;
	pa->pa_function = il->il_fn;
	pa->pa_id = pci_conf_read(pa->pa_pc, pa->pa_tag, PCI_ID_REG);
	pa->pa_class = pci_conf_read(pa->pa_pc, pa->pa_tag, PCI_CLASS_REG);
	pa->pa_flags = PCI_FLAGS_MEM_ENABLED | PCI_FLAGS_MSI_ENABLED;
	(void) snprintf(il->il_parent.dv_xname, sizeof (il->il_parent.dv_xname),
	    "nouveau%d", inst);
	il->il_parent.dv_unit = inst;
	il->il_parent.dv_private = dip;

	/*
	 * Linux's pci_enable_device and pci_set_master, which OpenBSD's
	 * linux/pci.h leaves to the bus code: memory decode and bus mastering
	 * on, so the falcons can DMA the GSP firmware in.
	 */
	csr = pci_conf_read(pa->pa_pc, pa->pa_tag, PCI_COMMAND_STATUS_REG);
	pci_conf_write(pa->pa_pc, pa->pa_tag, PCI_COMMAND_STATUS_REG,
	    csr | PCI_COMMAND_MEM_ENABLE | PCI_COMMAND_MASTER_ENABLE);

	err = nouveau_obsd_attach(pa, &il->il_parent, &il->il_drm);
	if (err != 0 || (il->il_drmunit = nouveau_glue_drm_unit(il->il_drm)) < 0) {
		cmn_err(CE_WARN, "nouveau%d: nouveau attach failed (%d)", inst,
		    err);
		/*
		 * NOTE: as i915, a failed OpenBSD attach is not undone: the drm
		 * child stays allocated and the module stays held.  But the GPU
		 * is in D0 now (nouveau_il_power_up above, then bus mastering
		 * on), with GSP-RM down or half-booted and nothing managing it,
		 * so it heats (1.0-1.6 C/s with no RM); nouveau_il_idle will not
		 * power it off, since that path needs a live attach
		 * (il_drm_state > 0).  So clear bus mastering and park it back in
		 * the state the DDI attach left it, D3hot (or D3cold with a _PR3
		 * resource): a failed boot then parks the GPU cold instead of
		 * leaving the thermal guard to reboot the host at MAXT.
		 */
		csr = pci_conf_read(pa->pa_pc, pa->pa_tag,
		    PCI_COMMAND_STATUS_REG);
		pci_conf_write(pa->pa_pc, pa->pa_tag, PCI_COMMAND_STATUS_REG,
		    csr & ~(pcireg_t)PCI_COMMAND_MASTER_ENABLE);
		nouveau_il_power_down(il);
		if (il->il_d3 || il->il_cold)
			il->il_offs++;
		return (ENXIO);
	}
	il->il_drm_state = 1;
	if (il->il_offs > il->il_ons)
		il->il_ons++;
	/*
	 * "selftest=1" in nouveau.conf: run a fence on each kernel channel
	 * (nouveau_glue.c) once, right after the attach.  For bring-up hosts.
	 */
	if (ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "selftest", 0) != 0)
		nouveau_glue_selftest(il->il_drm);
	return (0);
}

/*
 * Whether anything still holds the attached device: a file open on it, a
 * devmap mapping's pin (nouveau_il_map), or a drm reference beyond
 * drm_attach()'s own (a GPU VM still being freed; a dma-buf, once nouveau
 * can export one).  il_lock held.
 */
static int
nouveau_il_held(struct nouveau_il *il)
{
	return (nouveau_glue_open_count(il->il_drm) > 0 || il->il_maps > 0 ||
	    nouveau_glue_drm_refs(il->il_drm) > 0);
}

/*
 * N5's runtime power-off, with il_lock held and nothing holding the device:
 * the drm detach modunload runs (nouveau_obsd_detach, which shuts GSP-RM
 * down, then the drm child), then D3hot.  il_drm_state goes back to 0, so
 * the next open of card0 or renderD128 attaches again (nouveau_il_open).
 * The kstats stay: gsp:managed reads 0 until then.
 */
static void
nouveau_il_power_off(struct nouveau_il *il)
{
	nouveau_obsd_detach(il->il_drm);
	nouveau_glue_drm_free(il->il_drm);
	il->il_drm = NULL;
	il->il_drmunit = -1;
	il->il_drm_state = 0;
	il->il_offs++;
	nouveau_il_power_down(il);
	cmn_err(CE_CONT, "?nouveau%d: idle for %d s: detached, %s\n",
	    ddi_get_instance(il->il_dip), NOUVEAU_IL_HOLDOFF_S,
	    nouveau_il_pstate(il));
}

/*
 * The off task (il_pmtq, one at a time): powers the GPU off once nothing has
 * held it for NOUVEAU_IL_HOLDOFF_S, as Linux nouveau's runtime PM
 * autosuspend does.  A new open ends the task (the next idle edge queues
 * another).  A devmap pin or a drm reference without an open file restarts
 * the hold-off: the last unmap wakes the task (nouveau_il_idle), and a drm
 * reference's release is seen when the hold-off ends.
 * il_pmstop (detach) ends it.
 */
static void
nouveau_il_off_task(void *arg)
{
	struct nouveau_il *il = arg;
	clock_t hold = drv_usectohz(NOUVEAU_IL_HOLDOFF_S * MICROSEC), now;

	mutex_enter(&il->il_lock);
	while (!il->il_pmstop && il->il_drm_state > 0 &&
	    nouveau_glue_open_count(il->il_drm) == 0) {
		now = ddi_get_lbolt();
		if (nouveau_il_held(il)) {
			il->il_idle_since = now;
		} else if (now - il->il_idle_since >= hold) {
			nouveau_il_power_off(il);
			break;
		}
		(void) cv_reltimedwait(&il->il_pmcv, &il->il_lock,
		    MAX(il->il_idle_since + hold - now, 1), TR_CLOCK_TICK);
	}
	il->il_off_pending = 0;
	mutex_exit(&il->il_lock);
}

/*
 * The device just stopped being held by a file or a mapping (the last
 * close, the last devmap unmap after it, or a dma-buf's last close): start
 * the hold-off, queueing the off task unless it is already waiting, which
 * then restarts its hold-off.  A drm reference that remains (a dma-buf
 * another driver still holds) keeps the task waiting until it is dropped.
 * il_lock held.
 */
static void
nouveau_il_idle(struct nouveau_il *il)
{
	if (il->il_pmtq == NULL || il->il_pmstop || il->il_drm_state <= 0 ||
	    nouveau_glue_open_count(il->il_drm) > 0 || il->il_maps > 0)
		return;
	il->il_idle_since = ddi_get_lbolt();
	if (il->il_off_pending)
		cv_broadcast(&il->il_pmcv);
	else if (ddi_taskq_dispatch(il->il_pmtq, nouveau_il_off_task, il,
	    DDI_NOSLEEP) == DDI_SUCCESS)
		il->il_off_pending = 1;
}

static int
nouveau_il_detach(dev_info_t *dip, ddi_detach_cmd_t cmd)
{
	int inst = ddi_get_instance(dip);
	struct nouveau_il *il = ddi_get_soft_state(nouveau_il_state, inst);

	if (cmd != DDI_DETACH)
		return (DDI_FAILURE);
	/* the pseudo node (nouveau-poweron): no soft state, just the minor */
	if (strcmp(ddi_node_name(ddi_get_parent(dip)), "pseudo") == 0) {
		ddi_remove_minor_node(dip, NULL);
		nouveau_il_poweron_dip = NULL;
		return (DDI_SUCCESS);
	}
	if (il == NULL)
		return (DDI_FAILURE);
	mutex_enter(&il->il_lock);
	if (il->il_drm_state < 0 || il->il_npend > 0 ||
	    (il->il_drm_state > 0 && nouveau_il_held(il))) {
		/* a failed attach left state behind; files or maps hold it */
		mutex_exit(&il->il_lock);
		return (DDI_FAILURE);
	}
	/* end the off task first: it takes il_lock and detaches the drm */
	il->il_pmstop = 1;
	cv_broadcast(&il->il_pmcv);
	mutex_exit(&il->il_lock);
	if (il->il_pmtq != NULL)
		ddi_taskq_destroy(il->il_pmtq);
	/* ks_update takes il_lock: delete it unlocked, before the drm goes */
	if (il->il_gsp_ks != NULL)
		kstat_delete(il->il_gsp_ks);
	if (il->il_mem_ks != NULL)
		kstat_delete(il->il_mem_ks);
	if (il->il_pm_ks != NULL)
		kstat_delete(il->il_pm_ks);
	mutex_enter(&il->il_lock);
	if (il->il_drm_state > 0) {
		nouveau_obsd_detach(il->il_drm);
		nouveau_glue_drm_free(il->il_drm);
	}
	/* leave the GPU in D0 for whatever binds it next */
	(void) nouveau_il_power_up(il);
	if (il->il_pr3 != NULL)
		dgpu_pr3_fini(il->il_pr3);
	mutex_exit(&il->il_lock);
	nouveau_il_dips[inst] = NULL;
	if (il->il_intr_ks != NULL)
		kstat_delete(il->il_intr_ks);
	ddi_remove_minor_node(dip, NULL);
	cv_destroy(&il->il_pmcv);
	mutex_destroy(&il->il_lock);
	pci_config_teardown(&il->il_cfg);
	ddi_soft_state_free(nouveau_il_state, inst);
	return (DDI_SUCCESS);
}

/*
 * The driver instance behind a minor, whose instance field is the N of
 * card<N> (nouveau_il_attach): an attached instance is found by its N, one
 * not attached yet as N - drm-card-base.  -1 for neither.
 */
static int
nouveau_il_minor_inst(minor_t m)
{
	struct nouveau_il *il;
	int n = (int)I915_IL_INST(m), i;

	for (i = 0; i < NOUVEAU_IL_MAXUNIT; i++) {
		il = ddi_get_soft_state(nouveau_il_state, i);
		if (il != NULL && il->il_cardn == n)
			return (i);
	}
	i = n - nouveau_il_card_base;
	return (i >= 0 && i < NOUVEAU_IL_MAXUNIT ? i : -1);
}

static int
nouveau_il_getinfo(dev_info_t *dip, ddi_info_cmd_t cmd, void *arg, void **res)
{
	struct nouveau_il *il;
	minor_t m = getminor((dev_t)arg);
	int inst;

	(void) dip;
	/* the pseudo node's cold-attach minor maps to the pseudo dip */
	if (m == NOUVEAU_IL_MINOR_POWERON) {
		switch (cmd) {
		case DDI_INFO_DEVT2DEVINFO:
			if (nouveau_il_poweron_dip == NULL)
				return (DDI_FAILURE);
			*res = nouveau_il_poweron_dip;
			return (DDI_SUCCESS);
		case DDI_INFO_DEVT2INSTANCE:
			*res = (void *)(uintptr_t)(nouveau_il_poweron_dip == NULL ?
			    0 : ddi_get_instance(nouveau_il_poweron_dip));
			return (DDI_SUCCESS);
		default:
			return (DDI_FAILURE);
		}
	}
	inst = nouveau_il_minor_inst(m);
	if (inst < 0)
		return (DDI_FAILURE);
	switch (cmd) {
	case DDI_INFO_DEVT2DEVINFO:
		il = ddi_get_soft_state(nouveau_il_state, inst);
		if (il == NULL)
			return (DDI_FAILURE);
		*res = il->il_dip;
		return (DDI_SUCCESS);
	case DDI_INFO_DEVT2INSTANCE:
		*res = (void *)(uintptr_t)inst;
		return (DDI_SUCCESS);
	default:
		return (DDI_FAILURE);
	}
}

/* ------------------------------------------------------------- cdev */
/* OpenBSD's drm entry points (drm_drv.c, drm_ioctl.c). */
extern int drmopen(dev_t, int, int, struct proc *);
extern int drmclose(dev_t, int, int, struct proc *);
extern int drmread(dev_t, struct uio *, int);
extern int drmioctl(dev_t, u_long, caddr_t, int, struct proc *);

static struct nouveau_il *
nouveau_il_get(dev_t dev)
{
	int inst = nouveau_il_minor_inst(getminor(dev));

	return (inst < 0 ? NULL : ddi_get_soft_state(nouveau_il_state, inst));
}

/* The dev_t drm sees: same major, the OpenBSD minor (i915_drmioc.h). */
static dev_t
nouveau_il_odev(struct nouveau_il *il, dev_t dev)
{
	return (makedevice(getmajor(dev),
	    i915_il_ominor(getminor(dev), (uint32_t)il->il_drmunit)));
}

/*
 * The instance of a clone that has a drm_file, promoting a pending one
 * first: the nouveau attach (GSP boot, ~2 s) if the GPU is not up, then
 * drmopen with the open's flags.  0 and *ilp, or an errno; a pending clone
 * whose promotion failed stays pending, and its next use tries again.
 * The bare nodes (clone 0) have no drm_file.
 */
static int
nouveau_il_live(dev_t dev, struct nouveau_il **ilp)
{
	struct nouveau_il *il = nouveau_il_get(dev);
	minor_t m = getminor(dev);
	uint8_t *st = &nouveau_il_clone_st[I915_IL_CLONE(m)];
	int err = 0;

	/*
	 * A DMABUF-kind minor must never reach here: its CLONE field is a
	 * misc/dmabuf slot, not a clone id, so indexing the clone table with
	 * it would read another clone's state.
	 */
	if (il == NULL || I915_IL_CLONE(m) == 0 ||
	    I915_IL_KIND(m) == I915_IL_DMABUF)
		return (ENXIO);
	mutex_enter(&il->il_lock);
	if (*st & NOUVEAU_IL_CL_LIVE)
		goto out;
	if (!(*st & NOUVEAU_IL_CL_PENDING)) {
		err = ENXIO;
		goto out;
	}
	if ((err = nouveau_il_drm_attach(il)) != 0)
		goto out;
	err = drmopen(nouveau_il_odev(il, dev),
	    (*st & NOUVEAU_IL_CL_EXCL) ? O_EXCL : 0, S_IFCHR, curproc);
	if (err != 0) {
		nouveau_il_idle(il);	/* an attach this use made, unused */
		goto out;
	}
	*st = NOUVEAU_IL_CL_LIVE;
	il->il_npend--;
out:
	mutex_exit(&il->il_lock);
	*ilp = il;
	return (err);
}

/*
 * The open of nouveau-poweron, the pseudo node's cold-attach minor (root
 * only).  On lixi tzmon cuts the dGPU's slot and offlines its node at boot,
 * before nouveau's GPU attach could run; an offline node is never attached by
 * devfsadm, so nouveau never binds.  This open is nouveau's deliberate
 * recovery, the analog of the nvidia RTD3 BE's open of nvidia@0:nvidia-poweron
 * (nvidia-oss patch 0003, nv_cold_poweron): it powers the slot on and attaches
 * nouveau to the GPU node (dgpu_pr3_cold_attach: _ON, the BAR/ReBAR/MPS restore
 * and verify, then ndi_devi_online).
 *
 * The open contract (the three properties a cold attach must hold):
 *   (a) idempotent.  dgpu_pr3_cold_attach only acts on an offline, unattached
 *       node; after a successful attach the node is online and attached, so a
 *       second open finds nothing and returns 0.  Re-open never double-onlines
 *       or double-powers.
 *   (b) no half-powered GPU on failure.  Every failure after _ON (no link, no
 *       config response, a mis-sized BAR, not in D0, or the node not
 *       attaching) cuts the slot back (D3hot where the GPU answers, then _PR3
 *       _OFF).  A powered, unmanaged GPU is the state that forced lixi's
 *       earlier cold power-drains, so it is never left behind: a failed open
 *       returns the dGPU to the same cold state tzmon left it in.
 *   (c) deliberate, never automatic.  The pseudo node's attach only creates
 *       this minor; nothing opens it on its own.  tzmon's boot cut stands
 *       until a boot or session service opens it on purpose (the nix-config
 *       BE, mirroring site/solnix-nvidia's open for rtd3, gated on the
 *       diagnose-first step of docs/lixi-nvk-first-frame.md).
 *
 * 0 when the GPU was powered on and attached, or when none is offline
 * (already up, or no dGPU).  An errno (from drv_priv or the cold attach) with
 * the GPU left cold otherwise.  A module-wide lock serialises concurrent
 * opens: only one cold attach runs at a time.
 */
static kmutex_t nouveau_il_cold_lock;

static int
nouveau_il_cold_poweron(cred_t *cr)
{
	int rc;

	if ((rc = drv_priv(cr)) != 0)
		return (rc);
	mutex_enter(&nouveau_il_cold_lock);
	rc = dgpu_pr3_cold_attach("nouveau");
	mutex_exit(&nouveau_il_cold_lock);
	return (rc);
}

static int
nouveau_il_open(dev_t *devp, int flag, int otyp, cred_t *cr)
{
	struct nouveau_il *il;
	minor_t m = getminor(*devp);
	id_t clone;

	if (otyp != OTYP_CHR)
		return (ENXIO);
	/* the pseudo node's cold-attach minor: power on + attach a cut GPU */
	if (m == NOUVEAU_IL_MINOR_POWERON)
		return (nouveau_il_cold_poweron(cr));
	il = nouveau_il_get(*devp);
	(void) cr;
	if (il == NULL)
		return (ENXIO);
	if (I915_IL_KIND(m) == I915_IL_DMABUF)	/* only misc/dmabuf opens these */
		return (nouveau_glue_dmabuf_open(I915_IL_CLONE(m)));
	if (I915_IL_CLONE(m) != 0)
		return (ENXIO);		/* clones are never opened by name */
	if (I915_IL_KIND(m) != I915_IL_CARD && I915_IL_KIND(m) != I915_IL_RENDER)
		return (ENXIO);

	/*
	 * The open touches neither the GPU nor drm: the clone is pending until
	 * its first use (nouveau_il_live).  A device scan (libdrm's
	 * drmGetDevices2 opens every node it may, for DRM_IOCTL_GET_PCIINFO;
	 * Mesa's EGL and Vulkan loaders run one at start) then leaves the GPU
	 * in D3hot, instead of booting GSP-RM for ~2 s on each scan.
	 */
	if ((clone = id_alloc_nosleep(nouveau_il_clones)) == -1)
		return (EBUSY);
	mutex_enter(&il->il_lock);
	if (il->il_drm_state < 0) {
		mutex_exit(&il->il_lock);
		id_free(nouveau_il_clones, clone);
		return (ENXIO);		/* the attach failed for good */
	}
	nouveau_il_clone_st[clone] = NOUVEAU_IL_CL_PENDING |
	    ((flag & FEXCL) ? NOUVEAU_IL_CL_EXCL : 0);
	il->il_npend++;
	mutex_exit(&il->il_lock);
	*devp = makedevice(getmajor(*devp),
	    I915_IL_MINOR(I915_IL_INST(m), I915_IL_KIND(m), clone));
	return (0);
}

static int
nouveau_il_close(dev_t dev, int flag, int otyp, cred_t *cr)
{
	struct nouveau_il *il;
	uint8_t *st;
	dev_t odev;
	int err;

	(void) flag; (void) otyp; (void) cr;
	/* the pseudo node's cold-attach minor: its open held nothing */
	if (getminor(dev) == NOUVEAU_IL_MINOR_POWERON)
		return (0);
	il = nouveau_il_get(dev);
	st = &nouveau_il_clone_st[I915_IL_CLONE(getminor(dev))];
	if (I915_IL_KIND(getminor(dev)) == I915_IL_DMABUF) {
		/* the export's drm reference may have been the last holder */
		nouveau_glue_dmabuf_close(I915_IL_CLONE(getminor(dev)));
		if ((il = nouveau_il_get(dev)) != NULL) {
			mutex_enter(&il->il_lock);
			nouveau_il_idle(il);
			mutex_exit(&il->il_lock);
		}
		return (0);
	}
	if (il == NULL || I915_IL_CLONE(getminor(dev)) == 0)
		return (0);
	mutex_enter(&il->il_lock);
	if (!(*st & NOUVEAU_IL_CL_LIVE)) {
		/* never promoted: no drm_file, the GPU untouched */
		if (*st & NOUVEAU_IL_CL_PENDING)
			il->il_npend--;
		*st = 0;
		id_free(nouveau_il_clones, (id_t)I915_IL_CLONE(getminor(dev)));
		mutex_exit(&il->il_lock);
		return (0);
	}
	*st = 0;
	odev = nouveau_il_odev(il, dev);
	nouveau_glue_pollhead_clean(odev);
	err = drmclose(odev, 0, S_IFCHR, curproc);
	id_free(nouveau_il_clones, (id_t)I915_IL_CLONE(getminor(dev)));
	nouveau_il_idle(il);
	mutex_exit(&il->il_lock);
	return (err);
}

static int
nouveau_il_read(dev_t dev, struct uio *uio, cred_t *cr)
{
	struct nouveau_il *il;
	int err;

	(void) cr;
	if ((err = nouveau_il_live(dev, &il)) != 0)
		return (err);
	return (drmread(nouveau_il_odev(il, dev), uio,
	    (uio->uio_fmode & (FNDELAY | FNONBLOCK)) ? IO_NDELAY : 0));
}

static int
nouveau_il_chpoll(dev_t dev, short events, int anyyet, short *reventsp,
    struct pollhead **phpp)
{
	struct nouveau_il *il;
	int err;

	if (I915_IL_KIND(getminor(dev)) == I915_IL_DMABUF)
		return (nouveau_glue_dmabuf_chpoll(I915_IL_CLONE(getminor(dev)),
		    events, anyyet, reventsp, phpp));
	if ((err = nouveau_il_live(dev, &il)) != 0)
		return (err);
	return (nouveau_glue_chpoll(nouveau_il_odev(il, dev), events, anyyet,
	    reventsp, phpp));
}

/*
 * DRM_IOCTL_GET_PCIINFO on a clone that is still pending: answered from the
 * node's properties, with the values drm_getpciinfo gives once attached
 * (domain 0, revision 0: OpenBSD's drm_attach_pci), so libdrm's per-device
 * cache agrees either way.  Returns 1 with *errp set when it answered, 0
 * when the clone is live (the ioctl goes to drm as usual).
 */
static int
nouveau_il_pciinfo(dev_t dev, void *arg, int mode, int *errp)
{
	struct nouveau_il *il = nouveau_il_get(dev);
	struct nouveau_il_pciinfo pi;
	dev_info_t *dip;
	int live;

	if (il == NULL || I915_IL_CLONE(getminor(dev)) == 0) {
		*errp = ENXIO;
		return (1);
	}
	mutex_enter(&il->il_lock);
	live = (nouveau_il_clone_st[I915_IL_CLONE(getminor(dev))] &
	    NOUVEAU_IL_CL_LIVE) != 0;
	if (!live)
		il->il_pciinfo++;
	mutex_exit(&il->il_lock);
	if (live)
		return (0);
	dip = il->il_dip;
	bzero(&pi, sizeof (pi));
	pi.bus = (uint8_t)il->il_bus;
	pi.dev = (uint8_t)il->il_dev;
	pi.func = (uint8_t)il->il_fn;
#define	NOUVEAU_IL_PROP(n)	(uint16_t)ddi_prop_get_int(DDI_DEV_T_ANY, dip, \
	DDI_PROP_DONTPASS, (n), 0)
	pi.vendor_id = NOUVEAU_IL_PROP("vendor-id");
	pi.device_id = NOUVEAU_IL_PROP("device-id");
	pi.subvendor_id = NOUVEAU_IL_PROP("subsystem-vendor-id");
	pi.subdevice_id = NOUVEAU_IL_PROP("subsystem-id");
#undef	NOUVEAU_IL_PROP
	*errp = ddi_copyout(&pi, arg, sizeof (pi), mode) != 0 ? EFAULT : 0;
	return (1);
}

/*
 * Linux's dma-buf ioctls (include/uapi/linux/dma-buf.h, in the Linux _IOC
 * encoding solnix userland uses).  DMA_BUF_IOCTL_SYNC is a no-op, as
 * i915's and as Linux's for a GEM export (no begin_cpu_access).  The two
 * sync_file ioctls take struct { uint32_t flags; int32_t fd; }.
 */
#define	NOUVEAU_IL_DMA_BUF_SYNC		0x40086200u
#define	NOUVEAU_IL_DMA_BUF_EXPORT_SYNC	0xc0086202u
#define	NOUVEAU_IL_DMA_BUF_IMPORT_SYNC	0x40086203u

static int
nouveau_il_dmabuf_ioctl(uint32_t slot, int cmd, intptr_t arg, int mode)
{
	struct { uint32_t flags; int32_t fd; } a;
	int err;

	if ((uint32_t)cmd == NOUVEAU_IL_DMA_BUF_SYNC)
		return (0);
	if ((uint32_t)cmd != NOUVEAU_IL_DMA_BUF_EXPORT_SYNC &&
	    (uint32_t)cmd != NOUVEAU_IL_DMA_BUF_IMPORT_SYNC)
		return (ENOTTY);
	if (ddi_copyin((void *)arg, &a, sizeof (a), mode) != 0)
		return (EFAULT);
	if ((uint32_t)cmd == NOUVEAU_IL_DMA_BUF_IMPORT_SYNC)
		return (nouveau_glue_dmabuf_import_sync(slot, a.flags, a.fd));
	if ((err = nouveau_glue_dmabuf_export_sync(slot, a.flags, &a.fd)) == 0 &&
	    ddi_copyout(&a, (void *)arg, sizeof (a), mode) != 0) {
		(void) closeandsetf(a.fd, NULL);	/* the caller never saw it */
		err = EFAULT;
	}
	return (err);
}

/*
 * ioctl: as i915_il_ioctl.  A Linux-encoded DRM command (solnix userland
 * uses Linux's _IOC layout) becomes the OpenBSD command and the copy
 * directions; the argument goes through a zeroed kernel buffer of the
 * encoded size, copied in before and out after a successful call.
 */
static int
nouveau_il_ioctl(dev_t dev, int cmd, intptr_t arg, int mode, cred_t *cr,
    int *rval)
{
	struct nouveau_il *il;
	struct i915_ioc x;
	caddr_t buf = NULL;
	int err;

	(void) cr;
	if (I915_IL_KIND(getminor(dev)) == I915_IL_DMABUF) {
		*rval = 0;
		return (nouveau_il_dmabuf_ioctl(I915_IL_CLONE(getminor(dev)),
		    cmd, arg, mode));
	}
	if (i915_ioc_xlate((uint32_t)cmd, &x) != 0)
		return (ENOTTY);
	*rval = 0;
	if ((cmd & 0xff) == NOUVEAU_IL_PCIINFO_NR && I915_LIOC_TYPE(cmd) == 'd' &&
	    x.size == sizeof (struct nouveau_il_pciinfo) &&
	    nouveau_il_pciinfo(dev, (void *)arg, mode, &err))
		return (err);
	if ((err = nouveau_il_live(dev, &il)) != 0)
		return (err);
	/* NVIF copies its own variable-length argument, as on Linux. */
	if ((cmd & 0xff) == NOUVEAU_IL_NVIF_NR) {
		if (mode & FKIOCTL)
			return (ENOTSUP);
		return (nouveau_glue_nvif(nouveau_il_odev(il, dev),
		    (void *)arg, x.size));
	}
	if (x.size != 0) {
		buf = kmem_zalloc(x.size, KM_SLEEP);
		if (x.in && ddi_copyin((void *)arg, buf, x.size, mode) != 0) {
			kmem_free(buf, x.size);
			return (EFAULT);
		}
	}
	err = drmioctl(nouveau_il_odev(il, dev), x.ocmd, buf, 0, curproc);
	if (err == ERESTART || err == EJUSTRETURN)
		err = EINTR;		/* illumos restarts nothing for drivers */
	if (err == 0 && x.out && ddi_copyout(buf, (void *)arg, x.size, mode))
		err = EFAULT;
	if (buf != NULL)
		kmem_free(buf, x.size);
	return (err);
}

/*
 * devmap(9E): a drm clone maps a BO by the offset GEM_NEW or GEM_INFO
 * returned (map_handle).  nouveau_glue_bo_map pins the BO.  A BO behind the
 * BAR (VRAM) comes back as its BAR1 bus address, and devmap_devmem_setup
 * maps that range of the GPU's FB BAR "reg" entry to the user,
 * write-combined, as nvidia-drm's nvd_devmap does: no kernel mapping, so
 * the kernel's device arena does not bound how much VRAM a process maps.
 * A BO in system pages comes back kmapped whole; that kernel VA becomes a
 * KMEM_NON_PAGEABLE umem cookie (gfxp_umem_cookie_init), so segdev resolves
 * each user fault with hat_getpfnum on it.  The pin (with its BAR1 window),
 * any kmap and the cookie belong to the mapping and go with its last
 * devmap_unmap, as i915_il_devmap's.
 */
struct nouveau_il_map {
	struct nouveau_il	*m_il;		/* counted in its il_maps */
	ddi_umem_cookie_t	m_cookie;	/* NULL for a BAR mapping */
	void			*m_obj;		/* nouveau_glue_bo_map's handle */
	volatile uint32_t	m_refs;		/* devmap handles sharing it */
};

static int
nouveau_il_dm_map(devmap_cookie_t dhp, dev_t dev, uint_t flags, offset_t off,
    size_t len, void **pvtp)
{
	(void) dhp; (void) dev; (void) flags; (void) off; (void) len;
	(void) pvtp;		/* set by nouveau_il_devmap before this runs */
	return (0);
}

static int
nouveau_il_dm_dup(devmap_cookie_t dhp, void *pvtp, devmap_cookie_t ndhp,
    void **npvtp)
{
	struct nouveau_il_map *mp = pvtp;

	(void) dhp; (void) ndhp;
	atomic_inc_32(&mp->m_refs);
	*npvtp = mp;
	return (0);
}

static void
nouveau_il_dm_unmap(devmap_cookie_t dhp, void *pvtp, offset_t off,
    size_t len, devmap_cookie_t ndhp1, void **npvtp1, devmap_cookie_t ndhp2,
    void **npvtp2)
{
	struct nouveau_il_map *mp = pvtp;
	struct nouveau_il *il;

	(void) dhp; (void) off; (void) len;
	/* a partial unmap leaves one or two pieces that keep the mapping */
	if (ndhp1 != NULL) {
		atomic_inc_32(&mp->m_refs);
		*npvtp1 = mp;
	}
	if (ndhp2 != NULL) {
		atomic_inc_32(&mp->m_refs);
		*npvtp2 = mp;
	}
	if (atomic_dec_32_nv(&mp->m_refs) != 0)
		return;
	if (mp->m_cookie != NULL)
		gfxp_umem_cookie_destroy(mp->m_cookie);
	/*
	 * Note that specfs runs close(9E) before this when a process exits
	 * with a mapping, so the last pin, not the close, can be the device's
	 * idle edge.
	 */
	il = mp->m_il;
	nouveau_glue_bo_unmap(mp->m_obj);
	mutex_enter(&il->il_lock);
	il->il_maps--;
	nouveau_il_idle(il);
	mutex_exit(&il->il_lock);
	kmem_free(mp, sizeof (*mp));
}

static struct devmap_callback_ctl nouveau_il_dm_ops = {
	.devmap_rev = DEVMAP_OPS_REV,
	.devmap_map = nouveau_il_dm_map,
	.devmap_access = NULL,
	.devmap_dup = nouveau_il_dm_dup,
	.devmap_unmap = nouveau_il_dm_unmap,
};

static ddi_device_acc_attr_t nouveau_il_wc_attr = {
	.devacc_attr_version = DDI_DEVICE_ATTR_V0,
	.devacc_attr_endian_flags = DDI_NEVERSWAP_ACC,
	.devacc_attr_dataorder = DDI_MERGING_OK_ACC,	/* write-combining */
};

static ddi_device_acc_attr_t nouveau_il_wb_attr = {
	.devacc_attr_version = DDI_DEVICE_ATTR_V0,
	.devacc_attr_endian_flags = DDI_NEVERSWAP_ACC,
	.devacc_attr_dataorder = DDI_STORECACHING_OK_ACC,	/* write-back */
};

/*
 * Where [pa, pa + len) of a BO of size bytes lies in the GPU's FB BAR: the
 * BAR's "reg" index and the offset into it, for devmap_devmem_setup.  The
 * BAR is the one nvidia-drm maps (nvidia_drm_bar1.h nvd_bar1_locate: the
 * first memory BAR after the registers), which is nouveau's NVKM_BAR1_FB.
 * 0, ENXIO (no such BAR), or ERANGE (the range is not whole pages of the
 * BO inside the BAR).
 */
static int
nouveau_il_bar1(dev_info_t *dip, uint64_t pa, size_t size, size_t len,
    uint_t *rnumberp, offset_t *roffp)
{
	struct nvd_bar1 b;
	int *reg, *aa;
	uint_t nreg, naa;
	uint64_t roff;
	int err;

	if (ddi_prop_lookup_int_array(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "reg", &reg, &nreg) != DDI_PROP_SUCCESS)
		return (ENXIO);
	if (ddi_prop_lookup_int_array(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "assigned-addresses", &aa, &naa) != DDI_PROP_SUCCESS) {
		ddi_prop_free(reg);
		return (ENXIO);
	}
	err = nvd_bar1_locate(reg, nreg, aa, naa, &b);
	ddi_prop_free(aa);
	ddi_prop_free(reg);
	if (err == 0)
		err = nvd_bar1_range(&b, pa, size, P2ROUNDUP(len, PAGESIZE),
		    &roff);
	if (err == 0) {
		*rnumberp = b.rnumber;
		*roffp = (offset_t)roff;
	}
	return (err);
}

static int
nouveau_il_devmap(dev_t dev, devmap_cookie_t dhp, offset_t off, size_t len,
    size_t *maplen, uint_t model)
{
	struct nouveau_il *il;
	struct nouveau_il_map *mp;
	devmap_handle_t *h = (devmap_handle_t *)dhp;
	void *kva, *obj;
	uint64_t pa;
	size_t size;
	uint_t rnumber = 0;
	offset_t roff = 0;
	int wb = 0, err;

	(void) model;
	if (I915_IL_KIND(getminor(dev)) == I915_IL_DMABUF) {
		/* a dma-buf fd maps its BO from offset 0 */
		if (off != 0)
			return (EINVAL);
		if ((il = nouveau_il_get(dev)) == NULL || il->il_drm_state <= 0)
			return (ENXIO);
		err = nouveau_glue_dmabuf_map(I915_IL_CLONE(getminor(dev)),
		    &kva, &pa, &size, &wb, &obj);
	} else {
		if ((err = nouveau_il_live(dev, &il)) != 0)
			return (err);
		err = nouveau_glue_bo_map(nouveau_il_odev(il, dev),
		    (uint64_t)off, len, &kva, &pa, &size, &wb, &obj);
	}
	if (err != 0)
		return (err);
	if (len > size) {
		nouveau_glue_bo_unmap(obj);
		return (EINVAL);
	}
	if (pa != 0 &&
	    (err = nouveau_il_bar1(il->il_dip, pa, size, len, &rnumber,
	    &roff)) != 0) {
		nouveau_glue_bo_unmap(obj);
		return (err);
	}
	mp = kmem_zalloc(sizeof (*mp), KM_SLEEP);
	mp->m_obj = obj;
	mp->m_refs = 1;
	if (pa != 0) {
		err = devmap_devmem_setup(dhp, il->il_dip, &nouveau_il_dm_ops,
		    rnumber, roff, len, PROT_ALL, 0, &nouveau_il_wc_attr) ==
		    DDI_SUCCESS ? 0 : ENXIO;
	} else {
		mp->m_cookie = gfxp_umem_cookie_init(kva, size);
		/* the umem offset is from the BO's start, not the drm offset */
		err = gfxp_devmap_umem_setup(dhp, il->il_dip,
		    &nouveau_il_dm_ops, mp->m_cookie, 0, len, PROT_ALL, 0,
		    wb ? &nouveau_il_wb_attr : &nouveau_il_wc_attr);
	}
	if (err != 0) {
		if (mp->m_cookie != NULL)
			gfxp_umem_cookie_destroy(mp->m_cookie);
		nouveau_glue_bo_unmap(obj);
		kmem_free(mp, sizeof (*mp));
		return (err);
	}
	/* the callbacks own mp from here (i915_il_devmap says why) */
	mp->m_il = il;
	mutex_enter(&il->il_lock);
	il->il_maps++;
	mutex_exit(&il->il_lock);
	h->dh_pvtp = mp;
	*maplen = P2ROUNDUP(len, PAGESIZE);	/* i915_il_devmap says why */
	return (0);
}

/*
 * prop_op(9E): lseek(fd, 0, SEEK_END) on a dma-buf fd reads the "Size"
 * property (specfs spec_size), which is how Mesa learns an imported
 * buffer's size, as i915_il_prop_op.
 */
static int
nouveau_il_prop_op(dev_t dev, dev_info_t *dip, ddi_prop_op_t op, int flags,
    char *name, caddr_t valuep, int *lengthp)
{
	int64_t sz;

	if (dev != DDI_DEV_T_ANY && dev != DDI_DEV_T_NONE &&
	    I915_IL_KIND(getminor(dev)) == I915_IL_DMABUF &&
	    (sz = nouveau_glue_dmabuf_size(I915_IL_CLONE(getminor(dev)))) >= 0)
		return (ddi_prop_op_size(dev, dip, op, flags, name, valuep,
		    lengthp, (uint64_t)sz));
	return (ddi_prop_op(dev, dip, op, flags, name, valuep, lengthp));
}

static struct cb_ops nouveau_il_cb_ops = {
	.cb_open = nouveau_il_open,
	.cb_close = nouveau_il_close,
	.cb_strategy = nodev,
	.cb_print = nodev,
	.cb_dump = nodev,
	.cb_read = nouveau_il_read,
	.cb_write = nodev,
	.cb_ioctl = nouveau_il_ioctl,
	.cb_devmap = nouveau_il_devmap,
	.cb_mmap = nodev,
	.cb_segmap = ddi_devmap_segmap,
	.cb_chpoll = nouveau_il_chpoll,
	.cb_prop_op = nouveau_il_prop_op,
	.cb_str = NULL,
	.cb_flag = D_NEW | D_MP | D_64BIT | D_DEVMAP,
	.cb_rev = CB_REV,
	.cb_aread = nodev,
	.cb_awrite = nodev,
};

static struct dev_ops nouveau_il_dev_ops = {
	.devo_rev = DEVO_REV,
	.devo_refcnt = 0,
	.devo_getinfo = nouveau_il_getinfo,
	.devo_identify = nulldev,
	.devo_probe = nulldev,
	.devo_attach = nouveau_il_attach,
	.devo_detach = nouveau_il_detach,
	.devo_reset = nodev,
	.devo_cb_ops = &nouveau_il_cb_ops,
	.devo_bus_ops = NULL,
	.devo_power = NULL,
	.devo_quiesce = ddi_quiesce_not_supported,
};

/*
 * _DSM, _ROM and the GPU's ACPI node (port/include/linux/acpi.h) are
 * misc/acpica's; gfxp_umem_* (devmap) are misc/gfx_private's, as for i915;
 * the dma-buf slot table (fnew, fd_getfile) is misc/dmabuf's.
 */
char _depends_on[] = "misc/acpica misc/gfx_private misc/dmabuf";

static struct modldrv nouveau_il_modldrv = {
	&mod_driverops,
	"nouveau (Linux 6.18 nouveau, GSP-RM)",
	&nouveau_il_dev_ops,
};

static struct modlinkage nouveau_il_modlinkage = {
	MODREV_1, { &nouveau_il_modldrv, NULL }
};

int
_init(void)
{
	int err;

	if ((err = ddi_soft_state_init(&nouveau_il_state,
	    sizeof (struct nouveau_il), 1)) != 0)
		return (err);
	obsd_compat_init();
	(void) drm_sched_fence_slab_init();	/* pool_init cannot fail */
	mutex_init(&nouveau_il_cold_lock, NULL, MUTEX_DRIVER, NULL);
	nouveau_il_clones = id_space_create("nouveau_clone", 1,
	    I915_IL_CLONE_MAX + 1);
	if ((err = mod_install(&nouveau_il_modlinkage)) != 0) {
		id_space_destroy(nouveau_il_clones);
		mutex_destroy(&nouveau_il_cold_lock);
		drm_sched_fence_slab_fini();
		obsd_compat_fini();
		ddi_soft_state_fini(&nouveau_il_state);
	}
	return (err);
}

int
_fini(void)
{
	int err;

	if ((err = mod_remove(&nouveau_il_modlinkage)) != 0)
		return (err);
	id_space_destroy(nouveau_il_clones);
	mutex_destroy(&nouveau_il_cold_lock);
	drm_sched_fence_slab_fini();
	obsd_compat_fini();
	ddi_soft_state_fini(&nouveau_il_state);
	return (0);
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&nouveau_il_modlinkage, mi));
}
