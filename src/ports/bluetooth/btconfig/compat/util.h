/*
 * compat/util.h: the one NetBSD libutil function btconfig calls, snprintb(3)
 * (solnix, new code). The function itself is NetBSD's own, vendored in
 * upstream/libutil/snprintb.c.
 */
#ifndef _SOLNIX_BTCONFIG_UTIL_H
#define	_SOLNIX_BTCONFIG_UTIL_H

#include <stddef.h>
#include <stdint.h>

int snprintb(char *, size_t, const char *, uint64_t);
int snprintb_m(char *, size_t, const char *, uint64_t, size_t);

#endif	/* _SOLNIX_BTCONFIG_UTIL_H */
