/* SPDX-License-Identifier: MIT */
/*
 * <linux/hrtimer.h> for nouveau: schedule_hrtimeout(), the legacy fence wait's
 * sleep.  It sleeps on OpenBSD's schedule_timeout() (a cv_timedwait on
 * illumos), rounded up to one clock tick: never shorter than asked.
 */
#ifndef _NVK2_LINUX_HRTIMER_H
#define _NVK2_LINUX_HRTIMER_H
#include_next <linux/hrtimer.h>
#include <linux/ktime.h>
#include <linux/jiffies.h>

/* OpenBSD linux/sched.h declares it, but includes this header first. */
long schedule_timeout(long);

static inline int
schedule_hrtimeout(ktime_t *kt, int mode)
{
	long j = nsecs_to_jiffies(ktime_to_ns(*kt));

	(void)mode;
	(void) schedule_timeout(j > 0 ? j : 1);
	return (0);
}
#endif
