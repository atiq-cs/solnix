/*
 * polltest <unit>: sockbt's receive path wakes poll(2) (solnix, new code).
 * Root, with misc/netbt, socketmod/sockbt (33 4 1) and misc/btfx loaded,
 * and <unit> a btfx unit that is down. fixture-test.sh runs it.
 *
 * netbt queues a packet on a raw HCI socket only from hci_mtap(), which
 * needs a unit, so the unit here is btfx (no hardware). The test:
 *  1. An empty socket is not readable: poll(POLLIN|POLLRDNORM, 0) is 0.
 *  2. The socket is bound to BDADDR_ANY (bt_devopen(NULL): promiscuous),
 *     then the unit is brought up, so netbt queues the init sequence's
 *     Command Complete events on it. poll(POLLIN, 1000) must return 1 with
 *     POLLIN in under a second, and recv() must return an HCI event.
 * Then the unit goes down again. Exit 0 only if both pass.
 *
 * Both checks fail with a sockbt whose sd_poll is sock_poll_notsupp:
 * sockfs ORs its EOPNOTSUPP (0x7a) into revents, which hides queued data
 * from POLLIN and reports POLLRDNORM on an empty socket.
 */
#include <sys/cdefs.h>
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/time.h>
#include <bluetooth.h>

static int fails;

static void
check(int ok, const char *what)
{
	printf("%s: %s\n", ok ? "PASS" : "FAIL", what);
	if (!ok)
		fails++;
}

static int
set_up(const char *unit, int up)
{
	struct btreq btr;
	int c, r;

	if ((c = socket(PF_BLUETOOTH, SOCK_RAW, BTPROTO_HCI)) < 0)
		return (-1);
	memset(&btr, 0, sizeof (btr));
	(void) strlcpy(btr.btr_name, unit, sizeof (btr.btr_name));
	if ((r = ioctl(c, SIOCGBTINFO, &btr)) == 0) {
		btr.btr_flags = up ? (btr.btr_flags | BTF_UP) : (btr.btr_flags & ~BTF_UP);
		r = ioctl(c, SIOCSBTFLAGS, &btr);
	}
	if (r < 0)
		printf("%s: SIOCSBTFLAGS %s: %s\n", unit, up ? "up" : "down", strerror(errno));
	(void) close(c);
	return (r);
}

int
main(int argc, char **argv)
{
	struct pollfd p;
	uint8_t buf[HCI_EVENT_PKT_SIZE];
	hrtime_t t0, ms;
	ssize_t n;
	int r, s;

	if (argc != 2) {
		fprintf(stderr, "usage: polltest <btfx unit>\n");
		return (2);
	}
	if ((s = bt_devopen(NULL, 0)) < 0) {
		printf("FAIL: bt_devopen(NULL): %s\n", strerror(errno));
		return (1);
	}
	p.fd = s;
	p.events = POLLIN | POLLRDNORM;
	p.revents = 0;
	r = poll(&p, 1, 0);
	printf("empty socket: poll -> %d revents 0x%x\n", r, p.revents);
	check(r == 0 && p.revents == 0, "an empty socket is not readable");

	if (set_up(argv[1], 1) < 0) {
		printf("FAIL: %s up\n", argv[1]);
		return (1);
	}
	p.events = POLLIN;
	p.revents = 0;
	t0 = gethrtime();
	r = poll(&p, 1, 1000);
	ms = (gethrtime() - t0) / 1000000;
	printf("after up: poll -> %d revents 0x%x in %lld ms\n", r, p.revents, (long long)ms);
	check(r == 1 && (p.revents & POLLIN) && ms < 1000, "queued events wake poll(POLLIN) within 1 s");
	n = recv(s, buf, sizeof (buf), MSG_DONTWAIT);
	check(n >= 3 && buf[0] == HCI_EVENT_PKT && n == 3 + buf[2], "recv returns a whole HCI event");
	(void) set_up(argv[1], 0);
	(void) close(s);
	printf("polltest: %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
	return (fails != 0);
}
