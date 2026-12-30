/*
 * shim.h -- the minimal kernel environment axf_rx_make_packet() needs to
 * compile and run in userland.  scripts/test-axf-rx-bound.sh extracts the
 * function verbatim from an illumos-gate tree's axf_usbgem.c and compiles it
 * against this header, so the test exercises the driver's own parse loop, not
 * a hand-copied one.
 *
 * Only the names axf_rx_make_packet() touches are defined here: the mblk_t
 * message type and its three fields the loop reads (b_rptr, b_wptr, b_next),
 * dupb(), cmn_err(), the usbgem_dev/axf_dev/chip_info chain the AX88172 macro
 * walks, the usbgem_stats counters the bound bumps, PKT_HEADER_SIZE, LE16P and
 * the chip-type constants.  Everything else the real header pulls in is
 * irrelevant to this function and is left out.
 */
#ifndef AXF_RX_TEST_SHIM_H
#define AXF_RX_TEST_SHIM_H

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* cmn_err levels axf_rx_make_packet references. */
#define	CE_CONT	0
#define	CE_NOTE	1
#define	CE_WARN	2

/* ethernet bounds the DEBUG-only size note uses (values from sys/ethernet.h). */
#define	ETHERMIN	60
#define	ETHERMAX	1514

/* axf_usbgem.c's own definitions, restated so the extracted function sees them. */
#define	PKT_HEADER_SIZE	4
#define	LE16P(p)	((((uint8_t *)(p))[1] << 8) | ((uint8_t *)(p))[0])
#define	CHIP_TYPE_AX88172	0
#define	CHIP_TYPE_AX88772	1

/* the AX88172 macro walks dp->private->chip->type; AX88772 is the dongle we fix. */
#define	AX88172(dp)	\
	(((struct axf_dev *)(dp)->private)->chip->type == CHIP_TYPE_AX88172)

/* STREAMS message block: only the fields the parse loop reads. */
struct msgb {
	struct msgb	*b_next;
	struct msgb	*b_prev;
	struct msgb	*b_cont;
	unsigned char	*b_rptr;
	unsigned char	*b_wptr;
	void		*b_datap;
};
typedef struct msgb mblk_t;

/* usbgem's receive-error counters the bound increments. */
struct usbgem_stats {
	uint32_t	errrcv;
	uint32_t	frame_too_long;
	uint32_t	runt;
};

/* the chip-type carrier the AX88172 macro reaches through dp->private. */
struct chip_info {
	int	type;
};

struct axf_dev {
	struct chip_info	*chip;
};

/* usbgem_dev: only name, private and stats are touched here. */
struct usbgem_dev {
	char			name[32];
	void			*private;
	struct usbgem_stats	stats;
};

/*
 * dupb() clones a message header sharing the data block.  The driver uses it
 * to chain a second (and further) ethernet packet out of one bulk-in frame.
 * The real kernel dupb() can fail (returns NULL under memory pressure); the
 * harness never exhausts memory, so a failure here is a test-harness bug.
 */
static inline mblk_t *
dupb(mblk_t *mp)
{
	mblk_t *n = calloc(1, sizeof (*n));
	if (n == NULL) {
		(void) fprintf(stderr, "dupb: out of memory\n");
		exit(2);
	}
	n->b_rptr = mp->b_rptr;
	n->b_wptr = mp->b_wptr;
	n->b_datap = mp->b_datap;
	return (n);
}

/* cmn_err: the driver logs a corrupted header through it; swallow the message. */
static inline void
cmn_err(int level, const char *fmt, ...)
{
	(void) level;
	(void) fmt;
}

#endif /* AXF_RX_TEST_SHIM_H */
