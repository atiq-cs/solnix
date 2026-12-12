/* SPDX-License-Identifier: MIT */
/*
 * dgpu_pr3.c -- runtime D3cold for a discrete GPU through its root port's
 * ACPI _PR3 power resource, and the BAR restore a power cut needs
 * (dgpu_pr3.h has the calls and the caller contract).
 *
 * Moved from nvidia-oss patches 0002 (nvidia_rtd3.c) and 0003
 * (nvidia_cold.c), which have cut and restored the X1 Extreme Gen 5's RTX
 * 3080 Ti since 2026-11-11 ("cold attach: 4 BAR(s), 3 Resizable BAR(s)
 * restored and verified").  The sequences are theirs, step for step; what
 * changed is the state they hang off (dgpu_pr3_t instead of nvidia's
 * nv_rtd3_t and nv_illumos_state_t) and the log prefix.
 *
 * dgpu_pr3_cold_on() and dgpu_pr3_cold_attach() generalise patch 0003's
 * nv_cold_poweron() (kernel-illumos/nvidia/nvidia_cold.c), the power-on half
 * of nvidia's cold attach to a GPU tzmon offlined at boot: the device-tree
 * walk for the offline driver-bound NVIDIA display node (nv_cold_walk), the
 * root port's _PR3 _STA check, _ON with the Data Link Layer Link Active wait
 * and the vendor-id poll, dgpu_restore_bars() from "assigned-addresses" with
 * NO saved config image (a tzmon boot cut ran no dgpu_pr3_off() on this
 * driver), and ndi_devi_online().  nvidia keeps its own nv_cold_poweron();
 * this is the same sequence parameterised by the driver name so nouveau runs
 * it too (nouveau.conf pr3, src/drm-port/nouveau/port/nouveau_illumos.c).
 *
 * Why the restore is not optional: on that laptop PEG1.PXP's _ON (PON)
 * powers the slot and trains the link but restores no PCI config, so the
 * GPU comes out of a fundamental reset with every BAR 0, every Resizable BAR
 * at its default size and Max_Payload_Size 128.  Its BAR1 is a 16 GB resized
 * BAR.  pci_restore_config_regs() alone writes the saved image in register
 * order, the command register (decode on) and the BARs before the Resizable
 * BAR control, after which a BAR's contents are undefined (PCIe 6.0 7.8.6).
 * So the sizes and the bases are written again with decode off and read
 * back, and a driver never sees a BAR that decodes another size.
 */
#include <sys/types.h>
#include <sys/conf.h>
#include <sys/kmem.h>
#include <sys/cmn_err.h>
#include <sys/errno.h>
#include <sys/ddi.h>
#include <sys/sunddi.h>
#include <sys/sunndi.h>
#include <sys/ddi_impldefs.h>
#include <sys/ddi_implfuncs.h>
#include <sys/pci.h>
#include <sys/pcie.h>
#include <sys/pci_cap.h>
#include <sys/acpi/acpi.h>
#include <sys/acpica.h>
#include "dgpu_pr3.h"

#define	DGPU_MAXFN		8
#define	DGPU_LINK_WAIT_MS	5000	/* after _ON, until the GPU answers */
#define	DGPU_NBARS		6
#define	DGPU_REBAR_MAX		6
#define	DGPU_VENDOR_NVIDIA	0x10de	/* the only vendor the cold walk takes */

struct dgpu_pr3 {
	dev_info_t		*dp_dip;	/* the GPU (function 0) */
	ACPI_HANDLE		dp_pr;		/* the root port's _PR3 resource */
	ddi_acc_handle_t	dp_pcfg;	/* the root port's config space */
	uint16_t		dp_pcap;	/* its PCIe capability */
	int			dp_nsib;	/* functions offlined */
};

/* The parent's _PR3 power resource, or NULL (0003 nv_cold_pr3). */
static ACPI_HANDLE
dgpu_pr3_resource(dev_info_t *pdip)
{
	ACPI_HANDLE port, pr = NULL;
	ACPI_BUFFER rb;
	ACPI_OBJECT *pkg;
	ACPI_OBJECT_TYPE t;

	if (acpica_get_handle(pdip, &port) != AE_OK)
		return (NULL);
	rb.Length = ACPI_ALLOCATE_BUFFER;
	rb.Pointer = NULL;
	if (AcpiEvaluateObjectTyped(port, "_PR3", NULL, &rb,
	    ACPI_TYPE_PACKAGE) == AE_OK) {
		pkg = rb.Pointer;
		if (pkg->Package.Count >= 1 &&
		    pkg->Package.Elements[0].Type ==
		    ACPI_TYPE_LOCAL_REFERENCE &&
		    AcpiGetType(pkg->Package.Elements[0].Reference.Handle,
		    &t) == AE_OK && t == ACPI_TYPE_POWER)
			pr = pkg->Package.Elements[0].Reference.Handle;
		AcpiOsFree(rb.Pointer);
	}
	return (pr);
}

