/* SPDX-License-Identifier: MIT */
/*
 * tbt_nhi_test.c -- userland self-check of the NHI probe's CM-mode decode.
 *
 * The driver's one piece of real logic is the decode in tbt_cm.h: turn a
 * firmware-CM status word into a mode, and a mode into the report string that
 * is the phase-1 deliverable.  This harness links tbt_cm.h without a kernel or
 * a live NHI and checks every branch.  It is the gate the Nix derivation runs
 * before it trusts the module build (as ucsi_dp_test / tphkey_attr_test gate
 * theirs).
 *
 * Negative control: built with -DTBT_CM_SABOTAGE the decode is deliberately
 * wrong, so this program must EXIT NON-ZERO.  The derivation asserts the
 * sabotaged build fails; a test that cannot fail proves nothing.
 */

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "tbt_cm.h"

/*
 * Negative control: with -DTBT_CM_SABOTAGE the EXPECTED modes are swapped, so
 * the correct decode in tbt_cm.h disagrees and the FW/SW checks fail at run
 * time.  This sabotages the test's expectations, not the decode, so the
 * program still compiles and links (the derivation runs it and asserts it
 * exits non-zero).  A test that cannot fail proves nothing.
 */
#ifdef	TBT_CM_SABOTAGE
#define	EXPECT_SW	TBT_CM_FIRMWARE
#define	EXPECT_FW	TBT_CM_SOFTWARE
#else
#define	EXPECT_SW	TBT_CM_SOFTWARE
#define	EXPECT_FW	TBT_CM_FIRMWARE
#endif

static int failures;

static void
check(int cond, const char *what)
{
	if (!cond) {
		(void) fprintf(stderr, "FAIL: %s\n", what);
		failures++;
	}
}

int
main(void)
{
	/* The presence bit clear -> SW-CM (the OS would own the fabric). */
	check(tbt_cm_mode_from_status(0x0) == EXPECT_SW,
	    "status 0 decodes SW-CM");

	/* The presence bit set -> FW-CM, including with other bits noise. */
	check(tbt_cm_mode_from_status(TBT_NHI_FW_CM_PRESENT) == EXPECT_FW,
	    "status FW_CM_PRESENT decodes FW-CM");
	check(tbt_cm_mode_from_status(0xdeadbee0 | TBT_NHI_FW_CM_PRESENT) ==
	    EXPECT_FW, "presence bit set amid noise decodes FW-CM");

	/* Noise without the presence bit still reads SW-CM, not a false FW-CM. */
	check(tbt_cm_mode_from_status(0xdeadbee0) == EXPECT_SW,
	    "noise without presence bit decodes SW-CM");

	/* The report strings: each mode gets its own line, UNKNOWN included. */
	check(strstr(tbt_cm_mode_str(TBT_CM_SOFTWARE), "software") != NULL,
	    "SW-CM string says software");
	check(strstr(tbt_cm_mode_str(TBT_CM_FIRMWARE), "firmware") != NULL,
	    "FW-CM string says firmware");
	check(strstr(tbt_cm_mode_str(TBT_CM_UNKNOWN), "unknown") != NULL,
	    "UNKNOWN string says unknown");

	if (failures != 0) {
		(void) fprintf(stderr, "tbt_nhi_test: %d failure(s)\n", failures);
		return (1);
	}
	(void) printf("tbt_nhi_test: all checks passed\n");
	return (0);
}
