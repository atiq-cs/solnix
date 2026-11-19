/* SPDX-License-Identifier: MIT */
/*
 * nouveau_illumos.c -- the illumos driver entry points for Linux nouveau on
 * the OpenBSD drm layer, in the shape of src/drm-port/i915/i915_illumos.c.
 *
 * What it does:
 *   _init/_fini/_info: modlinkage for the "nouveau" driver; _init brings up
 *     the OpenBSD compat layer (obsd_compat_init).
 *   attach (DDI): pci_config_setup, check the node is an NVIDIA display
 *     controller, create the card<N> and renderD<128+N> minors.  Nothing
 *     touches the GPU yet: no BAR is mapped and no firmware is read.
 *   first open of card0 or renderD128: the nouveau attach
 *     (nouveau_obsd_attach in the port patch of nouveau_drm.c: drm_attach_pci,
 *     then nvkm_device_pci_new and nouveau_drm_device_init, which boots
 *     GSP-RM).  Deferred to the first open so that binding the driver never
 *     powers up the GPU by itself (N5: the thermal guard decides when).
 *   cdev: clone minors per open (i915_drmioc.h layout) into drmopen/
 *     drmclose/drmread/drmioctl; ioctls decoded from the Linux _IOC encoding
 *     solnix userland uses (i915_ioc_xlate), the argument copied in and out
 *     here as OpenBSD's sys_ioctl does; poll over the drm_file's selinfo.
 *   detach: nouveau_obsd_detach (nouveau_drm_device_remove, the Linux remove
 *     path), then the drm child; refused while a file is open.
 *
 * NOT BOUND TO ANYTHING.  Nothing installs an alias for this driver unless a
 * system sets hardware.graphics.nvidia.driver = "nouveau"
 * (modules/config/graphics-gpu.nix).  GEM mmap (devmap) is N3's work: an
 * mmap of a drm minor fails with ENODEV until then.
 */
#include <sys/types.h>
#include <sys/modctl.h>
#include <sys/conf.h>
#include <sys/stat.h>
#include <sys/id_space.h>
#include <sys/kstat.h>
#include <obsd_prelude.h>
#include "i915_drmioc.h"

/* The port patch of nouveau_drm.c (nouveau-glue.patch). */
struct drm_device;
extern int nouveau_obsd_attach(struct pci_attach_args *, struct device *,
    struct drm_device **);
extern void nouveau_obsd_detach(struct drm_device *);
/* nouveau_glue.c */
extern int nouveau_glue_drm_unit(struct drm_device *);
extern int nouveau_glue_chpoll(dev_t, short, int, short *, struct pollhead **);
extern void nouveau_glue_pollhead_clean(dev_t);
extern int nouveau_glue_open_count(struct drm_device *);
extern void nouveau_glue_drm_free(struct drm_device *);
extern void nouveau_glue_selftest(struct drm_device *);

#define	NOUVEAU_IL_MAXUNIT	4	/* obsd_glue.c OBSD_DRM_MAXUNIT */
#define	PCI_VENDOR_NVIDIA	0x10de
#define	PCI_CLASS_DISPLAY_BASE	0x03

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
	kmutex_t		il_lock;	/* drm attach, detach */
	int			il_drm_state;	/* 0 not tried, 1 up, -1 failed */
	int			il_drmunit;	/* drm_cd unit */
	kstat_t			*il_intr_ks;	/* nouveau:<inst>:intr */
};

/*
 * The interrupt counters of one instance, as kstat nouveau:<inst>:intr:
 * every call of the handler, and the calls nvkm claimed (IRQ_HANDLED).
 * A fixed line is shared, so unclaimed calls are other devices' interrupts.
 */
struct nouveau_il_intr_kstat {
	kstat_named_t	ik_calls;
	kstat_named_t	ik_claimed;
};

