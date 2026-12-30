/*
 * btabi_test: userland checks of the code the kernel modules share with no
 * kernel dependency (solnix, new code): btabi.h and bt1's ugen_evq.c, as ubt
 * and sockbt compile them. Run by `gmake test`; negative-controls.sh
 * sabotages each piece and requires this to fail.
 *
 * T0 (plan 5): cv_reltimedwait_sig -> NetBSD cv_timedwait_sig results;
 * sockaddr_bt user <-> netbt round trip and the length check; the Intel
 * gate's TLV walk on good, bootloader and malformed replies; and ubt's event
 * path: every event of each fixture transcript given, cut into 64-byte
 * interrupt packets (what xhci delivers), comes out of ugen_evq whole and in
 * order, including events that span packets and packets that carry two.
 */
#include <errno.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include "btabi.h"
#include "ugen_evq.h"

static int fails;

#define	CHECK(c, what) do {						\
	if (!(c)) {							\
		fprintf(stderr, "selftest FAIL: %s\n", (what));		\
		fails++;						\
	}								\
} while (0)

/* netbt's own sockaddr_bt (upstream bluetooth.h), as sockbt.c sees it */
struct sockaddr_bt {
	uint8_t		bt_len;
	sa_family_t	bt_family;
	struct { uint8_t b[6]; } __attribute__((packed)) bt_bdaddr;
	uint16_t	bt_psm;
	uint8_t		bt_channel;
	uint8_t		bt_zero[5];
};

static void
test_cv(void)
{
	CHECK(btabi_cv_rv(37) == 0, "cv: time left is a wakeup");
	CHECK(btabi_cv_rv(1) == 0, "cv: one tick left is a wakeup");
	CHECK(btabi_cv_rv(-1) == EWOULDBLOCK, "cv: -1 is a timeout");
	CHECK(btabi_cv_rv(0) == EINTR, "cv: 0 is a signal");
}

static void
test_sockaddr(void)
{
	struct btabi_sockaddr u = { 33, { 1, 2, 3, 4, 5, 6 }, 0x1001, 7, { 0 } }, v;
	struct sockaddr_bt k;

	CHECK(sizeof (u) == 16 && offsetof(struct btabi_sockaddr, bt_bdaddr) == 2,
	    "sockaddr: the user ABI is 16 bytes, bdaddr at 2 (no bt_len)");
	CHECK(BTABI_FROM_USER(&u, sizeof (u), &k) == 0, "sockaddr: user -> netbt");
	CHECK(k.bt_len == sizeof (k) && k.bt_family == 33 &&
	    memcmp(&k.bt_bdaddr, u.bt_bdaddr, 6) == 0 && k.bt_psm == 0x1001 &&
	    k.bt_channel == 7, "sockaddr: netbt fields");
	BTABI_TO_USER(&k, &v);
	CHECK(memcmp(&u, &v, sizeof (u)) == 0, "sockaddr: round trip");
	CHECK(BTABI_FROM_USER(&u, sizeof (u) - 1, &k) == EINVAL, "sockaddr: short is EINVAL");
	CHECK(BTABI_FROM_USER(&u, sizeof (struct sockaddr_storage), &k) == EINVAL,
	    "sockaddr: a sockaddr_storage length is EINVAL");
}

