/*
 * iwx_rate.h -- decode the firmware's TX rate (rate_n_flags) into a PHY rate.
 *
 * The iwx firmware picks the TX rate itself and reports it in the TLC update
 * notification (if_iwx.c iwx_rs_update). OpenBSD turns that into ifmedia words
 * (ni_txmcs plus the node's mode), which illumos has no consumer for, and it
 * leaves ni_txrate at 0 for HT and VHT, so the glue used to report the lowest
 * legacy rate (6 Mb/s) for every HT or VHT link. This decoder reads the raw
 * rate_n_flags instead, in both of its layouts, and works the PHY rate out
 * from IEEE 802.11-2020 (subcarriers x bits per subcarrier x coding rate over
 * the symbol time), so it doesn't depend on net80211's rate tables.
 *
 * Pure C with no kernel dependency: iwx_glue.c calls it under giant, and
 * iwx_rate_test.c runs it in userland.
 */
#ifndef _IWX_RATE_H
#define	_IWX_RATE_H

#include <sys/types.h>
#ifndef _KERNEL
#include <stdint.h>
#endif

/* tr_mode values */
#define	IWX_TXRATE_NONE	0	/* not decodable (reserved bits, EHT) */
#define	IWX_TXRATE_CCK	1	/* 802.11b */
#define	IWX_TXRATE_OFDM	2	/* 802.11a/g */
#define	IWX_TXRATE_HT	3	/* 802.11n */
#define	IWX_TXRATE_VHT	4	/* 802.11ac */
#define	IWX_TXRATE_HE	5	/* 802.11ax */

struct iwx_txrate {
	uint8_t		tr_mode;	/* IWX_TXRATE_* */
	uint8_t		tr_mcs;		/* HT: 0-31; VHT, HE: per stream */
	uint8_t		tr_nss;		/* spatial streams, 1 for legacy */
	uint16_t	tr_width;	/* channel width, MHz */
	uint16_t	tr_gi;		/* guard interval, ns */
	uint32_t	tr_kbps;	/* PHY rate, kb/s; 0 when tr_mode is NONE */
};

/*
 * Decode rate_n_flags. ver is the layout: 2 when the TLC notification is
 * version 3 or later (iwx_rs_update's rate_n_flags_ver2), else 1. Returns 0
 * and fills *tr, or -1 (tr_mode NONE, tr_kbps 0) for a value it can't place.
 */
extern int iwx_txrate_decode(uint32_t rate_n_flags, int ver,
    struct iwx_txrate *tr);

/*
 * Describe a decoded rate in buf, e.g., "866.7 vht mcs9 nss2 80MHz gi0.4" or
 * "54 ofdm": the rate in Mb/s first, then the fields. An undecodable rate
 * gives the empty string.
 */
extern void iwx_txrate_format(const struct iwx_txrate *tr, char *buf,
    size_t len);

#endif /* _IWX_RATE_H */
