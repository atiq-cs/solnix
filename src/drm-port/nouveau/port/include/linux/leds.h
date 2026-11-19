/* SPDX-License-Identifier: MIT */
/*
 * <linux/leds.h> for nouveau on illumos.  nouveau_led.h embeds a struct
 * led_classdev in struct nouveau_led, so the type must be complete; nouveau_led.c
 * (CONFIG_LEDS_CLASS, the GeForce logo LED) is not built, so no LED API is
 * declared.  MIT (src/drm-port).
 */
#ifndef _NVK1_LINUX_LEDS_H
#define _NVK1_LINUX_LEDS_H
struct led_classdev {
	const char	*name;
};
#endif
