/*
 * digi_test.c -- check hidptp.c's touchscreen and pen paths (usbdigi) on
 * captured Wacom report descriptors.
 *
 *   digi_test X1E2.bin [52E1.bin] -- [corpus files]
 *
 * The descriptors before "--" get the full check: their touchscreen and pen
 * fields, then hand-built reports through ptp_input() and ptp_pen_input()
 * with the evdev events each must produce (multitouch slots, no BTN_TOOL_*
 * on a touchscreen; pen in range, tip, pressure, barrel, eraser, tilt, out
 * of range).  X1E2.bin is the ThinkPad X1 Extreme 2nd's 056a:51a0, the
 * closest captured relative of lixi's 056a:52a3; 52E1.bin is the newest
 * Lenovo one (16-bit tilt in centidegrees).  Each file after "--" must parse
 * with a touchscreen or a pen.  Exit 0 = all checks passed.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "hidptp.h"
#include "evdev/input-event-codes.h"

static int fails;
#define	CHECK(c, ...) do { if (!(c)) { fails++; printf("FAIL %s:%d: ", \
	__FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

static ptp_desc_t pd;
static ptp_pen_desc_t pen;
static ptp_state_t st;
static ptp_pen_state_t ps;
static ptp_ev_t ev[PTP_MAX_EVENTS];

static int
has(int n, int type, int code, int value)
{
	for (int i = 0; i < n; i++)
		if (ev[i].type == type && ev[i].code == code &&
		    ev[i].value == value)
			return (1);
	return (0);
}

static int
hascode(int n, int type, int code)
{
	for (int i = 0; i < n; i++)
		if (ev[i].type == type && ev[i].code == code)
			return (1);
	return (0);
}

static size_t
load(const char *path, uint8_t *d, size_t max)
{
	FILE *f = fopen(path, "rb");
	size_t n;

	if (f == NULL) {
		perror(path);
		exit(2);
	}
	n = fread(d, 1, max, f);
	fclose(f);
	return (n);
}

/* one touchscreen report: contacts c[i] = { cid, x, y } in fingers 0..k-1 */
static int
touch_rep(uint8_t *r, int k, const int (*c)[3], int cc)
{
	memset(r, 0, 1 + pd.rlen);
	r[0] = pd.rid;
	for (int i = 0; i < k; i++) {
		ptp_put(r + 1, pd.rlen, pd.f[i].tip, 1);
		ptp_put(r + 1, pd.rlen, pd.f[i].conf, 1);
		ptp_put(r + 1, pd.rlen, pd.f[i].cid, c[i][0]);
		ptp_put(r + 1, pd.rlen, pd.f[i].x, c[i][1]);
		ptp_put(r + 1, pd.rlen, pd.f[i].y, c[i][2]);
	}
	ptp_put(r + 1, pd.rlen, pd.ccount, cc);
	return (1 + pd.rlen);
}

enum { P_RANGE = 1, P_TIP = 2, P_BARREL = 4, P_ERASER = 8, P_INVERT = 16 };

static int
pen_rep(uint8_t *r, int bits, int x, int y, int p, int tx, int ty)
{
	memset(r, 0, 1 + pen.rlen);
	r[0] = pen.rid;
	ptp_put(r + 1, pen.rlen, pen.range, (bits & P_RANGE) != 0);
	ptp_put(r + 1, pen.rlen, pen.tip, (bits & P_TIP) != 0);
	ptp_put(r + 1, pen.rlen, pen.barrel, (bits & P_BARREL) != 0);
	ptp_put(r + 1, pen.rlen, pen.eraser, (bits & P_ERASER) != 0);
	ptp_put(r + 1, pen.rlen, pen.invert, (bits & P_INVERT) != 0);
	ptp_put(r + 1, pen.rlen, pen.x, x);
	ptp_put(r + 1, pen.rlen, pen.y, y);
	ptp_put(r + 1, pen.rlen, pen.pressure, p);
	ptp_put(r + 1, pen.rlen, pen.xtilt, (uint32_t)tx);
	ptp_put(r + 1, pen.rlen, pen.ytilt, (uint32_t)ty);
	return (1 + pen.rlen);
}

static int
pen_feed(uint8_t *r, int len)
{
	return (ptp_pen_input(&pen, &ps, r, len, ev, PTP_MAX_PEN_EVENTS));
}