dgpu_pr3_t *
dgpu_pr3_init(dev_info_t *dip, const char **whyp)
{
	dev_info_t *pdip = ddi_get_parent(dip);
	ACPI_HANDLE pr;
	dgpu_pr3_t *p;

	if ((pr = dgpu_pr3_resource(pdip)) == NULL) {
		*whyp = "no _PR3 power resource on the root port";
		return (NULL);
	}
	p = kmem_zalloc(sizeof (*p), KM_SLEEP);
	p->dp_dip = dip;
	p->dp_pr = pr;
	if (pci_config_setup(pdip, &p->dp_pcfg) != DDI_SUCCESS ||
	    PCI_CAP_LOCATE(p->dp_pcfg, PCI_CAP_ID_PCI_E, &p->dp_pcap) !=
	    DDI_SUCCESS) {
		if (p->dp_pcfg != NULL)
			pci_config_teardown(&p->dp_pcfg);
		kmem_free(p, sizeof (*p));
		*whyp = "the root port has no PCIe capability";
		return (NULL);
	}
	return (p);
}

void
dgpu_pr3_fini(dgpu_pr3_t *p)
{
	pci_config_teardown(&p->dp_pcfg);
	kmem_free(p, sizeof (*p));
}

int
dgpu_pr3_sta(dgpu_pr3_t *p)
{
	int v = -1;

	if (acpica_eval_int(p->dp_pr, "_STA", &v) != AE_OK)
		return (-1);
	return (v);
}

/* PMCSR to state (0xffff: read only); the state read back (0002 rtd3_pmcsr). */
static int
dgpu_pmcsr(ddi_acc_handle_t h, uint16_t state)
{
	uint16_t cap, pmcsr;

	if (PCI_CAP_LOCATE(h, PCI_CAP_ID_PM, &cap) != DDI_SUCCESS)
		return (-1);
	pmcsr = pci_config_get16(h, cap + PCI_PMCSR);
	if (state != 0xffff) {
		pmcsr = (pmcsr & ~PCI_PMCSR_STATE_MASK) | state;
		pci_config_put16(h, cap + PCI_PMCSR, pmcsr);
		/* PCIe: 10 ms D0 <-> D3hot before the next access */
		delay(drv_usectohz(10000));
		pmcsr = pci_config_get16(h, cap + PCI_PMCSR);
	}
	return (pmcsr & PCI_PMCSR_STATE_MASK);
}

/*
 * The siblings with the GPU's bus and device number (its HDMI audio) lose
 * power with the slot, so they go offline before any cut, as 0002 does at
 * nvidia's attach; one tzmon already offlined at boot is skipped (0003).
 * NB: called from the GPU driver's attach(9E): the framework holds the
 * parent busy on this thread, so ndi_devi_offline()'s enter nests.
 */
int
dgpu_pr3_offline_siblings(dgpu_pr3_t *p)
{
	dev_info_t *pdip = ddi_get_parent(p->dp_dip), *c;
	dev_info_t *list[DGPU_MAXFN];
	int n = 0, i, b, d, f, gb, gd, gf;

	if (acpica_get_bdf(p->dp_dip, &gb, &gd, &gf) < 0)
		return (EINVAL);
	ndi_devi_enter(pdip);
	for (c = ddi_get_child(pdip); c != NULL; c = ddi_get_next_sibling(c)) {
		if (c == p->dp_dip || acpica_get_bdf(c, &b, &d, &f) < 0 ||
		    b != gb || d != gd)
			continue;
		if (DEVI_IS_DEVICE_OFFLINE(c) && !i_ddi_devi_attached(c))
			continue;
		if (n == DGPU_MAXFN) {
			ndi_devi_exit(pdip);
			return (EBUSY);
		}
		list[n++] = c;
	}
	for (i = 0; i < n; i++) {
		if (ndi_devi_offline(list[i], 0) != NDI_SUCCESS) {
			dev_err(p->dp_dip, CE_NOTE, "!pr3: %s%d will not go "
			    "offline", ddi_driver_name(list[i]),
			    ddi_get_instance(list[i]));
			while (--i >= 0)
				(void) ndi_devi_online(list[i], 0);
			ndi_devi_exit(pdip);
			return (EBUSY);
		}
	}
	ndi_devi_exit(pdip);
	p->dp_nsib = n;
	return (0);
}

