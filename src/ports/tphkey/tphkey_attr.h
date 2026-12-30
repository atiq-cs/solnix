/*
 * tphkey_attr.h -- the text attributes tphkey serves besides its evdev
 * node, and the HKEY argument layout behind them, as Linux thinkpad_acpi
 * has them:
 *
 *   /dev/leds/tpacpi::kbd_backlight/{brightness,max_brightness}
 *	(Linux /sys/class/leds/tpacpi::kbd_backlight), over HKEY.MLCG and
 *	HKEY.MLCS (kbdlight_get_level(), kbdlight_set_level()).
 *   /dev/power_supply/BAT0/charge_control_{start,end}_threshold
 *	(Linux /sys/class/power_supply/BAT0/...), over HKEY.BCTG/BCCS (start)
 *	and BCSG/BCSS (stop) (tpacpi_battery_get(), tpacpi_battery_set(),
 *	tpacpi_battery_store()).
 *
 * A read returns the value as sysfs does: decimal and a newline. A write
 * takes what sysfs's kstrtoul takes: decimal digits and at most one
 * trailing newline.
 *
 * Header-only, with no kernel or libc calls, so tphkey_attr_test.c checks
 * the same code the module runs. The parse and format helpers are
 * i915_backlight.h's (src/drm-port/i915), copied because the tphkey build
 * sees only src/ports.
 */
#ifndef _TPHKEY_ATTR_H
#define	_TPHKEY_ATTR_H

/* The attribute minors. 0 is the evdev node; clones start at 1 << 8. */
#define	TPHKEY_A_KBD		1u	/* leds: brightness */
#define	TPHKEY_A_KBD_MAX	2u	/* leds: max_brightness (read-only) */
#define	TPHKEY_A_START		3u	/* charge_control_start_threshold */
#define	TPHKEY_A_STOP		4u	/* charge_control_end_threshold */
#define	TPHKEY_A_IS(m)		((m) >= TPHKEY_A_KBD && (m) <= TPHKEY_A_STOP)

/* Room for any uint32_t in decimal, a newline and a NUL. */
#define	TPHKEY_TEXTMAX		12

/* The keyboard light: levels 0 (off), 1 and 2, as thinkpad_acpi's. */
#define	TPHKEY_KBD_MAX		2u
#define	TPHKEY_KBD_SUPPORTED	(1u << 9)	/* MLCG: has a backlight */

/*
 * The battery methods: bit 31 of every result flags an error; a get's
 * bit 8 says the threshold is supported and its low byte is the
 * percentage. A set's argument is the percentage in bits 0-7 and the
 * battery in bits 8-9. thinkpad_acpi addresses the primary battery (1)
 * unless the firmware reports individual addressing, which a one-battery
 * machine has no use for, so 1 is the only battery here.
 */
#define	TPHKEY_ACPI_ERR		(1u << 31)
#define	TPHKEY_BAT_SUPPORTED	(1u << 8)
#define	TPHKEY_BAT_PRIMARY	1u

/*
 * Parse a write of len bytes into *val. Returns 0, or EINVAL when the text
 * is empty, holds anything but digits and one trailing newline, or
 * overflows a uint32_t.
 */
static inline int
tphkey_parse(const char *buf, size_t len, uint32_t *val)
{
	uint64_t v = 0;
	size_t i;

	if (len > 0 && buf[len - 1] == '\n')
		len--;
	if (len == 0 || len > 10)
		return (EINVAL);
	for (i = 0; i < len; i++) {
		if (buf[i] < '0' || buf[i] > '9')
			return (EINVAL);
		v = v * 10 + (uint64_t)(buf[i] - '0');
	}
	if (v > 0xffffffffu)
		return (EINVAL);
	*val = (uint32_t)v;
	return (0);
}

/*
 * Format val as "<decimal>\n" into buf (TPHKEY_TEXTMAX bytes). Returns the
 * length, without a NUL.
 */
static inline size_t
tphkey_format(uint32_t val, char *buf)
{
	char tmp[TPHKEY_TEXTMAX];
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

/*
 * Decode MLCG's result into the level. Returns 0, EIO when the firmware
 * flags an error, or ENOTSUP when the machine has no keyboard backlight.
 */
static inline int
tphkey_kbd_decode(uint32_t ret, uint32_t *level)
{
	if ((ret & TPHKEY_ACPI_ERR) != 0)
		return (EIO);
	if ((ret & TPHKEY_KBD_SUPPORTED) == 0)
		return (ENOTSUP);
	*level = ret & 0x3;
	return (0);
}

/* MLCS's argument for level, or EINVAL above TPHKEY_KBD_MAX. */
static inline int
tphkey_kbd_encode(uint32_t level, uint32_t *arg)
{
	if (level > TPHKEY_KBD_MAX)
		return (EINVAL);
	*arg = level;
	return (0);
}

/*
 * Decode a BCTG (attr TPHKEY_A_START) or BCSG (TPHKEY_A_STOP) result into
 * a percentage. Returns 0, EIO on a firmware error, or ENOTSUP when the
 * battery has no such threshold. A stop of 0 is the firmware's default,
 * which charges to 100, so it reads as 100.
 */
static inline int
tphkey_bat_decode(uint32_t attr, uint32_t ret, uint32_t *pct)
{
	if ((ret & TPHKEY_ACPI_ERR) != 0)
		return (EIO);
	if ((ret & TPHKEY_BAT_SUPPORTED) == 0)
		return (ENOTSUP);
	*pct = ret & 0xff;
	if (attr == TPHKEY_A_STOP && *pct == 0)
		*pct = 100;
	return (0);
}

/*
 * The BCCS (start) or BCSS (stop) argument for pct, given other, the
 * current value of the other threshold. As thinkpad_acpi's store: a start
 * is 0-99 and no higher than the stop, a stop is 1-100 and no lower than
 * the start, else EINVAL. A stop of 100 goes to the firmware as 0, its
 * default.
 */
static inline int
tphkey_bat_encode(uint32_t attr, uint32_t pct, uint32_t other, uint32_t *arg)
{
	if (attr == TPHKEY_A_START) {
		if (pct > 99 || pct > other)
			return (EINVAL);
	} else {
		if (pct < 1 || pct > 100 || pct < other)
			return (EINVAL);
		if (pct == 100)
			pct = 0;
	}
#ifdef TPHKEY_ATTR_SABOTAGE
	/* negative control: the battery in BICS's bits 4-5, not bits 8-9 */
	*arg = pct | (TPHKEY_BAT_PRIMARY << 4);
#else
	*arg = pct | (TPHKEY_BAT_PRIMARY << 8);
#endif
	return (0);
}

#endif /* _TPHKEY_ATTR_H */
