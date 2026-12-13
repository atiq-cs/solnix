/*
 * Userland check of the UCSI DisplayPort decision logic (ucsi_dp.c) and the
 * SET_NEW_CAM encoding (ucsi.h).  The driver's blocking ACPI transport cannot
 * run in userland, but the pure functions that turn firmware replies into a
 * SET_NEW_CAM command can, and getting any of them wrong would silently fail to
 * light the monitor.  So the gate runs this, and a sabotage build (UCSI_DP_SABOTAGE)
 * must make it fail, proving the check bites.
 */

#include <stdio.h>
#include <string.h>
#include <stdint.h>

#include "ucsi.h"
#include "ucsi_dp.h"

static int failures;

#define	CHECK(cond, msg)						\
	do {								\
		if (!(cond)) {						\
			(void) printf("FAIL: %s\n", (msg));		\
			failures++;					\
		}							\
	} while (0)

/* Pack a 16-bit little-endian value into a buffer. */
static void
put16(uint8_t *p, uint16_t v)
{
	p[0] = v & 0xff;
	p[1] = (v >> 8) & 0xff;
}

/* Pack a 32-bit little-endian value into a buffer. */
static void
put32(uint8_t *p, uint32_t v)
{
	p[0] = v & 0xff;
	p[1] = (v >> 8) & 0xff;
	p[2] = (v >> 16) & 0xff;
	p[3] = (v >> 24) & 0xff;
}

static void
test_con_status(void)
{
	uint8_t raw[4];
	ucsi_con_status_t cs;

	/* Connect change set, connected, partner advertises alt modes. */
	put16(raw, UCSI_CONSTAT_CONNECT_CHANGE);
	put16(raw + 2, UCSI_CONSTAT_CONNECTED |
	    (UCSI_CONSTAT_PARTNER_FLAG_ALT_MODE << 5));
	ucsi_parse_con_status(raw, &cs);
	CHECK(cs.cs_connect_change, "con_status: connect-change not seen");
	CHECK(cs.cs_connected, "con_status: connected not seen");
	CHECK(cs.cs_alt_mode, "con_status: alt-mode flag not seen");

	/* Nothing connected: all three false. */
	put16(raw, 0);
	put16(raw + 2, 0);
	ucsi_parse_con_status(raw, &cs);
	CHECK(!cs.cs_connected, "con_status: false connect reported");
	CHECK(!cs.cs_alt_mode, "con_status: false alt-mode reported");

	/* Connected, but partner has no alt modes (USB flag only, bit 0). */
	put16(raw, 0);
	put16(raw + 2, UCSI_CONSTAT_CONNECTED | (1 << 5));
	ucsi_parse_con_status(raw, &cs);
	CHECK(cs.cs_connected, "con_status: connected (usb) not seen");
	CHECK(!cs.cs_alt_mode, "con_status: alt-mode set for usb-only partner");
}

static void
test_find_dp(void)
{
	uint8_t modes[18];	/* three {u16 svid, u32 mid} entries */
	uint32_t vdo;
	int cam;

	/* Entry 0 = some non-DP SVID, entry 1 = DP with a VDO, entry 2 = 0. */
	memset(modes, 0, sizeof (modes));
	put16(modes + 0, 0x8087);		/* TBT3, not DP */
	put32(modes + 2, 0x11111111);
	put16(modes + 6, UCSI_ALTMODE_SVID_DP);	/* DP at index 1 */
	put32(modes + 8, 0x00000c46);		/* a DP capability VDO */
	put16(modes + 12, 0);
	put32(modes + 14, 0);

	cam = ucsi_find_dp_altmode(modes, 3, &vdo);
	CHECK(cam == 1, "find_dp: wrong CAM offset for DP mode");
	CHECK(vdo == 0x00000c46, "find_dp: wrong DP VDO captured");

	/* No DP mode present at all. */
	memset(modes, 0, sizeof (modes));
	put16(modes + 0, 0x8087);
	cam = ucsi_find_dp_altmode(modes, 3, &vdo);
	CHECK(cam == -1, "find_dp: DP reported where none exists");
}

static void
test_pin_assignment(void)
{
	uint32_t vdo;

	/* Receptacle + UFP_D offering D and C: prefer D. */
	vdo = UCSI_DP_CAP_RECEPTACLE |
	    ((UCSI_DP_PIN_ASSIGN_D | UCSI_DP_PIN_ASSIGN_C) << 16);
	CHECK(ucsi_dp_pin_assignment(vdo) == UCSI_DP_PIN_ASSIGN_D,
	    "pin_assignment: did not prefer D (receptacle/UFP_D)");

	/* Receptacle + UFP_D offering only C: pick C. */
	vdo = UCSI_DP_CAP_RECEPTACLE | (UCSI_DP_PIN_ASSIGN_C << 16);
	CHECK(ucsi_dp_pin_assignment(vdo) == UCSI_DP_PIN_ASSIGN_C,
	    "pin_assignment: did not pick C");

	/* No receptacle: pin bits live in DFP_D (bits 8..15). */
	vdo = (UCSI_DP_PIN_ASSIGN_E << 8);
	CHECK(ucsi_dp_pin_assignment(vdo) == UCSI_DP_PIN_ASSIGN_E,
	    "pin_assignment: did not read DFP_D byte without receptacle");

	/* Nothing offered: 0. */
	CHECK(ucsi_dp_pin_assignment(0) == 0,
	    "pin_assignment: nonzero for an empty VDO");
}

static void
test_set_new_cam_encoding(void)
{
	/*
	 * SET_NEW_CAM for connector 1, enter=1, CAM offset 2, pins = D (0x8).
	 * Verify each field lands in the spec bit position, and that the
	 * decode macros read it back.
	 */
	uint64_t cmd = UCSI_CMD_SET_NEW_CAM(1, 1, 2, UCSI_DP_PIN_ASSIGN_D);

	CHECK(UCSI_COMMAND(cmd) == UCSI_SET_NEW_CAM,
	    "set_new_cam: command byte wrong");
	CHECK(((cmd >> 16) & 0x7f) == 1,
	    "set_new_cam: connector field wrong");
	CHECK(((cmd >> 23) & 0x1) == 1,
	    "set_new_cam: enter flag wrong");
	CHECK(((cmd >> 24) & 0xff) == 2,
	    "set_new_cam: CAM offset wrong");
	CHECK(((cmd >> 32) & 0xff) == UCSI_DP_PIN_ASSIGN_D,
	    "set_new_cam: pin-assignment (am) field wrong");
}

int
main(void)
{
	test_con_status();
	test_find_dp();
	test_pin_assignment();
	test_set_new_cam_encoding();

	if (failures != 0) {
		(void) printf("ucsi_dp_test: %d check(s) failed\n", failures);
		return (1);
	}
	(void) printf("ucsi_dp_test: all checks passed\n");
	return (0);
}