/* The off sequence (0002 rtd3_power_off): save, D3hot, _OFF. */
int
dgpu_pr3_off(dgpu_pr3_t *p, ddi_acc_handle_t cfg)
{
	int d3, sta0, sta1;

	if (pci_save_config_regs(p->dp_dip) != DDI_SUCCESS) {
		dev_err(p->dp_dip, CE_WARN, "pr3: cannot save config space; "
		    "the GPU stays on");
		return (EIO);
	}
	d3 = dgpu_pmcsr(cfg, PCI_PMCSR_D3HOT);
	sta0 = dgpu_pr3_sta(p);
	/* nothing touches the GPU from here until _ON */
	(void) AcpiEvaluateObject(p->dp_pr, "_OFF", NULL, NULL);
	sta1 = dgpu_pr3_sta(p);
	dev_err(p->dp_dip, CE_NOTE, "!pr3: off (PM state %d, _PR3 _STA "
	    "%d -> %d)", d3, sta0, sta1);
	return (0);
}

/*
 * The root port's Data Link Layer Link Active (0002 rtd3_wait_link): the
 * ms it took, or -1.  A port that cannot report it gets 1 s.
 */
static int
dgpu_wait_link(dgpu_pr3_t *p)
{
	uint32_t lcap;
	int ms;

	lcap = pci_config_get32(p->dp_pcfg, p->dp_pcap + PCIE_LINKCAP);
	if (!(lcap & PCIE_LINKCAP_DLL_ACTIVE_REP_CAPABLE)) {
		delay(drv_usectohz(1000000));
		return (1000);
	}
	for (ms = 0; ms <= DGPU_LINK_WAIT_MS; ms += 10) {
		if (pci_config_get16(p->dp_pcfg, p->dp_pcap + PCIE_LINKSTS) &
		    PCIE_LINKSTS_DLL_LINK_ACTIVE)
			return (ms);
		delay(drv_usectohz(10000));
	}
	return (-1);
}

/*
 * Refuse a GPU that responded but did not come back right: D3hot (it answers
 * config, so the PMCSR write lands), then _OFF, EIO.  "why" is the log prefix.
 */
static int
dgpu_pr3_refuse(dgpu_pr3_t *p, ddi_acc_handle_t cfg, const char *why,
    const char *what)
{
	(void) dgpu_pmcsr(cfg, PCI_PMCSR_D3HOT);
	(void) AcpiEvaluateObject(p->dp_pr, "_OFF", NULL, NULL);
	dev_err(p->dp_dip, CE_WARN, "%s: refused: %s; the GPU is off "
	    "again (_PR3 _STA %d)", why, what, dgpu_pr3_sta(p));
	return (EIO);
}

/*
 * Refuse a GPU that never answered after _ON (the link or the vendor id timed
 * out): just _OFF, since a PMCSR write to an unresponsive function is
 * meaningless (0003's nv_cold_poweron off: path skips the D3hot write unless
 * the vendor id read back).  Leaving the slot powered is the half-powered
 * state that overheats a laptop dGPU, so always cut it.
 */
static int
dgpu_pr3_off_only(dgpu_pr3_t *p, const char *why, const char *what)
{
	(void) AcpiEvaluateObject(p->dp_pr, "_OFF", NULL, NULL);
	dev_err(p->dp_dip, CE_WARN, "%s: refused: %s; the slot is cut again "
	    "(_PR3 _STA %d)", why, what, dgpu_pr3_sta(p));
	return (EIO);
}

/*
 * The shared on sequence (0002 rtd3_power_on_locked with 0003's restore).
 * As Linux's pcie_wait_for_link: no config request to the GPU until the root
 * port reports the data link up, then 100 ms, then the vendor id, then the
 * BAR/ReBAR/MPS restore and verify, then D0.  "why" is the log prefix.
 *
 * saved controls where the BARs come from.  A warm resume (dgpu_pr3_on)
 * passes B_TRUE: the caller cut the slot with dgpu_pr3_off(), which saved the
 * config image, so pci_restore_config_regs() writes it back first and
 * dgpu_restore_bars() then redoes the sizes and bases with decode off (the
 * image goes back in register order, BARs before the Resizable BAR control,
 * after which a BAR is undefined; PCIe 6.0 7.8.6).  A cold attach to a slot
 * tzmon cut at boot (dgpu_pr3_cold_on) passes B_FALSE: there was no
 * dgpu_pr3_off() on this driver and so no saved image, so the BIOS layout is
 * rebuilt from "assigned-addresses" alone, exactly as 0003's nv_cold_poweron
 * does.  Either way the GPU comes out of a fundamental reset with every BAR
 * 0 and every Resizable BAR at its default size.
 */
