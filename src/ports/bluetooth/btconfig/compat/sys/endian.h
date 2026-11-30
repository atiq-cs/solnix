/*
 * compat/sys/endian.h: NetBSD <sys/endian.h> for libbluetooth and btconfig
 * (solnix, new code). illumos <endian.h> has htole16() and le16toh(); the
 * NetBSD byte-stream decoder le16dec() is added here.
 */
#ifndef _SOLNIX_BTCONFIG_SYS_ENDIAN_H
#define	_SOLNIX_BTCONFIG_SYS_ENDIAN_H

#include <stdint.h>
#include <endian.h>

/* Decode a little-endian 16-bit value from a byte stream of any alignment. */
static inline uint16_t
le16dec(const void *buf)
{
	const uint8_t *p = buf;

	return ((uint16_t)(p[0] | (p[1] << 8)));
}

#endif	/* _SOLNIX_BTCONFIG_SYS_ENDIAN_H */
