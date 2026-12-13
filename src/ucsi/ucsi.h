/*
 * solnix UCSI (USB Type-C System Interface) over ACPI.
 *
 * Constants and the mailbox data layout, lifted from the UCSI specification
 * and cross-checked against lixi's firmware (ACPI SSDT "UsbCTabl", the device
 * \_SB.UBTC, _HID "USBC000").  The byte offsets below match the SystemMemory
 * OperationRegion that lixi exposes:
 *
 *     VERSION(2) reserved(2) CCI(4) CONTROL(8) MESSAGE_IN(16) MESSAGE_OUT(16)
 *
 * This header is the illumos analogue of the subset of Linux's
 * drivers/usb/typec/ucsi/ucsi.h that the DisplayPort-alt-mode goal needs.  It
 * is deliberately partial: no typec-class, power-role, cable or PDO
 * definitions, because the solnix driver only has to drive a connector into
 * DisplayPort alt mode, not model the whole Type-C topology.
 */

#ifndef	_SOLNIX_UCSI_H
#define	_SOLNIX_UCSI_H

#include <sys/types.h>

#ifdef	__cplusplus
extern "C" {
#endif

/*
 * The UCSI ACPI _DSM.  GUID and function numbers are fixed by the UCSI ACPI
 * binding; lixi's _DSM (ssdt "UsbCTabl") uses exactly this UUID and returns
 * 0x1F from function 0, so functions WRITE and READ are present.
 */
#define	UCSI_DSM_UUID		"6f8398c2-7ca4-11e4-ad36-631042b5008f"
#define	UCSI_DSM_REVISION	1
#define	UCSI_DSM_FUNC_WRITE	1	/* push CONTROL+MESSAGE_OUT to firmware */
#define	UCSI_DSM_FUNC_READ	2	/* pull CCI+MESSAGE_IN from firmware */

/* Byte offsets into the mailbox OperationRegion. */
#define	UCSI_VERSION		0
#define	UCSI_CCI		4
#define	UCSI_CONTROL		8
#define	UCSI_MESSAGE_IN		16
#define	UCSI_MESSAGE_OUT	32
#define	UCSI_MAILBOX_SIZE	48	/* 0x30; lixi's region is 0x38 (padded) */

/*
 * UCSI commands.  Only the ones the DisplayPort-alt-mode path uses are
 * defined; the full command set lives in the spec.
 */
#define	UCSI_PPM_RESET			0x01
#define	UCSI_CONNECTOR_RESET		0x03
#define	UCSI_ACK_CC_CI			0x04
#define	UCSI_SET_NOTIFICATION_ENABLE	0x05
#define	UCSI_GET_CAPABILITY		0x06
#define	UCSI_GET_CONNECTOR_CAPABILITY	0x07
#define	UCSI_GET_ALTERNATE_MODES	0x0c
#define	UCSI_GET_CAM_SUPPORTED		0x0d
#define	UCSI_GET_CURRENT_CAM		0x0e
#define	UCSI_SET_NEW_CAM		0x0f
#define	UCSI_GET_CONNECTOR_STATUS	0x12

/* CONTROL field packing: command in bits 0..7, then command-specific data. */
#define	UCSI_CMD(cmd)			((uint64_t)(cmd) & 0xff)
#define	UCSI_CMD_CONNECTOR(cmd, con)	((uint64_t)(con) << 16)

/*
 * SET_NEW_CAM: the one command that enters DisplayPort alt mode.  Encoding
 * taken from Linux displayport.c UCSI_CMD_SET_NEW_CAM():
 *   cmd=0x0f, connector in bits 16..22, enter flag bit 23, CAM offset bits
 *   24..31, and the alt-mode specific VDO (DP pin assignment) in bits 32+.
 */
#define	UCSI_CMD_SET_NEW_CAM(con, enter, cam, am)			\
	(UCSI_SET_NEW_CAM | ((uint64_t)(con) << 16) |			\
	((uint64_t)(enter) << 23) | ((uint64_t)(cam) << 24) |		\
	((uint64_t)(am) << 32))

/* CCI (Command Completion Indication) bits, read after a command. */
#define	UCSI_CCI_CONNECTOR(cci)		(((cci) >> 1) & 0x7f)
#define	UCSI_CCI_LENGTH(cci)		(((cci) >> 8) & 0xff)
#define	UCSI_CCI_NOT_SUPPORTED		(1U << 25)
#define	UCSI_CCI_CANCEL_COMPLETE	(1U << 26)
#define	UCSI_CCI_RESET_COMPLETE		(1U << 27)
#define	UCSI_CCI_BUSY			(1U << 28)
#define	UCSI_CCI_ACK_COMPLETE		(1U << 29)
#define	UCSI_CCI_ERROR			(1U << 30)
#define	UCSI_CCI_COMMAND_COMPLETE	(1U << 31)

/* The DisplayPort Standard ID, used to spot a DP alt mode in a partner's list. */
#define	UCSI_ALTMODE_SVID_DP		0xff01

#ifdef	__cplusplus
}
#endif

#endif	/* _SOLNIX_UCSI_H */