/* the touchscreen: two contacts, a move, one lifts, then the other */
static void
touch_checks(const char *name)
{
	static const int one[1][3] = { { 7, 1000, 2000 } };
	static const int two[2][3] = { { 7, 1010, 2000 }, { 9, 5000, 6000 } };
	uint8_t r[256];
	int n;

	ptp_state_init(&st, 10);
	st.direct = pd.direct;
	n = ptp_input(&pd, &st, r, touch_rep(r, 1, one, 1), ev,
	    PTP_MAX_EVENTS);
	CHECK(has(n, EV_ABS, ABS_MT_TRACKING_ID, 0) &&
	    has(n, EV_ABS, ABS_MT_POSITION_X, 1000) &&
	    has(n, EV_KEY, BTN_TOUCH, 1) && has(n, EV_ABS, ABS_X, 1000) &&
	    has(n, EV_SYN, SYN_REPORT, 0), "%s: first contact", name);
	CHECK(!hascode(n, EV_KEY, BTN_TOOL_FINGER),
	    "%s: a touchscreen has no BTN_TOOL_FINGER", name);
	n = ptp_input(&pd, &st, r, touch_rep(r, 2, two, 2), ev,
	    PTP_MAX_EVENTS);
	CHECK(has(n, EV_ABS, ABS_MT_POSITION_X, 1010) &&
	    has(n, EV_ABS, ABS_MT_SLOT, 1) &&
	    has(n, EV_ABS, ABS_MT_TRACKING_ID, 1) &&
	    has(n, EV_ABS, ABS_MT_POSITION_Y, 6000) &&
	    !hascode(n, EV_KEY, BTN_TOOL_DOUBLETAP) &&
	    !hascode(n, EV_KEY, BTN_TOUCH), "%s: second contact", name);
	/* contact 7 is no longer reported: lifted, 9 stays */
	n = ptp_input(&pd, &st, r, touch_rep(r, 1, &two[1], 1), ev,
	    PTP_MAX_EVENTS);
	CHECK(has(n, EV_ABS, ABS_MT_SLOT, 0) &&
	    has(n, EV_ABS, ABS_MT_TRACKING_ID, -1) && st.ntouch == 1 &&
	    has(n, EV_ABS, ABS_X, 5000), "%s: one lifts, the pointer follows "
	    "the other", name);
	n = ptp_input(&pd, &st, r, touch_rep(r, 0, one, 0), ev,
	    PTP_MAX_EVENTS);
	CHECK(has(n, EV_KEY, BTN_TOUCH, 0) && st.ntouch == 0,
	    "%s: all up", name);
	/* NEG: the pen's report is not the touchscreen's */
	r[0] = pen.rid;
	CHECK(ptp_input(&pd, &st, r, 1 + pd.rlen, ev, PTP_MAX_EVENTS) == -1,
	    "%s: touchscreen takes a pen report", name);
	CHECK(ptp_input(&pd, &st, r, 3, ev, PTP_MAX_EVENTS) == -1,
	    "%s: short report taken", name);
}

/* the pen: hover, touch with pressure, barrel, eraser, out of range */
static void
pen_checks(const char *name)
{
	uint8_t r[64];
	int n, t = pen.tmax / 3;

	memset(&ps, 0, sizeof (ps));
	n = pen_feed(r, pen_rep(r, P_RANGE, 3000, 4000, 0, t, -t));
	CHECK(has(n, EV_KEY, BTN_TOOL_PEN, 1) && has(n, EV_ABS, ABS_X, 3000) &&
	    has(n, EV_ABS, ABS_Y, 4000) && !hascode(n, EV_KEY, BTN_TOUCH) &&
	    has(n, EV_SYN, SYN_REPORT, 0), "%s: hover", name);
	CHECK(pen.xtilt.size == 0 || (has(n, EV_ABS, ABS_TILT_X, t) &&
	    has(n, EV_ABS, ABS_TILT_Y, -t)), "%s: tilt (signed)", name);
	n = pen_feed(r, pen_rep(r, P_RANGE | P_TIP, 3001, 4000, 900, t, -t));
	CHECK(has(n, EV_KEY, BTN_TOUCH, 1) &&
	    has(n, EV_ABS, ABS_PRESSURE, 900) && has(n, EV_ABS, ABS_X, 3001) &&
	    !hascode(n, EV_ABS, ABS_Y) && !hascode(n, EV_KEY, BTN_TOOL_PEN),
	    "%s: tip down with pressure, only X moved", name);
	n = pen_feed(r, pen_rep(r, P_RANGE | P_TIP | P_BARREL, 3001, 4000,
	    900, t, -t));
	CHECK(n == 2 && has(n, EV_KEY, BTN_STYLUS, 1), "%s: barrel button",
	    name);
	n = pen_feed(r, pen_rep(r, P_RANGE, 3001, 4000, 0, t, -t));
	CHECK(has(n, EV_KEY, BTN_TOUCH, 0) && has(n, EV_KEY, BTN_STYLUS, 0) &&
	    has(n, EV_ABS, ABS_PRESSURE, 0), "%s: lift, button up", name);
	n = pen_feed(r, pen_rep(r, P_RANGE | P_INVERT, 3001, 4000, 0, t, -t));
	CHECK(has(n, EV_KEY, BTN_TOOL_PEN, 0) &&
	    has(n, EV_KEY, BTN_TOOL_RUBBER, 1) && ps.tool == BTN_TOOL_RUBBER,
	    "%s: turned over: pen out, eraser in", name);
	n = pen_feed(r, pen_rep(r, P_RANGE | P_ERASER, 3001, 4000, 500, t,
	    -t));
	CHECK(has(n, EV_KEY, BTN_TOUCH, 1) &&
	    has(n, EV_ABS, ABS_PRESSURE, 500), "%s: erasing", name);
	n = pen_feed(r, pen_rep(r, 0, 0, 0, 0, 0, 0));
	CHECK(has(n, EV_KEY, BTN_TOUCH, 0) &&
	    has(n, EV_KEY, BTN_TOOL_RUBBER, 0) && ps.tool == 0,
	    "%s: out of range", name);
	CHECK(pen_feed(r, pen_rep(r, 0, 0, 0, 0, 0, 0)) == 0,
	    "%s: out of range stays quiet", name);
	n = pen_feed(r, pen_rep(r, P_RANGE | P_TIP, 10, 20, 100, 0, 0));
	CHECK(ptp_pen_release(&ps, ev, PTP_MAX_PEN_EVENTS) > 0 &&
	    ps.tool == 0 && ps.touch == 0 &&
	    ptp_pen_release(&ps, ev, PTP_MAX_PEN_EVENTS) == 0,
	    "%s: release, once", name);
	/* NEG: a touchscreen report is not the pen's */
	r[0] = pd.rid != 0 ? pd.rid : (uint8_t)(pen.rid + 1);
	CHECK(pen_feed(r, 1 + pen.rlen) == -1, "%s: pen takes report %u",
	    name, r[0]);
}

