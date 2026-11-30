/*
 * compat_test: the compat layer btconfig and libbluetooth build on (solnix,
 * new code). Each check prints PASS or FAIL; exit 0 only if all pass.
 * negative-controls.sh breaks each piece in turn and requires a FAIL.
 *
 *  * sockaddr_bt (compat/netbt/bluetooth.h): 16 bytes, laid out as the
 *    kernel's user ABI (kmod/btabi.h), and the kernel's own conversion
 *    (BTABI_FROM_USER, the code sockbt runs) reads the address libbluetooth
 *    writes, with bt_len set as the vendored callers set it.
 *  * kqueue/kevent over event ports (compat/kevent.c), through the vendored
 *    bt_devrecv(): a timeout is ETIMEDOUT, a whole event packet is returned,
 *    a short one is EIO. bt_devsend() writes the H4 command it was given.
 *  * __BIT/__BITS/__SHIFTOUT and le16dec (compat/sys/cdefs.h, endian.h) on the values
 *    btconfig decodes, and snprintb (vendored) on btconfig's flags format.
 */
/* first, as in the NetBSD sources: bluetooth.h uses __BEGIN_DECLS without including it */
#include <sys/cdefs.h>
#include <errno.h>
#include <stddef.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/socket.h>
#include <bluetooth.h>
#include <util.h>
#include "btabi.h"

static int fails;

static void
check(int ok, const char *what)
{
	printf("%s: %s\n", ok ? "PASS" : "FAIL", what);
	if (!ok)
		fails++;
}

static void
test_sockaddr(void)
{
	struct sockaddr_bt sa;
	struct sockaddr_bt_netbsd k;	/* netbt's own, as the kernel sees it */
	bdaddr_t a = { { 0x39, 0x53, 0x00, 0x5e, 0x00, 0x00 } };

	check(sizeof (sa) == sizeof (struct btabi_sockaddr), "sockaddr_bt is the ABI's 16 bytes");
	check(offsetof(struct sockaddr_bt, bt_bdaddr) == offsetof(struct btabi_sockaddr, bt_bdaddr) &&
	    offsetof(struct sockaddr_bt, bt_psm) == offsetof(struct btabi_sockaddr, bt_psm) &&
	    offsetof(struct sockaddr_bt, bt_channel) == offsetof(struct btabi_sockaddr, bt_channel),
	    "sockaddr_bt field offsets match the ABI");
	check(sizeof (struct sockaddr_bt_netbsd) == 18, "NetBSD's layout would be 18 bytes here");
	/* the way bt_devopen and btconfig's set_unit fill one */
	memset(&sa, 0, sizeof (sa));
	sa.bt_len = sizeof (sa);
	sa.bt_family = AF_BLUETOOTH;
	bdaddr_copy(&sa.bt_bdaddr, &a);
	sa.bt_psm = 0x1234;
	check(BTABI_FROM_USER((struct btabi_sockaddr *)&sa, sizeof (sa), &k) == 0 &&
	    k.bt_family == AF_BLUETOOTH && bdaddr_same(&k.bt_bdaddr, &a) && k.bt_psm == 0x1234,
	    "the kernel's conversion reads libbluetooth's address");
	check(AF_BLUETOOTH == 33 && PF_BLUETOOTH == AF_BLUETOOTH, "AF_BLUETOOTH 33 (sock2path 33 4 1)");
}

static void
test_devrecv(void)
{
	static const uint8_t ok[] = { HCI_EVENT_PKT, 0x0e, 0x04, 0x01, 0x03, 0x0c, 0x00 };
	static const uint8_t shortev[] = { HCI_EVENT_PKT, 0x0e, 0x05, 0x01, 0x03, 0x0c, 0x00 };
	uint8_t buf[HCI_EVENT_PKT_SIZE];
	int sv[2], s;
	ssize_t n;

	if (socketpair(AF_UNIX, SOCK_DGRAM, 0, sv) != 0) {
		check(0, "socketpair");
		return;
	}
	s = sv[0];
	/* nonblocking: a kevent that reported readiness falsely makes recv fail, not hang */
	(void) fcntl(s, F_SETFL, O_NONBLOCK);
	errno = 0;
	n = bt_devrecv(s, buf, sizeof (buf), 0);
	check(n == -1 && errno == ETIMEDOUT, "bt_devrecv on an idle socket: ETIMEDOUT");
	errno = 0;
	n = bt_devrecv(s, buf, sizeof (buf), 1);
	check(n == -1 && errno == ETIMEDOUT, "bt_devrecv 1 s timeout: ETIMEDOUT");
	(void) write(sv[1], ok, sizeof (ok));
	n = bt_devrecv(s, buf, sizeof (buf), 1);
	check(n == (ssize_t)sizeof (ok) && memcmp(buf, ok, sizeof (ok)) == 0,
	    "bt_devrecv returns a whole event packet");
	(void) write(sv[1], shortev, sizeof (shortev));
	errno = 0;
	n = bt_devrecv(s, buf, sizeof (buf), 1);
	check(n == -1 && errno == EIO, "bt_devrecv refuses a short event: EIO");
	n = bt_devsend(sv[1], HCI_CMD_READ_LOCAL_NAME, NULL, 0);
	check(n == 4 && recv(s, buf, sizeof (buf), 0) == 4 && buf[0] == HCI_CMD_PKT &&
	    buf[1] == 0x14 && buf[2] == 0x0c && buf[3] == 0, "bt_devsend writes 01 14 0c 00");
	(void) close(sv[0]);
	(void) close(sv[1]);
}

static void
test_bits(void)
{
	static const uint8_t le[] = { 0x34, 0x12 };
	uint32_t class = 0x5a020c;	/* phone/smartphone, the fixture's first device */
	char buf[256];
	bdaddr_t a;

	check(__BITS(0, 1) == 0x3 && __BITS(2, 7) == 0xfc && __BITS(8, 12) == 0x1f00 &&
	    __BITS(12, 8) == 0x1f00 && __BIT(23) == 0x800000, "__BIT/__BITS masks");
	check(__SHIFTOUT(class, __BITS(8, 12)) == 0x02 && __SHIFTOUT(class, __BITS(2, 7)) == 0x03 &&
	    __SHIFTOUT(class, __BITS(0, 1)) == 0, "__SHIFTOUT on a class of device");
	check(le16dec(le) == 0x1234, "le16dec");
	(void) snprintb(buf, sizeof (buf), "\20\001UP\002RUNNING\003XMIT_CMD", 0x3);
	check(strcmp(buf, "0x3<UP,RUNNING>") == 0, "snprintb on btconfig's flags format");
	check(bt_aton("00:00:5e:00:53:39", &a) == 1 && a.b[0] == 0x39 && a.b[5] == 0x00 &&
	    strcmp(bt_ntoa(&a, NULL), "00:00:5e:00:53:39") == 0, "bt_aton/bt_ntoa round trip");
}

int
main(void)
{
	test_sockaddr();
	test_devrecv();
	test_bits();
	printf("compat_test: %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
	return (fails != 0);
}