static int
dgpu_pr3_on_common(dgpu_pr3_t *p, ddi_acc_handle_t cfg, const char *why,
    boolean_t saved)
{
	uint16_t ven = 0xffff, vid, cmd;
	int i, sta0, sta1, d0, link;

	vid = (uint16_t)ddi_prop_get_int(DDI_DEV_T_ANY, p->dp_dip,
	    DDI_PROP_DONTPASS, "vendor-id", 0x10de);
	sta0 = dgpu_pr3_sta(p);
	(void) AcpiEvaluateObject(p->dp_pr, "_ON", NULL, NULL);
	sta1 = dgpu_pr3_sta(p);
	if ((link = dgpu_wait_link(p)) < 0) {
		dev_err(p->dp_dip, CE_WARN, "%s: the link did not come "
		    "up within %d ms of _ON (_PR3 _STA %d -> %d)",
		    why, DGPU_LINK_WAIT_MS, sta0, sta1);
		/*
		 * A cold attach must not leave the slot powered with no link:
		 * that half-powered, unmanaged state overheats a laptop dGPU (it
		 * is what forced lixi's earlier cold power-drains).  Cut it.  The
		 * warm resume's caller already owns the GPU and handles the
		 * failure, so its behaviour stays as it was.
		 */
		if (!saved)
			return (dgpu_pr3_off_only(p, why, "no link after _ON"));
		return (EIO);
	}
	delay(drv_usectohz(100000));
	for (i = 0; i < DGPU_LINK_WAIT_MS / 10; i++) {
		if ((ven = pci_config_get16(cfg, PCI_CONF_VENID)) == vid)
			break;
		delay(drv_usectohz(10000));
	}
	if (ven != vid) {
		dev_err(p->dp_dip, CE_WARN, "%s: no config response %d ms "
		    "after _ON (_PR3 _STA %d -> %d, vendor 0x%x)",
		    why, DGPU_LINK_WAIT_MS, sta0, sta1, ven);
		if (!saved)
			return (dgpu_pr3_off_only(p, why,
			    "no config response after _ON"));
		return (EIO);
	}
	if (saved)
		(void) pci_restore_config_regs(p->dp_dip);
	if (dgpu_restore_bars(p->dp_dip, cfg, why, &cmd) != 0)
		return (dgpu_pr3_refuse(p, cfg, why,
		    "the BARs did not read back as the BIOS set them"));
	if (saved) {
		/*
		 * A warm resume gives the GPU back as it was, decode on.  A cold
		 * attach leaves memory/IO decode off (dgpu_restore_bars left it
		 * off): the GPU driver's own node attach enables decode and bus
		 * mastering (nouveau_il_drm_attach; nvidia's nv_attach_gpu), after
		 * ndi_devi_online brings the node back.
		 */
		pci_config_put16(cfg, PCI_CONF_COMM, cmd);
	}
	d0 = dgpu_pmcsr(cfg, PCI_PMCSR_D0);
	if (!saved && d0 != PCI_PMCSR_D0) {
		/* a fundamental reset leaves it in D0; anything else is wrong */
		return (dgpu_pr3_refuse(p, cfg, why, "not in D0 after _ON"));
	}
	dev_err(p->dp_dip, CE_NOTE, "!%s (_PR3 _STA %d -> %d, link up "
	    "after %d ms, config after +%d ms, PM state %d)", why, sta0, sta1,
	    link, 100 + i * 10, d0);
	return (0);
}

/*
 * Warm resume from dgpu_pr3_off(): the saved config image goes back, then the
 * restore and verify.  See dgpu_pr3_on_common.  0, or EIO with the GPU cut
 * again (D3hot, _OFF).
 */
int
dgpu_pr3_on(dgpu_pr3_t *p, ddi_acc_handle_t cfg)
{
	return (dgpu_pr3_on_common(p, cfg, "pr3: on", B_TRUE));
}

/*
 * Cold attach to a slot a boot-time agent (tzmon) cut and offlined, with no
 * prior dgpu_pr3_off() on this driver and so no saved config image: _ON,
 * the link wait and vendor-id poll, then the BIOS layout rebuilt from
 * "assigned-addresses" (dgpu_restore_bars) and verified, decode left off for
 * the node attach.  This is 0003's nv_cold_poweron power-on half, for a
 * driver that keeps the boot cut and powers the GPU on on first open.  0, or
 * EIO with the GPU cut again; the caller must keep its driver off the GPU and
 * not online the node on a failure.
 * NB: cfg is the GPU's config access handle (pci_config_setup only sets up
 * addressing, so it is valid across the power-on); the first read through it
 * is the vendor-id poll, after _ON and the link are up.
 */
