/*
 * tphkey_map.c -- the ThinkPad HKEY event -> evdev key map, shared by the
 * tphkey driver and its userland test (tphkey_map_test.c).
 *
 * The table is Linux thinkpad_acpi's keymap_lenovo[] (thinkpad_acpi.c),
 * rewritten as HKEY event codes: thinkpad_acpi first folds the event into a
 * "scancode" (0x1001.. -> 0.., 0x1103.. -> 0x20 + .., 0x1300.. -> 0x34 + ..)
 * and then looks the scancode up. The fold exists there only to keep
 * userspace hwdb scancodes stable. Here the event code itself is the key.
 *
 * Linux masks the volume and mute events (0x1015-0x1017) off by default,
 * because the EC also sends them as keyboard scancodes. On the X1 Extreme
 * Gen 5 they come only as scancodes, so they are left out here. Leaving
 * them out keeps one press from becoming two keys. Fn+Space (0x1012) changes
 * the keyboard light inside the EC, and Linux sends no key for it, so it is
 * absent too.
 */
#include "tphkey_map.h"
#include "../touchpad/evdev/input-event-codes.h"

static const tphkey_map_t tphkey_map[] = {
	{ 0x1001, KEY_FN_F1 },
	{ 0x1002, KEY_COFFEE },			/* Fn+F2: screen lock */
	{ 0x1003, KEY_BATTERY },
	{ 0x1004, KEY_SLEEP },
	{ 0x1005, KEY_WLAN },			/* X1E Gen 5 F8: airplane */
	{ 0x1006, KEY_CAMERA },
	{ 0x1007, KEY_SWITCHVIDEOMODE },	/* X1E Gen 5 F7 */
	{ 0x1008, KEY_FN_F8 },
	{ 0x1009, KEY_FN_F9 },
	{ 0x100a, KEY_FN_F10 },
	{ 0x100b, KEY_FN_F11 },
	{ 0x100c, KEY_SUSPEND },
	{ 0x1010, KEY_BRIGHTNESSUP },		/* X1E Gen 5 F6 */
	{ 0x1011, KEY_BRIGHTNESSDOWN },		/* X1E Gen 5 F5 */
	{ 0x1014, KEY_ZOOM },
	{ 0x1018, KEY_VENDOR },
	{ 0x101b, KEY_MICMUTE },		/* X1E Gen 5 F4 */
	{ 0x101d, KEY_CONFIG },
	{ 0x101e, KEY_SEARCH },
	{ 0x101f, KEY_SCALE },
	{ 0x1020, KEY_FILE },
	{ 0x1104, KEY_BRIGHTNESS_MIN },		/* adaptive row */
	{ 0x1105, KEY_SELECTIVE_SCREENSHOT },
	{ 0x1106, KEY_XFER },
	{ 0x1108, KEY_VOICECOMMAND },
	{ 0x110e, KEY_CONFIG },
	{ 0x1110, KEY_REFRESH },
	{ 0x1111, KEY_BACK },
	{ 0x1311, KEY_BOOKMARKS },		/* X1E Gen 5 F12: star */
	{ 0x1312, KEY_SELECTIVE_SCREENSHOT },	/* Fn+PrtSc: snipping */
	{ 0x1313, KEY_CALC },
	{ 0x1314, KEY_BLUETOOTH },
	{ 0x1315, KEY_KEYBOARD },
	{ 0x1316, KEY_FN_RIGHT_SHIFT },
	{ 0x1317, KEY_NOTIFICATION_CENTER },	/* X1E Gen 5 F9 */
	{ 0x1318, KEY_PICKUP_PHONE },		/* X1E Gen 5 F10 */
	{ 0x1319, KEY_HANGUP_PHONE },		/* X1E Gen 5 F11 */
	{ 0x131d, KEY_VENDOR },
	{ 0x1320, KEY_LINK_PHONE },
	{ 0x1402, KEY_LINK_PHONE },
	{ 0x8036, KEY_PROG4 },			/* TrackPoint double tap */
};

#define	TPHKEY_NMAP	(sizeof (tphkey_map) / sizeof (tphkey_map[0]))

/*
 * The evdev key for HKEY event ev, or 0 when it is not a key (thermal,
 * dock, lid, and the like).
 */
int
tphkey_key(int ev)
{
	unsigned i;

	for (i = 0; i < TPHKEY_NMAP; i++) {
		if (tphkey_map[i].ev == ev)
			return (tphkey_map[i].key);
	}
	return (0);
}

/* Entry i of the table (for the EVIOCGBIT answer), or NULL past the end. */
const tphkey_map_t *
tphkey_map_entry(unsigned i)
{
	return (i < TPHKEY_NMAP ? &tphkey_map[i] : (const tphkey_map_t *)0);
}

/*
 * The firmware mask bits to open for the keys above. HKEY.MHKM(n, 1)
 * opens event 0x1000 + n for n in 1..32 (the DHKN word); 0x1001-0x1020
 * are the only maskable keys. The 0x13xx events sit behind DHKF, which
 * the X1E Gen 5 firmware opens by default (DHKF = 0x01FF0000).
 */
unsigned
tphkey_mask(void)
{
	unsigned i, m = 0;

	for (i = 0; i < TPHKEY_NMAP; i++) {
		int ev = tphkey_map[i].ev;

		if (ev >= 0x1001 && ev <= 0x1020)
			m |= 1U << (ev - 0x1001);
	}
	return (m);
}
