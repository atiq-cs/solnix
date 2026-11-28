/*
 * tphkey_attr_test.c -- check tphkey_attr.h, the text format and the HKEY
 * argument layout of tphkey's keyboard-light and charge-threshold nodes,
 * against Linux thinkpad_acpi (kbdlight_*, tpacpi_battery_*).
 *   cc -I. -o tphkey_attr_test tphkey_attr_test.c && ./tphkey_attr_test
 *   cc -DTPHKEY_ATTR_SABOTAGE ...   # negative control: must FAIL
 * Exit 0 = all checks passed.
 */
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "tphkey_attr.h"

static int fails;
#define	CHECK(c, ...) do { if (!(c)) { fails++; printf("FAIL %s:%d: ", \
	__FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

/* parse(text) == want_err, and on success the value */
static void
parse(const char *text, int want_err, uint32_t want)
{
	uint32_t v = 0xdead;
	int e = tphkey_parse(text, strlen(text), &v);

	CHECK(e == want_err, "parse \"%s\": err %d, want %d", text, e, want_err);
	if (e == 0 && want_err == 0)
		CHECK(v == want, "parse \"%s\": %u, want %u", text, v, want);
}

static void
check_text(void)
{
	char buf[TPHKEY_TEXTMAX];
	size_t n;

	parse("80", 0, 80);
	parse("80\n", 0, 80);
	parse("0\n", 0, 0);
	parse("4294967295", 0, 4294967295u);
	parse("", EINVAL, 0);
	parse("\n", EINVAL, 0);
	parse("80\n\n", EINVAL, 0);
	parse(" 80", EINVAL, 0);
	parse("-1", EINVAL, 0);
	parse("8a", EINVAL, 0);
	parse("4294967296", EINVAL, 0);
	parse("12345678901", EINVAL, 0);

	n = tphkey_format(0, buf);
	CHECK(n == 2 && memcmp(buf, "0\n", 2) == 0, "format 0");
	n = tphkey_format(100, buf);
	CHECK(n == 4 && memcmp(buf, "100\n", 4) == 0, "format 100");
	n = tphkey_format(4294967295u, buf);
	CHECK(n == 11 && memcmp(buf, "4294967295\n", 11) == 0, "format max");
}

/*
 * MLCG: thinkpad_acpi's kbdlight_is_supported() comment lists the replies
 * of machines with a backlight (bit 9 set, level in bits 0-1) and without.
 */
static void
check_kbd(void)
{
	uint32_t lv = 9, arg = 9;

	CHECK(tphkey_kbd_decode(0x50200 | 2, &lv) == 0 && lv == 2,
	    "X1 Carbon 3 reply, level 2: %u", lv);
	CHECK(tphkey_kbd_decode(0xd1200 | 1, &lv) == 0 && lv == 1,
	    "x230 (backlit) reply, level 1: %u", lv);
	CHECK(tphkey_kbd_decode(0x50200, &lv) == 0 && lv == 0, "level 0");
	CHECK(tphkey_kbd_decode(0xa1000, &lv) == ENOTSUP,
	    "x230 (no light) reply must be unsupported");
	CHECK(tphkey_kbd_decode(0xb1000, &lv) == ENOTSUP, "E430 reply");
	CHECK(tphkey_kbd_decode(0, &lv) == ENOTSUP, "E450 reply (0)");
	CHECK(tphkey_kbd_decode(0x80000200u, &lv) == EIO, "error bit");

	CHECK(tphkey_kbd_encode(0, &arg) == 0 && arg == 0, "MLCS(0)");
	CHECK(tphkey_kbd_encode(2, &arg) == 0 && arg == 2, "MLCS(2)");
	CHECK(tphkey_kbd_encode(3, &arg) == EINVAL, "level 3 above max");
}

/*
 * BCTG/BCSG and BCCS/BCSS: the result and argument layouts of
 * tpacpi_battery_probe(), _get(), _set() and _store().
 */
static void
check_bat(void)
{
	uint32_t p = 0, a = 0;

	/* get: bit 8 supported, low byte the value; stop 0 reads as 100 */
	CHECK(tphkey_bat_decode(TPHKEY_A_START, 0x100 | 75, &p) == 0 && p == 75,
	    "start 75: %u", p);
	CHECK(tphkey_bat_decode(TPHKEY_A_STOP, 0x100 | 80, &p) == 0 && p == 80,
	    "stop 80: %u", p);
	CHECK(tphkey_bat_decode(TPHKEY_A_STOP, 0x100, &p) == 0 && p == 100,
	    "stop 0 (firmware default) reads 100: %u", p);
	CHECK(tphkey_bat_decode(TPHKEY_A_START, 0x100, &p) == 0 && p == 0,
	    "start 0 stays 0: %u", p);
	CHECK(tphkey_bat_decode(TPHKEY_A_START, 0x300 | 40, &p) == 0 && p == 40,
	    "bit 9 (individual addressing) ignored: %u", p);
	CHECK(tphkey_bat_decode(TPHKEY_A_START, 75, &p) == ENOTSUP,
	    "no bit 8: unsupported");
	CHECK(tphkey_bat_decode(TPHKEY_A_STOP, 0x80000100u, &p) == EIO,
	    "error bit");

	/* set: value in bits 0-7, battery 1 in bits 8-9 */
	CHECK(tphkey_bat_encode(TPHKEY_A_START, 75, 80, &a) == 0 && a == 0x14b,
	    "BCCS(75) = 0x14b: 0x%x", a);
	CHECK(tphkey_bat_encode(TPHKEY_A_STOP, 80, 75, &a) == 0 && a == 0x150,
	    "BCSS(80) = 0x150: 0x%x", a);
	CHECK(tphkey_bat_encode(TPHKEY_A_STOP, 100, 0, &a) == 0 && a == 0x100,
	    "BCSS(100) goes as 0 (default): 0x%x", a);
	CHECK(tphkey_bat_encode(TPHKEY_A_START, 0, 100, &a) == 0 && a == 0x100,
	    "BCCS(0): 0x%x", a);
	CHECK(tphkey_bat_encode(TPHKEY_A_START, 80, 80, &a) == 0, "start == stop");
	CHECK(tphkey_bat_encode(TPHKEY_A_STOP, 1, 0, &a) == 0 && a == 0x101,
	    "stop 1: 0x%x", a);

	/* the ranges and the ordering, as thinkpad_acpi's store */
	CHECK(tphkey_bat_encode(TPHKEY_A_START, 100, 100, &a) == EINVAL,
	    "start 100");
	CHECK(tphkey_bat_encode(TPHKEY_A_START, 81, 80, &a) == EINVAL,
	    "start above stop");
	CHECK(tphkey_bat_encode(TPHKEY_A_STOP, 0, 0, &a) == EINVAL, "stop 0");
	CHECK(tphkey_bat_encode(TPHKEY_A_STOP, 101, 0, &a) == EINVAL,
	    "stop 101");
	CHECK(tphkey_bat_encode(TPHKEY_A_STOP, 74, 75, &a) == EINVAL,
	    "stop below start");
}

int
main(void)
{
	check_text();
	check_kbd();
	check_bat();
	CHECK(TPHKEY_A_IS(TPHKEY_A_KBD) && TPHKEY_A_IS(TPHKEY_A_STOP) &&
	    !TPHKEY_A_IS(0) && !TPHKEY_A_IS(5), "TPHKEY_A_IS");
	if (fails == 0)
		printf("tphkey_attr_test: all checks passed\n");
	return (fails != 0);
}
