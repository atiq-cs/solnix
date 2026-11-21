/*
 * i915_backlight.h -- the text format of the backlight nodes
 * (/dev/backlight/intel_backlight/{brightness,max_brightness,
 * actual_brightness}), solnix's /sys/class/backlight/intel_backlight.
 *
 * A read returns the value as Linux's sysfs attribute does: decimal and a
 * newline. A write to brightness takes what Linux's brightness_store takes
 * (kstrtoul base 10): decimal digits, optionally followed by one newline,
 * nothing else, and a value above max_brightness is EINVAL.
 *
 * Header-only, with no kernel or libc calls, so test/test_backlight.c checks
 * the same code the module runs.
 */
#ifndef _I915_BACKLIGHT_H
#define _I915_BACKLIGHT_H

/* The three attributes, in minor-number order (I915_IL_BL + attr). */
#define	I915_BL_BRIGHTNESS	0u
#define	I915_BL_MAX		1u
#define	I915_BL_ACTUAL		2u
#define	I915_BL_NATTR		3u

/* Room for any uint32_t in decimal, a newline and a NUL. */
#define	I915_BL_TEXTMAX		12

/*
 * Parse a write of len bytes into *val. Returns 0, or EINVAL when the text
 * is empty, holds anything but digits and one trailing newline, overflows a
 * uint32_t, or names a value above max.
 */
static inline int
i915_bl_parse(const char *buf, size_t len, uint32_t max, uint32_t *val)
{
	uint64_t v = 0;
	size_t i;

	if (len > 0 && buf[len - 1] == '\n')
		len--;
#ifdef I915_BL_SABOTAGE
	/* negative control: accept a value above max */
	max = UINT32_MAX;
#endif
	if (len == 0 || len > 10)
		return (EINVAL);
	for (i = 0; i < len; i++) {
		if (buf[i] < '0' || buf[i] > '9')
			return (EINVAL);
		v = v * 10 + (uint64_t)(buf[i] - '0');
	}
	if (v > max)
		return (EINVAL);
	*val = (uint32_t)v;
	return (0);
}

/*
 * Format val as "<decimal>\n" into buf (I915_BL_TEXTMAX bytes). Returns the
 * length, without a NUL.
 */
static inline size_t
i915_bl_format(uint32_t val, char *buf)
{
	char tmp[I915_BL_TEXTMAX];
	size_t n = 0, i;

	do {
		tmp[n++] = (char)('0' + val % 10);
		val /= 10;
	} while (val != 0);
	for (i = 0; i < n; i++)
		buf[i] = tmp[n - 1 - i];
	buf[n++] = '\n';
	return (n);
}

#endif /* _I915_BACKLIGHT_H */
