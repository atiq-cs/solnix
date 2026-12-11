/*
 * arx.c -- driver for the axf_rx_make_packet() bound regression test.
 *
 * scripts/test-axf-rx-bound.sh extracts axf_rx_make_packet() from an
 * illumos-gate tree and compiles it with this file and shim.h.  This driver
 * builds synthetic AX88772 bulk-in frames in a buffer placed right against a
 * PROT_NONE guard page, so any read past the frame end faults the same way
 * the kernel page-faults when b_rptr walks off a received message.  It runs
 * the frames the brief names (a runt, a short transfer, and a header claiming
 * a length past the buffer) and reports whether the parse dropped each frame
 * (returned NULL and bumped errrcv) or walked off the end.
 *
 * Exit 0 iff the parse handled every malformed frame without faulting (the
 * patched expectation).  The unpatched function faults on the oversized frame
 * before this program can print anything, which is the negative control the
 * test script detects as a non-zero exit / signal.
 */

#include "shim.h"
#include <sys/mman.h>
#include <unistd.h>
#include <signal.h>
#include <setjmp.h>

/* the extracted driver function. */
mblk_t *axf_rx_make_packet(struct usbgem_dev *dp, mblk_t *mp);

/*
 * A page-aligned region whose last page is PROT_NONE.  A frame written to end
 * exactly at the guard boundary turns any read past its end into SIGSEGV,
 * mirroring the kernel #pf the bug causes.
 */
static unsigned char *region;
static long pgsz;

static void
map_guarded(void)
{
	pgsz = sysconf(_SC_PAGESIZE);
	region = mmap(NULL, (size_t)pgsz * 2, PROT_READ | PROT_WRITE,
	    MAP_PRIVATE | MAP_ANON, -1, 0);
	if (region == MAP_FAILED) {
		perror("mmap");
		exit(2);
	}
	/* second page is a guard: a read into it faults. */
	if (mprotect(region + pgsz, (size_t)pgsz, PROT_NONE) != 0) {
		perror("mprotect");
		exit(2);
	}
}

/*
 * Lay a byte buffer so its LAST byte abuts the guard page, then point an
 * mblk_t at it.  b_wptr is the guard boundary, so the delivered length is
 * exactly buf's length and any read past b_wptr hits the guard.
 */
static void
frame_from(mblk_t *mp, const unsigned char *buf, size_t n)
{
	unsigned char *end = region + pgsz;	/* guard boundary */
	unsigned char *start = end - n;
	memcpy(start, buf, n);
	memset(mp, 0, sizeof (*mp));
	mp->b_rptr = start;
	mp->b_wptr = end;
}

/* build a 4-byte AX88772 per-packet header: len and its one's complement. */
static void
put_hdr(unsigned char *p, uint16_t len)
{
	uint16_t cksum = (uint16_t)(0xffff - len);
	p[0] = (unsigned char)(len & 0xff);
	p[1] = (unsigned char)(len >> 8);
	p[2] = (unsigned char)(cksum & 0xff);
	p[3] = (unsigned char)(cksum >> 8);
}

static struct usbgem_dev dp;
static struct axf_dev lp;
static struct chip_info chip;

static void
dev_init(void)
{
	chip.type = CHIP_TYPE_AX88772;	/* the dongle we fix; not AX88172 */
	lp.chip = &chip;
	(void) strcpy(dp.name, "axftest0");
	dp.private = &lp;
}

/* a frame whose single header claims `claim` bytes, delivered in `deliver`. */
static int
run_one(const char *label, uint16_t claim, size_t deliver)
{
	unsigned char buf[64];
	mblk_t mp;
	uint32_t before;
	mblk_t *r;

	if (deliver > sizeof (buf) || deliver > (size_t)pgsz) {
		(void) fprintf(stderr, "%s: bad deliver size\n", label);
		exit(2);
	}
	memset(buf, 0, sizeof (buf));
	if (deliver >= PKT_HEADER_SIZE)
		put_hdr(buf, claim);

	frame_from(&mp, buf, deliver);
	before = dp.stats.errrcv;
	r = axf_rx_make_packet(&dp, &mp);

	if (r == NULL) {
		(void) printf("%-22s claim=%u deliver=%zu -> DROPPED (errrcv %u->%u)\n",
		    label, claim, deliver, before, dp.stats.errrcv);
		return (0);
	}
	(void) printf("%-22s claim=%u deliver=%zu -> accepted (b_wptr-b_rptr=%ld)\n",
	    label, claim, deliver,
	    (long)(r->b_wptr - r->b_rptr));
	return (1);
}

int
main(void)
{
	int accepted = 0;

	map_guarded();
	dev_init();

	/*
	 * The malformed frames the brief names.  Each must be DROPPED, not
	 * walked past.  "oversized" is the one that crashes the unpatched
	 * driver: a self-consistent header claims 1500 bytes while the
	 * transfer delivered only 20, so the unsigned rest subtraction wraps
	 * and the next read walks into the guard page.
	 */
	accepted += run_one("runt (3 bytes)", 0, 3);		  /* below PKT_HEADER_SIZE */
	accepted += run_one("header only (4)", 0, 4);		  /* exactly the header */
	accepted += run_one("short transfer", 100, 10);		  /* claim 100, got 10 */
	accepted += run_one("oversized claim", 1500, 20);	  /* the crasher */
	accepted += run_one("claim past by one", 40, 40);	  /* 4+40 > 40 delivered */

	/* a well-formed single packet must still be accepted. */
	{
		unsigned char buf[64];
		mblk_t mp, *r;
		memset(buf, 0, sizeof (buf));
		put_hdr(buf, 20);
		frame_from(&mp, buf, PKT_HEADER_SIZE + 20);
		r = axf_rx_make_packet(&dp, &mp);
		if (r == NULL) {
			(void) printf("well-formed packet    -> DROPPED (regression)\n");
			return (1);
		}
		(void) printf("well-formed packet     claim=20 deliver=24 -> accepted (ok)\n");
	}

	if (accepted != 0) {
		(void) printf("FAIL: %d malformed frame(s) accepted instead of dropped\n",
		    accepted);
		return (1);
	}
	(void) printf("PASS: every malformed frame dropped without faulting\n");
	return (0);
}
