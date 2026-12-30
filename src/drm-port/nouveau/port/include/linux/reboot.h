/* SPDX-License-Identifier: MIT */
/*
 * <linux/reboot.h> for nouveau on illumos.  OpenBSD's version calls its own
 * reboot(9), which does not exist here.  nouveau uses only orderly_poweroff(),
 * from the pre-GSP therm subdev's critical-temperature path; it needs an illumos
 * body (N1c).
 */
#ifndef _NVK1_LINUX_REBOOT_H
#define _NVK1_LINUX_REBOOT_H
extern void orderly_poweroff(bool force);
#endif
