/*
 * compat/sys/cdefs.h: the NetBSD <sys/cdefs.h> names btconfig.c, bt_dev.c,
 * bluetooth.c and snprintb.c use (solnix, new code). illumos has no
 * <sys/cdefs.h>; its <sys/ccompile.h> already gives __packed and
 * __NORETURN.
 */
#ifndef _SOLNIX_BTCONFIG_SYS_CDEFS_H
#define	_SOLNIX_BTCONFIG_SYS_CDEFS_H

#include <sys/ccompile.h>
#include <stdint.h>

/* The ident strings are dropped; "struct __hack" swallows the trailing ';' (FreeBSD's __FBSDID trick). */
#define	__RCSID(s)	struct __hack
#define	__COPYRIGHT(s)	struct __hack

#define	__dead		__NORETURN
#define	__arraycount(a)	(sizeof (a) / sizeof ((a)[0]))

/*
 * NetBSD's bit-field macros, as btconfig's print_class() uses them: __BIT(n)
 * is bit n, __BITS(m, n) the mask of bits m..n (either order), and
 * __SHIFTOUT(x, mask) the field under mask shifted down to bit 0.
 */
#define	__BIT(n)	((uintmax_t)1 << (n))
#define	__BITS(m, n)	\
	((__BIT((m) > (n) ? (m) : (n)) - 1 + __BIT((m) > (n) ? (m) : (n))) & \
	~(__BIT((m) > (n) ? (n) : (m)) - 1))
#define	__SHIFTOUT(x, mask)	(((x) & (mask)) / ((mask) & ~((mask) - 1)))

#ifdef __cplusplus
#define	__BEGIN_DECLS	extern "C" {
#define	__END_DECLS	}
#else
#define	__BEGIN_DECLS
#define	__END_DECLS
#endif

#endif	/* _SOLNIX_BTCONFIG_SYS_CDEFS_H */
