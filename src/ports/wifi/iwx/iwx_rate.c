/*
 * iwx_rate.c -- decode the firmware's TX rate (rate_n_flags); see iwx_rate.h.
 *
 * The two rate_n_flags layouts are the ones if_iwxreg.h documents (version 1
 * at :5750-5945, version 2 at :5947-6070). The bit positions are written out
 * here rather than taken from that header so this file builds in userland
 * for iwx_rate_test.c without the driver's compat world.
 */
#ifdef _KERNEL
#include <sys/types.h>
#include <sys/systm.h>
#include <sys/cmn_err.h>
#else
#include <stdio.h>
#include <string.h>
#endif
#include "iwx_rate.h"

/* version 1 (if_iwxreg.h IWX_RATE_MCS_*_V1, IWX_RATE_VHT_MCS_*) */
#define	V1_HT		(1U << 8)	/* IWX_RATE_MCS_HT_MSK_V1 */
#define	V1_CCK		(1U << 9)	/* IWX_RATE_MCS_CCK_MSK_V1 */
#define	V1_HE		(1U << 10)	/* IWX_RATE_MCS_HE_MSK_V1 */
#define	V1_VHT		(1U << 26)	/* IWX_RATE_MCS_VHT_MSK_V1 */
#define	V1_SGI		(1U << 13)	/* IWX_RATE_MCS_SGI_MSK_V1 */
#define	V1_WIDTH(r)	(((r) >> 11) & 0x3)	/* IWX_RATE_MCS_CHAN_WIDTH_MSK_V1 */
#define	V1_HE_LTF(r)	(((r) >> 20) & 0x3)	/* IWX_RATE_MCS_HE_GI_LTF_MSK_V1 */

/* version 2 (if_iwxreg.h IWX_RATE_MCS_MOD_TYPE_MSK and the rest) */
#define	V2_TYPE(r)	(((r) >> 8) & 0x7)	/* IWX_RATE_MCS_MOD_TYPE_MSK */
#define	V2_CCK		0
#define	V2_OFDM		1
#define	V2_HT		2
#define	V2_VHT		3
#define	V2_HE		4
#define	V2_NSS2		(1U << 4)		/* IWX_RATE_MCS_NSS_MSK */
#define	V2_WIDTH(r)	(((r) >> 11) & 0x7)	/* IWX_RATE_MCS_CHAN_WIDTH_MSK */
#define	V2_GI(r)	(((r) >> 20) & 0x7)	/* IWX_RATE_MCS_HE_GI_LTF_MSK */

/*
 * Per MCS (HT index mod 8, VHT, HE): coded bits per subcarrier and the coding
 * rate num/den. 802.11-2020 Tables 19-27..19-41 (HT), 21-30..21-61 (VHT) and
 * 27-55..27-109 (HE).
 */
static const uint8_t mcs_bits[12] = { 1, 2, 2, 4, 4, 6, 6, 6, 8, 8, 10, 10 };
static const uint8_t mcs_num[12] = { 1, 1, 3, 1, 3, 2, 3, 5, 3, 5, 3, 5 };
static const uint8_t mcs_den[12] = { 2, 2, 4, 2, 4, 3, 4, 6, 4, 6, 4, 6 };

/* Data subcarriers at 20, 40, 80, and 160 MHz. */
static const uint16_t nsd_htvht[4] = { 52, 108, 234, 468 };
static const uint16_t nsd_he[4] = { 234, 468, 980, 1960 };

static const uint32_t cck_kbps[4] = { 1000, 2000, 5500, 11000 };
static const uint32_t ofdm_kbps[8] = {
	6000, 9000, 12000, 18000, 24000, 36000, 48000, 54000
};

/*
 * The PHY rate: nss streams of nsd subcarriers carrying bits * num / den
 * each, one symbol every tsym_ns.
 */
static uint32_t
phy_kbps(int mcs, int nss, int nsd, int tsym_ns)
{
	uint64_t bits;

	bits = (uint64_t)nss * nsd * mcs_bits[mcs] * mcs_num[mcs];
	return ((uint32_t)(bits * 1000000ULL /
	    ((uint64_t)mcs_den[mcs] * tsym_ns)));
}