int
dgpu_pr3_cold_on(dgpu_pr3_t *p, ddi_acc_handle_t cfg)
{
	int sta = dgpu_pr3_sta(p);

	if (sta != 0) {
		dev_err(p->dp_dip, CE_WARN, "cold attach: refused: the root "
		    "port's _PR3 _STA is %d, not 0 (the slot is not cut)", sta);
		return (ENXIO);
	}
	return (dgpu_pr3_on_common(p, cfg, "cold attach", B_FALSE));
}

/*
 * Find the offline, unattached NVIDIA display node bound to the driver named
 * drvname (0003 nv_cold_walk): tzmon offlines the GPU's functions at boot, and
 * an offline node is never attached by devfsadm, so the driver that would own
 * it is never called.  The walk holds the node it returns (ndi_hold_devi);
 * the caller releases it.
 */
typedef struct {
	major_t		major;
	dev_info_t	*dip;
} dgpu_find_t;

static int
dgpu_cold_walk(dev_info_t *dip, void *arg)
{
	dgpu_find_t *f = arg;
	int cls;

	if (ddi_driver_major(dip) != f->major || i_ddi_devi_attached(dip) ||
	    !DEVI_IS_DEVICE_OFFLINE(dip))
		return (DDI_WALK_CONTINUE);
	cls = ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "class-code", -1);
	if (ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS, "vendor-id",
	    -1) != DGPU_VENDOR_NVIDIA || cls == -1 ||
	    ((cls >> 16) & 0xff) != PCI_CLASS_DISPLAY)
		return (DDI_WALK_CONTINUE);
	ndi_hold_devi(dip);
	f->dip = dip;
	return (DDI_WALK_TERMINATE);
}

/*
 * Attach a GPU a boot-time agent (tzmon) cut and offlined, bound to the driver
 * named drvname.  This is 0003's nv_cold_poweron, generalised so a second
 * driver (nouveau) runs the same sequence: find the offline node, confirm its
 * root port's _PR3 reads off, power it on and restore and verify its BARs
 * (dgpu_pr3_cold_on), then ndi_devi_online it so the framework attaches the
 * driver to it (which enables decode and bus mastering and brings the GPU
 * up).  The caller serialises this against its own driver's power changes.
 *
 * Returns 0 when a GPU was powered on and attached, or when none is offline
 * (nothing to do: already attached, or no such GPU).  Otherwise an errno,
 * with the GPU powered off again (the node stays offline and detached, so the
 * driver never sees a mis-powered or mis-sized GPU).
 */
int
dgpu_pr3_cold_attach(const char *drvname)
{
	dgpu_find_t f;
	dev_info_t *dip;
	dgpu_pr3_t *p;
	ddi_acc_handle_t cfg;
	const char *why = NULL;
	int rc = 0;

	f.major = ddi_name_to_major((char *)drvname);
	f.dip = NULL;
	if (f.major == DDI_MAJOR_T_NONE)
		return (ENXIO);
	ndi_devi_enter(ddi_root_node());
	ddi_walk_devs(ddi_get_child(ddi_root_node()), dgpu_cold_walk, &f);
	ndi_devi_exit(ddi_root_node());
	if ((dip = f.dip) == NULL)
		return (0);		/* nothing offline: nothing to do */

	/*
	 * The parent's _PR3 lookup and the root port's config handle
	 * (dgpu_pr3_init); then confirm the slot is cut and power it on.
	 */
	if ((p = dgpu_pr3_init(dip, &why)) == NULL) {
		dev_err(dip, CE_WARN, "cold attach: refused: %s", why);
		rc = ENXIO;
		goto out;
	}
	if (dgpu_pr3_sta(p) != 0) {
		dev_err(dip, CE_WARN, "cold attach: refused: offline but its "
		    "root port's _PR3 _STA is %d, not powered off",
		    dgpu_pr3_sta(p));
		rc = ENXIO;
		goto fini;
	}
	/*
	 * The GPU's config access handle: pci_config_setup only establishes
	 * addressing, so the handle is valid across the power-on and its reads
	 * reflect live config space once dgpu_pr3_cold_on's _ON has powered the
	 * slot (dgpu_pr3_on uses a handle set up at attach the same way).  Reads
	 * through it before _ON return all 1s, which dgpu_pr3_cold_on does not
	 * do: its first GPU read is the vendor-id poll after the link is up.
	 */
	if (pci_config_setup(dip, &cfg) != DDI_SUCCESS) {
		dev_err(dip, CE_WARN, "cold attach: cannot set up config space");
		rc = EIO;
		goto fini;
	}
	rc = dgpu_pr3_cold_on(p, cfg);
	pci_config_teardown(&cfg);
	if (rc != 0)
		goto fini;		/* cold_on cut it again on a failure */
	if (ndi_devi_online(dip, 0) != NDI_SUCCESS ||
	    !i_ddi_devi_attached(dip)) {
		dev_err(dip, CE_WARN, "cold attach: %s did not attach after "
		    "power-on", drvname);
		rc = EIO;
		/* an unattached powered GPU: cut it again, nothing owns it */
		if (!i_ddi_devi_attached(dip) &&
		    pci_config_setup(dip, &cfg) == DDI_SUCCESS) {
			(void) dgpu_pmcsr(cfg, PCI_PMCSR_D3HOT);
			pci_config_teardown(&cfg);
			(void) AcpiEvaluateObject(p->dp_pr, "_OFF", NULL, NULL);
			dev_err(dip, CE_NOTE, "!cold attach: _PR3 _OFF again, "
			    "_STA %d", dgpu_pr3_sta(p));
		}
	}
fini:
	dgpu_pr3_fini(p);
out:
	ndi_rele_devi(dip);
	return (rc);
}

