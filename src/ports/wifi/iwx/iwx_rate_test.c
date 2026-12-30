/*
 * iwx_rate_test.c -- userland test of iwx_rate.c against published 802.11
 * PHY rates. Build and run:
 *   cc -O1 -o rt iwx_rate.c iwx_rate_test.c && ./rt
 * Exit 0 when every case passes. iwx-driver.nix runs it in the module build.
 *
 * The expected rates are the standard's (802.11-2020 Tables 19-27ff., 21-30ff.,
 * 27-55ff.), written as 0.1 Mb/s, not recomputed with the formula under test.
 */
#include <stdio.h>
#include <string.h>
#include "iwx_rate.h"

static int fails;

/* Version 2 fields: modulation type, NSS-1, MCS, width index, GI/LTF. */
static uint32_t
v2(int type, int nss, int mcs, int wi, int gi)
{
	return ((uint32_t)type << 8 | (uint32_t)(nss - 1) << 4 | mcs |
	    (uint32_t)wi << 11 | (uint32_t)gi << 20);
}

/* Version 1 HT: the low 5 bits are the 802.11n MCS index. */
static uint32_t
v1ht(int mcs, int wi, int sgi)
{
	return (1U << 8 | mcs | (uint32_t)wi << 11 | (uint32_t)sgi << 13);
}

/* Version 1 VHT: bits 0-3 the MCS, 4-5 NSS-1. */
static uint32_t
v1vht(int nss, int mcs, int wi, int sgi)
{
	return (1U << 26 | (uint32_t)(nss - 1) << 4 | mcs |
	    (uint32_t)wi << 11 | (uint32_t)sgi << 13);
}

/* One positive case: decodes, the mode matches, and the rate is dmbps/10. */
static void
want(const char *what, uint32_t r, int ver, int mode, unsigned dmbps)
{
	struct iwx_txrate tr;
	unsigned got;

	if (iwx_txrate_decode(r, ver, &tr) != 0) {
		printf("FAIL %s (0x%08x v%d): not decoded\n", what, r, ver);
		fails++;
		return;
	}
	got = (tr.tr_kbps + 50) / 100;
	if (tr.tr_mode != mode || got != dmbps) {
		printf("FAIL %s (0x%08x v%d): mode %u rate %u.%u, want mode %d "
		    "rate %u.%u\n", what, r, ver, tr.tr_mode, got / 10, got % 10,
		    mode, dmbps / 10, dmbps % 10);
		fails++;
	}
}

/* One negative case: the decoder must refuse it and leave a zero rate. */
static void
refuse(const char *what, uint32_t r, int ver)
{
	struct iwx_txrate tr;

	tr.tr_kbps = 12345;
	if (iwx_txrate_decode(r, ver, &tr) == 0 || tr.tr_kbps != 0 ||
	    tr.tr_mode != IWX_TXRATE_NONE) {
		printf("FAIL %s (0x%08x v%d): decoded as %u kb/s, want refused\n",
		    what, r, ver, tr.tr_kbps);
		fails++;
	}
}

static void
want_text(uint32_t r, int ver, const char *text)
{
	struct iwx_txrate tr;
	char buf[64];

	(void) iwx_txrate_decode(r, ver, &tr);
	iwx_txrate_format(&tr, buf, sizeof (buf));
	if (strcmp(buf, text) != 0) {
		printf("FAIL format 0x%08x v%d: \"%s\", want \"%s\"\n", r, ver,
		    buf, text);
		fails++;
	}
}

/* Full MCS rows from the standard, through both layouts where they exist. */
static void
rows(void)
{
	static const unsigned ht20[8] = { 65, 130, 195, 260, 390, 520, 585, 650 };
	static const unsigned ht40s[8] = { 150, 300, 450, 600, 900, 1200, 1350,
	    1500 };
	static const unsigned vht80[10] = { 293, 585, 878, 1170, 1755, 2340,
	    2633, 2925, 3510, 3900 };
	static const unsigned vht80s[10] = { 325, 650, 975, 1300, 1950, 2600,
	    2925, 3250, 3900, 4333 };
	static const unsigned he80[12] = { 360, 721, 1081, 1441, 2162, 2882,
	    3243, 3603, 4324, 4804, 5404, 6005 };
	int m;

	for (m = 0; m < 8; m++) {
		want("ht20 lgi v2", v2(2, 1, m, 0, 0), 2, IWX_TXRATE_HT, ht20[m]);
		want("ht20 lgi v1", v1ht(m, 0, 0), 1, IWX_TXRATE_HT, ht20[m]);
		want("ht40 sgi mimo2 v2", v2(2, 2, m, 1, 1), 2, IWX_TXRATE_HT,
		    2 * ht40s[m]);
		want("ht40 sgi mimo2 v1", v1ht(8 + m, 1, 1), 1, IWX_TXRATE_HT,
		    2 * ht40s[m]);
	}
	for (m = 0; m < 10; m++) {
		want("vht80 lgi v2", v2(3, 1, m, 2, 0), 2, IWX_TXRATE_VHT,
		    vht80[m]);
		want("vht80 sgi v1", v1vht(1, m, 2, 1), 1, IWX_TXRATE_VHT,
		    vht80s[m]);
	}
	for (m = 0; m < 12; m++)
		want("he80 gi0.8 v2", v2(4, 1, m, 2, 1), 2, IWX_TXRATE_HE,
		    he80[m]);
}

