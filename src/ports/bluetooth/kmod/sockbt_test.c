/*
 * sockbt_test: tier T3 of bluetooth-phase1-plan.md 5, run as root on a host
 * with misc/netbt and socketmod/sockbt loaded and `soconfig 33 4 1 sockbt`
 * (solnix, new code). With no unit attached (EC2) it checks the socket
 * paths btconfig uses and the protocol table; on lixi with ubt0 attached,
 * SIOCNBTINFO names it instead (-u). Prints one line per check; exit 0 when
 * every check passes.
 *
 * Until btconfig is ported (plan P8), three actions make the same socket
 * calls `btconfig ubt0 up|down|inquiry` makes (btconfig.c, bt_dev.c):
 *   -U unit   SIOCSBTFLAGS with BTF_UP (hci_enable: the Intel gate, then the
 *             init sequence), then print the unit as SIOCGBTINFO reports it
 *   -D unit   the same with BTF_UP cleared
 *   -I unit   HCI_Inquiry (general LAP, 7 x 1.28 s, 10 responses) on a
 *             connected raw socket; print each responder's OUI and the count
 */
#include <errno.h>
#include <poll.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <netbt/bluetooth.h>
#include <netbt/hci.h>

#ifndef AF_BLUETOOTH
#define	AF_BLUETOOTH	33
#endif

/* the user ABI (kmod/btabi.h): NetBSD's sockaddr_bt without bt_len */
struct usa {
	sa_family_t	bt_family;
	uint8_t		bt_bdaddr[6];
	uint16_t	bt_psm;
	uint8_t		bt_channel;
	uint8_t		bt_zero[5];
};

static int fails;

static void
check(int ok, const char *what, int err)
{
	printf("%s: %s (errno %d %s)\n", ok ? "PASS" : "FAIL", what, err,
	    err ? strerror(err) : "-");
	if (!ok)
		fails++;
}

static int
unit_info(int s, const char *name, struct btreq *btr)
{
	memset(btr, 0, sizeof (*btr));
	(void) strlcpy(btr->btr_name, name, sizeof (btr->btr_name));
	return (ioctl(s, SIOCGBTINFO, btr));
}

static int
act_updown(int s, const char *name, int up)
{
	struct btreq btr;
	const uint8_t *a;

	if (unit_info(s, name, &btr) < 0) {
		printf("%s: SIOCGBTINFO: %s\n", name, strerror(errno));
		return (1);
	}
	btr.btr_flags = up ? (btr.btr_flags | BTF_UP) : (btr.btr_flags & ~BTF_UP);
	if (ioctl(s, SIOCSBTFLAGS, &btr) < 0) {
		printf("%s: SIOCSBTFLAGS %s: %s (errno %d)\n", name, up ? "up" : "down",
		    strerror(errno), errno);
		return (1);
	}
	(void) unit_info(s, name, &btr);
	a = btr.btr_bdaddr.b;
	printf("%s: bdaddr %02x:%02x:%02x:%02x:%02x:%02x flags 0x%04x%s, acl mtu %u x %u, "
	    "sco mtu %u x %u\n", name, a[5], a[4], a[3], a[2], a[1], a[0], btr.btr_flags,
	    (btr.btr_flags & BTF_UP) ? " UP" : "", btr.btr_acl_mtu, btr.btr_max_acl,
	    btr.btr_sco_mtu, btr.btr_max_sco);
	return (0);
}

/* the responder addresses in one inquiry result event; prints the OUI only */
static int
act_results(const uint8_t *ev, int n)
{
	int k, cnt = 0, step;

	switch (ev[0]) {
	case HCI_EVENT_INQUIRY_RESULT: step = 14; break;
	case HCI_EVENT_RSSI_RESULT: step = 14; break;
	case HCI_EVENT_EXTENDED_RESULT: step = 0; break;
	default: return (0);
	}
	cnt = step == 0 ? 1 : ev[2];
	for (k = 0; k < cnt && 3 + (step ? k * step : 0) + 6 <= n; k++) {
		const uint8_t *a = ev + 3 + (step ? k * step : 0);
		printf("  device: %02x:%02x:%02x:xx:xx:xx (event 0x%02x)\n", a[5], a[4],
		    a[3], ev[0]);
	}
	return (cnt);
}

static int
act_inquiry(int s, const char *name)
{
	uint8_t cmd[] = { HCI_CMD_PKT, 0x01, 0x04, 0x05, 0x33, 0x8b, 0x9e, 7, 10 };
	struct usa sa;
	struct btreq btr;
	struct hci_filter f;
	struct pollfd pfd = { s, POLLIN, 0 };
	uint8_t buf[300];
	int n, total = 0, left = 20000;

	if (unit_info(s, name, &btr) < 0 || !(btr.btr_flags & BTF_UP)) {
		printf("%s: not up (bring it up first: -U %s)\n", name, name);
		return (1);
	}
	memset(&sa, 0, sizeof (sa));
	sa.bt_family = AF_BLUETOOTH;
	memcpy(sa.bt_bdaddr, btr.btr_bdaddr.b, 6);
	memset(&f, 0, sizeof (f));
	hci_filter_set(HCI_EVENT_COMMAND_STATUS, &f);
	hci_filter_set(HCI_EVENT_INQUIRY_COMPL, &f);
	hci_filter_set(HCI_EVENT_INQUIRY_RESULT, &f);
	hci_filter_set(HCI_EVENT_RSSI_RESULT, &f);
	hci_filter_set(HCI_EVENT_EXTENDED_RESULT, &f);
	if (bind(s, (struct sockaddr *)&sa, sizeof (sa)) < 0 ||
	    connect(s, (struct sockaddr *)&sa, sizeof (sa)) < 0 ||
	    setsockopt(s, BTPROTO_HCI, SO_HCI_EVT_FILTER, &f, sizeof (f)) < 0 ||
	    write(s, cmd, sizeof (cmd)) != (ssize_t)sizeof (cmd)) {
		printf("%s: inquiry setup: %s (errno %d)\n", name, strerror(errno), errno);
		return (1);
	}
	printf("%s: inquiry: general LAP, 7 x 1.28 s, max 10 responses\n", name);
	while (left > 0 && poll(&pfd, 1, 500) >= 0) {
		left -= 500;
		if (!(pfd.revents & POLLIN) || (n = (int)recv(s, buf, sizeof (buf), 0)) < 4)
			continue;
		if (buf[1] == HCI_EVENT_COMMAND_STATUS && buf[3] != 0) {
			printf("%s: inquiry refused (status 0x%02x)\n", name, buf[3]);
			return (1);
		}
		if (buf[1] == HCI_EVENT_INQUIRY_COMPL) {
			printf("%s: inquiry complete, %d device(s)\n", name, total);
			return (total > 0 ? 0 : 5);
		}
		total += act_results(buf + 1, n - 1);
	}
	printf("%s: no Inquiry Complete within 20 s (%d results)\n", name, total);
	return (1);
}