/* ---------------------------------------- the restore (0003 nvidia_cold.c) */

/* The BARs of assigned-addresses (memory and I/O). */
typedef struct {
	uint16_t	off;
	uint64_t	base;
	uint64_t	size;
	boolean_t	is64;
	boolean_t	io;
} dgpu_bar_t;

/* The count, or -1 (0003 nv_cold_bars). */
static int
dgpu_bars(dev_info_t *dip, dgpu_bar_t *b)
{
	pci_regspec_t *regs;
	uint_t nelem, n, i;
	int nb = 0;

	if (ddi_prop_lookup_int_array(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "assigned-addresses", (int **)&regs, &nelem) != DDI_PROP_SUCCESS)
		return (-1);
	n = nelem / (sizeof (pci_regspec_t) / sizeof (int));
	for (i = 0; i < n && nb < DGPU_NBARS; i++) {
		uint_t space = PCI_REG_ADDR_G(regs[i].pci_phys_hi);
		uint_t off = PCI_REG_REG_G(regs[i].pci_phys_hi);

		if (space != PCI_REG_ADDR_G(PCI_ADDR_MEM32) &&
		    space != PCI_REG_ADDR_G(PCI_ADDR_MEM64) &&
		    space != PCI_REG_ADDR_G(PCI_ADDR_IO))
			continue;
		if (off < PCI_CONF_BASE0 || off > PCI_CONF_BASE5 ||
		    ((off - PCI_CONF_BASE0) % 4) != 0)
			continue;
		b[nb].off = (uint16_t)off;
		b[nb].base = ((uint64_t)regs[i].pci_phys_mid << 32) |
		    regs[i].pci_phys_low;
		b[nb].size = ((uint64_t)regs[i].pci_size_hi << 32) |
		    regs[i].pci_size_low;
		b[nb].is64 = (space == PCI_REG_ADDR_G(PCI_ADDR_MEM64));
		b[nb].io = (space == PCI_REG_ADDR_G(PCI_ADDR_IO));
		if (b[nb].size != 0)
			nb++;
	}
	ddi_prop_free(regs);
	return (nb);
}

/* log2 of a power-of-two size, or -1 */
static int
dgpu_log2(uint64_t v)
{
	int i;

	if (v == 0 || (v & (v - 1)) != 0)
		return (-1);
	for (i = 0; (v >> i) != 1; i++)
		;
	return (i);
}

/* The standard sizing probe of one BAR (decode must be off). */
static uint64_t
dgpu_bar_size(ddi_acc_handle_t h, const dgpu_bar_t *b)
{
	uint32_t lo, hi = 0, mlo, mhi = 0xffffffffU;
	uint64_t mask;

	lo = pci_config_get32(h, b->off);
	pci_config_put32(h, b->off, 0xffffffffU);
	mlo = pci_config_get32(h, b->off);
	pci_config_put32(h, b->off, lo);
	if (b->is64) {
		hi = pci_config_get32(h, b->off + 4);
		pci_config_put32(h, b->off + 4, 0xffffffffU);
		mhi = pci_config_get32(h, b->off + 4);
		pci_config_put32(h, b->off + 4, hi);
	}
	if (b->io)
		/* 16-bit I/O decoders read the upper half back as 0 */
		mask = 0xffffffffffff0000ULL |
		    (mlo & PCI_BASE_IO_ADDR_M & 0xfffcU);
	else
		mask = ((uint64_t)mhi << 32) | (mlo & PCI_BASE_M_ADDR_M);
	if (!b->is64 && !b->io)
		mask |= 0xffffffff00000000ULL;
	return (mask == 0 ? 0 : ~mask + 1);
}

