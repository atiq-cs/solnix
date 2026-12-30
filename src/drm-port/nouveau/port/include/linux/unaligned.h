/* SPDX-License-Identifier: MIT */
/*
 * <linux/unaligned.h> for nouveau: the 16-bit little-endian load the VBIOS and
 * MXM parsers use.  x86 loads unaligned words directly, as lemtoh32 does.
 */
#ifndef _NVK2_LINUX_UNALIGNED_H
#define _NVK2_LINUX_UNALIGNED_H
#include_next <linux/unaligned.h>

#ifndef get_unaligned_le16
#define get_unaligned_le16(p)	lemtoh16(p)
#endif
#endif
