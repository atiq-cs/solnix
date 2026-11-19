/* SPDX-License-Identifier: MIT */
/*
 * <linux/rcupdate.h> for nouveau: unrcu_pointer().  obsd-norcu.patch makes
 * __rcu pointers plain pointers, so dropping the annotation is the identity.
 */
#ifndef _NVK2_LINUX_RCUPDATE_H
#define _NVK2_LINUX_RCUPDATE_H
#include_next <linux/rcupdate.h>

#define unrcu_pointer(p)	(p)
#endif
