/* SPDX-License-Identifier: MIT */
/*
 * nv_illumos.c -- the illumos side of the Linux interfaces nouveau calls
 * that the OpenBSD drm layer does not cover: MMIO mapping (ioremap and its
 * write-combining variant), the PCI expansion ROM, PCI config helpers, the
 * ACPI node of a device, to_pci_dev, interrupts, coherent DMA memory, the AC
 * adapter state and the over-temperature poweroff.
 *
 * Compiled with nouveau's flags (gate.mk), so struct pci_dev and struct
 * device are the OpenBSD layer's (obsd-compat/obsd_kern.h).
 */
#include <linux/types.h>
#include <linux/slab.h>
#include <linux/pci.h>
#include <linux/io.h>
#include <linux/acpi.h>
#include <linux/interrupt.h>
#include <linux/dma-mapping.h>
#include <linux/power_supply.h>
#include <linux/reboot.h>
#include <drm/drm_device.h>

/* uts/i86pc/os/mp_implfuncs.c: kernel VA for a physical range, via hat_devload. */
extern caddr_t psm_map_phys_new(paddr_t, size_t, int);
extern void psm_unmap_phys(caddr_t, size_t);
/* uts/intel/sys/acpica.h */
extern acpi_status acpica_get_handle(dev_info_t *, acpi_handle *);

/*
 * psm_map_phys_new() passes its prot argument to hat_devload() as the
 * attribute word, so a cache attribute rides along with the protection:
 * HAT_STRICTORDER (0) is uncached, HAT_MERGING_OK is write-combining under
 * PAT (uts/common/vm/hat.h, uts/i86pc/vm/hat_i86.c).
 */
#define NV_HAT_MERGING_OK	0x0200

/*
 * The live mappings.  Linux's iounmap() takes only the address, while
 * psm_unmap_phys() needs the length, so each mapping is recorded.  nouveau
 * makes a handful (BAR0, the BAR1/BAR2 windows, instance memory, the VBIOS),
 * so a list is enough.
 */
struct nv_iomap {
	struct nv_iomap	*next;
	caddr_t		va;
	size_t		size;
};
static struct nv_iomap *nv_iomaps;
static kmutex_t nv_iomaps_lock;

static void *
nv_ioremap(resource_size_t pa, unsigned long size, int attr)
{
	struct nv_iomap *m;
	caddr_t va;

	if (size == 0)
		return (NULL);
	m = kzalloc(sizeof (*m), GFP_KERNEL);
	if (m == NULL)
		return (NULL);
	va = psm_map_phys_new((paddr_t)pa, (size_t)size,
	    PROT_READ | PROT_WRITE | attr);
	if (va == NULL) {
		kfree(m);
		return (NULL);
	}
	m->va = va;
	m->size = size;
	mutex_enter(&nv_iomaps_lock);
	m->next = nv_iomaps;
	nv_iomaps = m;
	mutex_exit(&nv_iomaps_lock);
	return (va);
}

/* Uncached, strictly ordered: registers. */
void *
ioremap(resource_size_t pa, unsigned long size)
{
	return (nv_ioremap(pa, size, 0));
}

/* Write-combining: VRAM apertures. */
void *
ioremap_wc(resource_size_t pa, unsigned long size)
{
	return (nv_ioremap(pa, size, NV_HAT_MERGING_OK));
}

void
iounmap(volatile void *va)
{
	struct nv_iomap **mp, *m = NULL;

	if (va == NULL)
		return;
	mutex_enter(&nv_iomaps_lock);
	for (mp = &nv_iomaps; *mp != NULL; mp = &(*mp)->next) {
		if ((*mp)->va == (caddr_t)va) {
			m = *mp;
			*mp = m->next;
			break;
		}
	}
	mutex_exit(&nv_iomaps_lock);
	if (m == NULL) {
		cmn_err(CE_WARN, "nouveau: iounmap of unknown address %p",
		    (void *)va);
		return;
	}
	psm_unmap_phys(m->va, m->size);
	kfree(m);
}