static void *nouveau_il_state;
/* Clone indices for card/render opens, shared by every instance. */
static id_space_t *nouveau_il_clones;
/* Instance of each interrupt cookie (nouveau_il_irq_dip). */
static dev_info_t *nouveau_il_dips[NOUVEAU_IL_MAXUNIT];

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
	if (inst >= NOUVEAU_IL_MAXUNIT ||
	    ddi_soft_state_zalloc(nouveau_il_state, inst) != DDI_SUCCESS)
		return (DDI_FAILURE);
	il = ddi_get_soft_state(nouveau_il_state, inst);
	il->il_dip = dip;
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
	mutex_init(&il->il_lock, NULL, MUTEX_DRIVER, NULL);

	/*
	 * The names are global (/dev/dri/<name>, devlink.tab's
	 * ddi_display:drm rule), so they count from "drm-card-base"
	 * (nouveau.conf, default 0), as nvidia_drm.conf's: a hybrid laptop
	 * where i915 is card0 sets 1.
	 */
	base = ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "drm-card-base", 0) + inst;
	(void) snprintf(card, sizeof (card), "card%d", base);
	(void) snprintf(render, sizeof (render), "renderD%d", 128 + base);
	if (ddi_create_minor_node(dip, card, S_IFCHR,
	    I915_IL_MINOR(inst, I915_IL_CARD, 0), DDI_NT_DISPLAY_DRM, 0) !=
	    DDI_SUCCESS ||
	    ddi_create_minor_node(dip, render, S_IFCHR,
	    I915_IL_MINOR(inst, I915_IL_RENDER, 0), DDI_NT_DISPLAY_DRM, 0) !=
	    DDI_SUCCESS) {
		ddi_remove_minor_node(dip, NULL);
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
	nouveau_il_dips[inst] = dip;
	cmn_err(CE_CONT, "?nouveau%d: %04x:%04x; nouveau attach on first "
	    "open\n", inst, ven, pci_config_get16(il->il_cfg, PCI_ID_REG + 2));
	ddi_report_dev(dip);
	return (DDI_SUCCESS);

fail:
	if (il->il_cfg != NULL)
		pci_config_teardown(&il->il_cfg);
	ddi_soft_state_free(nouveau_il_state, inst);
	return (DDI_FAILURE);
}

/*
 * The nouveau attach, run once from the first open of card0 or renderD128
 * with il_lock held.  0, or ENXIO if it failed; a failure is final for this
 * instance, as i915's.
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
	il->il_drm_state = -1;
	il->il_pc.pc_dip = dip;
	il->il_pc.pc_cfg = il->il_cfg;
	il->il_pc.pc_self = pci_make_tag(NULL, il->il_bus, il->il_dev,
	    il->il_fn);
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
		 * child stays allocated and the module stays held.
		 */
		return (ENXIO);
	}
	il->il_drm_state = 1;
	/*
	 * "selftest=1" in nouveau.conf: run a fence on each kernel channel
	 * (nouveau_glue.c) once, right after the attach.  For bring-up hosts.
	 */
	if (ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "selftest", 0) != 0)
		nouveau_glue_selftest(il->il_drm);
	return (0);
}

static int
nouveau_il_detach(dev_info_t *dip, ddi_detach_cmd_t cmd)
{
	int inst = ddi_get_instance(dip);
	struct nouveau_il *il = ddi_get_soft_state(nouveau_il_state, inst);

	if (cmd != DDI_DETACH || il == NULL)
		return (DDI_FAILURE);
	mutex_enter(&il->il_lock);
	if (il->il_drm_state < 0 ||
	    (il->il_drm_state > 0 && nouveau_glue_open_count(il->il_drm) > 0)) {
		/* a failed attach left state behind; open files hold the device */
		mutex_exit(&il->il_lock);
		return (DDI_FAILURE);
	}
	if (il->il_drm_state > 0) {
		nouveau_obsd_detach(il->il_drm);
		nouveau_glue_drm_free(il->il_drm);
	}
	mutex_exit(&il->il_lock);
	nouveau_il_dips[inst] = NULL;
	if (il->il_intr_ks != NULL)
		kstat_delete(il->il_intr_ks);
	ddi_remove_minor_node(dip, NULL);
	mutex_destroy(&il->il_lock);
	pci_config_teardown(&il->il_cfg);
	ddi_soft_state_free(nouveau_il_state, inst);
	return (DDI_SUCCESS);
}

static int
nouveau_il_getinfo(dev_info_t *dip, ddi_info_cmd_t cmd, void *arg, void **res)
{
	struct nouveau_il *il;
	int inst = (int)I915_IL_INST(getminor((dev_t)arg));

	(void) dip;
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
	return (ddi_get_soft_state(nouveau_il_state,
	    (int)I915_IL_INST(getminor(dev))));
}

/* The dev_t drm sees: same major, the OpenBSD minor (i915_drmioc.h). */
static dev_t
nouveau_il_odev(struct nouveau_il *il, dev_t dev)
{
	return (makedevice(getmajor(dev),
	    i915_il_ominor(getminor(dev), (uint32_t)il->il_drmunit)));
}

/* drm clones only; the bare nodes have no drm_file. */
static struct nouveau_il *
nouveau_il_drmfile(dev_t dev)
{
	struct nouveau_il *il = nouveau_il_get(dev);

	if (il == NULL || il->il_drm_state <= 0 ||
	    I915_IL_CLONE(getminor(dev)) == 0)
		return (NULL);
	return (il);
}

