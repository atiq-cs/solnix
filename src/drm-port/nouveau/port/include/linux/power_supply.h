/* SPDX-License-Identifier: MIT */
/*
 * <linux/power_supply.h> for nouveau on illumos, in place of OpenBSD's (which
 * reads its apm hw_power variable).  The body (port/nv_illumos.c) asks the ACPI
 * AC adapters' _PSR, as illumos's acpi_drv does.  MIT (src/drm-port).
 */
#ifndef _LINUX_POWER_SUPPLY_H
#define _LINUX_POWER_SUPPLY_H
extern int power_supply_is_system_supplied(void);
#endif