/*
 * The PCI expansion ROM (shadowpci.c reads the VBIOS from it when PRAMIN
 * and ACPI _ROM have no image).  The ROM BAR at 0x30 holds the address the
 * firmware assigned in bits 31:11 and the decode enable in bit 0.
 */
#define NV_ROM_ENABLE		0x00000001U
#define NV_ROM_ADDR_MASK	0xfffff800U

int
pci_enable_rom(struct pci_dev *pdev)
{
	pcireg_t r = pci_conf_read(pdev->pc, pdev->tag, PCI_ROM_REG);

	if ((r & NV_ROM_ADDR_MASK) == 0)
		return (-ENOENT);
	pci_conf_write(pdev->pc, pdev->tag, PCI_ROM_REG, r | NV_ROM_ENABLE);
	return (0);
}

void
pci_disable_rom(struct pci_dev *pdev)
{
	pcireg_t r = pci_conf_read(pdev->pc, pdev->tag, PCI_ROM_REG);

	pci_conf_write(pdev->pc, pdev->tag, PCI_ROM_REG, r & ~NV_ROM_ENABLE);
}

/*
 * Map the ROM and return its size in *sizep.  The size comes from the BAR
 * itself: write all ones to the address bits and read back which stick,
 * then restore.  NULL when the firmware assigned no address.
 */
void *
pci_map_rom(struct pci_dev *pdev, size_t *sizep)
{
	pcireg_t orig, probe;
	size_t size;
	void *va;

	orig = pci_conf_read(pdev->pc, pdev->tag, PCI_ROM_REG);
	if ((orig & NV_ROM_ADDR_MASK) == 0)
		return (NULL);
	pci_conf_write(pdev->pc, pdev->tag, PCI_ROM_REG, NV_ROM_ADDR_MASK);
	probe = pci_conf_read(pdev->pc, pdev->tag, PCI_ROM_REG);
	pci_conf_write(pdev->pc, pdev->tag, PCI_ROM_REG, orig);
	probe &= NV_ROM_ADDR_MASK;
	if (probe == 0)
		return (NULL);
	size = (size_t)(~probe + 1) & NV_ROM_ADDR_MASK;
	if (pci_enable_rom(pdev) != 0)
		return (NULL);
	va = ioremap(orig & NV_ROM_ADDR_MASK, size);
	if (va == NULL) {
		pci_disable_rom(pdev);
		return (NULL);
	}
	*sizep = size;
	return (va);
}

void
pci_unmap_rom(struct pci_dev *pdev, void *rom)
{
	iounmap(rom);
	pci_disable_rom(pdev);
}

/*
 * A pci_dev for any bus/slot: NV04..NV1x code reads host-bridge registers
 * through it.  With pc == NULL, obsd-compat's pci_conf_read() goes through
 * the kernel's pci_getl_func by tag.  OpenBSD's pci_dev_put() is a no-op,
 * so each call leaks one small allocation; it is only reached on pre-NV20
 * GPUs, once per init.
 */
struct pci_dev *
pci_get_domain_bus_and_slot(int domain, unsigned int bus, unsigned int devfn)
{
	struct pci_dev *p = kzalloc(sizeof (*p), GFP_KERNEL);

	(void)domain;
	if (p == NULL)
		return (NULL);
	p->devfn = devfn;
	p->tag = pci_make_tag(NULL, (int)bus, (int)(devfn >> 3),
	    (int)(devfn & 7));
	p->vendor = pci_conf_read(NULL, p->tag, PCI_ID_REG) & 0xffff;
	p->device = pci_conf_read(NULL, p->tag, PCI_ID_REG) >> 16;
	return (p);
}

