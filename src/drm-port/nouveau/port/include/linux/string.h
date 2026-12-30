/* SPDX-License-Identifier: MIT */
/*
 * <linux/string.h> for nouveau: OpenBSD's, plus kstrndup() and the 2-argument
 * strscpy() Linux 6.8 added (the size is the destination array's).
 */
#ifndef _NVK2_LINUX_STRING_H
#define _NVK2_LINUX_STRING_H
#include_next <linux/string.h>

/* Body in port/nv_linux.c. */
extern char *kstrndup(const char *, size_t, gfp_t);

/*
 * strscpy(dst, src) or strscpy(dst, src, size).  The macro names itself in
 * its expansion, which the preprocessor does not expand again, so the
 * 3-argument form reaches OpenBSD's inline function unchanged.
 */
#define __nv_strscpy2(d, s)		strscpy((d), (s), sizeof (d))
#define __nv_strscpy3(d, s, n)		strscpy((d), (s), (n))
#define __nv_strscpy_sel(_1, _2, _3, f, ...)	f
#define strscpy(...)	\
	__nv_strscpy_sel(__VA_ARGS__, __nv_strscpy3, __nv_strscpy2, 0)(__VA_ARGS__)
#endif