/* The Resizable BAR capability's offset and BAR count (0 = none). */
static int
dgpu_rebar(ddi_acc_handle_t cfg, uint16_t *rbp)
{
	int nrb;

	if (PCI_CAP_LOCATE(cfg, PCI_CAP_XCFG_SPC(PCIE_EXT_CAP_ID_RESIZE_BAR),
	    rbp) != DDI_SUCCESS)
		return (0);
	nrb = (pci_config_get32(cfg, *rbp + 8) >> 5) & 0x7;
	return (nrb > DGPU_REBAR_MAX ? DGPU_REBAR_MAX : nrb);
}

/* log2 of the size of the memory BAR at index idx, or -1. */
static int
dgpu_bar_l2(const dgpu_bar_t *b, int nb, int idx)
{
	int i, l2 = -1;

	for (i = 0; i < nb; i++)
		if (!b[i].io && b[i].off == PCI_CONF_BASE0 + 4 * idx)
			l2 = dgpu_log2(b[i].size);
	return (l2);
}

/* Step 1: each Resizable BAR control to its BAR's size; the misfits. */
static int
dgpu_rebar_write(dev_info_t *dip, ddi_acc_handle_t cfg, const char *why,
    const dgpu_bar_t *b, int nb)
{
	uint16_t rb = 0;
	int j, nrb = dgpu_rebar(cfg, &rb), bad = 0;

	for (j = 0; j < nrb; j++) {
		uint16_t co = rb + 8 + 8 * j;
		uint32_t cap = pci_config_get32(cfg, rb + 4 + 8 * j);
		uint32_t ctl = pci_config_get32(cfg, co);
		int idx = ctl & 0x7, l2 = dgpu_bar_l2(b, nb, idx), sz;

		if (l2 < 20)
			continue;	/* not a BAR this node has, or < 1 MB */
		sz = l2 - 20;		/* 0 = 1 MB ... */
		/* 1 MB..128 TB are cap bits 4..31 (0..27), larger ctl 16..31 */
		if (!(sz <= 27 ? (cap >> (4 + sz)) & 1 :
		    (ctl >> (16 + sz - 28)) & 1)) {
			dev_err(dip, CE_WARN, "%s: BAR%d size %d MB is not one "
			    "its Resizable BAR capability supports (cap 0x%x)",
			    why, idx, 1 << sz, cap);
			bad++;
			continue;
		}
		pci_config_put32(cfg, co, (ctl & ~(0x3fU << 8)) |
		    ((uint32_t)sz << 8));
	}
	return (bad);
}

/* Step 3: Device Control's Max_Payload_Size from the root port. */
static int
dgpu_mps(dev_info_t *dip, ddi_acc_handle_t cfg, const char *why)
{
	ddi_acc_handle_t pcfg;
	uint16_t pcap, ppcap, pmps, dc;
	int bad = 0;

	if (PCI_CAP_LOCATE(cfg, PCI_CAP_ID_PCI_E, &pcap) != DDI_SUCCESS ||
	    pci_config_setup(ddi_get_parent(dip), &pcfg) != DDI_SUCCESS)
		return (0);
	if (PCI_CAP_LOCATE(pcfg, PCI_CAP_ID_PCI_E, &ppcap) == DDI_SUCCESS) {
		pmps = pci_config_get16(pcfg, ppcap + PCIE_DEVCTL) &
		    PCIE_DEVCTL_MAX_PAYLOAD_MASK;
		dc = pci_config_get16(cfg, pcap + PCIE_DEVCTL);
		pci_config_put16(cfg, pcap + PCIE_DEVCTL,
		    (dc & ~PCIE_DEVCTL_MAX_PAYLOAD_MASK) | pmps);
		if ((pci_config_get16(cfg, pcap + PCIE_DEVCTL) &
		    PCIE_DEVCTL_MAX_PAYLOAD_MASK) != pmps) {
			dev_err(dip, CE_WARN, "%s: Max_Payload_Size did not "
			    "take the root port's 0x%x", why, pmps);
			bad++;
		}
	}
	pci_config_teardown(&pcfg);
	return (bad);
}

/* Step 4: the ids against the node's properties; the mismatches. */
static int
dgpu_verify_ids(dev_info_t *dip, ddi_acc_handle_t cfg, const char *why)
{
	uint16_t ven = pci_config_get16(cfg, PCI_CONF_VENID);
	uint16_t dev = pci_config_get16(cfg, PCI_CONF_DEVID);
	uint16_t svid = pci_config_get16(cfg, PCI_CONF_SUBVENID);
	uint16_t ssid = pci_config_get16(cfg, PCI_CONF_SUBSYSID);
	int psv = ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "subsystem-vendor-id", -1);
	int pss = ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "subsystem-id", -1);

	if (ven != ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "vendor-id", -1) ||
	    dev != ddi_prop_get_int(DDI_DEV_T_ANY, dip, DDI_PROP_DONTPASS,
	    "device-id", -1) ||
	    (psv != -1 && svid != psv) || (pss != -1 && ssid != pss)) {
		dev_err(dip, CE_WARN, "%s: ids %04x:%04x %04x:%04x differ from "
		    "the node's properties", why, ven, dev, svid, ssid);
		return (1);
	}
	return (0);
}