int
nouveau_pci_find_capability(struct pci_dev *pdev, int cap)
{
	int off = 0;

	if (!pci_get_capability(pdev->pc, pdev->tag, cap, &off, NULL))
		return (0);
	return (off);
}

/* Only IORESOURCE_MEM_64 is tested by nouveau (device/pci.c's BAR index walk). */
unsigned long
nouveau_pci_resource_flags(struct pci_dev *pdev, int bar)
{
	pcireg_t t = pci_mapreg_type(pdev->pc, pdev->tag,
	    PCI_MAPREG_START + bar * 4);
	unsigned long f = 0;

	if (PCI_MAPREG_TYPE(t) != PCI_MAPREG_TYPE_IO) {
		f |= IORESOURCE_MEM;
		if (PCI_MAPREG_MEM_TYPE(t) == PCI_MAPREG_MEM_TYPE_64BIT)
			f |= IORESOURCE_MEM_64;
	}
	return (f);
}

/*
 * The ACPI node of a device.  The illumos attach code (N2) points nouveau's
 * struct device at the OpenBSD-layer device whose dv_private is the GPU's
 * dip; acpica_get_handle() finds the node the firmware's _ADR names for it.
 */
acpi_handle
nouveau_acpi_handle(struct device *dev)
{
	acpi_handle h = NULL;

	if (dev == NULL || dev->dv_private == NULL)
		return (NULL);
	if (ACPI_FAILURE(acpica_get_handle((dev_info_t *)dev->dv_private, &h)))
		return (NULL);
	return (h);
}

/*
 * r570's boot info tells GSP-RM whether this GPU drives the firmware's boot
 * display, so it can keep that framebuffer alive.  shortcut: always false;
 * true on neither N2 target (the A10G has no display outputs, and lixi boots
 * on the Iris Xe).  Upgrade by comparing the boot framebuffer's address with
 * the GPU's BARs before nouveau runs on a dGPU-primary machine.
 */
bool
nouveau_video_is_primary_device(struct device *dev)
{
	(void)dev;
	return (false);
}

/*
 * to_pci_dev() (nouveau_prelude.h).  Every struct device nouveau holds is the
 * drm softc drm_attach_pci() made (nouveau_obsd_attach in the port patch sets
 * pdev->_dev to it), and the drm core keeps the PCI identity in its drm_device.
 */
struct pci_dev *
nouveau_to_pci_dev(struct device *dev)
{
	struct drm_softc *sc = (struct drm_softc *)dev;

	if (sc == NULL || sc->sc_drm == NULL)
		return (NULL);
	return (sc->sc_drm->pdev);
}

/*
 * pci_enable_msi (port/include/linux/pci.h): 0 when the GPU's node offers MSI,
 * which is when nouveau_request_irq() below takes an MSI vector; -ENOTSUP
 * otherwise, and nvkm then uses the fixed line with no MSI re-arm.  nouveau
 * never asks for MSI-X.  Both decisions read the same DDI interrupt types.
 */
static int
nv_has_msi(dev_info_t *dip)
{
	int types;

	return (dip != NULL &&
	    ddi_intr_get_supported_types(dip, &types) == DDI_SUCCESS &&
	    (types & DDI_INTR_TYPE_MSI) != 0);
}

int
nouveau_pci_enable_msi(struct pci_dev *pdev)
{
	struct device *dev = pdev->_dev;

	return (nv_has_msi(dev != NULL ? dev->dv_private : NULL) ? 0 : -ENOTSUP);
}