int
main(int argc, char **argv)
{
	int unit = argc > 1 && strcmp(argv[1], "-u") == 0;
	struct usa sa;
	struct btreq btr;
	struct hci_filter f;
	socklen_t fl = sizeof (f);
	uint8_t cmd[] = { HCI_CMD_PKT, 0x01, 0x10, 0x00 };	/* Read_Local_Version */
	int s, r, e;

	if (argc == 3 && argv[1][0] == '-' && strchr("UDI", argv[1][1]) != NULL) {
		if ((s = socket(AF_BLUETOOTH, SOCK_RAW, BTPROTO_HCI)) < 0) {
			printf("socket: %s (is sockbt registered? soconfig -l)\n", strerror(errno));
			return (1);
		}
		return (argv[1][1] == 'I' ? act_inquiry(s, argv[2]) :
		    act_updown(s, argv[2], argv[1][1] == 'U'));
	}
	errno = 0;
	s = socket(AF_BLUETOOTH, SOCK_RAW, BTPROTO_HCI);
	check(s >= 0, "socket(33, SOCK_RAW, BTPROTO_HCI)", s < 0 ? errno : 0);
	if (s < 0)
		return (1);
	r = socket(AF_BLUETOOTH, SOCK_RAW, BTPROTO_L2CAP);
	check(r < 0 && errno == EPROTONOSUPPORT, "socket(33, SOCK_RAW, L2CAP) refused", errno);
	r = socket(AF_BLUETOOTH, SOCK_DGRAM, BTPROTO_HCI);
	e = errno;
	check(r < 0, "socket(33, SOCK_DGRAM, HCI) refused", e);

	memset(&sa, 0, sizeof (sa));
	sa.bt_family = AF_BLUETOOTH;
	r = bind(s, (struct sockaddr *)&sa, sizeof (sa) - 1);
	check(r < 0 && errno == EINVAL, "bind with a short sockaddr_bt -> EINVAL", errno);
	errno = 0;
	r = bind(s, (struct sockaddr *)&sa, sizeof (sa));
	check(r == 0, "bind(BDADDR_ANY) (promiscuous, as bt_devopen)", r ? errno : 0);

	errno = 0;
	r = getsockopt(s, BTPROTO_HCI, SO_HCI_EVT_FILTER, &f, &fl);
	check(r == 0 && fl == sizeof (f) && hci_filter_test(HCI_EVENT_COMMAND_COMPL, &f),
	    "getsockopt SO_HCI_EVT_FILTER (default: Command Complete set)", r ? errno : 0);
	hci_filter_set(HCI_EVENT_INQUIRY_RESULT, &f);
	errno = 0;
	r = setsockopt(s, BTPROTO_HCI, SO_HCI_EVT_FILTER, &f, sizeof (f));
	check(r == 0, "setsockopt SO_HCI_EVT_FILTER", r ? errno : 0);
	r = setsockopt(s, BTPROTO_HCI, SO_HCI_EVT_FILTER, &f, sizeof (f) - 1);
	check(r < 0 && errno == EINVAL, "setsockopt with a short filter -> EINVAL", errno);

	memset(&btr, 0, sizeof (btr));
	errno = 0;
	r = ioctl(s, SIOCNBTINFO, &btr);
	if (unit) {
		check(r == 0 && strncmp(btr.btr_name, "ubt", 3) == 0,
		    "SIOCNBTINFO names a ubt unit", r ? errno : 0);
		printf("unit %s flags 0x%04x\n", btr.btr_name, btr.btr_flags);
	} else {
		check(r < 0 && errno == ENXIO, "SIOCNBTINFO with no unit -> ENXIO", errno);
		strcpy(btr.btr_name, "ubt0");
		r = ioctl(s, SIOCGBTINFO, &btr);
		check(r < 0 && errno == ENXIO, "SIOCGBTINFO ubt0 with no unit -> ENXIO", errno);
		r = write(s, cmd, sizeof (cmd));
		check(r < 0 && errno == ENETDOWN, "send a command with no unit -> ENETDOWN", errno);
	}
	r = ioctl(s, _IOWR('b', 99, struct btreq), &btr);
	check(r < 0, "unknown 'b' ioctl refused", errno);
	check(close(s) == 0, "close", 0);
	printf("sockbt_test: %s (%d failures)\n", fails ? "FAIL" : "PASS", fails);
	return (fails ? 1 : 0);
}
