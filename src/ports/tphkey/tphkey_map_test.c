/*
 * tphkey_map_test.c -- check tphkey_map.c against the X1 Extreme Gen 5
 * keys (lixi DSDT _Qxx -> HKEY event) and Linux thinkpad_acpi's map.
 *   cc -I. -o tphkey_map_test tphkey_map_test.c tphkey_map.c && ./tphkey_map_test
 * Exit 0 = all checks passed.
 */
#include <stdio.h>
#include "tphkey_map.h"
#include "../touchpad/evdev/input-event-codes.h"

static int fails;
#define	CHECK(c, ...) do { if (!(c)) { fails++; printf("FAIL %s:%d: ", \
	__FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

int
main(void)
{
	/* Each X1E Gen 5 key that arrives as an HKEY event, and its evdev key. */
	static const struct { int ev, key; const char *what; } x1e[] = {
		{ 0x101b, KEY_MICMUTE, "F4 mic-mute (_Q6A)" },
		{ 0x1011, KEY_BRIGHTNESSDOWN, "F5 (_Q15)" },
		{ 0x1010, KEY_BRIGHTNESSUP, "F6 (_Q14)" },
		{ 0x1007, KEY_SWITCHVIDEOMODE, "F7 (_Q16)" },
		{ 0x1005, KEY_WLAN, "F8 (_Q64)" },
		{ 0x1317, KEY_NOTIFICATION_CENTER, "F9 (_Q78)" },
		{ 0x1318, KEY_PICKUP_PHONE, "F10 (_Q79)" },
		{ 0x1319, KEY_HANGUP_PHONE, "F11 (_Q7A)" },
		{ 0x1311, KEY_BOOKMARKS, "F12 (_Q62)" },
		{ 0x1312, KEY_SELECTIVE_SCREENSHOT, "Fn+PrtSc (_Q65)" },
		{ 0x1316, KEY_FN_RIGHT_SHIFT, "Fn+RShift (_Q71)" },
		{ 0x1014, KEY_ZOOM, "Fn+Space on older models (_Q63)" },
		{ 0x1018, KEY_VENDOR, "ThinkVantage (_Q19)" },
	};
	/* Events that must NOT become keys. */
	static const int notkey[] = {
		0x1012,			/* Fn+Space: the EC changes the kbd light */
		0x1015, 0x1016, 0x1017,	/* volume/mute: already PS/2 scancodes */
		0x1019, 0x101a,		/* _Q1C/_Q1D: no Linux key */
		0x131a,			/* AMT toggle: a mode, not a key */
		0x6011, 0x6012, 0x6021, 0x6022,	/* thermal alarms */
		0x6032, 0x6040, 0x6060, 0x7000, 0x5001, 0x5002, 0x4010,
		0, -1, 0x1000, 0x1021, 0x1300,
	};
	unsigned i, m;
	const tphkey_map_t *e;

	for (i = 0; i < sizeof (x1e) / sizeof (x1e[0]); i++)
		CHECK(tphkey_key(x1e[i].ev) == x1e[i].key, "%s: 0x%x -> %d, want %d",
		    x1e[i].what, x1e[i].ev, tphkey_key(x1e[i].ev), x1e[i].key);
	for (i = 0; i < sizeof (notkey) / sizeof (notkey[0]); i++)
		CHECK(tphkey_key(notkey[i]) == 0, "0x%x is a key (%d)",
		    notkey[i], tphkey_key(notkey[i]));

	/* Every entry: a real key code, no duplicate event. */
	for (i = 0; (e = tphkey_map_entry(i)) != NULL; i++) {
		unsigned j;

		CHECK(e->key > 0 && e->key <= KEY_MAX, "entry %u key %d", i, e->key);
		for (j = 0; j < i; j++)
			CHECK(tphkey_map_entry(j)->ev != e->ev, "0x%x twice", e->ev);
	}
	CHECK(i >= 30, "only %u entries", i);

	/*
	 * The MHKM mask: bit n-1 opens 0x1000 + n. It must open F4-F8's events
	 * and must not open the volume keys (they would arrive twice), the
	 * kbd-light event, or bit 2 (MHKM refuses 0x1003's bit: 0xFFFFFFFB).
	 */
	m = tphkey_mask();
	CHECK(m & (1U << 26), "0x101b (mic-mute) not unmasked: 0x%x", m);
	CHECK(m & (1U << 15) && m & (1U << 16), "brightness not unmasked: 0x%x", m);
	CHECK(m & (1U << 6) && m & (1U << 4), "F7/F8 not unmasked: 0x%x", m);
	CHECK(!(m & (7U << 20)), "volume/mute unmasked: 0x%x", m);
	CHECK(!(m & (1U << 17)), "0x1012 unmasked: 0x%x", m);
	m &= 0xFFFFFFFBU;
	CHECK(m != 0, "empty mask");

	if (fails == 0)
		printf("tphkey_map_test: all checks passed (%u entries, mask 0x%08x)\n",
		    i, tphkey_mask());
	return (fails != 0);
}