/*
 * request_irq/free_irq (port/include/linux/interrupt.h) on obsd-compat's
 * pci_intr_*, the way OpenBSD drivers attach their handler: MSI when the node
 * offers it (nouveau_pci_enable_msi said yes), else the fixed line.  irq is
 * the cookie nouveau_obsd_attach put in pdev->irq: the instance number plus
 * one.
 *
 * On a cold _PR3 attach the GPU comes out of a fundamental reset with its MSI
 * capability at reset defaults (dgpu_pr3_cold_on skips pci_restore_config_regs
 * and restores only the BARs and the command register).  nvkm_device_init asks
 * for the interrupt (request_irq) during nouveau_obsd_attach, inside
 * nvkm_device_pci_new; if the MSI establish fails there, the whole ctor returns
 * EIO and nouveau never attaches (lixi's GA103, Dec 2026: pci_intr_establish
 * returned NULL on the MSI vector after the cold reset).  So where the node
 * offers MSI we try it first and fall back to the fixed line, the path the A10G
 * ran on, rather than failing the attach; nvidia's driver falls back to INTx
 * the same way.
 */
extern dev_info_t *nouveau_il_irq_dip(unsigned int);

struct nv_irq {
	irq_handler_t	handler;
	void		*arg;
	unsigned int	irq;
	void		*cookie;	/* pci_intr_establish's */
};
static struct nv_irq nv_irqs[4];

/* port/nouveau_illumos.c: the instance's nouveau:<inst>:intr kstat. */
extern void nouveau_il_intr_note(unsigned int, int);

static int
nv_irq_trampoline(void *a)
{
	struct nv_irq *ni = a;
	int claimed = ni->handler((int)ni->irq, ni->arg) == IRQ_HANDLED;

	nouveau_il_intr_note(ni->irq, claimed);
	return (claimed);
}

/*
 * Map one interrupt type (DDI_INTR_TYPE_MSI or _FIXED) and establish the
 * handler on it.  Returns the established cookie, or NULL with the vector freed
 * again.  type names the type in the log.
 */
static void *
nv_try_irq(struct pci_attach_args *pa, struct obsd_pci_chipset *pc,
    unsigned int irq, int type, struct nv_irq *ni, const char *name)
{
	pci_intr_handle_t ih;
	void *cookie;
	const char *what = (type == DDI_INTR_TYPE_MSI) ? "MSI" : "fixed";

	if ((type == DDI_INTR_TYPE_MSI ? pci_intr_map_msi(pa, &ih) :
	    pci_intr_map(pa, &ih)) != 0) {
		cmn_err(CE_WARN, "nouveau%u: no %s interrupt (map)", irq - 1,
		    what);
		return (NULL);
	}
	cookie = pci_intr_establish(pc, ih, IPL_TTY, nv_irq_trampoline, ni, name);
	if (cookie == NULL) {
		cmn_err(CE_WARN, "nouveau%u: %s interrupt establish failed",
		    irq - 1, what);
		(void) ddi_intr_free(ih.ih);
		return (NULL);
	}
	return (cookie);
}

int
nouveau_request_irq(unsigned int irq, irq_handler_t handler, unsigned long flags,
    const char *name, void *arg)
{
	struct obsd_pci_chipset pc = { 0 };
	struct pci_attach_args pa = { 0 };
	struct nv_irq *ni;
	dev_info_t *dip = nouveau_il_irq_dip(irq);

	(void)flags;
	if (dip == NULL || irq > ARRAY_SIZE(nv_irqs))
		return (-EINVAL);
	ni = &nv_irqs[irq - 1];
	if (ni->cookie != NULL)
		return (-EBUSY);
	pc.pc_dip = dip;
	pa.pa_pc = &pc;
	pa.pa_flags = PCI_FLAGS_MSI_ENABLED;
	ni->handler = handler;
	ni->arg = arg;
	ni->irq = irq;

	/*
	 * MSI first where the node offers it, else the fixed line; on an MSI
	 * establish failure (the cold-reset case) fall back to the fixed line
	 * rather than failing the whole device ctor.  Each nv_try_irq() that
	 * fails has already logged which type and whether map or establish
	 * failed, so a bare EIO here names its cause in the log above it.
	 */
	if (nv_has_msi(dip)) {
		ni->cookie = nv_try_irq(&pa, &pc, irq, DDI_INTR_TYPE_MSI, ni,
		    name);
		if (ni->cookie == NULL) {
			cmn_err(CE_NOTE, "!nouveau%u: MSI unavailable, "
			    "falling back to the fixed line", irq - 1);
			ni->cookie = nv_try_irq(&pa, &pc, irq,
			    DDI_INTR_TYPE_FIXED, ni, name);
		}
	} else {
		ni->cookie = nv_try_irq(&pa, &pc, irq, DDI_INTR_TYPE_FIXED, ni,
		    name);
	}
	if (ni->cookie == NULL)
		return (-EIO);
	return (0);
}

