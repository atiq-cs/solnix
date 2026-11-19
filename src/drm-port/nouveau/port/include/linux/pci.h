/* SPDX-License-Identifier: MIT */
/*
 * <linux/pci.h> for nouveau on illumos: OpenBSD's header, with pci_enable_msi()
 * reporting whether the device offers MSI.  OpenBSD's always succeeds, so nvkm
 * would pick MSI and re-arm it after every interrupt (nvkm/subdev/pci) on a
 * device without it: the EC2 A10G offers only MSI-X and the fixed line.  As on
 * Linux, a failed pci_enable_msi() makes nouveau use the fixed line.
 * MIT (src/drm-port).
 */
#ifndef _NVK3_LINUX_PCI_H
#define _NVK3_LINUX_PCI_H
#include_next <linux/pci.h>
extern int nouveau_pci_enable_msi(struct pci_dev *);
#define pci_enable_msi(pdev)	nouveau_pci_enable_msi(pdev)
#endif
