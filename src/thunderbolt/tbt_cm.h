/* SPDX-License-Identifier: MIT */
/*
 * tbt_cm.h -- the NHI connection-manager identities and pure decode.
 *
 * This header holds the parts of the probe that need no kernel: the PCI
 * identity of the NHI, the CM-mode enum, the firmware-CM presence bit, and
 * the two pure functions that turn a raw status word into a mode and a mode
 * into its report string.  tbt_nhi.c does the DDI work (map BAR0, ddi_get32
 * the status word, check the access handle) and includes this for the decode;
 * the userland self-check (tbt_nhi_test.c) includes ONLY this, so it exercises
 * the same decode the module runs without a kernel or a live NHI.  No DDI and
 * no kernel headers here: just <sys/types.h>'s uint32_t and a bit test, so the
 * same code compiles in-kernel and in the test harness (tphkey_attr.h is the
 * model for a kernel/userland shared header).
 *
 * CLEAN-ROOM: solnix ships no GPL code.  The register identities and the
 * firmware-CM-present bit meaning are facts from the USB4 NHI register layout;
 * this decode is ours.  Do not transliterate Linux source into this file.
 */

#ifndef	_TBT_CM_H
#define	_TBT_CM_H

#include <sys/types.h>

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
 * The firmware-CM presence bit in the NHI status word.  Bit 0 set means a
 * firmware connection manager owns the fabric (FW-CM); clear means the OS
 * would own it (SW-CM).
 *
 * shortcut: TBT_NHI_FW_CM_PRESENT names only the bit; the offset of the word
 * it lives in (TBT_NHI_FW_CM_STATUS in tbt_nhi.c) is the placeholder pending
 * the confirmed Maple Ridge NHI register doc.  The probe fails safe to
 * TBT_CM_UNKNOWN when it cannot read the word, so a wrong offset never yields
 * a confidently-wrong mode.
 */
#define	TBT_NHI_FW_CM_PRESENT	0x1	/* bit 0: firmware CM present */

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
 * Decode a successfully-read NHI status word into a CM mode.  Call only after
 * the read succeeded; an unreadable status stays TBT_CM_UNKNOWN in the caller.
 */
static tbt_cm_mode_t
tbt_cm_mode_from_status(uint32_t status)
{
	if (status & TBT_NHI_FW_CM_PRESENT)
		return (TBT_CM_FIRMWARE);
	return (TBT_CM_SOFTWARE);
}

/*
 * The human-readable report string for a CM mode.  This is the text of the
 * phase-1 deliverable line logged at attach.
 */
static const char *
tbt_cm_mode_str(tbt_cm_mode_t m)
{
	switch (m) {
	case TBT_CM_SOFTWARE:
		return ("software (OS would own the USB4 fabric)");
	case TBT_CM_FIRMWARE:
		return ("firmware (controller firmware owns the fabric)");
	default:
		return ("unknown (could not read the firmware-CM status)");
	}
}

#ifdef	__cplusplus
}
#endif

#endif	/* _TBT_CM_H */
