/* SPDX-License-Identifier: MIT */
/*
 * <linux/device.h> for nouveau on illumos: OpenBSD's header, with dev_info()
 * printing.  OpenBSD compiles dev_info() to nothing unless DRMDEBUG, which
 * hides every nvkm info line (the chipset, the VBIOS source and version, VRAM,
 * the GSP-RM version): what a first boot on new hardware is read from.
 * dev_dbg() stays empty; nouveau's debug level (CONFIG_NOUVEAU_DEBUG_DEFAULT 3)
 * filters it anyway.  MIT (src/drm-port).
 */
#ifndef _NVK3_LINUX_DEVICE_H
#define _NVK3_LINUX_DEVICE_H
#include_next <linux/device.h>
#ifndef DRMDEBUG
#define dev_info(dev, fmt, arg...)	printf("drm: " fmt, ## arg)
#endif
#endif
