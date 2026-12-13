/*
 * UCSI DisplayPort-alt-mode decision logic (see ucsi_dp.h).
 *
 * These functions turn raw UCSI firmware replies into the three decisions the
 * driver makes on a connector change: is there a newly connected partner, does
 * it advertise DisplayPort, and which pin assignment should SET_NEW_CAM enter.
 * They touch no kernel state, so ucsi_dp_test.c links them unchanged for a
 * userland check (and its sabotage build proves the check bites).
 */

#include "ucsi_dp.h"

/*
 * Read a little-endian unsigned value of 2 or 4 bytes from a byte buffer.
 * The UCSI mailbox is byte-addressed and the replies are packed
 * little-endian, so the driver never casts the buffer to a wider type (that
 * would assume alignment the mailbox does not promise).
 */
static uint32_t
ucsi_le(const uint8_t *p, uint_t width)
{
	uint32_t v = 0;
	uint_t i;

	for (i = 0; i < width; i++)
		v |= (uint32_t)p[i] << (8 * i);
	return (v);
}

void
ucsi_parse_con_status(const uint8_t *raw, ucsi_con_status_t *out)
{
	uint16_t change = (uint16_t)ucsi_le(raw, 2);
	uint16_t flags = (uint16_t)ucsi_le(raw + 2, 2);
	uint8_t partner = UCSI_CONSTAT_PARTNER_FLAGS(flags);

	out->cs_connect_change = (change & UCSI_CONSTAT_CONNECT_CHANGE) != 0;
	out->cs_connected = (flags & UCSI_CONSTAT_CONNECTED) != 0;
	out->cs_alt_mode =
	    (partner & UCSI_CONSTAT_PARTNER_FLAG_ALT_MODE) != 0;
}

int
ucsi_find_dp_altmode(const uint8_t *raw, uint_t n, uint32_t *vdop)
{
	uint_t i;

	/* Each GET_ALTERNATE_MODES entry is 6 bytes: u16 svid, u32 mid. */
	for (i = 0; i < n; i++) {
		const uint8_t *e = raw + (i * 6);
		uint16_t svid = (uint16_t)ucsi_le(e, 2);

		if (svid == UCSI_ALTMODE_SVID_DP) {
			*vdop = ucsi_le(e + 2, 4);
			return ((int)i);
		}
	}
	return (-1);
}

uint8_t
ucsi_dp_pin_assignment(uint32_t dp_vdo)
{
	/*
	 * The receptacle bit selects which byte of the VDO advertises the pin
	 * assignments the connector (not the plug) can drive.  Prefer the
	 * multi-function assignment D, then C, then E.
	 */
	uint8_t pins = (dp_vdo & UCSI_DP_CAP_RECEPTACLE) ?
	    UCSI_DP_CAP_UFP_D_PIN(dp_vdo) : UCSI_DP_CAP_DFP_D_PIN(dp_vdo);

#ifdef	UCSI_DP_SABOTAGE
	/*
	 * Negative control: ignore the receptacle bit and always read the
	 * DFP_D byte.  The test's receptacle/UFP_D case then picks the wrong
	 * (empty) assignment, so ucsi_dp_test must fail under -DUCSI_DP_SABOTAGE.
	 */
	pins = UCSI_DP_CAP_DFP_D_PIN(dp_vdo);
#endif

	if (pins & UCSI_DP_PIN_ASSIGN_D)
		return (UCSI_DP_PIN_ASSIGN_D);
	if (pins & UCSI_DP_PIN_ASSIGN_C)
		return (UCSI_DP_PIN_ASSIGN_C);
	if (pins & UCSI_DP_PIN_ASSIGN_E)
		return (UCSI_DP_PIN_ASSIGN_E);
	return (0);
}
