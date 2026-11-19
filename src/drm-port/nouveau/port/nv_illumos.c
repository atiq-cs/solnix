/* SPDX-License-Identifier: MIT */
/*
 * nv_illumos.c -- the illumos side of the Linux interfaces nouveau calls
 * that the OpenBSD drm layer does not cover: MMIO mapping (ioremap and its
 * write-combining variant), the PCI expansion ROM, PCI config helpers, and
 * the ACPI node of a device.
 *
 * Compiled with nouveau's flags (gate.mk), so struct pci_dev and struct
 * device are the OpenBSD layer's (obsd-compat/obsd_kern.h).
 */
#include <linux/types.h>
#include <linux/slab.h>
#include <linux/pci.h>
#include <linux/io.h>
#include <linux/acpi.h>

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
