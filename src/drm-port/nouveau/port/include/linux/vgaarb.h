/* SPDX-License-Identifier: MIT */
/*
 * <linux/vgaarb.h> for nouveau: the VGA resource bits Linux's arbiter defines.
 * OpenBSD's vga_client_register() is a no-op (no arbiter), as illumos has none.
 */
#ifndef _NVK2_LINUX_VGAARB_H
#define _NVK2_LINUX_VGAARB_H
#include_next <linux/vgaarb.h>

#ifndef VGA_RSRC_LEGACY_MEM
#define VGA_RSRC_LEGACY_MEM	0x02
#endif
#define VGA_RSRC_NORMAL_IO	0x04
#define VGA_RSRC_NORMAL_MEM	0x08
#endif