/* Width index 0..3 (20..160 MHz) to MHz; -1 for anything wider. */
static int
width_mhz(uint32_t w)
{
	return (w <= 3 ? (20 << w) : -1);
}

static void
set_legacy(struct iwx_txrate *tr, int mode, uint32_t kbps)
{
	tr->tr_mode = mode;
	tr->tr_nss = 1;
	tr->tr_width = 20;
	tr->tr_kbps = kbps;
}

/* OFDM legacy PLCP codes of version 1 (if_iwxreg.h IWX_RATE_*M_PLCP). */
static int
ofdm_plcp_kbps(uint32_t plcp, uint32_t *kbps)
{
	static const uint8_t plcp_code[8] = {
		13, 15, 5, 7, 9, 11, 1, 3
	};
	int i;

	for (i = 0; i < 8; i++) {
		if (plcp_code[i] == plcp) {
			*kbps = ofdm_kbps[i];
			return (0);
		}
	}
	return (-1);
}

/*
 * HE guard interval from the GI/LTF field and, for version 1's type 3, the SGI
 * bit (if_iwxreg.h :5894-5915 and :6036-6053, the SU rows). -1 if reserved.
 */
static int
he_gi_ns(uint32_t ltf, int ver, int sgi)
{
	switch (ltf) {
	case 0:
	case 1:
		return (800);
	case 2:
		return (1600);
	case 3:
		return ((ver == 1 && sgi) ? 800 : 3200);
	case 4:
		return (ver == 2 ? 800 : -1);
	default:
		return (-1);
	}
}

/* Version 1: modulation flags in bits 8, 9, 10, and 26. */
static int
decode_v1(uint32_t r, struct iwx_txrate *tr)
{
	uint32_t kbps;

	if (r & V1_HT) {
		if (r & 0x20)		/* MCS 32, the 40 MHz duplicate */
			return (-1);
		tr->tr_mode = IWX_TXRATE_HT;
		tr->tr_mcs = r & 0x1f;
		tr->tr_nss = tr->tr_mcs / 8 + 1;
	} else if (r & (V1_VHT | V1_HE)) {
		tr->tr_mode = (r & V1_VHT) ? IWX_TXRATE_VHT : IWX_TXRATE_HE;
		tr->tr_mcs = r & 0xf;
		tr->tr_nss = ((r >> 4) & 0x3) + 1;
	} else if (r & V1_CCK) {
		kbps = (r & 0x7f) * 100;
		if (kbps != 1000 && kbps != 2000 && kbps != 5500 &&
		    kbps != 11000)
			return (-1);
		set_legacy(tr, IWX_TXRATE_CCK, kbps);
		return (0);
	} else {
		if (ofdm_plcp_kbps(r & 0xff, &kbps) != 0)
			return (-1);
		set_legacy(tr, IWX_TXRATE_OFDM, kbps);
		return (0);
	}
	tr->tr_width = width_mhz(V1_WIDTH(r));
	if (tr->tr_mode == IWX_TXRATE_HE) {
		int gi = he_gi_ns(V1_HE_LTF(r), 1, (r & V1_SGI) != 0);

		if (gi < 0)
			return (-1);
		tr->tr_gi = gi;
	} else {
		tr->tr_gi = (r & V1_SGI) ? 400 : 800;
	}
	return (0);
}