/* Step 4: each BAR's base and size, each Resizable BAR size; mismatches. */
static int
dgpu_verify_bars(dev_info_t *dip, ddi_acc_handle_t cfg, const char *why,
    const dgpu_bar_t *b, int nb)
{
	uint16_t rb = 0;
	int i, j, nrb = dgpu_rebar(cfg, &rb), bad = 0;

	for (i = 0; i < nb; i++) {
		uint64_t base = pci_config_get32(cfg, b[i].off) &
		    (b[i].io ? PCI_BASE_IO_ADDR_M : PCI_BASE_M_ADDR_M);
		uint64_t size;

		if (b[i].is64)
			base |= (uint64_t)pci_config_get32(cfg, b[i].off + 4)
			    << 32;
		size = dgpu_bar_size(cfg, &b[i]);
		if (base != b[i].base || size != b[i].size) {
			dev_err(dip, CE_WARN, "%s: BAR at 0x%x: base 0x%llx "
			    "size 0x%llx, the BIOS assigned base 0x%llx size "
			    "0x%llx", why, b[i].off, (u_longlong_t)base,
			    (u_longlong_t)size, (u_longlong_t)b[i].base,
			    (u_longlong_t)b[i].size);
			bad++;
		}
	}
	for (j = 0; j < nrb; j++) {
		uint32_t ctl = pci_config_get32(cfg, rb + 8 + 8 * j);
		int idx = ctl & 0x7, l2 = dgpu_bar_l2(b, nb, idx);

		if (l2 >= 20 && (int)((ctl >> 8) & 0x3f) != l2 - 20) {
			dev_err(dip, CE_WARN, "%s: Resizable BAR%d control size "
			    "%u, want %d (%llu MB)", why, idx, (ctl >> 8) & 0x3f,
			    l2 - 20, (u_longlong_t)(((uint64_t)1 << l2) >> 20));
			bad++;
		}
	}
	return (bad);
}

int
dgpu_restore_bars(dev_info_t *dip, ddi_acc_handle_t cfg, const char *why,
    uint16_t *cmdp)
{
	dgpu_bar_t b[DGPU_NBARS];
	uint16_t cmd, rb = 0;
	int nb, i, bad;

	/* The BIOS layout the boot's PCI enumeration recorded. */
	if ((nb = dgpu_bars(dip, b)) <= 0) {
		dev_err(dip, CE_WARN, "%s: no memory BARs in "
		    "assigned-addresses", why);
		return (EIO);
	}
	cmd = pci_config_get16(cfg, PCI_CONF_COMM);
	if (cmdp != NULL)
		*cmdp = cmd;
	pci_config_put16(cfg, PCI_CONF_COMM,
	    cmd & ~(PCI_COMM_MAE | PCI_COMM_IO | PCI_COMM_ME));

	/* 1. Resizable BAR sizes before the bases (PCIe 6.0 7.8.6). */
	bad = dgpu_rebar_write(dip, cfg, why, b, nb);

	/* 2. The BAR bases. */
	for (i = 0; i < nb; i++) {
		uint32_t lo = pci_config_get32(cfg, b[i].off);
		uint32_t m = b[i].io ? PCI_BASE_IO_ADDR_M : PCI_BASE_M_ADDR_M;

		pci_config_put32(cfg, b[i].off,
		    (uint32_t)(b[i].base & m) | (lo & ~m));
		if (b[i].is64)
			pci_config_put32(cfg, b[i].off + 4,
			    (uint32_t)(b[i].base >> 32));
	}

	/* 3. Max_Payload_Size: a reset puts the GPU at 128, under its port. */
	bad += dgpu_mps(dip, cfg, why);

	/* 4. VERIFY, all from config space, decode still off. */
	bad += dgpu_verify_ids(dip, cfg, why);
	bad += dgpu_verify_bars(dip, cfg, why, b, nb);
	if (bad != 0)
		return (EIO);
	for (i = 0; i < nb; i++)
		dev_err(dip, CE_NOTE, "!%s: BAR 0x%x %s base 0x%llx size "
		    "0x%llx: restored, read back equal", why, b[i].off,
		    b[i].io ? "io" : (b[i].is64 ? "mem64" : "mem32"),
		    (u_longlong_t)b[i].base, (u_longlong_t)b[i].size);
	dev_err(dip, CE_NOTE, "!%s: %d BAR(s), %d Resizable BAR(s) restored "
	    "and verified", why, nb, dgpu_rebar(cfg, &rb));
	return (0);
}
