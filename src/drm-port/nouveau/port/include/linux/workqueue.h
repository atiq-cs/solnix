/* SPDX-License-Identifier: MIT */
/*
 * <linux/workqueue.h> for nouveau: Linux's alloc_workqueue() takes a printf
 * format and its arguments; OpenBSD's takes a fixed name.  The format string
 * itself becomes the taskq name (nouveau's formats only add a pid), and
 * max_active is the bound Linux's WQ_MAX_ACTIVE names.
 */
#ifndef _NVK2_LINUX_WORKQUEUE_H
#define _NVK2_LINUX_WORKQUEUE_H
#include_next <linux/workqueue.h>

#ifndef WQ_MAX_ACTIVE
#define WQ_MAX_ACTIVE		512
#endif
#define alloc_workqueue(fmt, flags, max, ...)	alloc_workqueue((fmt), (flags), (max))
#endif