/* Version 2: a modulation type in bits 8-10. */
static int
decode_v2(uint32_t r, struct iwx_txrate *tr)
{
	int w, gi;

	switch (V2_TYPE(r)) {
	case V2_CCK:
		if ((r & 0x7) >= 4)
			return (-1);
		set_legacy(tr, IWX_TXRATE_CCK, cck_kbps[r & 0x7]);
		return (0);
	case V2_OFDM:
		set_legacy(tr, IWX_TXRATE_OFDM, ofdm_kbps[r & 0x7]);
		return (0);
	case V2_HT:
		tr->tr_mode = IWX_TXRATE_HT;
		tr->tr_nss = (r & V2_NSS2) ? 2 : 1;
		tr->tr_mcs = (tr->tr_nss - 1) * 8 + (r & 0x7);
		break;
	case V2_VHT:
	case V2_HE:
		tr->tr_mode = (V2_TYPE(r) == V2_VHT) ? IWX_TXRATE_VHT :
		    IWX_TXRATE_HE;
		tr->tr_nss = (r & V2_NSS2) ? 2 : 1;
		tr->tr_mcs = r & 0xf;
		break;
	default:		/* EHT, reserved */
		return (-1);
	}
	w = width_mhz(V2_WIDTH(r));
	if (tr->tr_mode == IWX_TXRATE_HE) {
		gi = he_gi_ns(V2_GI(r), 2, 0);
	} else {
		gi = (V2_GI(r) == 0) ? 800 : (V2_GI(r) == 1 ? 400 : -1);
	}
	if (w < 0 || gi < 0)
		return (-1);
	tr->tr_width = w;
	tr->tr_gi = gi;
	return (0);
}

/* Range checks the layouts can't express, then the rate itself. */
static int
finish(struct iwx_txrate *tr)
{
	int wi;

	if (tr->tr_mode == IWX_TXRATE_CCK || tr->tr_mode == IWX_TXRATE_OFDM)
		return (0);
	for (wi = 0; wi < 4 && (20 << wi) != tr->tr_width; wi++)
		;
	switch (tr->tr_mode) {
	case IWX_TXRATE_HT:
		if (tr->tr_mcs > 31 || wi > 1)
			return (-1);
		tr->tr_kbps = phy_kbps(tr->tr_mcs % 8, tr->tr_nss,
		    nsd_htvht[wi], 3200 + tr->tr_gi);
		return (0);
	case IWX_TXRATE_VHT:
		if (tr->tr_mcs > 9 || wi > 3)
			return (-1);
		tr->tr_kbps = phy_kbps(tr->tr_mcs, tr->tr_nss, nsd_htvht[wi],
		    3200 + tr->tr_gi);
		return (0);
	default:		/* HE: a 12.8 us symbol plus the GI */
		if (tr->tr_mcs > 11 || wi > 3)
			return (-1);
		tr->tr_kbps = phy_kbps(tr->tr_mcs, tr->tr_nss, nsd_he[wi],
		    12800 + tr->tr_gi);
		return (0);
	}
}

int
iwx_txrate_decode(uint32_t rate_n_flags, int ver, struct iwx_txrate *tr)
{
	int err;

	(void) memset(tr, 0, sizeof (*tr));
	err = (ver >= 2) ? decode_v2(rate_n_flags, tr) :
	    decode_v1(rate_n_flags, tr);
	if (err == 0)
		err = finish(tr);
	if (err != 0) {
		(void) memset(tr, 0, sizeof (*tr));
		return (-1);
	}
	return (0);
}

void
iwx_txrate_format(const struct iwx_txrate *tr, char *buf, size_t len)
{
	static const char *mode_name[] = {
		"", "cck", "ofdm", "ht", "vht", "he"
	};
	/* The rate to 0.1 Mb/s, nearest; ".0" is left off. */
	uint32_t d = (tr->tr_kbps + 50) / 100;
	char mbps[16];

	if (tr->tr_mode == IWX_TXRATE_NONE || tr->tr_mode > IWX_TXRATE_HE) {
		buf[0] = '\0';
		return;
	}
	if (d % 10 != 0)
		(void) snprintf(mbps, sizeof (mbps), "%u.%u", d / 10, d % 10);
	else
		(void) snprintf(mbps, sizeof (mbps), "%u", d / 10);
	if (tr->tr_mode == IWX_TXRATE_CCK || tr->tr_mode == IWX_TXRATE_OFDM) {
		(void) snprintf(buf, len, "%s %s", mbps, mode_name[tr->tr_mode]);
		return;
	}
	(void) snprintf(buf, len, "%s %s mcs%u nss%u %uMHz gi%u.%u", mbps,
	    mode_name[tr->tr_mode], tr->tr_mcs, tr->tr_nss, tr->tr_width,
	    tr->tr_gi / 1000, (tr->tr_gi % 1000) / 100);
}
