/* SPDX-License-Identifier: MIT */
/*
 * <linux/overflow.h> for nouveau: array3_size(), saturating at SIZE_MAX on
 * overflow as Linux's does, so an oversized allocation fails instead of
 * succeeding short.
 */
#ifndef _NVK2_LINUX_OVERFLOW_H
#define _NVK2_LINUX_OVERFLOW_H
#include_next <linux/overflow.h>

static inline size_t
array3_size(size_t a, size_t b, size_t c)
{
	size_t r;

	if (__builtin_mul_overflow(a, b, &r) || __builtin_mul_overflow(r, c, &r))
		return (SIZE_MAX);
	return (r);
}
#endif
