/*
 * btabi.h: pure functions shared by the kernel modules and their userland
 * tests (solnix, new code). No kernel or libc calls, so the same file is
 * compiled in both and the test exercises the code the kernel runs.
 *
 * * btabi_cv_rv: illumos cv_reltimedwait_sig's result as NetBSD
 *   cv_timedwait_sig's (bluetooth-phase1-plan.md 2.3).
 * * struct btabi_sockaddr: the userland sockaddr_bt (plan 2.6: NetBSD's without
 *   bt_len, since illumos has no sa_len and a 16-bit sa_family_t), and the
 *   conversions to and from netbt's own, done at the socket boundary so the
 *   vendored files stay unmodified.
 * * btabi_intel_img_type: the image type in an Intel Read Version (0xfc05)
 *   Command Complete, the TLV walk of FreeBSD iwmbt_parse_tlv reimplemented
 *   (no code copied); the bootloader gate (plan 0.3).
 */
#ifndef _SOLNIX_BTABI_H
#define	_SOLNIX_BTABI_H

#define	BTABI_EWOULDBLOCK_IS	EWOULDBLOCK	/* named so the test can see the mapping */

static inline int
btabi_cv_rv(long r)
{
	if (r > 0)
		return (0);		/* woken: time left */
	if (r == -1)
		return (EWOULDBLOCK);	/* timed out */
	return (EINTR);			/* 0: a signal */
}

struct btabi_sockaddr {
	sa_family_t	bt_family;
	uint8_t		bt_bdaddr[6];
	uint16_t	bt_psm;
	uint8_t		bt_channel;
	uint8_t		bt_zero[5];
};

/* user -> netbt; EINVAL unless the length is exactly the ABI's (as NetBSD checks bt_len) */
#define	BTABI_FROM_USER(u, ulen, k) (						\
	(ulen) != sizeof (struct btabi_sockaddr) ? EINVAL :			\
	(memset((k), 0, sizeof (*(k))),						\
	(k)->bt_len = sizeof (*(k)),						\
	(k)->bt_family = (u)->bt_family,					\
	memcpy(&(k)->bt_bdaddr, (u)->bt_bdaddr, 6),				\
	(k)->bt_psm = (u)->bt_psm,						\
	(k)->bt_channel = (u)->bt_channel, 0))

#define	BTABI_TO_USER(k, u) (							\
	memset((u), 0, sizeof (*(u))),						\
	(u)->bt_family = (k)->bt_family,					\
	memcpy((u)->bt_bdaddr, &(k)->bt_bdaddr, 6),				\
	(u)->bt_psm = (k)->bt_psm,						\
	(u)->bt_channel = (k)->bt_channel)

#define	BTABI_TLV_IMAGE_TYPE	0x1c

/*
 * ev = one HCI event (code, length, params). Returns the image type, or -1 if
 * ev is not a well-formed, successful Command Complete for 0xfc05 carrying it.
 */
static inline int
btabi_intel_img_type(const uint8_t *ev, size_t n)
{
	size_t i, end;

	if (n < 6 || ev[0] != 0x0e || n != (size_t)2 + ev[1] ||
	    ev[3] != 0x05 || ev[4] != 0xfc || ev[5] != 0x00)
		return (-1);
	end = n;
	for (i = 6; i + 2 <= end; i += (size_t)2 + ev[i + 1]) {
		if (i + 2 + ev[i + 1] > end)
			return (-1);
		if (ev[i] == BTABI_TLV_IMAGE_TYPE && ev[i + 1] == 1)
			return (ev[i + 2]);
	}
	return (-1);
}

#endif	/* _SOLNIX_BTABI_H */