int
main(int argc, char **argv)
{
	static uint8_t d[8192];
	int a, full = 1, nparse = 0;
	size_t n;

	for (a = 1; a < argc; a++) {
		if (strcmp(argv[a], "--") == 0) {
			full = 0;
			continue;
		}
		n = load(argv[a], d, sizeof (d));
		CHECK(ptp_parse_digitizer(d, n, &pd, &pen) == 0,
		    "%s: no touchscreen or pen", argv[a]);
		nparse++;
		if (!full)
			continue;
		printf("%s: touch rid %u len %u fingers %d x 0..%d (%d/mm) "
		    "y 0..%d; pen rid %u len %u x 0..%d (%d/mm) y 0..%d "
		    "pressure 0..%d tilt %d..%d (%d/rad); inmax %u\n", argv[a],
		    pd.rid, pd.rlen, pd.nfingers, pd.xmax, pd.xres, pd.ymax,
		    pen.rid, pen.rlen, pen.xmax, pen.xres, pen.ymax, pen.pmax,
		    pen.tmin, pen.tmax, pen.tres, pd.inmax);
		CHECK(pd.rid != 0 && pd.nfingers >= 2 && pd.direct &&
		    pd.nbuttons == 0 && pd.xres > 0 && pd.ccount.size,
		    "%s: touchscreen layout", argv[a]);
		CHECK(pen.rid != 0 && pen.range.size && pen.tip.size &&
		    pen.barrel.size && pen.eraser.size && pen.invert.size &&
		    pen.pressure.size && pen.pmax > 0 && pen.xres > 0,
		    "%s: pen layout", argv[a]);
		CHECK(pd.inmax >= 1 + pd.rlen && pd.inmax >= 1 + pen.rlen,
		    "%s: transfer length", argv[a]);
		touch_checks(argv[a]);
		pen_checks(argv[a]);
	}
	/* NEG: lixi's touchpad (a PTP, no touchscreen or pen) and garbage */
	{
		static const uint8_t pop[] = { 0x05, 0x0d, 0x09, 0x02, 0xa1, 0x01,
		    0xb4, 0xc0 };
		static const uint8_t mouse[] = { 0x05, 0x01, 0x09, 0x02, 0xa1,
		    0x01, 0x85, 0x01, 0x09, 0x30, 0x15, 0x81, 0x25, 0x7f, 0x75,
		    0x08, 0x95, 0x01, 0x81, 0x06, 0xc0 };
		CHECK(ptp_parse_digitizer(pop, sizeof (pop), &pd, &pen) != 0,
		    "Pop-first descriptor accepted");
		CHECK(ptp_parse_digitizer(mouse, sizeof (mouse), &pd, &pen) != 0,
		    "a mouse taken for a digitizer");
		CHECK(ptp_parse_digitizer(d, 5, &pd, &pen) != 0,
		    "a truncated descriptor accepted");
	}
	printf("%s: %d descriptors, %d failed\n", fails ? "FAIL" : "PASS",
	    nparse, fails);
	return (fails != 0);
}
