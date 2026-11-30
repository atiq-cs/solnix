/*
 * compat/netbt/bluetooth.h: NetBSD's <netbt/bluetooth.h> for userland, with
 * the solnix socket address (solnix, new code; bluetooth-phase1-plan.md 2.6).
 *
 * The vendored header (../netbt/upstream/netbt/bluetooth.h) is included as
 * it is, with its struct sockaddr_bt renamed out of the way. NetBSD's starts
 * with a uint8_t bt_len, and illumos has no sa_len and a 16-bit sa_family_t,
 * so that layout comes out at 18 bytes here and the kernel refuses it
 * (kmod/btabi.h takes exactly 16). The struct below is the kernel's 16-byte
 * one. Its bt_len is the last pad byte, which the kernel never reads, so the
 * vendored callers' `sa.bt_len = sizeof(sa)` compiles and does no harm.
 * compat_test.c checks this layout against the kernel's own conversion.
 */
#ifndef _SOLNIX_BTCONFIG_NETBT_BLUETOOTH_H
#define	_SOLNIX_BTCONFIG_NETBT_BLUETOOTH_H

#define	sockaddr_bt	sockaddr_bt_netbsd
#include_next <netbt/bluetooth.h>
#undef	sockaddr_bt

struct sockaddr_bt {
	sa_family_t	bt_family;
	bdaddr_t	bt_bdaddr;
	uint16_t	bt_psm;
	uint8_t		bt_channel;
	uint8_t		bt_zero[4];
	uint8_t		bt_len;		/* the ABI's last pad byte: never read */
};

/* Not in the gate's <sys/socket.h> yet (plan 2.5); the kernel side uses the same number. */
#ifndef AF_BLUETOOTH
#define	AF_BLUETOOTH	33
#endif
#ifndef PF_BLUETOOTH
#define	PF_BLUETOOTH	AF_BLUETOOTH
#endif

#endif	/* _SOLNIX_BTCONFIG_NETBT_BLUETOOTH_H */