static void
test_gate(void)
{
	/* the fixture's reply: status 0, TLV 0x1c len 1 = 03 */
	uint8_t ok[] = { 0x0e, 0x07, 0x01, 0x05, 0xfc, 0x00, 0x1c, 0x01, 0x03 };
	uint8_t boot[] = { 0x0e, 0x07, 0x01, 0x05, 0xfc, 0x00, 0x1c, 0x01, 0x01 };
	uint8_t later[] = { 0x0e, 0x0d, 0x01, 0x05, 0xfc, 0x00, 0x10, 0x04, 1, 2, 3, 4,
	    0x1c, 0x01, 0x03 };
	uint8_t bad_status[] = { 0x0e, 0x07, 0x01, 0x05, 0xfc, 0x01, 0x1c, 0x01, 0x03 };
	uint8_t other_op[] = { 0x0e, 0x07, 0x01, 0x03, 0x0c, 0x00, 0x1c, 0x01, 0x03 };
	/* the image-type TLV's value byte lies one past the event's end (n = 8) */
	uint8_t overrun[] = { 0x0e, 0x06, 0x01, 0x05, 0xfc, 0x00, 0x1c, 0x01, 0x03 };

	CHECK(btabi_intel_img_type(ok, sizeof (ok)) == 3, "gate: operational");
	CHECK(btabi_intel_img_type(boot, sizeof (boot)) == 1, "gate: bootloader");
	CHECK(btabi_intel_img_type(later, sizeof (later)) == 3, "gate: type after another TLV");
	CHECK(btabi_intel_img_type(bad_status, sizeof (bad_status)) == -1, "gate: failed status");
	CHECK(btabi_intel_img_type(other_op, sizeof (other_op)) == -1, "gate: other opcode");
	CHECK(btabi_intel_img_type(overrun, sizeof (overrun) - 1) == -1, "gate: TLV past the end");
	CHECK(btabi_intel_img_type(ok, sizeof (ok) - 1) == -1, "gate: length byte disagrees");
}

static int
hexval(int c)
{
	if (c >= '0' && c <= '9')
		return (c - '0');
	if (c >= 'a' && c <= 'f')
		return (c - 'a' + 10);
	return (-1);
}

/* The E lines of one transcript, concatenated as the device sends them. */
static size_t
load_events(const char *path, uint8_t *buf, size_t size, int *nev)
{
	char line[1024], *h;
	size_t n = 0;
	FILE *f = fopen(path, "r");

	*nev = 0;
	if (f == NULL)
		return (0);
	while (fgets(line, sizeof (line), f) != NULL) {
		if (line[0] != 'E' || (h = strchr(line + 2, ' ')) == NULL)
			continue;
		for (h++; hexval(h[0]) >= 0 && hexval(h[1]) >= 0 && n < size; h += 2)
			buf[n++] = (uint8_t)(hexval(h[0]) << 4 | hexval(h[1]));
		(*nev)++;
	}
	fclose(f);
	return (n);
}

/* Feed the stream in pkt-byte packets, as ubt_evt_packet; count whole events back. */
static void
test_reassembly(const char *path, size_t pkt)
{
	static uint8_t in[65536], out[65536];
	uint8_t ev[258];
	struct ugen_evq q;
	size_t n, off, got = 0, full;
	int nev, seen = 0, r;
	char what[300];

	n = load_events(path, in, sizeof (in), &nev);
	snprintf(what, sizeof (what), "evq %s: transcript has events", path);
	CHECK(n > 0 && nev > 0, what);
	ugen_evq_init(&q);
	for (off = 0; off < n; off += pkt) {
		ugen_evq_push(&q, in + off, n - off < pkt ? n - off : pkt);
		while ((r = ugen_evq_pop(&q, ev, sizeof (ev), &full)) > 0) {
			memcpy(out + got, ev, r);
			got += r;
			seen++;
		}
	}
	snprintf(what, sizeof (what), "evq %s/%zu: %d of %d events, %zu of %zu bytes, in order",
	    path, pkt, seen, nev, got, n);
	CHECK(seen == nev && got == n && memcmp(in, out, n) == 0, what);
}

int
main(int argc, char **argv)
{
	int i;

	test_cv();
	test_sockaddr();
	test_gate();
	for (i = 1; i < argc; i++) {
		test_reassembly(argv[i], 64);	/* the AX211's wMaxPacketSize */
		test_reassembly(argv[i], 16);	/* a smaller one: more spans */
		test_reassembly(argv[i], 1);	/* every event passes through one-byte-short */
	}
	CHECK(argc > 1, "no transcripts given");
	printf("btabi selftest %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
	return (fails ? 1 : 0);
}
