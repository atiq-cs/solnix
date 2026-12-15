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

/* Longest reply this driver reads from MESSAGE_IN (GET_CAPABILITY is largest). */
#define	UCSI_MAX_DATA_LENGTH	16

/*
 * UCSI commands.  Only the ones the DisplayPort-alt-mode path uses are
 * defined; the full command set lives in the spec.
 */
#define	UCSI_PPM_RESET			0x01
#define	UCSI_CANCEL			0x02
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

/* The command byte, read back from a CONTROL word. */
#define	UCSI_COMMAND(_c_)		((_c_) & 0xff)

/* CONTROL field packing: command in bits 0..7, then command-specific data. */
#define	UCSI_CMD_CONNECTOR_NUMBER(_n_)	((uint64_t)(_n_) << 16)

/*
 * ACK_CC_CI data bits (UCSI spec 4.5): acknowledge a command completion, a
 * connector change, or both.
 */
#define	UCSI_ACK_CONNECTOR_CHANGE	((uint64_t)1 << 16)
#define	UCSI_ACK_COMMAND_COMPLETE	((uint64_t)1 << 17)

/*
 * SET_NOTIFICATION_ENABLE data bits (UCSI spec 4.5.1): the PPM raises a
 * notification only for the events enabled here.  The DP-alt path needs command
 * completion (so a command's completion can be seen) and the connector change
 * that signals a partner was attached.  Bit positions from Linux ucsi.h
 * (UCSI_ENABLE_NTFY_CMD_COMPLETE etc.).
 */
#define	UCSI_ENABLE_NTFY_CMD_COMPLETE	((uint64_t)1 << 16)
#define	UCSI_ENABLE_NTFY_CONNECTOR_CHANGE ((uint64_t)1 << 30)
#define	UCSI_ENABLE_NTFY_ERROR		((uint64_t)1 << 31)

/*
 * GET_ALTERNATE_MODES data bits (UCSI spec 4.5.6): recipient in bits 16..18,
 * connector in bits 24..30, the alt-mode list offset in bits 32..39.  The
 * recipient "SOP" asks for the attached partner's modes.
 */
#define	UCSI_GET_ALTMODE_RECIPIENT(_r_)		((uint64_t)(_r_) << 16)
#define	UCSI_RECIPIENT_SOP			1
#define	UCSI_GET_ALTMODE_CONNECTOR_NUMBER(_n_)	((uint64_t)(_n_) << 24)
#define	UCSI_GET_ALTMODE_OFFSET(_o_)		((uint64_t)(_o_) << 32)

/*
 * SET_NEW_CAM: the one command that enters DisplayPort alt mode.  Encoding
 * taken from Linux displayport.c UCSI_CMD_SET_NEW_CAM():
 *   cmd=0x0f, connector in bits 16..22, enter flag bit 23, CAM offset bits
 *   24..31, and the alt-mode specific VDO (DP pin assignment) in bits 32+.
 */
#define	UCSI_CMD_SET_NEW_CAM(con, enter, cam, am)			\
	((uint64_t)UCSI_SET_NEW_CAM | ((uint64_t)(con) << 16) |		\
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

/*
 * GET_CONNECTOR_STATUS reply (UCSI spec 4.5.15): the first word holds the
 * change bits, the second the connector-status flags.  The driver only needs
 * to know whether a partner is connected and whether it supports alt modes.
 */
#define	UCSI_CONSTAT_CONNECTED			(1U << 3)
#define	UCSI_CONSTAT_CONNECT_CHANGE		(1U << 14)
#define	UCSI_CONSTAT_PARTNER_FLAGS(_f_)		(((_f_) >> 5) & 0xff)
#define	UCSI_CONSTAT_PARTNER_FLAG_ALT_MODE	2

/*
 * The DisplayPort alt-mode Standard ID (SVID), used to spot a DP alt mode in a
 * partner's GET_ALTERNATE_MODES list.  A ucsi_altmode entry is {u16 svid; u32
 * mid}; the mid of a DP mode is the DP capability VDO.
 */
#define	UCSI_ALTMODE_SVID_DP		0xff01

/*
 * The DP capability VDO (the mid of a DP alt mode) carries which pin
 * assignments the partner offers, in two bytes (DFP_D at 8..15, UFP_D at
 * 16..23) gated by the receptacle bit.  Pin assignment D is the preferred
 * multi-function one; we fall back to C, then E.  Encodings from
 * Linux include/linux/usb/typec_dp.h.
 */
#define	UCSI_DP_CAP_RECEPTACLE		(1U << 6)
#define	UCSI_DP_CAP_DFP_D_PIN(_v_)	(((_v_) >> 8) & 0xff)
#define	UCSI_DP_CAP_UFP_D_PIN(_v_)	(((_v_) >> 16) & 0xff)
#define	UCSI_DP_PIN_ASSIGN_C		(1U << 2)
#define	UCSI_DP_PIN_ASSIGN_D		(1U << 3)
#define	UCSI_DP_PIN_ASSIGN_E		(1U << 4)

#ifdef	__cplusplus
}
#endif

#endif	/* _SOLNIX_UCSI_H */
