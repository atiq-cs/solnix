/*
 * UCSI DisplayPort-alt-mode decision logic, kept free of kernel dependencies
 * so a userland test (ucsi_dp_test.c) can exercise it directly.  These are the
 * pure functions the driver uses to decide, from firmware replies, whether a
 * connector has a DisplayPort partner and which SET_NEW_CAM to issue.
 */

#ifndef	_SOLNIX_UCSI_DP_H
#define	_SOLNIX_UCSI_DP_H

#include <sys/types.h>
#include "ucsi.h"

#ifdef	__cplusplus
extern "C" {
#endif

/*
 * A parsed GET_CONNECTOR_STATUS reply: whether the change word reported a
 * connect change, whether a partner is now connected, and whether that partner
 * advertises alternate modes.  "raw" is the 4 bytes MESSAGE_IN returns.
 */
typedef struct ucsi_con_status {
	boolean_t	cs_connect_change;
	boolean_t	cs_connected;
	boolean_t	cs_alt_mode;
} ucsi_con_status_t;

/*
 * Parse the first 4 bytes of a GET_CONNECTOR_STATUS reply into the three
 * facts the DP-alt path needs.  "raw" must point at >= 4 bytes.
 */
extern void ucsi_parse_con_status(const uint8_t *raw, ucsi_con_status_t *out);

/*
 * Scan a GET_ALTERNATE_MODES reply (an array of {u16 svid; u32 mid} entries,
 * little-endian) for a DisplayPort mode.  On a match, store the DP capability
 * VDO (the mid) in *vdop and return the entry index (the CAM offset to hand to
 * GET_CAM / SET_NEW_CAM); return -1 if no DP mode is present.  "n" is the
 * number of entries "raw" holds.
 */
extern int ucsi_find_dp_altmode(const uint8_t *raw, uint_t n, uint32_t *vdop);

/*
 * Choose the SET_NEW_CAM "am" pin-assignment selector from a DP capability
 * VDO.  Prefers assignment D (multi-function), then C, then E; returns 0 if
 * the VDO offers none of them (the firmware then picks a default).
 */
extern uint8_t ucsi_dp_pin_assignment(uint32_t dp_vdo);

#ifdef	__cplusplus
}
#endif

#endif	/* _SOLNIX_UCSI_DP_H */