int
main(void)
{
	rows();

	/* Single points across widths, streams, and guard intervals. */
	want("vht80 2ss mcs9 sgi v2", v2(3, 2, 9, 2, 1), 2, IWX_TXRATE_VHT, 8667);
	want("vht160 1ss mcs9 lgi v2", v2(3, 1, 9, 3, 0), 2, IWX_TXRATE_VHT, 7800);
	want("vht20 1ss mcs8 sgi v1", v1vht(1, 8, 0, 1), 1, IWX_TXRATE_VHT, 867);
	want("vht40 2ss mcs9 lgi v1", v1vht(2, 9, 1, 0), 1, IWX_TXRATE_VHT, 3600);
	want("he160 2ss mcs11 gi0.8 v2", v2(4, 2, 11, 3, 4), 2, IWX_TXRATE_HE,
	    24020);
	want("he80 1ss mcs11 gi3.2 v2", v2(4, 1, 11, 2, 3), 2, IWX_TXRATE_HE,
	    5104);
	want("he20 1ss mcs7 gi0.8 v1", 1U << 10 | 7, 1, IWX_TXRATE_HE, 860);
	want("he20 1ss mcs7 ltf3+sgi v1", 1U << 10 | 7 | 3U << 20 | 1U << 13, 1,
	    IWX_TXRATE_HE, 860);
	want("ofdm 54 v2", v2(1, 1, 7, 0, 0), 2, IWX_TXRATE_OFDM, 540);
	want("ofdm 6 v1", 13, 1, IWX_TXRATE_OFDM, 60);
	want("ofdm 54 v1", 3, 1, IWX_TXRATE_OFDM, 540);
	want("cck 11 v2", v2(0, 1, 3, 0, 0), 2, IWX_TXRATE_CCK, 110);
	want("cck 1 v1", 1U << 9 | 10, 1, IWX_TXRATE_CCK, 10);
	want("cck 5.5 v1", 1U << 9 | 55, 1, IWX_TXRATE_CCK, 55);

	/* What the decoder must not place. */
	refuse("eht v2", v2(5, 1, 0, 0, 0), 2);
	refuse("reserved type v2", v2(7, 1, 0, 0, 0), 2);
	refuse("vht mcs10 v2", v2(3, 1, 10, 2, 0), 2);
	refuse("ht at 80MHz v2", v2(2, 1, 7, 2, 0), 2);
	refuse("320MHz v2", v2(4, 1, 0, 4, 1), 2);
	refuse("cck index 4 v2", v2(0, 1, 4, 0, 0), 2);
	refuse("vht gi code 2 v2", v2(3, 1, 0, 2, 2), 2);
	refuse("ht mcs32 v1", v1ht(32, 1, 0), 1);
	refuse("ofdm bad plcp v1", 2, 1);
	refuse("cck 3 Mb v1", 1U << 9 | 30, 1);
	refuse("vht160 ht v1", v1ht(7, 2, 0), 1);

	want_text(v2(3, 2, 9, 2, 1), 2, "866.7 vht mcs9 nss2 80MHz gi0.4");
	want_text(v1ht(7, 0, 0), 1, "65 ht mcs7 nss1 20MHz gi0.8");
	want_text(v2(1, 1, 7, 0, 0), 2, "54 ofdm");
	want_text(v2(5, 1, 0, 0, 0), 2, "");

	if (fails != 0) {
		printf("iwx_rate_test: %d FAILED\n", fails);
		return (1);
	}
	printf("iwx_rate_test: all passed\n");
	return (0);
}
