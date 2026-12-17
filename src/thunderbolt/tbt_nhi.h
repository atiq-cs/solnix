/* SPDX-License-Identifier: MIT */
/*
 * tbt_nhi.h -- Thunderbolt 4 / USB4 Native Host Interface (NHI) driver,
 * phase 1: bind the NHI (Intel Maple Ridge, PCI 8086,1138), map its
 * registers, and determine whether the platform runs a software connection
 * manager (SW-CM, the OS owns the fabric) or a firmware connection manager
 * (FW-CM, the controller firmware owns it).
 *
 * WHY THIS EXISTS: lixi's USB-C dongle's USB3 path (gigabit ethernet,
 * DP-alt/HDMI) is tunneled over USB4 through this NHI.  illumos has no USB4
 * connection manager, so the tunnel is never built and the tunneled xHCI
 * root port parks at SS.Inactive (see docs/design-usb4-thunderbolt-port.md).
 * A full connection manager is a multi-week clean-room driver.  Its size
 * depends entirely on whether the platform is SW-CM or FW-CM, and nothing in
 * the tree answers that for lixi.  This phase-1 driver is the cheap, safe
 * answer: it binds the NHI, maps the registers read-only, reports the CM
 * mode, and does NOTHING else -- no ring programming, no tunnel building, no
 * device authorization.  It is the go/no-go probe the design doc calls for.
 *
 * CLEAN-ROOM: solnix ships no GPL code.  Linux's drivers/thunderbolt is
 * GPL-2.0 and is NOT a source for this driver.  Everything here is written
 * from the USB4 specification and the public NHI register layout; the
 * register offsets and field meanings are facts, the implementation is ours.
 * Do not transliterate Linux source into this file.
 *
 * NB: this driver intentionally does not claim the fabric.  It does not run
 * the ACPI _OSC "OS is the connection manager" handshake; it only reads what
 * is already true.  Reading state cannot leave the fabric in an undefined
 * ownership state, so a probe-only attach is safe on a daily-driver laptop.
 */

#ifndef	_TBT_NHI_H
#define	_TBT_NHI_H

#include <sys/types.h>
#include <sys/sunddi.h>

#ifdef	__cplusplus
extern "C" {
#endif

/*
 * PCI identity of the NHI this phase-1 driver binds.  Maple Ridge (the TB4
 * controller on lixi's ThinkPad X1 Extreme Gen 5) presents the NHI as
 * 8086,1138.  tbt_nhi.conf aliases this to the driver; add further device
 * ids there as other hosts are tested, not here.
 */
#define	TBT_NHI_VENDOR_INTEL	0x8086
#define	TBT_NHI_DEV_MAPLE_RIDGE	0x1138

/*
 * The connection-manager mode the NHI reports.  UNKNOWN means the firmware-CM
 * capability could not be read (the driver then declines to guess).
 */
typedef enum tbt_cm_mode {
	TBT_CM_UNKNOWN = 0,
	TBT_CM_SOFTWARE,	/* no firmware CM: the OS would own the fabric */
	TBT_CM_FIRMWARE		/* a firmware CM is present and owns the fabric */
} tbt_cm_mode_t;

/*
 * Per-instance soft state.  Phase 1 holds only what a read-only probe needs:
 * the dev_info, the mapped NHI register handle and base, and the CM mode the
 * probe found.  The full CM would add the rings, the router/adapter model and
 * its locking here; phase 1 deliberately does not.
 */
typedef struct tbt_nhi {
	dev_info_t		*tn_dip;
	ddi_acc_handle_t	tn_regs_handle;	/* NHI BAR0 */
	caddr_t			tn_regs_base;
	tbt_cm_mode_t		tn_cm_mode;
} tbt_nhi_t;

#ifdef	__cplusplus
}
#endif

#endif	/* _TBT_NHI_H */