void
nouveau_free_irq(unsigned int irq, void *arg)
{
	struct nv_irq *ni;

	if (irq == 0 || irq > ARRAY_SIZE(nv_irqs))
		return;
	ni = &nv_irqs[irq - 1];
	if (ni->cookie == NULL || ni->arg != arg)
		return;
	pci_intr_disestablish(NULL, ni->cookie);
	ni->cookie = NULL;
}

/*
 * dma_alloc_coherent (port/include/linux/dma-mapping.h): one physically
 * contiguous, zeroed, DMA-consistent buffer bound for the GPU, through the DDI
 * DMA calls on the GPU's dip.  OpenBSD's version goes through bus_dma, which
 * obsd-compat does not implement (obsd_glue.c), and GSP-RM's message queues,
 * its radix3 page table and the falcon firmware images all come from here.
 * A list records each buffer's handles for dma_free_coherent.
 */
struct nv_dmabuf {
	struct nv_dmabuf	*next;
	void			*kva;
	size_t			size;
	ddi_dma_handle_t	dmah;
	ddi_acc_handle_t	acch;
};
static struct nv_dmabuf *nv_dmabufs;
static kmutex_t nv_dmabufs_lock;

static ddi_dma_attr_t nv_dma_attr = {
	.dma_attr_version = DMA_ATTR_V0,
	.dma_attr_addr_lo = 0,
	.dma_attr_addr_hi = 0xffffffffffULL,	/* 40 bits: every nouveau MMU */
	.dma_attr_count_max = 0xffffffffffULL,
	.dma_attr_align = PAGE_SIZE,
	.dma_attr_burstsizes = 0x7ff,
	.dma_attr_minxfer = 1,
	.dma_attr_maxxfer = 0xffffffffffULL,
	.dma_attr_seg = 0xffffffffffULL,
	.dma_attr_sgllen = 1,
	.dma_attr_granular = 1,
	.dma_attr_flags = 0,
};

static ddi_device_acc_attr_t nv_dma_acc = {
	.devacc_attr_version = DDI_DEVICE_ATTR_V0,
	.devacc_attr_endian_flags = DDI_NEVERSWAP_ACC,
	.devacc_attr_dataorder = DDI_STRICTORDER_ACC,
};

void *
nouveau_dma_alloc_coherent(struct device *dev, size_t size, dma_addr_t *dma,
    int gfp)
{
	int (*wait)(caddr_t) = (gfp & M_NOWAIT) ? DDI_DMA_DONTWAIT : DDI_DMA_SLEEP;
	struct nv_dmabuf *b;
	ddi_dma_cookie_t cookie;
	caddr_t kva;
	size_t real;
	uint_t ncookies;

	if (dev == NULL || dev->dv_private == NULL || size == 0)
		return (NULL);
	b = kmem_zalloc(sizeof (*b), (gfp & M_NOWAIT) ? KM_NOSLEEP : KM_SLEEP);
	if (b == NULL)
		return (NULL);
	if (ddi_dma_alloc_handle((dev_info_t *)dev->dv_private, &nv_dma_attr,
	    wait, NULL, &b->dmah) != DDI_SUCCESS)
		goto fail;
	if (ddi_dma_mem_alloc(b->dmah, size, &nv_dma_acc, DDI_DMA_CONSISTENT,
	    wait, NULL, &kva, &real, &b->acch) != DDI_SUCCESS)
		goto fail_handle;
	if (ddi_dma_addr_bind_handle(b->dmah, NULL, kva, size,
	    DDI_DMA_RDWR | DDI_DMA_CONSISTENT, wait, NULL, &cookie,
	    &ncookies) != DDI_DMA_MAPPED)
		goto fail_mem;
	bzero(kva, size);
	b->kva = kva;
	b->size = size;
	*dma = cookie.dmac_laddress;
	mutex_enter(&nv_dmabufs_lock);
	b->next = nv_dmabufs;
	nv_dmabufs = b;
	mutex_exit(&nv_dmabufs_lock);
	return (kva);

fail_mem:
	ddi_dma_mem_free(&b->acch);
fail_handle:
	ddi_dma_free_handle(&b->dmah);
fail:
	kmem_free(b, sizeof (*b));
	return (NULL);
}

