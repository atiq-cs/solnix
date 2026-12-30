/*
 * test_backlight.c -- userland check of i915_backlight.h, the text the
 * backlight nodes read and write (Linux sysfs brightness semantics).
 * Build: Makefile "test-backlight". -DI915_BL_SABOTAGE must FAIL.
 */
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "../i915_backlight.h"

static int fails;
#define CHECK(c, ...) do { if (!(c)) { fails++; printf("FAIL " __VA_ARGS__); \
	printf("\n"); } } while (0)

/* Parse s against max; expect rc, and want when rc is 0. */
static void
parse(const char *s, uint32_t max, int rc, uint32_t want)
{
	uint32_t v = 0xdeadbeefu;
	int r = i915_bl_parse(s, strlen(s), max, &v);

	CHECK(r == rc, "parse %s (max %u): rc %d, want %d", s, max, r, rc);
	if (r == 0 && rc == 0)
		CHECK(v == want, "parse %s: %u, want %u", s, v, want);
	if (r != 0)
		CHECK(v == 0xdeadbeefu, "parse %s: wrote %u on error", s, v);
}

int
main(void)
{
	char buf[I915_BL_TEXTMAX];
	uint32_t vals[] = { 0, 1, 9, 10, 160, 600, 4294967295u }, i;

	/* What csd and a shell write: the value, with or without "\n". */
	parse("300\n", 600, 0, 300);
	parse("300", 600, 0, 300);
	parse("0\n", 600, 0, 0);
	parse("600\n", 600, 0, 600);
	parse("007", 600, 0, 7);
	/* Linux brightness_store: above max is EINVAL, not a clamp. */
	parse("601\n", 600, EINVAL, 0);
	parse("4294967296", 4294967295u, EINVAL, 0);
	parse("99999999999", 4294967295u, EINVAL, 0);
	/* Not a number. */
	parse("", 600, EINVAL, 0);
	parse("\n", 600, EINVAL, 0);
	parse("-1", 600, EINVAL, 0);
	parse("+1", 600, EINVAL, 0);
	parse(" 1", 600, EINVAL, 0);
	parse("1 ", 600, EINVAL, 0);
	parse("1\n\n", 600, EINVAL, 0);
	parse("0x10", 600, EINVAL, 0);

	/* Format round-trips through parse and ends in one newline. */
	for (i = 0; i < sizeof (vals) / sizeof (vals[0]); i++) {
		size_t n = i915_bl_format(vals[i], buf);
		uint32_t v = 0;
		char want[32];

		(void) snprintf(want, sizeof (want), "%u\n", vals[i]);
		CHECK(n == strlen(want) && memcmp(buf, want, n) == 0,
		    "format %u: %.*s", vals[i], (int)n, buf);
		CHECK(n <= I915_BL_TEXTMAX - 1, "format %u: %zu bytes", vals[i], n);
		CHECK(i915_bl_parse(buf, n, UINT32_MAX, &v) == 0 && v == vals[i],
		    "round trip %u", vals[i]);
	}
	printf("backlight text: %s: %d failure(s)\n", fails ? "FAIL" : "PASS",
	    fails);
	return (fails != 0);
}
