/* SPDX-License-Identifier: MIT */
/*
 * <linux/refcount.h> for nouveau: refcount_t is OpenBSD's atomic_t, so the
 * mutex variant is OpenBSD's atomic_dec_and_mutex_lock() (drm_linux.c).
 */
#ifndef _NVK2_LINUX_REFCOUNT_H
#define _NVK2_LINUX_REFCOUNT_H
#include_next <linux/refcount.h>
#include <linux/mutex.h>

#define refcount_dec_and_mutex_lock(r, l)	atomic_dec_and_mutex_lock((r), (l))
#endif
