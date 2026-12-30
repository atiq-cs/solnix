/* SPDX-License-Identifier: MIT */
/*
 * dgpu_pr3.h -- runtime D3cold for a discrete GPU behind a root port whose
 * ACPI _PR3 names a power resource (the ThinkPad X1 Extreme Gen 5's PEG1.PXP).
 *
 * One source unit (dgpu_pr3.c), linked into each GPU driver that uses it,
 * as obsd-compat is.  It is nvidia-oss patches 0002 (nvidia_rtd3.c: the _PR3
 * lookup, the sibling offline, D3hot then _OFF, _ON then the link wait and
 * the vendor-id poll) and 0003 (nvidia_cold.c: the Resizable BAR, BAR and
 * Max_Payload_Size restore after the fundamental reset, then the verify),
 * moved out of nvidia so a second driver runs the tested sequence instead of
 * a rewrite.  nouveau calls it (nouveau.conf pr3); nvidia still carries its
 * own copy in those patches.
 *
 * NB: every call that touches the GPU expects the caller to serialise power
 * changes for that GPU (nouveau: il_lock) and to keep its own driver off the
 * GPU between dgpu_pr3_off() and a successful dgpu_pr3_on().
 */
#ifndef _DGPU_PR3_H
#define	_DGPU_PR3_H

#include <sys/types.h>
#include <sys/sunddi.h>

typedef struct dgpu_pr3 dgpu_pr3_t;

/*
 * The parent's _PR3 power resource and its PCIe capability for dip, or NULL
 * with *whyp naming what is missing ("no _PR3 power resource on the root
 * port" on a host without one, e.g. an EC2 g5).  Touches nothing.
 */
dgpu_pr3_t *dgpu_pr3_init(dev_info_t *dip, const char **whyp);
void dgpu_pr3_fini(dgpu_pr3_t *p);

/*
 * Offline the GPU's other functions (HDMI audio), which lose power with the
 * slot.  0, or EBUSY after putting back the ones it took (one would not go
 * offline): then the caller must not cut the slot.  They stay offline.
 */
int dgpu_pr3_offline_siblings(dgpu_pr3_t *p);

/* The power resource's _STA: 1 on, 0 off, -1 unreadable. */
int dgpu_pr3_sta(dgpu_pr3_t *p);

/*
 * D3cold: save the GPU's config space, D3hot, then _OFF.  0, or EIO when the
 * config space could not be saved (nothing was cut; the GPU stays in D0).
 */
int dgpu_pr3_off(dgpu_pr3_t *p, ddi_acc_handle_t cfg);

/*
 * Back from dgpu_pr3_off(): _ON, the root port's Data Link Layer Link
 * Active, 100 ms, the vendor id, then the saved config space and
 * dgpu_restore_bars(), the command register, D0.  0, or EIO with the GPU cut
 * again (D3hot, _OFF): the caller's driver must not touch it.
 */
int dgpu_pr3_on(dgpu_pr3_t *p, ddi_acc_handle_t cfg);

/*
 * Cold attach to a slot a boot-time agent (tzmon) cut and offlined at boot,
 * with no prior dgpu_pr3_off() on this driver and so no saved config image:
 * _ON, the link wait and vendor-id poll, then the BIOS layout rebuilt from
 * "assigned-addresses" (dgpu_restore_bars) and verified; memory/IO decode is
 * left off for the node attach to enable.  Refuses (ENXIO) unless the
 * resource's _STA reads 0 (the slot is cut).  0, or an errno with the GPU cut
 * again; on a non-zero return the caller must keep its driver off the GPU and
 * not online the node.  cfg is the GPU's config access handle, valid across
 * the power-on (pci_config_setup only sets up addressing).
 */
int dgpu_pr3_cold_on(dgpu_pr3_t *p, ddi_acc_handle_t cfg);

/*
 * Attach a GPU that a boot-time agent (tzmon) cut and offlined, bound to the
 * driver named drvname: walk the device tree for the offline, unattached
 * NVIDIA display node that driver owns, confirm its root port's _PR3 reads
 * off, power it on and restore and verify its BARs (dgpu_pr3_cold_on), then
 * online the node so the framework attaches the driver to it.  This is
 * nvidia-oss 0003's nv_cold_poweron, for any driver that keeps the boot cut
 * and powers the GPU on on demand.  The caller serialises it against its own
 * driver's power changes, and calls it from a root-only context (it onlines a
 * device and powers hardware).
 *
 * 0 when a GPU was powered on and attached, or when none is offline (nothing
 * to do).  Otherwise an errno, with the GPU powered off again and the node
 * left offline and detached.
 */
int dgpu_pr3_cold_attach(const char *drvname);

/*
 * After a fundamental reset (or as a test, after any D0 entry): with memory
 * and I/O decode off, write the Resizable BAR sizes, then the BAR bases from
 * "assigned-addresses", then Max_Payload_Size from the root port; then verify
 * the ids, each BAR's base and size (the sizing probe) and each Resizable BAR
 * size.  Decode and bus mastering stay off.  0, or EIO after logging each
 * mismatch.  *cmdp (if not NULL) gets the command register as it was.
 */
int dgpu_restore_bars(dev_info_t *dip, ddi_acc_handle_t cfg, const char *why,
    uint16_t *cmdp);

#endif /* _DGPU_PR3_H */