void
nouveau_dma_free_coherent(struct device *dev, size_t size, void *kva,
    dma_addr_t dma)
{
	struct nv_dmabuf **bp, *b = NULL;

	(void)dev; (void)dma;
	mutex_enter(&nv_dmabufs_lock);
	for (bp = &nv_dmabufs; *bp != NULL; bp = &(*bp)->next) {
		if ((*bp)->kva == kva) {
			b = *bp;
			*bp = b->next;
			break;
		}
	}
	mutex_exit(&nv_dmabufs_lock);
	if (b == NULL || b->size != size) {
		cmn_err(CE_WARN, "nouveau: dma_free_coherent of an unknown buffer "
		    "%p (%lu bytes)", kva, (ulong_t)size);
		return;
	}
	(void) ddi_dma_unbind_handle(b->dmah);
	ddi_dma_mem_free(&b->acch);
	ddi_dma_free_handle(&b->dmah);
	kmem_free(b, sizeof (*b));
}

/*
 * power_supply_is_system_supplied (port/include/linux/power_supply.h): 1 when
 * an ACPI AC adapter (_HID ACPI0003) reports online through _PSR, the state
 * illumos's acpi_drv reads; also 1 when the machine has no AC adapter (a
 * desktop or server runs on mains).  nvkm/subdev/clk picks the AC or battery
 * clock profile from it (pre-GSP chips).
 */
typedef acpi_status (*nv_acpi_walk_t)(acpi_handle, uint32_t, void *, void **);
extern acpi_status AcpiGetDevices(char *, nv_acpi_walk_t, void *, void **);

struct nv_ac {
	int	found, online;
};

static acpi_status
nv_ac_walk(acpi_handle h, uint32_t level, void *ctx, void **ret)
{
	struct nv_ac *ac = ctx;
	unsigned long long psr;

	(void)level; (void)ret;
	ac->found = 1;
	if (ACPI_SUCCESS(acpi_evaluate_integer(h, "_PSR", NULL, &psr)) && psr != 0)
		ac->online = 1;
	return (AE_OK);
}

int
power_supply_is_system_supplied(void)
{
	struct nv_ac ac = { 0, 0 };

	if (ACPI_FAILURE(AcpiGetDevices("ACPI0003", nv_ac_walk, &ac, NULL)))
		return (1);
	return (!ac.found || ac.online);
}

/*
 * orderly_poweroff (port/include/linux/reboot.h): Linux runs the userland
 * poweroff command; illumos's equivalent is SIGPWR to init, whose inittab
 * powerfail entry runs shutdown -i5.  Only the pre-GSP therm subdev calls it,
 * on a GPU over its shutdown temperature.
 */
void
orderly_poweroff(bool force)
{
	(void)force;
	cmn_err(CE_WARN, "nouveau: GPU over its shutdown temperature: powering "
	    "off");
	if (proc_init != NULL)
		psignal(proc_init, SIGPWR);
}