static int
nouveau_il_open(dev_t *devp, int flag, int otyp, cred_t *cr)
{
	struct nouveau_il *il = nouveau_il_get(*devp);
	minor_t m = getminor(*devp);
	id_t clone;
	dev_t ndev;
	int err;

	(void) cr;
	if (il == NULL || otyp != OTYP_CHR || I915_IL_CLONE(m) != 0)
		return (ENXIO);		/* clones are never opened by name */
	if (I915_IL_KIND(m) != I915_IL_CARD && I915_IL_KIND(m) != I915_IL_RENDER)
		return (ENXIO);

	mutex_enter(&il->il_lock);
	if ((err = nouveau_il_drm_attach(il)) != 0)
		goto out;
	if ((clone = id_alloc_nosleep(nouveau_il_clones)) == -1) {
		err = EBUSY;
		goto out;
	}
	ndev = makedevice(getmajor(*devp),
	    I915_IL_MINOR(I915_IL_INST(m), I915_IL_KIND(m), clone));
	err = drmopen(nouveau_il_odev(il, ndev), (flag & FEXCL) ? O_EXCL : 0,
	    S_IFCHR, curproc);
	if (err != 0) {
		id_free(nouveau_il_clones, clone);
		goto out;
	}
	*devp = ndev;
out:
	mutex_exit(&il->il_lock);
	return (err);
}

static int
nouveau_il_close(dev_t dev, int flag, int otyp, cred_t *cr)
{
	struct nouveau_il *il = nouveau_il_drmfile(dev);
	dev_t odev;
	int err;

	(void) flag; (void) otyp; (void) cr;
	if (il == NULL)
		return (0);
	odev = nouveau_il_odev(il, dev);
	mutex_enter(&il->il_lock);
	nouveau_glue_pollhead_clean(odev);
	err = drmclose(odev, 0, S_IFCHR, curproc);
	id_free(nouveau_il_clones, (id_t)I915_IL_CLONE(getminor(dev)));
	mutex_exit(&il->il_lock);
	return (err);
}

static int
nouveau_il_read(dev_t dev, struct uio *uio, cred_t *cr)
{
	struct nouveau_il *il = nouveau_il_drmfile(dev);

	(void) cr;
	if (il == NULL)
		return (ENXIO);
	return (drmread(nouveau_il_odev(il, dev), uio,
	    (uio->uio_fmode & (FNDELAY | FNONBLOCK)) ? IO_NDELAY : 0));
}

static int
nouveau_il_chpoll(dev_t dev, short events, int anyyet, short *reventsp,
    struct pollhead **phpp)
{
	struct nouveau_il *il = nouveau_il_drmfile(dev);

	if (il == NULL)
		return (ENXIO);
	return (nouveau_glue_chpoll(nouveau_il_odev(il, dev), events, anyyet,
	    reventsp, phpp));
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
	struct nouveau_il *il = nouveau_il_drmfile(dev);
	struct i915_ioc x;
	caddr_t buf = NULL;
	int err;

	(void) cr;
	if (il == NULL)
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
	err = drmioctl(nouveau_il_odev(il, dev), x.ocmd, buf, 0, curproc);
	if (err == ERESTART || err == EJUSTRETURN)
		err = EINTR;		/* illumos restarts nothing for drivers */
	if (err == 0 && x.out && ddi_copyout(buf, (void *)arg, x.size, mode))
		err = EFAULT;
	if (buf != NULL)
		kmem_free(buf, x.size);
	return (err);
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
	.cb_devmap = nodev,
	.cb_mmap = nodev,
	.cb_segmap = nodev,
	.cb_chpoll = nouveau_il_chpoll,
	.cb_prop_op = ddi_prop_op,
	.cb_str = NULL,
	.cb_flag = D_NEW | D_MP | D_64BIT,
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

/* _DSM, _ROM and the GPU's ACPI node (port/include/linux/acpi.h) are misc/acpica's. */
char _depends_on[] = "misc/acpica";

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
	nouveau_il_clones = id_space_create("nouveau_clone", 1,
	    I915_IL_CLONE_MAX + 1);
	if ((err = mod_install(&nouveau_il_modlinkage)) != 0) {
		id_space_destroy(nouveau_il_clones);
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
	obsd_compat_fini();
	ddi_soft_state_fini(&nouveau_il_state);
	return (0);
}

int
_info(struct modinfo *mi)
{
	return (mod_info(&nouveau_il_modlinkage, mi));
}
